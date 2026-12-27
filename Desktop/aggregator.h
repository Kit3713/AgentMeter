#pragma once
#include "fleet.h"
#include <atomic>

// Qt owns the platform sampler and the loopback socket lifetime. The engine
// constructs the sanitized document and checks the current publication role.
namespace Hub {
inline bool claim() {
    static bool owner=false; // called only on the owning application thread
    if (!owner && QDir().mkpath(root()))
        owner=am_claim_watcher((root()+"/FleetWatcher.lock").toUtf8())==1;
    return owner;
}
inline QJsonObject role() {
    // The socket checks for local role changes on every accept timeout.
    // Avoid opening the usage index or reloading the desktop source catalog.
    const auto path=root()+"/aggregator.json";
    QFile file(path);
    if (QFileInfo(path).isSymLink() || !QFileInfo(path).isFile() ||
        !file.open(QIODevice::ReadOnly) || file.size()>1024) return {};
    const auto document=QJsonDocument::fromJson(file.read(1025));
    if (!document.isObject()) return {};
    const auto r=document.object();
    static const QRegularExpression pattern("\\A[a-f0-9]{32}\\z");
    const auto key=r.value("key").toString();
    if (!Fleet::valid(r.value("name").toString()) || !r.value("share").isBool() || !r.value("key").isString()
        || (key.isEmpty() ? !r.value("share").toBool() : !pattern.match(key).hasMatch())) return {};
    return r;
}
inline bool configure(const QString &name,bool phone,bool share) {
    QStringList args{"hub",name};
    if (phone) args<<"--phone";
    if (share) args<<"--share";
    return command(args).value("enabled").toBool();
}
inline bool disable() {
    return command({"hub","off"}).value("enabled")==false;
}
class Publisher {
    std::atomic<bool> stopping{false};
    std::unique_ptr<QThread> thread;
    std::unique_ptr<Reader> scanner;
public:
    ~Publisher() { stopping=true; if (thread) thread->wait(); }
    QString tick(const Snapshot *gui=nullptr, QJsonObject *history=nullptr) {
        const auto config=role();
        if (config.isEmpty() && !history) return {};
        if (!claim()) return "Using background watcher or storage unavailable";
        bool unavailable=false;
        if (!config["key"].toString().isEmpty() && (!thread || thread->isFinished())) {
            const auto fd=am_phone_open(8098);
            if (fd<0) unavailable=true;
            else {
                const auto serve=[this,fd]{
                    while (!stopping) {
                        const auto r=role();
                        const auto key=r.value("key").toString().toLatin1();
                        if (key.isEmpty()) break;
                        const auto client=am_phone_accept(fd,key.constData());
                        if (client<0) continue;
                        QByteArray bytes;
                        if (role()==r) {
                            const auto value=Engine::query({"manage"},{{"fleetAction","phone"}});
                            if (value.value("v")==1 && role()==r)
                                bytes=QJsonDocument(value).toJson(QJsonDocument::Compact);
                        }
                        am_phone_reply(client,bytes.constData(),bytes.size());
                    }
                    am_phone_close(fd);
                };
                thread.reset(QThread::create(serve));
                thread->start();
            }
        }
        Snapshot current;
        if (!gui) {
            if (!scanner) { scanner=std::make_unique<Reader>(); scanner->warmUp(); QThread::sleep(1); }
            // A history-only watcher needs native counters but no dashboard
            // projection. The shared archive writer takes care of ingestion.
            current=scanner->scan(QDir::homePath(),QSettings().value("local").toString(),false,config.isEmpty());
            if (history) {
                QJsonObject payload{{"fleetAction","watchHistory"},{"load",current.engineImpact.value("load")}};
                if (!config.isEmpty()) payload["indexedPartial"]=current.partial || current.unreadable>0;
                *history=Engine::query({"manage"},payload,current.engineContext);
                if (config.isEmpty()) return {};
            }
            gui=&current;
        }
        const auto row=Fleet::report(*gui,config["name"].toString(),gui->sampleSeconds,false,true);
        if (role()!=config || row.isEmpty() ||
            !Engine::query({"manage"},{{"fleetAction","publish"},{"report",row}}).value("saved").toBool())
            return unavailable ? "Loopback port 8098 unavailable" : "Waiting for a local sample";
        return unavailable ? "Loopback port 8098 unavailable" : "Aggregator running";
    }
};
}
