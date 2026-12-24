#pragma once
#include "fleet.h"
#include <atomic>

// Hub::root, json, list and cache are defined by hub.h. All exports are
// validated Fleet reports. Linked reports are view-only and never re-exported.
namespace Hub {
constexpr int maxBundle=4194304;
inline bool claim() {
    static bool owner=false; // called from the main thread
    if (!owner && QDir().mkpath(root()))
        owner=am_claim_watcher((root()+"/FleetWatcher.lock").toUtf8())==1;
    return owner;
}
inline QString roleFile() { return root()+"/aggregator.json"; }
inline QString localFile() { return root()+"/HubLocal.json"; }
inline QString linkFile(QString host) { return cache()+"/"+id(host)+".linked"; }
inline bool store(const QString &path,const QJsonObject &data,int limit) {
    const auto bytes=QJsonDocument(data).toJson(QJsonDocument::Compact);
    if (bytes.size()>limit || QFileInfo(path).isSymLink() || !QDir().mkpath(QFileInfo(path).absolutePath())) return false;
    QSaveFile f(path);
    if (!f.open(QIODevice::WriteOnly)) return false;
#ifndef Q_OS_WIN
    if (!f.setPermissions(QFile::ReadOwner|QFile::WriteOwner)) return false;
#endif
    return f.write(bytes)==bytes.size() && f.commit();
}
inline QJsonObject role() {
    auto r=json(roleFile(),1024);
    static const QRegularExpression pattern("\\A[a-f0-9]{32}\\z");
    auto key=r.value("key").toString();
    if (!Fleet::valid(r.value("name").toString()) || !r.value("share").isBool() || !r.value("key").isString()
        || (key.isEmpty() ? !r.value("share").toBool() : !pattern.match(key).hasMatch())) return {};
    return r;
}
inline bool configure(QString name,bool phone,bool share) {
    name=name.toLower();
    if (!Fleet::valid(name) || (!phone && !share)) return false;
    for (QJsonValue p:list()) if (!p["hub"].toBool() && p["id"]==name) return false;
    QString key=phone?QUuid::createUuid().toString(QUuid::Id128):QString("");
    return store(roleFile(),{{"name",name},{"share",share},{"key",key}},1024);
}
inline bool disable() {
    if (QFileInfo::exists(roleFile()) && !QFile::remove(roleFile())) return false;
    return !QFileInfo::exists(localFile()) || QFile::remove(localFile());
}
inline bool validate(QJsonObject &m,qint64 now,bool models) {
    qint64 n=0,a=0;
    if (m.value("version").toInt()!=1 || !Fleet::valid(m.value("id").toString()) ||
        m.value("timestamp").toInteger()<=0 || m.value("timestamp").toInteger()>now+10 ||
        !Fleet::decode(m,n,a,true)) return false;
    if (!models) {
        m.remove("models");
        auto groups=m.value("readings").toObject();
        groups.remove("models");
        for (auto key:groups.keys()) {
            QJsonArray clean;
            for (QJsonValue entry:groups.value(key).toArray()) {
                auto row=entry.toObject(); row.remove("model"); clean.append(row);
            }
            groups[key]=clean;
        }
        if (m.contains("readings")) m["readings"]=groups;
    }
    return QJsonDocument(m).toJson(QJsonDocument::Compact).size()<=524288;
}
inline QJsonObject bundle(const QJsonObject &obj,bool live,bool models=false) {
    const auto now=QDateTime::currentSecsSinceEpoch(),stamp=obj["generated"].toInteger();
    const auto rows=obj["machines"].toArray();
    if (obj["schema"].toInt()!=1 || !obj["machines"].isArray() || rows.size()>64 ||
        stamp<=0 || stamp>now+10 || (live && stamp<now-150)) return {};
    QSet<QString> seen;
    QJsonArray clean;
    for (QJsonValue entry:rows) {
        auto m=entry.toObject();
        const auto name=m.value("id").toString().toLower();
        if (seen.contains(name) || !validate(m,stamp,models)) return {};
        seen.insert(name); clean.append(m);
    }
    return {{"schema",1},{"generated",stamp},{"machines",clean}};
}
inline bool saveLink(QJsonValue peer,const QByteArray &bytes) {
    if (bytes.size()>maxBundle || !list().contains(peer)) return false;
    auto b=bundle(QJsonDocument::fromJson(bytes).object(),true,peer["models"].toBool());
    if (b.isEmpty()) return false;
    const auto path=linkFile(peer["host"].toString());
    auto previous=bundle(json(path,maxBundle),false);
    if (previous.value("generated").toInteger()>b.value("generated").toInteger()) return true;
    if (!store(path,b,maxBundle)) return false;
    if (!list().contains(peer)) { QFile::remove(path); return false; }
    return true;
}
inline QJsonObject inventory(bool linked=true) {
    QJsonArray incoming;
    if (linked) {
        const auto own=role().value("name").toString();
        for (QJsonValue p:list()) if (p["hub"].toBool()) {
            auto b=bundle(json(linkFile(p["host"].toString()),maxBundle),false,p["models"].toBool());
            for (QJsonValue r:b.value("machines").toArray()) {
                auto m=r.toObject();
                const auto name=m.value("id").toString().toLower();
                if (name==own || name==p["exclude"].toString().toLower()) continue;
                m["connection"]="hub:"+p["id"].toString();
                incoming.append(m);
            }
        }
    }
    return Fleet::read(QSettings().value("fleetFolder").toString(),cache(),incoming);
}
inline QJsonArray reports(const QJsonObject &config,bool linked) {
    const auto now=QDateTime::currentSecsSinceEpoch();
    QJsonArray result;
    auto local=json(localFile(),524288);
    if (local.value("id")==config["name"] && validate(local,now,false)) result.append(local);
    for (QJsonValue v:inventory(linked).value("machines").toArray()) {
        auto m=v.toObject();
        if (result.size()<64 && m.value("id").toString().toLower()!=config["name"] && validate(m,now,false)) result.append(m);
    }
    return result;
}
inline QJsonObject phone(const QJsonArray &reports,qint64 now) {
    QJsonArray machines,limits,agents,usage,profiles;
    qint64 total=0,active=0,seen=0;
    int fresh=0,partial=0;
    for (QJsonValue m:reports) {
        const auto host=m["id"].toString();
        const auto t=m["timestamp"].toInteger();
        QJsonObject machine{{"name",host},{"seen",t},{"cpu",m["aiCPUPercent"]},{"mem",m["aiMemoryBytes"]}};
        if (t<now-150 || t>now+10) { machines.append(machine); continue; }
        auto copy=m.toObject();
        qint64 n=0,a=0;
        if (!Fleet::decode(copy,n,a,true)) continue;
        copy["fresh"]=true;
        profiles.append(copy);
        total+=n; active+=a; ++fresh; seen=qMax(seen,t);
        if (m["tools"].isArray() || m["tokens"].isArray()) machine["tokensToday"]=n;
        if (m["tools"].isArray()) machine["activeAgents"]=a;
        machine["writeBps"]=m["writeBytesPerSecond"];
        const bool incomplete=m["tokensPartial"].toBool() || (!m["tools"].isArray() && !m["tokens"].isArray());
        machine["partial"]=incomplete;
        if (incomplete) ++partial;
        machines.append(machine);
        usage=Savings::combine(usage,m["localUsage"].toArray());
        for (QJsonValue row:m["readings"]["agents"].toArray()) if (agents.size()<96)
            agents.append(QJsonObject{{"title",host+" · "+row["tool"].toString()},{"busy",row["values"]["running"].toInt()==1}});
        const QStringList providers{"Codex","Claude Code","AG Gemini","AG Claude/GPT"};
        for (int p=0;p<4;++p) {
            QJsonObject limit{{"name",host+" · "+providers[p]}};
            QJsonArray windows;
            for (QJsonValue q:copy.value("readings").toObject().value("quotas").toArray()) {
                const auto v=q["values"];
                if (q["account"].isString() || v["sourceIndex"].toInt()!=p) continue;
                if (v["uncapped"].toInt()==1) limit["plan"]="5h unlimited";
                else windows.append(QJsonObject{{"label",v["minutes"].toInt()==300?"5h":"7d"},{"left",v["remainingPct"]},{"reset",v["reset"]}});
            }
            if (windows.isEmpty() && !limit.contains("plan")) continue;
            limit["windows"]=windows;
            if (p<2) for (QJsonValue tool:m["tools"].toArray()) if (tool["id"]==(p?"Claude":"Codex"))
                limit["tokensToday"]=tool["input"].toInteger()+tool["cached"].toInteger()+tool["output"].toInteger();
            limits.append(limit);
        }
    }
    for (QJsonValue row : Fleet::accounts(profiles)) {
        if (row["windows"].toArray().isEmpty()) continue;
        const auto account=row["account"].toString();
        QJsonObject limit{{"name",row["tool"].toString()+" · "+(row["linked"].toBool()?account.left(8):account)}};
        if (row["total"].isDouble()) limit["tokensToday"]=row["total"];
        QJsonArray windows;
        for (QJsonValue w : row["windows"].toArray()) {
            if (w["uncapped"].toInt()==1) limit["plan"]="5h unlimited";
            else windows.append(QJsonObject{{"label",w["minutes"].toInt()==300?"5h":"7d"},{"left",w["remainingPct"]},{"reset",w["reset"]}});
        }
        limit["windows"]=windows;
        limits.append(limit);
    }
    QJsonObject doc{{"v",1},{"now",now},{"machines",machines},{"limits",limits},
        {"fleet",QJsonObject{{"fresh",fresh},{"stale",reports.size()-fresh},{"partial",partial}}}};
    if (fresh) doc["mac"]=QJsonObject{{"seen",seen},{"tokensToday",total},{"activeAgents",active},{"agents",agents}};
    if (!usage.isEmpty()) {
        QJsonArray rows,tokens;
        const auto periods=Savings::estimate(usage).value("periods").toArray();
        for (QJsonValue v:periods) tokens.append(v["total"]);
        for (auto model:Savings::models) {
            QJsonArray prices;
            for (QJsonValue v:periods) prices.append(std::round(v["cost"][model].toDouble()*100)/100);
            rows.append(QJsonObject{{"name",model.mid(7)},{"usd",prices}});
        }
        doc["savings"]=QJsonObject{{"seen",seen},{"periods",QJsonArray{"Today","7 days","All"}},{"rows",rows},{"tokens",tokens}};
    }
    return doc;
}
class Publisher {
    std::atomic<bool> stopping{false};
    std::unique_ptr<QThread> thread;
    std::unique_ptr<Reader> scanner;
public:
    ~Publisher() { stopping=true; if (thread) thread->wait(); }
    QString tick(const Snapshot *gui=nullptr) {
        const auto config=role();
        if (config.isEmpty()) return {};
        if (!claim()) return "Using background watcher or storage unavailable";
        bool unavailable=false;
        if (!config["key"].toString().isEmpty() && (!thread || thread->isFinished())) {
            auto fd=am_phone_open(8098);
            if (fd<0) unavailable=true;
            else {
                thread.reset(QThread::create([this,fd]{
                    while (!stopping) {
                        const auto r=role();
                        auto key=r["key"].toString().toLatin1();
                        if (key.isEmpty()) break;
                        auto client=am_phone_accept(fd,key.constData());
                        if (client<0) continue;
                        QByteArray bytes;
                        if (role()==r) bytes=QJsonDocument(phone(reports(r,true),QDateTime::currentSecsSinceEpoch())).toJson(QJsonDocument::Compact);
                        if (role()!=r) bytes.clear();
                        am_phone_reply(client,bytes.constData(),bytes.size());
                    }
                    am_phone_close(fd);
                }));
                thread->start();
            }
        }
        Snapshot current;
        if (!gui) {
            if (!scanner) { scanner=std::make_unique<Reader>(); scanner->warmUp(); QThread::sleep(1); }
            current=scanner->scan(QDir::homePath(),QSettings().value("local").toString());
            gui=&current;
        }
        auto row=Fleet::report(*gui,config["name"].toString(),gui->sampleSeconds,false,true);
        if (role()!=config || !validate(row,QDateTime::currentSecsSinceEpoch(),false) || !store(localFile(),row,524288))
            return unavailable?"Loopback port 8098 unavailable":"Waiting for a local sample";
        return unavailable?"Loopback port 8098 unavailable":"Aggregator running";
    }
};
}
