#pragma once
#include "accounts.h"
#include "engine.h"
#include "meter.h"
#include "quotaschedule.h"

// Qt adapts platform I/O and existing settings. Eligibility, observation
// merging, parsing and independent plan windows belong to the Swift engine.
namespace Limits {
inline QStringList providers() {
    QStringList names;
    for (const auto &p : Accounts::all()) names << p.name();
    return names;
}
inline QString key(int provider, int minutes) {
    return (provider >= 4 ? Accounts::all().at(provider).key : QString::number(provider))
        + "/" + QString::number(minutes);
}
// The display snapshot already contains the eligible windows. Keep its
// numeric percentage until the gauge and its label are drawn separately.
struct Balance {
    double left=-1;
    int minutes=0;
};
inline Balance tightest(const QJsonObject &windows,int provider) {
    Balance result;
    if (provider<0) return result;
    for (int minutes:{300,10080}) {
        const auto row=windows.value(key(provider,minutes)).toObject();
        const auto left=row.value("remainingPct").toDouble(-1);
        if (left>=0 && left<=100 && (!result.minutes || left<result.left)) result={left,minutes};
    }
    return result;
}
inline QString gaugeNumber(double percent,int decimals=0) {
    if (percent<0 || !qIsFinite(percent)) return QStringLiteral("—");
    if (percent>0 && percent<1) return QStringLiteral("<1");
    if (percent>99 && percent<100) return QStringLiteral(">99");
    return QLocale().toString(percent,'f',decimals);
}
inline QJsonObject adapt(const QString &operation, const QJsonObject &payload = {}) {
    // The immutable account catalog lasts for the same lifetime as the reader.
    // Do not enumerate folders, prices or SQLite feeds to paint a window.
    static const auto profile = qEnvironmentVariableIsSet("AGENTMETER_TEST_HOME")
        ? QJsonObject{} : Engine::context();
    return Engine::query({"quota-bridge", operation}, payload, profile);
}
inline QJsonObject fresh(const QJsonObject &limits, qint64 now) {
    if (limits.isEmpty()) return {};
    return adapt("fresh", {{"windows",limits}, {"now",now}}).value("windows").toObject();
}
inline QJsonObject merge(const QJsonObject &limits, const QJsonObject &updates, qint64 now) {
    if (updates.isEmpty()) return fresh(limits, now);
    return adapt("merge", {{"windows",limits}, {"updates",updates}, {"now",now}}).value("windows").toObject();
}
inline void observe(QJsonObject &limits, int provider, int minutes, double used, qint64 reset, qint64 at,
                    const QString &source, const QString &plan = {}) {
    if (provider < 0 || provider >= Accounts::all().size()) return;
    const auto response = adapt("observe", {{"account",Accounts::all().at(provider).key},
        {"windows",limits}, {"minutes",minutes}, {"usedPct",used}, {"observed",at},
        {"reset",reset}, {"source",source}, {"plan",plan}});
    if (response.contains("windows")) limits = response.value("windows").toObject();
}
inline void codex(QJsonObject &limits, const QJsonObject &q, qint64 at, bool account, int provider = 0) {
    if (provider < 0 || provider >= Accounts::all().size()) return;
    const auto response = adapt("codex", {{"windows",limits}, {"plan",q}, {"observed",at},
        {"signedIn",account}, {"account",Accounts::all().at(provider).key}});
    if (response.contains("windows")) limits = response.value("windows").toObject();
}
inline void local(QJsonObject &limits, const QString &home, qint64 now) {
    if (home != QDir::homePath()) { limits = fresh(limits,now); return; }
    limits = adapt("local", {{"windows",limits},{"now",now}}).value("windows").toObject();
}
inline QString statusPath(int p = 1) {
    const auto directory = qEnvironmentVariableIsSet("AGENTMETER_TEST_HOME")
        ? QDir(qEnvironmentVariable("AGENTMETER_TEST_HOME")).filePath("data/qt")
        : QStandardPaths::writableLocation(QStandardPaths::AppLocalDataLocation);
    return directory + "/claude-windows" + (p == 1 ? QString() : "-" + Accounts::all().at(p).key) + ".json";
}
inline int statusLine(int p = 1) {
    if (p < 0 || p >= Accounts::all().size() || Accounts::all().at(p).kind != 1) return 1;
    QFile input;
    if (!input.open(stdin,QIODevice::ReadOnly)) return 1;
    constexpr qsizetype maximum = 1048576;
    QByteArray bytesIn;
    while (bytesIn.size() <= maximum) {
        const auto part = input.read(qMin<qsizetype>(65536, maximum + 1 - bytesIn.size()));
        if (part.isEmpty()) break;
        bytesIn += part;
    }
    if (bytesIn.size() > maximum) return 0;
    const auto document = QJsonDocument::fromJson(bytesIn);
    if (!document.isObject()) return 0;
    const auto rates = document.object().value("rate_limits").toObject();
    QJsonObject counters;
    for (const auto *name : {"five_hour","seven_day"}) {
        const auto row = rates.value(name).toObject();
        if (!row.isEmpty()) counters[name] = QJsonObject{{"used_percentage",row.value("used_percentage")},
                                                        {"resets_at",row.value("resets_at")}};
    }
    if (qEnvironmentVariableIsSet("AGENTMETER_TEST_HOME") &&
        !Engine::query({"index","status"}).value("testProfile").toBool()) return 1;
    const auto path = statusPath(p);
    if (QFileInfo(path).isSymLink() || !QDir().mkpath(QFileInfo(path).absolutePath())) return 1;
    QLockFile lock(path + ".lock");
    if (!lock.tryLock(150)) return 1;
    QJsonObject previous;
    QFile old(path);
    if (old.exists()) {
        if (!old.open(QIODevice::ReadOnly) || old.size() > 8192) return 1;
        const auto doc = QJsonDocument::fromJson(old.read(8192));
        if (doc.isObject()) previous = doc.object();
        old.close();
    }
    const auto response = adapt("receipt", {{"account",Accounts::all().at(p).key},
                                           {"rates",counters}, {"windows",previous}});
    if (response.contains("error")) return 1;
    if (response.value("changed").toBool()) {
        if (!response.value("receipt").isObject()) return 1;
        const auto bytes = QJsonDocument(response.value("receipt").toObject()).toJson(QJsonDocument::Compact);
        QSaveFile output(path);
        if (!output.open(QIODevice::WriteOnly)) return 1;
        if (!QFileInfo::exists(path)) output.setPermissions(QFileDevice::ReadOwner | QFileDevice::WriteOwner);
        if (output.write(bytes) != bytes.size() || !output.commit()) return 1;
    }
    const auto summary = response.value("summary").toString();
    if (!summary.isEmpty()) QTextStream(stdout) << summary << Qt::endl;
    return 0;
}

#ifdef Q_OS_WIN
// Windows pipes transport the existing Codex and agy responses to the shared
// parser. Claude needs a real pseudoconsole, provided by SharedCore instead.
inline QByteArray readPipe(const QString &tool, int provider) {
    if (tool != "agy" && tool != "codex") return {};
    auto env = QProcessEnvironment::systemEnvironment();
    auto paths = env.value("PATH").split(QDir::listSeparator(), Qt::SkipEmptyParts);
    paths.prepend(QDir::homePath() + "/.local/bin");
    const auto binary = QStandardPaths::findExecutable(tool, paths);
    if (binary.isEmpty()) return {};
    QProcess child;
    const bool codex = tool == "codex";
    if (codex) {
        const auto folder = Accounts::all().at(provider).folder;
        if (!QFileInfo(folder).absoluteDir().exists()) return {};
        env.insert("CODEX_HOME",QFileInfo(folder).absolutePath());
    }
    child.setProcessEnvironment(env);
    child.setWorkingDirectory(QDir::homePath());
    child.setStandardErrorFile(QProcess::nullDevice());
    child.start(binary,QStringList{codex ? "app-server" : "usage"});
    if (!child.waitForStarted(2000)) return {};
    if (codex) {
        const auto request = adapt("request").value("request").toString().toUtf8();
        if (request.isEmpty() || child.write(request) != request.size()) {
            child.kill();
            child.waitForFinished(500);
            return {};
        }
    } else child.closeWriteChannel();
    QElapsedTimer timer;
    timer.start();
    QByteArray bytes;
    constexpr int maximum = 262144;
    while (timer.elapsed() < 12000 && child.state()!=QProcess::NotRunning && bytes.size() <= maximum) {
        child.waitForReadyRead(250);
        bytes += child.read(maximum + 1 - bytes.size());
        if (codex && bytes.contains("\"rateLimits") && bytes.endsWith('\n')) break;
    }
    const bool complete = codex || (child.state() == QProcess::NotRunning &&
                                    child.exitStatus() == QProcess::NormalExit && child.exitCode() == 0);
    if (child.state()!=QProcess::NotRunning) {
        child.terminate();
        if (!child.waitForFinished(500)) { child.kill(); child.waitForFinished(500); }
    }
    if (bytes.size() <= maximum) bytes += child.read(maximum + 1 - bytes.size());
    return complete && bytes.size() <= maximum ? bytes : QByteArray();
}
#endif

inline QJsonObject check(const QString &tool, int provider, const QuotaSchedule::Ticket &attempt) {
    if (qEnvironmentVariableIsSet("AGENTMETER_TEST_HOME")) return {};
    if (!attempt || !attempt->begin()) return {};
    QJsonObject payload = {{"tool",tool},{"approved",true}};
    if (tool != "agy") payload["account"] = Accounts::all().at(provider).key;
#ifdef Q_OS_WIN
    if (tool != "claude") {
        payload["bytes"] = QString::fromLatin1(readPipe(tool, provider).toBase64());
        return adapt("response",payload);
    }
#endif
    return adapt("check",payload);
}
}
