#pragma once
#include "fleet.h"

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
inline QString id(QString host) { return host.toLower().replace('.','-'); }
inline bool valid(const QString &host) {
    static const QRegularExpression test("\\A[A-Za-z0-9][A-Za-z0-9._-]{0,31}\\z");
    return test.match(host).hasMatch() && Fleet::valid(id(host));
}
inline QJsonObject command(const QStringList &args, int *status=nullptr) {
    int code=0;
    const auto reply=Engine::request({"manage"},{{"fleetAction","command"},
                                                 {"arguments",QJsonArray::fromStringList(args)}},{},false,&code);
    if (status) *status=code ? code : reply.value("exit").toInt();
    return reply.contains("result") ? reply.value("result").toObject() : reply;
}
inline QJsonObject list() { return command({"list"}); }
inline bool add(const QString &host,bool windows,bool models,bool hub=false,const QString &exclude={}) {
    QStringList args{"add",host};
    if (windows) args<<"--windows";
    if (!models) args<<"--no-models";
    if (hub) args<<"--hub";
    if (!exclude.isEmpty()) args<<"--exclude"<<exclude;
    return command(args).value("registered")==id(host);
}
inline bool setPaused(const QString &host,bool pause) {
    const auto result=command({pause ? "pause" : "resume",host});
    return result.value("id")==id(host) && result.value("paused")==pause;
}
inline bool remove(const QString &host) {
    return command({"remove",host}).value("removed")==id(host);
}
struct PollResult {
    QString status;
    bool cliMissing = false, deferred = false, revoked = false;
    static PollResult from(const QJsonObject &result) {
        if (result.contains("error")) return {result.value("error").toString("Fleet unavailable")};
        return {result.value("status").toString("Fleet unavailable"),result.value("cliMissing").toBool(),
                result.value("deferred").toBool(),result.value("revoked").toBool()};
    }
};
inline PollResult pull(const QJsonValue &peer, bool automatic) {
    const auto result=Engine::query({"manage"},{{"fleetAction","poll"},{"id",peer["id"]},
                                                {"automatic",automatic}});
    return PollResult::from(result);
}
inline QJsonObject inventory(bool decorated=false) {
    return Engine::query({"manage"},{{"fleetAction","inventory"},{"decorated",decorated}});
}
inline QString inventoryError(const QJsonObject &result) {
    const auto machines = result.value("machines");
    if (result.contains("error") || !machines.isArray() || !result.value("hosts").isDouble() ||
        (result.value("incomplete").toBool() && machines.toArray().isEmpty())) {
        const auto message = result.value("error").toString();
        return message.isEmpty() ? QString("Check the reports folder and local Fleet settings.") : message;
    }
    return {};
}
}
#include "aggregator.h"
#include "remote.h"

namespace Hub {
inline int cli(QStringList args) {
    args.removeAll("--json");
    const bool watch=args.value(0)=="watch" && !args.contains("--help");
    if (watch && !claim()) {
        QTextStream(stderr)<<"Another watcher owns this profile or storage is unavailable."<<Qt::endl;
        return 2;
    }
    Publisher publisher;
    do {
        QElapsedTimer clock;
        clock.start();
        int status=0;
        auto result=command(args,&status);
        if (watch && !status) {
            QJsonObject history;
            const auto message=publisher.tick(nullptr,args.contains("--history") ? &history : nullptr);
            if (!history.isEmpty()) result["localHistory"]=history;
            if (!message.isEmpty()) QTextStream(stderr)<<message<<Qt::endl;
        }
        if (watch && !Engine::accessCheck({},false,true)) result={};
        const auto bytes=QJsonDocument(result).toJson(QJsonDocument::Compact);
        QFile output;
        if (!output.open(stdout,QIODevice::WriteOnly) || output.write(bytes)!=bytes.size() ||
            !output.putChar('\n') || !output.flush()) return 2;
        if (!watch || status || args.contains("--once")) return status;
        const auto delay=std::chrono::minutes(1)-clock.durationElapsed();
        if (delay>std::chrono::nanoseconds::zero()) QThread::sleep(delay);
    } while (watch);
    return 0;
}
}
