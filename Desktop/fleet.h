#pragma once
#include "meter.h"

// Same opt-in, bounded report as the Swift host. Never share paths or process IDs.
namespace Fleet {
inline bool valid(const QString &name) {
    static const QRegularExpression pattern("\\A[A-Za-z0-9][A-Za-z0-9_-]{0,31}\\z");
    return pattern.match(name).hasMatch();
}
inline QString family(QString name) {
    if (name=="Claude Code") return "Claude";
    if (name.startsWith("AG ")) return "Antigravity";
    if (name.startsWith("API / ")) return "Other";
    return name;
}
inline QJsonObject report(const Snapshot &s,const QString &name,double elapsed,bool shareModels=false) {
#if defined(Q_OS_WIN)
    const QString os="Windows";
#elif defined(Q_OS_MACOS)
    const QString os="macOS";
#else
    const QString os="Linux";
#endif
    const auto impact=s.impact;
    QJsonObject result{{"version",1},{"id",name},{"platform",os},{"timestamp",s.now},
        {"cores",qMax(1,QThread::idealThreadCount())},{"sampleSeconds",elapsed},
        {"aiCPUPercent",impact["cpuPct"]},{"aiMemoryBytes",impact["memoryBytes"]},
        {"writeBytesPerSecond",impact["writeBps"].isDouble() ? QJsonValue(qRound64(impact["writeBps"].toDouble())) : QJsonValue(QJsonValue::Null)},{"linked",impact["directProcesses"]},
        {"measured",impact["cpuSamples"]},{"tokensPartial",s.partial || s.unreadable>0},
        {"busy",int(s.busy.size())},{"workers",impact["workerProcesses"]}};
    QMap<QString,Bucket> totals;
    QMap<QString,QJsonObject> resources;
    QStringList runtimes;
    for (auto [provider,m] : s.providers.asKeyValueRange()) totals[family(provider)].combine(m);
    for (QJsonValue row : impact["processes"].toArray()) {
        const auto tool=row["provider"].toString();
        auto &t=resources[tool];
        t["processes"]=t["processes"].toInt()+1;
        if (row["local"].toBool() && !runtimes.contains(tool)) runtimes.append(tool);
        for (const QString key : {"cpuPct","memoryBytes","readBps","writeBps","gpuMsPerSecond"}) {
            if (!row[key].isDouble()) continue;
            QString k=key=="cpuPct" ? QString("cpuPercent") : key;
            const auto v=t.value(k).toDouble()+row[key].toDouble();
            t[k]=(key=="cpuPct" || key=="gpuMsPerSecond") ? QJsonValue(v) : QJsonValue(qRound64(v));
        }
        totals[tool];
    }
    const auto estimates=s.estimates();
    for (auto it=estimates.begin();it!=estimates.end();++it) {
        auto key=family(it.key());
        totals[key];
        resources[key]["agents"]=resources[key].value("agents").toInt()+it.value().toInt();
    }
    QJsonArray tools;
    for (auto [key,m] : totals.asKeyValueRange()) {
        auto t=resources.value(key);
        t["id"]=key; t["processes"]=t.value("processes").toInt(); t["children"]=0;
        t["agents"]=t.value("agents").toInt();
        t["input"]=m.fresh; t["cached"]=m.cached; t["output"]=m.output;
        t["records"]=m.records; t["priced"]=m.priced;
        if (m.priced) t["estimatedUSD"]=m.usd();
        tools.append(t);
    }
    int jobs=0,subs=0;
    for (const auto &list : s.jobs) jobs+=int(list.size());
    for (const auto &list : s.subagents) subs+=int(list.size());
    if (shareModels) {
        QJsonArray models;
        const QRegularExpression modelName("\\A[A-Za-z0-9][A-Za-z0-9._:/+@ -]{0,95}\\z");
        auto keys=s.models.keys();
        std::sort(keys.begin(),keys.end(),[&](auto a,auto b){return s.models.constFind(a)->total()>s.models.constFind(b)->total();});
        for (const auto &key : keys) {
            const auto model=key.section(" · ",1);
            if (!modelName.match(model).hasMatch()) continue;
            const auto &m=*s.models.constFind(key);
            models.append(QJsonObject{{"tool",family(key.section(" · ",0,0))},{"model",model},
                {"input",m.fresh},{"cached",m.cached},{"output",m.output}});
            if (models.size()>=24) break;
        }
        result["models"]=models;
    }
    result["jobs"]=jobs; result["subagents"]=subs;
    result["tools"]=tools; result["runtimes"]=QJsonArray::fromStringList(runtimes);
    return result;
}
inline bool write(const QString &path,const QJsonObject &report) {
    const auto name=report["id"].toString();
    if (!valid(name) || path.isEmpty() || !QDir(path).exists()) return false;
    const auto dst=QDir(path).filePath(name+".agentmeter.json");
    const auto data=QJsonDocument(report).toJson(QJsonDocument::Compact);
    if (data.size()>16384 || QFileInfo(dst).isSymLink()) return false;
    if (QFileInfo::exists(dst)) {
        QFile prior(dst);
        if (!prior.open(QIODevice::ReadOnly) || prior.size()>16384) return false;
        auto obj=QJsonDocument::fromJson(prior.read(16385)).object();
        if (obj["id"]!=name || obj["version"].toInt()!=1) return false;
    }
    QSaveFile file(dst);
    return file.open(QIODevice::WriteOnly) && file.write(data)==data.size() && file.commit();
}
inline QJsonObject read(const QString &path) {
    QJsonArray reports;
    int live=0, agents=0, skipped=0;
    const auto now=QDateTime::currentSecsSinceEpoch();
    QDir dir(path);
    if (path.isEmpty() || !dir.exists()) return {};
    for (const auto &name : dir.entryList({"*.agentmeter.json"},QDir::Files|QDir::NoSymLinks)) {
        if (reports.size()>=64) break;
        QFile file(dir.filePath(name));
        if (file.size()>16384 || !file.open(QIODevice::ReadOnly)) { ++skipped; continue; }
        auto r=QJsonDocument::fromJson(file.read(16385)).object();
        auto id=r["id"].toString();
        if (!valid(id) || id+".agentmeter.json"!=name || r["version"].toInt()!=1 ||
            r["tools"].toArray().size()>32 || r["timestamp"].toInteger()<=0 || r["timestamp"].toInteger()>4102444800LL) {
            ++skipped; continue;
        }
        const auto age=now-r["timestamp"].toInteger();
        const bool fresh=age>=-10 && age<=150;
        r["fresh"]=fresh; r["ageSeconds"]=age;
        if (fresh) {
            ++live;
            for (QJsonValue t : r["tools"].toArray()) agents+=qBound(0,t["agents"].toInt(),100000);
        }
        reports.append(r);
    }
    return {{"machines",reports},{"hosts",live},{"estimatedAgents",agents},{"ignored",skipped}};
}
}
