#pragma once

// Included by PrivateReview.h after Target and the dedicated desktop bridge.
// This is deliberately separate from timer events, dashboard snapshots,
// support reports and the glance stream.
namespace Dashboard::PrivateReview {
struct Notice {
    Target target{QJsonObject{}};
    QString token,muted,announced;
    qint64 checked=0,expires=0,sharedUntil=0;
    bool partial=false,reviewable=false,interrupted=false;
    std::shared_ptr<std::atomic_bool> enabled=std::make_shared<std::atomic_bool>(true);
    bool live(qint64 time) const {
        return !interrupted && checked>0 && checked>=time-150 && checked<=time+10 && target.available() &&
            (!target.remote || expires>time);
    }
    bool accept(const QJsonObject &reply,qint64 time) {
        const auto stamp=reply["asOf"].toInteger();
        const auto end=reply["expiresAt"].toInteger();
        const auto id=reply["token"].toString();
        const bool pending=reply["pending"].toBool();
        interrupted=reply.contains("error") || !reply["fresh"].toBool() || !target.available() ||
            stamp<time-150 || stamp>time+10 || stamp<checked || (target.remote && end<=time) ||
            !reply["partial"].isBool() || !reply["pending"].isBool() || !reply["canReview"].isBool() ||
            (pending ? !validID(id) : reply.contains("token"));
        // Neither a transient outage nor an ordinary quiet sample is an
        // acknowledgment. Only the exact ID the operator reviewed can clear.
        if (interrupted) return false;
        checked=stamp;
        expires=end;
        sharedUntil=target.remote ? 0 : reply["sharedUntil"].toInteger();
        partial=reply["partial"].toBool();
        reviewable=reply["canReview"].toBool();
        if (!pending || id==muted) return false;
        token=id;
        return announced!=token;
    }
    bool dismiss(const QString &expected) {
        if (expected.isEmpty() || token!=expected) return false;
        muted=token;
        token.clear();
        return true;
    }
};

// App-owned. Closing a page/dialog does not own or stop this subscription.
// Only opt-in switches and the stable IDs of selected reporters reach settings.
// A single local lane keeps monitor-stop ordered relative to previous starts.
// Remote checks are serialized separately and never queue an extra poll.
class Notices final : public QObject {
    Q_DISABLE_COPY_MOVE(Notices)
    Q_DECLARE_TR_FUNCTIONS(Notices)
    QMap<QString,Notice> watches;
    QTimer heartbeat;
    QSettings *settings=nullptr;
    Invoke invoke=bridge;
    std::function<QJsonArray()> inventory=[] {
        const auto result=Engine::query({"manage","list","--dashboard","--json"});
        return result.contains("error") ? QJsonArray{} : result["dashboard"].toArray();
    };
    bool running=false,localBusy=false,remoteBusy=false,started=false;
    qint64 nextLocal=0,nextRemote=0;
    static QThreadPool *lane(bool remote) {
        static QThreadPool here,away;
        static const bool init=[] {here.setMaxThreadCount(1);away.setMaxThreadCount(1);return true;}();
        Q_UNUSED(init);
        return remote ? &away : &here;
    }
    struct Sample {
        QString key;
        std::shared_ptr<std::atomic_bool> enabled;
        Target target{QJsonObject{}};
        QJsonObject reply;
    };
    static QStringList ids(const QMap<QString,Notice> &entries) {
        QStringList result;
        for (auto it=entries.cbegin();it!=entries.cend();++it)
            if (validID(it.key())) result<<it.key();
        return result;
    }
    void publish() {
        if (changed) changed();
        for (auto &entry:watches) {
            if (!entry.token.isEmpty() && entry.token!=entry.announced && entry.live(time()) && announce &&
                announce(sound)) entry.announced=entry.token;
        }
    }
    void poll(bool remote) {
        if (!remote && sharingBusy) return;
        auto &busy=remote ? remoteBusy : localBusy;
        if (busy) return;
        QList<Sample> batch;
        for (auto it=watches.cbegin();it!=watches.cend();++it) {
            if (remote!=(it.key()!="@local")) continue;
            batch.append(Sample{it.key(),it->enabled,it->target,{}});
        }
        if (batch.isEmpty()) return;
        busy=true;
        const auto operation=remote || started ? QString("signal") :
            network ? (access ? QString("monitor-both") : QString("monitor-network")) :
            access ? QString("monitor-access") : QString("monitor");
        auto *job=new QFutureWatcher<QList<Sample>>(this);
        connect(job,&QFutureWatcher<QList<Sample>>::finished,this,[this,job,remote] {
            auto samples=job->result();
            job->deleteLater();
            (remote ? remoteBusy : localBusy)=false;
            if (!running) return;
            for (const auto &sample:std::as_const(samples)) {
                auto it=watches.find(sample.key);
                if (it==watches.end() || it->enabled!=sample.enabled || !sample.enabled->load()) continue;
                it->target=sample.target;
                it->accept(sample.reply,time());
                if (!remote) started=!it->interrupted;
            }
            publish();
        });
        job->setFuture(QtConcurrent::run(lane(remote),[batch,operation,remote,read=invoke,list=inventory]() mutable {
            const auto rows=remote ? list() : QJsonArray{};
            for (auto &sample:batch) {
                if (!sample.enabled->load()) continue;
                if (remote) {
                    int matches=0;
                    for (QJsonValue row:rows) {
                        if (row["machineID"]!=sample.key) continue;
                        sample.target=Target(row.toObject());
                        ++matches;
                    }
                    if (matches!=1 || !sample.target.available() || !sample.target.notifications) continue;
                }
                if (sample.enabled->load()) sample.reply=read({operation,sample.target.host,sample.target.identity,{},{},{}});
            }
            return batch;
        }));
    }
    void tick() {
        if (!running || watches.isEmpty()) return;
        const auto at=time();
        if (at>=nextLocal || at<nextLocal-5) {nextLocal=at+5;poll(false);}
        if (at>=nextRemote || at<nextRemote-30) {nextRemote=at+30;poll(true);}
        // Never retain a "live" claim past a signal or target deadline.
        for (auto &entry:watches)
            if (entry.checked && !entry.live(at) && !entry.interrupted) {
                entry.interrupted=true;
                if (changed) changed();
            }
    }
    void stopLocal() {
        started=false;
        lane(false)->start([read=invoke]{read({"monitor-stop",{},{},{},{},{}});});
    }
    void shareOperation(const QString &operation,const QString &identity={}) {
        const auto *local=find("@local");
        if (!running || !local || sharingBusy) return;
        const bool stop=operation=="monitor-unshare",list=operation=="monitor-controllers";
        if (!stop && (!local->live(time()) || local->sharedUntil>time())) return;
        if (!stop && !list) {
            if (operation!="monitor-share" || !validID(identity)) return;
            const auto it=std::find_if(controllers.cbegin(),controllers.cend(),[&](const Controller &row){
                return row.id==identity && row.until>time();
            });
            if (it==controllers.cend()) return;
        }
        const auto key=local->enabled;
        sharingBusy=true;
        sharingMessage=tr("Checking…");
        if (changed) changed();
        auto *job=new QFutureWatcher<QJsonObject>(this);
        connect(job,&QFutureWatcher<QJsonObject>::finished,this,[this,job,key,stop,list] {
            const auto result=job->result();
            job->deleteLater();
            if (!running || !key->load() || !watches.contains("@local") || watches["@local"].enabled!=key) return;
            sharingBusy=false;
            controllers.clear();
            sharingMessage=tr("Could not confirm notification sharing. Check this computer’s Fleet permissions.");
            auto &local=watches["@local"];
            if (!result.contains("error")) {
                if (list && result["rows"].isArray()) {
                    for (const QJsonValue row:result["rows"].toArray()) {
                        const auto id=row["id"].toString();
                        const auto label=row["label"].toString();
                        const auto end=row["expiresAt"].toInteger();
                        if (!validID(id) || label.isEmpty() || label.size()>80 || end<=time() ||
                            std::any_of(label.cbegin(),label.cend(),[](QChar c){return !c.isPrint();})) continue;
                        controllers.append({id,label,end});
                        if (controllers.size()>=64) break;
                    }
                    sharingMessage=controllers.isEmpty() ? tr("No eligible direct administrators. Check enrollment and privacy access.") :
                        tr("Choose an approved administrator. Sharing ends at the grant deadline or when monitoring stops.");
                } else if (!list && result["shared"].isBool() && result["shared"].toBool()==!stop &&
                           (stop || result["expiresAt"].toInteger()>time())) {
                    local.sharedUntil=stop ? 0 : result["expiresAt"].toInteger();
                    sharingMessage=stop ? tr("Notification sharing stopped.") : QString();
                }
            }
            if (changed) changed();
        });
        job->setFuture(QtConcurrent::run(lane(false),[key,read=invoke,operation,identity] {
            if (!key->load()) return QJsonObject{};
            return read({operation,{},identity,{},{},{}});
        }));
    }
    void persist() {
        if (!settings) return;
        settings->setValue("guardLocal",watches.contains("@local"));
        settings->setValue("guardAccess",access);
        settings->setValue("guardNetwork",network);
        settings->setValue("guardSound",sound);
        settings->setValue("guardReporters",ids(watches));
    }
public:
    std::function<void()> changed;
    std::function<bool(bool)> announce;
    std::function<qint64()> time=now;
    bool access=false,network=false,sound=false;
    struct Controller {QString id,label;qint64 until;};
    QList<Controller> controllers;
    bool sharingBusy=false;
    QString sharingMessage;
    void loadControllers() {shareOperation("monitor-controllers");}
    void share(const QString &identity) {shareOperation("monitor-share",identity);}
    void unshare() {shareOperation("monitor-unshare");}

