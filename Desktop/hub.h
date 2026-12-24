#pragma once
#include <QtConcurrent/QtConcurrentRun>
#include "fleet.h"

// Same local JSON connection and sample formats as the Swift hub. The only
// remote operation is a bounded, noninteractive AgentMeter report.
namespace Hub {
inline QString root() {
#ifdef Q_OS_WIN
    return QStandardPaths::writableLocation(QStandardPaths::AppLocalDataLocation);
#elif defined(Q_OS_MACOS)
    return QDir::homePath()+"/Library/Application Support/AgentMeter";
#else
    return QDir::homePath()+"/.local/share/AgentMeter";
#endif
}
inline QString cache() { return root()+"/DirectFleet"; }
inline QString config() { return root()+"/FleetConnections"; }
inline QString id(QString host) { return host.toLower().replace('.','-'); }
inline bool valid(const QString &host) {
    static const QRegularExpression test("\\A[A-Za-z0-9][A-Za-z0-9._-]{0,31}\\z");
    return test.match(host).hasMatch() && Fleet::valid(id(host));
}
inline QString sample(QString host) { return cache()+"/"+id(host)+".agentmeter.json"; }
inline QString settings(QString host) { return config()+"/"+id(host)+".json"; }
inline QJsonObject json(const QString &path,int limit) {
    QFile f(path);
    if (QFileInfo(path).isSymLink() || !QFileInfo(path).isFile() || f.size()>limit || !f.open(QIODevice::ReadOnly)) return {};
    return QJsonDocument::fromJson(f.read(limit+1)).object();
}
inline QJsonArray list() {
    QJsonArray result;
    for (const auto &name : QDir(config()).entryList({"*.json"},QDir::Files|QDir::NoSymLinks)) {
        auto p=json(config()+"/"+name,1024);
        const auto host=p.value("host").toString();
        if (!valid(host) || id(host)+".json"!=name || !p.value("windows").isBool() || !p.value("models").isBool()) continue;
        result.append(QJsonObject{{"host",host},{"id",id(host)},{"windows",p["windows"]},{"models",p["models"]}});
        if (result.size()==16) break;
    }
    return result;
}
inline bool add(QString host,bool windows,bool models) {
    if (!valid(host) || !QDir().mkpath(config())) return false;
    for (QJsonValue p : list()) if (p["id"]==id(host))
        return p["host"]==host && p["windows"].toBool()==windows && p["models"].toBool()==models;
    if (list().size()>=16) return false;
    QFile f(settings(host));
    const auto bytes=QJsonDocument(QJsonObject{{"host",host},{"windows",windows},{"models",models}}).toJson(QJsonDocument::Compact);
    if (!f.open(QIODevice::WriteOnly|QIODevice::NewOnly,QFile::ReadOwner|QFile::WriteOwner)) return false;
    if (f.write(bytes)==bytes.size() && f.flush()) return true;
    f.remove();
    return false;
}
inline bool remove(QString host) {
    if (!valid(host)) return false;
    for (QJsonValue p : list()) if (p["id"]==id(host)) {
        if (!QFile::remove(settings(host))) return false;
        return !QFileInfo::exists(sample(host)) || QFile::remove(sample(host));
    }
    return false;
}
inline QStringList arguments(QJsonValue peer) {
    const auto host=peer["host"].toString();
    if (!valid(host)) return {};
    QString report=" report --name "+id(host)+" --details --snapshot";
    if (peer["models"].toBool()) report+=" --models";
    QString cmd;
    if (peer["windows"].toBool()) {
        QString script="$x=Join-Path $env:LOCALAPPDATA 'Programs\\AgentMeter\\agentmeter.exe';"
            "if (!(Test-Path -LiteralPath $x)) { $x=(Get-Command agentmeter.exe -CommandType Application -ErrorAction SilentlyContinue | Select-Object -First 1).Source };"
            "if (!$x) {exit 41}; & $x"+report+"; exit $LASTEXITCODE";
        QByteArray utf16;
        for (QChar c : script) { utf16.append(c.toLatin1()); utf16.append(char(0)); }
        cmd="powershell.exe -NoProfile -NonInteractive -EncodedCommand "+QString::fromLatin1(utf16.toBase64());
    } else cmd="PATH=\"$HOME/.local/bin:/opt/homebrew/bin:/usr/local/bin:$PATH\"; export PATH; agentmeter"+report;
    return {"-T","-oBatchMode=yes","-oStrictHostKeyChecking=yes","-oConnectTimeout=6","-oForwardAgent=no",
        "-oClearAllForwardings=yes","-oPermitLocalCommand=no","-oRequestTTY=no","--",host,cmd};
}
inline bool save(QJsonValue peer,QByteArray raw) {
    const auto host=peer["host"].toString();
    if (!valid(host) || raw.size()>524288 || !list().contains(peer)) return false;
    auto r=QJsonDocument::fromJson(raw).object();
    const auto t=r.value("timestamp").toInteger();
    const auto now=QDateTime::currentSecsSinceEpoch();
    qint64 tokens=0,agents=0;
    if (t<now-150 || t>now+10 || r.value("id")!=id(host) || r.value("version").toInt()!=1 ||
        (r.value("platform")=="Windows")!=peer["windows"].toBool() || !Fleet::decode(r,tokens,agents,true)) return false;
    const auto path=sample(host);
    auto previous=json(path,524288);
    QJsonArray history;
    if (Fleet::decode(previous,tokens,agents,true)) {
        const auto last=previous.value("timestamp").toInteger();
        if (last>t && last<=now+10) return true;
        history=previous.value("history").toArray();
    }
    if (!peer["models"].toBool()) {
        r.remove("models");
        auto groups=r.value("readings").toObject();
        groups.remove("models");
        for (const auto &key : groups.keys()) {
            QJsonArray rows;
            for (auto row : groups.value(key).toArray()) {
                auto entry=row.toObject(); entry.remove("model"); rows.append(entry);
            }
            groups[key]=rows;
        }
        r["readings"]=groups;
    }
    Fleet::includeHistory(r,history,524288);
    auto bytes=QJsonDocument(r).toJson(QJsonDocument::Compact);
    if (bytes.size()>524288 || !QDir().mkpath(cache()) || QFileInfo(path).isSymLink()) return false;
    QSaveFile file(path);
    if (!file.open(QIODevice::WriteOnly)) return false;
#ifndef Q_OS_WIN
    if (!file.setPermissions(QFile::ReadOwner|QFile::WriteOwner)) return false;
#endif
    if (file.write(bytes)!=bytes.size() || !list().contains(peer) || !file.commit()) return false;
    if (!list().contains(peer)) QFile::remove(path);
    return true;
}
inline QString pull(QJsonValue peer) {
    const auto args=arguments(peer);
    if (args.isEmpty() || !list().contains(peer)) return "Invalid host";
    QProcess ssh;
    ssh.setStandardInputFile(QProcess::nullDevice());
    ssh.setStandardErrorFile(QProcess::nullDevice());
#ifdef Q_OS_WIN
    const auto exe=QDir::fromNativeSeparators(qEnvironmentVariable("SystemRoot"))+"/System32/OpenSSH/ssh.exe";
#else
    const QString exe="/usr/bin/ssh";
#endif
    ssh.start(exe,args);
    if (!ssh.waitForStarted(2000)) return "OpenSSH unavailable";
    QElapsedTimer deadline;
    deadline.start();
    QByteArray data;
    while (ssh.state()!=QProcess::NotRunning && deadline.elapsed()<22000 && data.size()<=524288) {
        ssh.waitForReadyRead(250);
        data+=ssh.read(524289-data.size());
    }
    if (ssh.state()!=QProcess::NotRunning) { ssh.kill(); ssh.waitForFinished(1000); return "Timeout or oversized report"; }
    data+=ssh.read(524289-data.size());
    if (ssh.exitStatus()!=QProcess::NormalExit || ssh.exitCode()) return ssh.exitCode()==255 ?
        "Check SSH and trusted host key" : "Check remote CLI version and system type";
    return save(peer,data) ? "ok" : "Invalid report or local cache unavailable";
}
} // namespace Hub

