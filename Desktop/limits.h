#pragma once
#include "accounts.h"
#include "meter.h"

namespace Limits {
inline QStringList providers() { QStringList out;
    for (const auto &p:Accounts::all()) out << p.name();
    return out; }
inline QString key(int provider, int minutes)
{
    return (provider>=4 ? Accounts::all().at(provider).key : QString::number(provider))+"/"+QString::number(minutes);
}
inline void observe(QJsonObject &limits,int provider,int minutes,double used,qint64 reset,qint64 at,
                    QString source,QString plan = {})
{
    if (provider<0 || provider>=Accounts::all().size() || (minutes!=300 && minutes!=10080) ||
        used<0 || used>100 || reset<=at || at<=0 || at>QDateTime::currentSecsSinceEpoch()+5) return;
    const auto k = key(provider,minutes);
    if (limits.value(k)["observed"].toInteger()>at) return;
    QJsonObject row{{"provider",providers()[provider]},{"minutes",minutes},{"usedPct",used},
                    {"remainingPct",100-used},{"reset",reset},{"observed",at},{"source",source}};
    if (minutes==10080 && am_weekly_plan(Accounts::all().at(provider).kind,plan.toUtf8().constData())) row["plan"] = plan;
    limits.insert(k,row);
}
inline QJsonObject fresh(const QJsonObject &limits, qint64 now)
{
    QJsonObject out;
    for (int p=0;p<Accounts::all().size();++p) {
        for (int m : {10080,300}) {
            const auto k = key(p,m);
            const auto sample = limits.value(k).toObject();
            const auto plan = out.value(key(p,10080))["plan"].toString();
            if (am_quota_fresh(Accounts::all().at(p).kind,m,sample["usedPct"].toDouble(-1),sample["reset"].toInteger(),
                               sample["observed"].toInteger(),now))
                out[k] = sample;
            else if (m==300 && am_weekly_plan(Accounts::all().at(p).kind,plan.toUtf8().constData()))
                out[k] = QJsonObject{{"plan",out.value(key(p,10080))["plan"]},{"uncapped",true}};
        }
    }
    return out;
}

inline void codex(QJsonObject &limits, const QJsonObject &q, qint64 at, bool account,int provider=0)
{
    if (q["limit_id"].toString("codex")!="codex" || q["limitId"].toString("codex")!="codex") return;
    for (auto slot : {"primary","secondary"}) {
        const auto w = q[slot].toObject();
        const auto m = w[account?"windowDurationMins":"window_minutes"].toInt();
        const auto tier = q[account?"planType":"plan_type"].toString().toLower();
        const auto plan = m==10080 && QByteArray(slot)=="primary" && q["secondary"].isNull() ?
            QMap<QString,QString>{{"promax","Pro Max"},{"prolite","Pro Lite"},{"pro","Pro"}}.value(tier) : QString();
        observe(limits,provider,m,w[account?"usedPercent":"used_percent"].toDouble(-1),
                w[account?"resetsAt":"resets_at"].toInteger(),at,account?"Codex account":"Codex session",plan);
    }
}

inline QString statusPath(int p=1)
{
    return QStandardPaths::writableLocation(QStandardPaths::AppLocalDataLocation)+"/claude-windows"+(p==1 ? QString() : "-"+Accounts::all().at(p).key)+".json";
}
inline int statusLine(int p=1)
{
    QFile input;
    if (!input.open(stdin,QIODevice::ReadOnly)) return 1;
    const auto rates = QJsonDocument::fromJson(input.read(1048576)).object().value("rate_limits").toObject();
    if (rates.isEmpty()) return 0;
    const auto path = statusPath(p);
    if (!QDir().mkpath(QFileInfo(path).absolutePath())) return 1;
    QLockFile lock(path+".lock");
    if (!lock.tryLock(150)) return 1;
    QJsonObject limits;
    QFile old(path);
    if (old.open(QIODevice::ReadOnly)) limits = QJsonDocument::fromJson(old.read(8192)).object();
    old.close();
    const auto now = QDateTime::currentSecsSinceEpoch();
    QStringList summary;
    for (int m : {300,10080}) {
        const auto w = rates[m==300?"five_hour":"seven_day"].toObject();
        const auto used = w["used_percentage"].toDouble(-1);
        const auto reset = w["resets_at"].toInteger();
        if (used<0 || used>100 || reset<=now) continue;
        observe(limits,p,m,used,reset,now,"Claude status line");
        summary << QString("%1 %2% left").arg(m==300?"5h":"7d").arg(100-used);
    }
    if (summary.isEmpty()) return 0;
    QTextStream(stdout)<<summary.join("   ")<<Qt::endl;
    QSaveFile output(path);
    const auto bytes = QJsonDocument(fresh(limits,now)).toJson(QJsonDocument::Compact);
    return output.open(QIODevice::WriteOnly) && output.write(bytes)==bytes.size() && output.commit() ? 0 : 1;
}

inline void local(QJsonObject &limits, const QString &home, qint64 now)
{
    for (int p=1;p<Accounts::all().size();++p) {
    if (Accounts::all().at(p).kind!=1) continue;
    QFile f(statusPath(p));
    if (f.open(QIODevice::ReadOnly)) {
        const auto values = QJsonDocument::fromJson(f.read(8192)).object();
        for (int m : {300,10080}) {
            const auto w = values.value(key(p,m));
            observe(limits,p,m,w["usedPct"].toDouble(-1),w["reset"].toInteger(),
                    w["observed"].toInteger(),"Claude status line");
        }
    }
    }
#ifdef Q_OS_MACOS
    QFile mac(home+"/Library/Application Support/AgentMeter/snapshot.json");
    if (mac.open(QIODevice::ReadOnly)) {
        const auto root = QJsonDocument::fromJson(mac.read(4194304)).object();
        const auto age = now-root["updated"].toInteger();
        if (age>=-5 && age<=90) {
            for (QJsonValue w : root["limits"].toArray())
                if (w["provider"].toInt(-1)<4) observe(limits,w["provider"].toInt(-1),w["minutes"].toInt(),w["used"].toDouble(-1),
                        w["reset"].toInteger(),w["time"].toInteger(),"Mac collector",w["weeklyOnlyPlan"].toString());
        }
    }
#else
    Q_UNUSED(home)
#endif
    limits = fresh(limits,now);
}

inline void check(QJsonObject &limits, bool ag,int provider=0)
{
    auto paths = QProcessEnvironment::systemEnvironment().value("PATH").split(QDir::listSeparator(),Qt::SkipEmptyParts);
    paths.prepend(QDir::homePath()+"/.local/bin");
#ifdef Q_OS_MACOS
    paths << "/opt/homebrew/bin" << "/Applications/Codex.app/Contents/Resources";
#endif
    const auto binary = QStandardPaths::findExecutable(ag?"agy":"codex",paths);
    if (binary.isEmpty()) return;
    QProcess p;
    if (!ag) {
        const auto folder=Accounts::all().at(provider).folder;
        if (!QFileInfo(folder).absoluteDir().exists()) return;
        auto env=QProcessEnvironment::systemEnvironment();
        env.insert("CODEX_HOME",QFileInfo(folder).absolutePath());
        p.setProcessEnvironment(env);
    }
    p.setWorkingDirectory(QDir::homePath());
    p.setStandardErrorFile(QProcess::nullDevice());
    p.start(binary,QStringList{ag?"usage":"app-server"});
    if (!p.waitForStarted(2000)) return;
    if (!ag) p.write(R"({"id":1,"method":"initialize","params":{"clientInfo":{"name":"agentmeter","title":"AgentMeter","version":"0.6.1"}}}
{"method":"initialized","params":{}}
{"id":2,"method":"account/rateLimits/read","params":{}}
)");
    else p.closeWriteChannel();
    QElapsedTimer timer;
    timer.start();
    QByteArray bytes;
    while (timer.elapsed()<8000 && p.state()!=QProcess::NotRunning && bytes.size()<1048576) {
        p.waitForReadyRead(250);
        bytes += p.readAllStandardOutput();
        if (!ag && bytes.contains("\"rateLimits\"") && bytes.endsWith('\n')) break;
    }
    if (p.state()!=QProcess::NotRunning) {
        p.terminate();
        if (!p.waitForFinished(500)) { p.kill(); p.waitForFinished(500); }
    }
    bytes += p.readAllStandardOutput();
    const auto at = QDateTime::currentSecsSinceEpoch();
    for (auto line : bytes.split('\n')) {
        if (!ag) {
            const auto msg = QJsonDocument::fromJson(line).object();
            if (msg["id"].toInt()!=2) continue;
            const auto result = msg["result"].toObject();
            auto q = result["rateLimitsByLimitId"]["codex"].toObject();
            if (q.isEmpty()) q = result["rateLimits"].toObject();
            codex(limits,q,at,true,provider);
            continue;
        }
        auto fields = line.toLower().split('\t');
        if (fields.size()<4) continue;
        const auto label = fields[1];
        const int provider = fields[0].contains("gemini") ? 2 :
            (fields[0].contains("claude") || fields[0].contains("gpt")) ? 3 : -1;
        const int minutes = label.contains("week") ? 10080 :
            (label.contains("five hour") || label.contains("5 hour") || label.contains("5h")) ? 300 : 0;
        if (label.contains("remaining")==label.contains("used") || fields[2].contains(char(0))) continue;
        const auto value = am_usage_percentage(fields[2].constData());
        if (value<0) continue;
        const auto reset = QDateTime::fromString(QString::fromUtf8(line.split('\t')[3].trimmed()),Qt::ISODate).toSecsSinceEpoch();
        observe(limits,provider,minutes,label.contains("remaining") ? 100-value : value,reset,at,"agy usage");
    }
}
}