    static QString key(const Target &target) {return target.remote ? target.identity : QString("@local");}
    Notices() {
        heartbeat.setInterval(1000);
        connect(&heartbeat,&QTimer::timeout,this,&Notices::tick);
    }
    ~Notices() override {stop();}
    bool ready() const {return running;}
    bool reporters() const {return watches.size()>(watches.contains("@local") ? 1:0);}
    QStringList remoteIDs() const {return ids(watches);}
    const Notice *find(const QString &key) const {
        const auto it=watches.constFind(key);
        return it==watches.cend() ? nullptr : &it.value();
    }
    QString firstPending() const {
        for (auto it=watches.cbegin();it!=watches.cend();++it)
            if (!it->token.isEmpty()) return it.key();
        return {};
    }
    void dismiss(const QString &key,const QString &expected) {
        auto it=watches.find(key);
        if (it!=watches.end() && it->dismiss(expected) && changed) changed();
    }
    void start(QSettings &prefs) {
#if defined(Q_OS_WIN) || defined(Q_OS_LINUX)
        if (running || qEnvironmentVariableIsSet("AGENTMETER_TEST_HOME") ||
            QGuiApplication::platformName()=="offscreen" || QGuiApplication::platformName()=="minimal") return;
        settings=&prefs;
        access=prefs.value("guardAccess",false).toBool();
        network=prefs.value("guardNetwork",false).toBool();
        sound=prefs.value("guardSound",false).toBool();
        if (prefs.value("guardLocal",false).toBool()) watches.insert("@local",Notice{});
        for (const auto &id:prefs.value("guardReporters").toStringList())
            if (validID(id) && watches.size()<65) watches.insert(id,Notice{});
        running=true;
        if (!watches.isEmpty()) {heartbeat.start();tick();}
#else
        Q_UNUSED(prefs)
#endif
    }
    void stop() {
        if (!running) return;
        running=false;
        heartbeat.stop();
        for (auto &entry:watches) entry.enabled->store(false);
        if (watches.contains("@local")) stopLocal();
        if (reporters()) GuardRecipient::forget();
        watches.clear();
    }
    void setSound(bool enabled) {sound=enabled;persist();if (changed) changed();}
    void enable(const Target &target,bool fileAccess=false,bool connections=false) {
        const auto name=key(target);
        if (!running || !target.available() || !target.notifications || watches.contains(name) || (target.remote && ids(watches).size()>=64)) return;
        if (!target.remote) {access=fileAccess;network=connections;}
        Notice item;
        item.target=target;
        watches.insert(name,item);
        persist();
        if (settings && !heartbeat.isActive()) heartbeat.start();
        (target.remote ? nextRemote : nextLocal)=0;
        publish();
        tick();
    }
    void disable(const QString &key) {
        auto it=watches.find(key);
        if (it==watches.end()) return;
        it->enabled->store(false);
        watches.erase(it);
        if (key=="@local") {
            stopLocal();access=false;network=false;
            controllers.clear();sharingMessage.clear();sharingBusy=false;
        }
        else if (!reporters()) GuardRecipient::forget();
        persist();
        if (watches.isEmpty()) heartbeat.stop();
        if (changed) changed();
    }
#ifdef AGENTMETER_PRIVATE_TESTS
    void fixture(Invoke read,std::function<QJsonArray()> rows,std::function<qint64()> clock) {
        invoke=std::move(read);
        inventory=std::move(rows);
        time=std::move(clock);
        running=true;
    }
    void testPulse() {tick();}
#endif
};
} // namespace Dashboard::PrivateReview