namespace Hub {
inline int cli(QStringList args) {
    args.removeAll("--json");
    auto send=[](const QJsonObject &data,int status=0) {
        QTextStream(stdout)<<QJsonDocument(data).toJson(QJsonDocument::Compact)<<Qt::endl;
        return status;
    };
    auto help=[&](int code=1) {
        return send({{"fleet","add HOST [--windows] [--no-models] | list | remove HOST | refresh [HOST] | watch | --by hosts|providers|models|agents|quotas|processes|usage|history [--host HOST] [--filter TEXT] [--details] [--limit 1..100] [--json]"},{"network","Only watch and refresh contact registered hosts."}},code);
    };
    if (args.contains("--help") || args.value(0)=="help") return help(0);
    const auto action=args.value(0),name=args.value(1);
    if (action=="list") return args.size()==1 ? send({{"connections",list()}}) : help();
    if (action=="add") {
        for (int i=2;i<args.size();++i)
            if (!QStringList{"--windows","--no-models","--models"}.contains(args[i])) return help();
        if (!valid(name) || (args.contains("--models") && args.contains("--no-models"))) return help();
        if (!add(name,args.contains("--windows"),!args.contains("--no-models"))) return send({{"error","Could not save host. Check alias and connection limit."}},2);
        return send({{"registered",id(name)},{"models",!args.contains("--no-models")}});
    }
    if (action=="remove") {
        if (args.size()!=2 || !remove(name)) return help();
        return send({{"removed",id(name)}});
    }
    if (action=="refresh" || action=="watch") {
        if (args.size()>(action=="watch" ? 1 : 2)) return help();
        do {
            QElapsedTimer clock; clock.start();
            QJsonObject results;
            bool failure=false;
            auto peers=list();
            QList<QFuture<QString>> tasks;
            QStringList names;
            for (QJsonValue peer : peers) {
                if (!name.isEmpty() && peer["id"]!=id(name)) continue;
                names<<peer["id"].toString();
                tasks.append(QtConcurrent::run([peer]{return pull(peer);}));
            }
            if (!name.isEmpty() && names.isEmpty()) return help();
            for (int i=0;i<tasks.size();++i) {
                auto result=tasks[i].result();
                results[names[i]]=result; failure|=result!="ok";
            }
            send({{"results",results}});
            if (action=="refresh") return failure ? 2 : 0;
            QThread::msleep(qMax<qint64>(0,60000-clock.elapsed()));
        } while (true);
    }
    const bool details=args.removeAll("--details")>0;
    QMap<QString,QString> opt;
    while (!args.isEmpty()) {
        const auto key=args.takeFirst();
        if (args.isEmpty() || opt.contains(key) || !QStringList{"--host","--by","--filter","--limit"}.contains(key)) return help();
        opt[key]=args.takeFirst();
    }
    const auto group=opt.value("--by","hosts"),host=id(opt.value("--host")),filter=opt.value("--filter");
    const auto limit=opt.value("--limit","10").toInt();
    if (limit<1 || limit>100 || !QStringList{"hosts","providers","models","agents","quotas","processes","usage","history"}.contains(group)) return help();
    const auto fleet=Fleet::read(QSettings().value("fleetFolder").toString(),cache());
    QList<QPair<double,QJsonObject>> rows;
    QSet<QString> seen;
    QJsonArray included;
    int fresh=0,stale=0,partial=0;
    qint64 tokens=0,agents=0;
    for (QJsonValue r : fleet["machines"].toArray()) {
        const auto key=r["id"].toString();
        if (!host.isEmpty() && key!=host) continue;
        seen.insert(key);
        const bool live=r["fresh"].toBool();
        if (live) ++fresh; else ++stale;
        if (!live && group!="hosts") continue;
        if (live && r["tokensPartial"].toBool()) ++partial;
        auto append=[&](QJsonObject row,double score) {
            if (!filter.isEmpty() && !(key+" "+row.value("tool").toString()+" "+row.value("model").toString()).contains(filter,Qt::CaseInsensitive)) return;
            row["connection"]=r["connection"]; row["host"]=key; row["ageSeconds"]=qMax<qint64>(0,r["ageSeconds"].toInteger());
            rows.append(qMakePair(score,row));
        };
        if (group=="hosts") {
            qint64 n=0,a=0;
            auto copy=r.toObject();
            if (!Fleet::decode(copy,n,a)) continue;
            if (live) { tokens+=n; agents+=a; included.append(r); }
            QJsonObject summary{{"fresh",live},{"platform",r["platform"]},{"tokens",n},{"agents",a},{"aiCPUPercent",r["aiCPUPercent"]},
                {"memoryBytes",r["aiMemoryBytes"]},{"details",r["readings"].isObject()},{"truncated",r["truncated"]}};
            for (const auto &key:{QString("read"),QString("write"),QString("directWrite"),QString("childWrite"),QString("diskRead"),QString("diskWrite")})
                summary[key+"Bps"]=r[key+"BytesPerSecond"];
            if (details && live && r["localUsage"].isArray()) summary["savings"]=Savings::estimate(r["localUsage"].toArray());
            append(summary,r["aiCPUPercent"].toDouble(-1));
        } else if (group=="providers") {
            for (QJsonValue t : r["tools"].toArray()) {
                const auto total=t["input"].toInteger()+t["cached"].toInteger()+t["output"].toInteger();
                QJsonObject row=details ? t.toObject() : QJsonObject{{"agents",t["agents"]},{"cpuPct",t["cpuPercent"]},{"estimatedUSD",t["estimatedUSD"]}};
                row["tool"]=t["id"]; row["total"]=total;
                append(row,total);
            }
        } else if (group=="history") {
            for (QJsonValue point : r["history"].toArray()) {
                const auto p=point.toArray();
                QJsonObject row{{"timestamp",p.at(0)}};
                int i=1;
                for (QString field : {"cpuPct","memoryBytes","writeBps","runtimeCPUPercent"}) {
                    if (p.at(i).toDouble()>=0) row[field]=p.at(i).toDouble()/((i==1 || i==4)?10.:1.);
                    ++i;
                }
                append(row,p.at(0).toDouble());
            }
        } else {
            const auto readings=r["readings"][group].toArray();
            if (readings.isEmpty() && group=="models") for (QJsonValue m : r["models"].toArray())
                append(m.toObject(),m["input"].toDouble()+m["cached"].toDouble()+m["output"].toDouble());
            for (QJsonValue m : readings) {
                auto v=m["values"].toObject();
                QJsonObject row=details ? v : QJsonObject{};
                row["tool"]=m["tool"]; row["model"]=m["model"];
                for (QString field : {"total","output","estimatedUSD","running","last15mUncached","cpuPct","memoryBytes","minutes","remainingPct","reset","uncapped","sourceIndex"})
                    if (v.contains(field)) row[field]=v.value(field);
                const auto sort=group=="agents" ? "last15mUncached" : group=="processes" ? "cpuPct" : group=="quotas" ? "usedPct" : "total";
                append(row,v.value(sort).toDouble(v.value("total").toDouble(-1)));
            }
        }
    }
    std::stable_sort(rows.begin(),rows.end(),[](const auto &a,const auto &b){return a.first>b.first;});
    QJsonArray top,missing;
    for (int i=0;i<limit && i<rows.size();++i) top.append(rows[i].second);
    for (QJsonValue p : list()) if (!seen.contains(p["id"].toString()) && (host.isEmpty() || host==p["id"])) missing.append(p["id"]);
    QJsonObject out{{"fresh",fresh},{"stale",stale},{"partial",partial},{"rows",top},{"matches",int(rows.size())},{"missing",missing}};
    if (group=="hosts") {
        out["tokens"]=tokens; out["estimatedAgents"]=agents;
        const auto totals=Fleet::resources(included);
        for (auto it=totals.begin();it!=totals.end();++it) out[it.key()]=it.value();
    }
    return send(out);
}
}
