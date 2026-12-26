#pragma once
#include "meter.h"
#include "limits.h"
#include "savings.h"

// Same opt-in, bounded report as the Swift host. Never share paths or process IDs.
namespace Fleet {
inline bool valid(const QString &name) {
    static const QRegularExpression pattern("\\A[A-Za-z0-9][A-Za-z0-9_-]{0,31}\\z");
    return pattern.match(name).hasMatch();
}
inline QString family(QString name) {
    name=Accounts::base(name);
    if (name=="Claude Code") return "Claude";
    if (name.startsWith("AG ")) return "Antigravity";
    if (name.startsWith("API / ")) return "Other";
    return name;
}
// Explicit links span hosts. Unlinked profile keys remain local to one reporter.
inline QJsonArray accounts(const QJsonArray &machines) {
    QMap<QString,QJsonObject> grouped;
    for (QJsonValue host : machines) {
        if (!host["fresh"].toBool()) continue;
        const auto id=host["id"].toString();
        for (QString group : {"usage","quotas"}) for (QJsonValue row : host["readings"][group].toArray()) {
            const auto key=row["account"].toString(),tool=row["tool"].toString();
            if (key.isEmpty()) continue;
            const bool linked=Accounts::validLink(key);
            const auto account=linked ? key : id+"/"+key;
            auto &entry=grouped[tool+" "+account];
            entry["account"]=account; entry["tool"]=tool; entry["linked"]=linked;
            auto hosts=entry.value("hosts").toArray();
            if (!hosts.contains(id)) hosts.append(id);
            entry["hosts"]=hosts;
            const auto values=row["values"].toObject();
            if (group=="usage") {
                for (QString k : {"total","input","cached","output","records","estimatedUSD","pricedRecords"})
                    if (values.value(k).toDouble(-1)>=0) entry[k]=entry.value(k).toDouble()+values.value(k).toDouble();
            } else {
                const auto span=QString::number(values.value("minutes").toInt());
                const auto old=entry.value(span).toObject();
                const bool real=values.contains("usedPct"),prior=old.contains("usedPct");
                if (old.isEmpty() || (real!=prior ? real : values.value("observed").toInteger()>old.value("observed").toInteger()))
                    entry[span]=values;
            }
        }
    }
    QJsonArray result;
    for (auto entry : std::as_const(grouped)) {
        QJsonArray windows;
        for (QString key : {"300","10080"}) if (entry.contains(key)) windows.append(entry.take(key));
        entry["windows"]=windows;
        result.append(entry);
    }
    return result;
}
inline QJsonObject report(const Snapshot &s,const QString &name,double elapsed,bool shareModels=false,bool snapshot=false) {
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
        {"writeBytesPerSecond",impact["writeBps"].isDouble() ? QJsonValue(qRound64(impact["writeBps"].toDouble())) : QJsonValue(QJsonValue::Null)},{"linked",impact["linkedProcesses"].isDouble()?impact["linkedProcesses"]:impact["directProcesses"]},
        {"measured",impact["cpuSamples"]},{"tokensPartial",s.partial || s.unreadable>0},
        {"busy",int(s.busy.size())},{"workers",impact["workerProcesses"]}};
    for (const auto &key : {QString("read"),QString("diskRead"),QString("diskWrite"),QString("directWrite"),QString("childWrite")}) {
        const auto value=impact[key+"Bps"];
        if (value.isDouble()) result[key+"BytesPerSecond"]=qRound64(value.toDouble());
    }
    if (impact["systemCPUPercent"].isDouble()) result["systemCPUPercent"]=impact["systemCPUPercent"];
    if (!s.localUsage.isEmpty() && !s.partial && !s.unreadable) result["localUsage"]=s.localUsage;
    QMap<QString,Bucket> totals;
    QMap<QString,QJsonObject> resources;
    QStringList runtimes;
    for (auto [provider,m] : s.providers.asKeyValueRange()) totals[family(provider)].combine(m);
    for (QJsonValue row : impact["processes"].toArray()) {
        const auto tool=row["provider"].toString();
        auto &t=resources[tool];
        t["processes"]=t["processes"].toInt()+1;
        if (row["child"].toBool()) t["children"]=t["children"].toInt()+1;
        if (row["local"].toBool()) {
            if (!runtimes.contains(tool)) runtimes.append(tool);
            if (row["cpuPct"].isDouble())
                result["runtimeCPUPercent"]=qMin(100.,result.value("runtimeCPUPercent").toDouble()+row["cpuPct"].toDouble());
            if (row["memoryBytes"].isDouble())
                result["runtimeMemoryBytes"]=result.value("runtimeMemoryBytes").toInteger()+row["memoryBytes"].toInteger();
        }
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
        t["id"]=key; t["processes"]=t.value("processes").toInt(); t["children"]=t.value("children").toInt();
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
    if (snapshot) {
        // Never export raw session keys, PIDs, commands, paths or arbitrary JSON.
        const QRegularExpression modelName("\\A[A-Za-z0-9][A-Za-z0-9._:/+@ -]{0,95}\\z");
        QJsonObject readings;
        auto append=[&](QString group,QString tool,QString model,const QJsonObject &fields) {
            auto rows=readings[group].toArray();
            if (rows.size()>=96) { result["truncated"]=true; return; }
            QJsonObject numbers;
            for (auto it=fields.begin();it!=fields.end();++it)
                if (it.value().isDouble() && std::isfinite(it.value().toDouble()) && qAbs(it.value().toDouble())<=1e16)
                    numbers.insert(it.key(),it.value());
            // v1 strict readers reject unknown numeric fields. Keep direct
            // request rates local until a capability exchange is available.
            numbers.remove("reported-tps");
            numbers.remove("reported-tpsKnown");
            QJsonObject entry{{"tool",family(tool)},{"values",numbers}};
            const int i=Accounts::index(tool);
            if (i>=0 && group!="processes" && Accounts::all().at(i).kind<=1) {
                const auto &a=Accounts::all().at(i);
                entry["account"]=a.link.isEmpty()?a.key:a.link;
            }
            if (shareModels && modelName.match(model).hasMatch()) entry["model"]=model;
            rows.append(entry);
            readings[group]=rows;
        };
        const auto windows=Limits::fresh(s.quotas,s.now);
        for (int p=0;p<Accounts::all().size();++p) for (int minutes : {300,10080}) {
            auto w=windows.value(Limits::key(p,minutes)).toObject();
            if (w.isEmpty()) continue;
            w["minutes"]=minutes;
            w["sourceIndex"]=Accounts::all().at(p).kind;
            if (w["uncapped"].toBool()) {
                w["uncapped"]=1;
                const auto weekly=windows.value(Limits::key(p,10080)).toObject();
                w["observed"]=weekly["observed"];
                w["reset"]=weekly["reset"];
            }
            append("quotas",Limits::providers()[p],{},w);
        }
        for (QJsonValue row : impact["processes"].toArray()) {
            QJsonObject values;
            for (const auto k : {"cpuPct","memoryBytes","readBps","writeBps","gpuMsPerSecond"})
                if (row[k].isDouble()) values[k]=row[k];
            append("processes",row["provider"].toString(),{},values);
        }
        const auto recent=s.agents();
        auto keys=recent.keys();
        std::sort(keys.begin(),keys.end(),[&](const auto &a,const auto &b){
            if (s.busy.contains(a)!=s.busy.contains(b)) return s.busy.contains(a);
            return s.lastSeen.value(a)>s.lastSeen.value(b);
        });
        for (const auto &key : keys) {
            if (readings.value("agents").toArray().size()>=96) { result["truncated"]=true; break; }
            const auto &m=*recent.constFind(key);
            auto row=m.json();
            const auto window=m.slice(s.now/60-14,s.now/60+1);
            row["last15mUncached"]=window.fresh+window.output;
            row["last15mOutput"]=window.output;
            row["running"]=s.busy.contains(key)?1:0;
            row["jobs"]=int(s.jobs.value(key).size());
            row["subagents"]=int(s.subagents.value(key).size());
            append("agents",key.section(" · ",0,0),s.sessionModels.value(key),row);
        }
        for (auto [key,m] : s.providers.asKeyValueRange()) append("usage",key,{},m.json());
        if (shareModels) {
            auto ordered=s.models.keys();
            std::sort(ordered.begin(),ordered.end(),[&](const auto &a,const auto &b){
                return s.models.constFind(a)->total()>s.models.constFind(b)->total();
            });
            for (const auto &key : ordered) {
                if (readings.value("models").toArray().size()>=96) { result["truncated"]=true; break; }
                const auto model=key.section(" · ",1);
                if (modelName.match(model).hasMatch()) append("models",key.section(" · ",0,0),model,s.models.constFind(key)->json());
            }
        }
        result["readings"]=readings;
    }
    result["jobs"]=jobs; result["subagents"]=subs;
    result["tools"]=tools; result["runtimes"]=QJsonArray::fromStringList(runtimes);
    return result;
}
inline void includeHistory(QJsonObject &report,QJsonArray &history,int limit=16384) {
    const auto t=report.value("timestamp").toInteger();
    while (!history.isEmpty() && history.last().toArray().at(0).toInteger()/60>=t/60) history.removeLast();
    while (!history.isEmpty() && history.first().toArray().at(0).toInteger()/60<=t/60-60) history.removeFirst();
    auto cpu=[](QJsonValue n){return n.isDouble()?qRound(n.toDouble()*10):-1;};
    history.append(QJsonArray{t,cpu(report.value("aiCPUPercent")),report.value("aiMemoryBytes").toInteger(-1),
                              report.value("writeBytesPerSecond").toInteger(-1),cpu(report.value("runtimeCPUPercent"))});
    report["history"]=history;
    while (history.size()>1 && QJsonDocument(report).toJson(QJsonDocument::Compact).size()>limit) {
        history.removeFirst();
        report["history"]=history;
    }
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
// Project untrusted shared files onto the supported schema before displaying or exporting them.
inline bool decode(QJsonObject &report,qint64 &total,qint64 &agents,bool direct=false) {
    const auto r=report;
    auto integer=[](QJsonValue v,qint64 maximum) {
        const auto n=v.toInteger(-1);
        return n>=0 && n<=maximum;
    };
    auto local=[](const QString &s) {
        return !s.contains(QChar::Null) && am_local_provider(s.toUtf8().constData());
    };
    auto tool=[&](const QString &s) {
        if (s=="Other" || s=="Local AI") return true;
        for (const auto &c : am_clients) if (s==QString::fromLatin1(c.provider)) return true;
        return false;
    };
    auto optional=[&](QJsonObject &out,const QJsonObject &in,QString name,double max,bool whole=true) {
        const auto v=in.value(name);
        if (v.isUndefined() || v.isNull()) return true;
        if (whole ? !integer(v,qint64(max)) : (!v.isDouble() || v.toDouble()<0 || v.toDouble()>max)) return false;
        out[name]=v;
        return true;
    };
    const QStringList platforms{"Linux","macOS","Windows"};
    if (!platforms.contains(r["platform"].toString()) || !integer(r["cores"],65536) || !r["cores"].toInt() ||
        !integer(r["linked"],10000000) || !integer(r["measured"],r["linked"].toInteger()) ||
        r["sampleSeconds"].toDouble()<=0 || r["sampleSeconds"].toDouble()>95 ||
        !r["runtimes"].isArray() || r["runtimes"].toArray().size()>16) return false;
    for (QJsonValue v : r["runtimes"].toArray()) if (!local(v.toString())) return false;
    QJsonObject clean;
    for (const QString k : {"version","id","platform","timestamp","cores","linked","measured","sampleSeconds","runtimes"})
        clean[k]=r[k];
    for (const QString k : {"jobs","busy","subagents","workers"}) if (!optional(clean,r,k,1e7)) return false;
    for (const QString k : {"aiMemoryBytes","runtimeMemoryBytes","writeBytesPerSecond","readBytesPerSecond","diskReadBytesPerSecond","diskWriteBytesPerSecond","directWriteBytesPerSecond","childWriteBytesPerSecond"}) if (!optional(clean,r,k,1e15)) return false;
    for (const QString k : {"aiCPUPercent","runtimeCPUPercent","systemCPUPercent"}) if (!optional(clean,r,k,101,false)) return false;
    if (r.contains("localUsage")) {
        if (!Savings::valid(r["localUsage"].toArray())) return false;
        clean["localUsage"]=r["localUsage"];
    }
    if (r["tokensPartial"].isBool()) clean["tokensPartial"]=r["tokensPartial"];
    if (r.contains("tokens")) {
        const auto since=r["tokensSince"].toInteger(-1);
        if (since<0 || since>r["timestamp"].toInteger() || r["timestamp"].toInteger()-since>90000) return false;
        clean["tokensSince"]=since;
    }
    const QStringList providers{"Codex","Claude Code","Grok","Local AI"};
    static const QRegularExpression modelName("\\A[A-Za-z0-9][A-Za-z0-9._:/+@ -]{0,95}\\z");
    for (const QString kind : {"tools","tokens","models"}) {
        if (!r.contains(kind)) continue;
        const auto rows=r[kind].toArray();
        if (!r[kind].isArray() || rows.size()>(kind=="tools" ? 32 : kind=="models" ? 24 : 4)) return false;
        QSet<QString> seen;
        QJsonArray filtered;
        for (QJsonValue item : rows) {
            const auto row=item.toObject();
            QJsonObject out;
            for (const QString k : {"input","cached","output"}) {
                if (!integer(row[k],1000000000000000LL)) return false;
                out[k]=row[k];
                if (kind=="tools" || (kind=="tokens" && r["tools"].toArray().isEmpty())) total+=row[k].toInteger();
            }
            if (kind=="models") {
                if (!modelName.match(row["model"].toString()).hasMatch() || !tool(row["tool"].toString())) return false;
                out["model"]=row["model"]; out["tool"]=row["tool"];
            } else {
                const QString key=kind=="tools" ? "id" : "provider";
                const auto name=row[key].toString();
                if (seen.contains(name) || !(kind=="tools" ? tool(name) : providers.contains(name))) return false;
                seen.insert(name); out[key]=name;
            }
            if (kind=="tools") {
                for (const QString k : {"agents","processes","children","records","priced"}) {
                    if (!integer(row[k],1000000000)) return false;
                    out[k]=row[k];
                }
                if (row["priced"].toInteger()>row["records"].toInteger() ||
                    row["children"].toInteger()>row["processes"].toInteger()) return false;
                for (const QString k : {"memoryBytes","readBps","writeBps"}) if (!optional(out,row,k,1e15)) return false;
                if (!optional(out,row,"cpuPercent",101,false) || !optional(out,row,"estimatedUSD",1e12,false) ||
                    !optional(out,row,"gpuMsPerSecond",1e10,false)) return false;
                agents+=row["agents"].toInteger();
            }
            filtered.append(out);
        }
        clean[kind]=filtered;
    }
    if (r.contains("history")) {
        const auto records=r["history"].toArray();
        if (records.isEmpty() || records.size()>60) return false;
        qint64 prev=0;
        for (QJsonValue raw : records) {
            const auto p=raw.toArray();
            if (p.size()!=5) return false;
            for (QJsonValue n : p) if (!n.isDouble() || n.toInteger(-2)<-1) return false;
            if (!am_valid_point(r["timestamp"].toInteger(),prev,p.at(0).toInteger(),p.at(1).toInteger(),
                p.at(2).toInteger(),p.at(3).toInteger(),p.at(4).toInteger())) return false;
            prev=p.at(0).toInteger();
        }
        clean["history"]=records;
    }
    if (direct && r.contains("readings")) {
        static const auto allowed=[]{
            QSet<QString> keys;
            const QString names="last total input cached output uncached records peakUncached write writeKnown thinking thinkingKnown activeMinutes peakMinute peakMinuteAt longInput cachePct estimatedUSD inputUSD cachedUSD outputUSD writeUSD pricedRecords assumedRecords avgOutput ttft-msSum turn-msSum last15mUncached last15mOutput running jobs subagents busySince contextCapacity cpuPct memoryBytes readBps writeBps gpuMsPerSecond minutes sourceIndex usedPct remainingPct reset observed uncapped";
            for (const auto &key : names.split(' ')) keys.insert(key);
            for (const auto &key : detailNames()) { keys.insert(key); keys.insert(key+"Known"); }
            return keys;
        }();
        QJsonObject result;
        if (!r["readings"].isObject()) return false;
        for (const QString group : {"usage","models","processes","agents","quotas"}) {
            auto rows=r["readings"][group].toArray();
            if (rows.size()>96) return false;
            QJsonArray safe;
            for (QJsonValue row : rows) {
                if (!tool(row["tool"].toString())) return false;
                QJsonObject entry{{"tool",row["tool"]}},fields;
                if (!row["account"].isUndefined()) {
                    const auto key=row["account"].toString(), name=row["tool"].toString();
                    static const QRegularExpression profile("\\AP[A-F0-9]{1,16}\\z");
                    if (group=="processes" || (name!="Claude" && name!="Codex") ||
                        (!Accounts::validLink(key) && key!=(name=="Claude"?"CC":"CX") && !profile.match(key).hasMatch())) return false;
                    entry["account"]=key;
                }
                if (modelName.match(row["model"].toString()).hasMatch()) entry["model"]=row["model"];
                const auto numbers=row["values"].toObject();
                for (auto i=numbers.begin();i!=numbers.end();++i)
                    if (allowed.contains(i.key()) && i.value().isDouble() && qAbs(i.value().toDouble())<=1e16) fields[i.key()]=i.value();
                if (group=="quotas") {
                    const int provider=fields.value("sourceIndex").toInt(-1);
                    const bool uncapped=fields.value("uncapped").toInt()==1;
                    const int span=fields.value("minutes").toInt();
                    if (provider<0 || provider>3 || (uncapped && (provider>1 || span!=300)) ||
                        !am_quota_fresh(provider,span,uncapped?0:fields.value("usedPct").toDouble(-1),
                            fields.value("reset").toInteger(),fields.value("observed").toInteger(),QDateTime::currentSecsSinceEpoch())) continue;
                    if (uncapped) { fields.remove("usedPct"); fields.remove("remainingPct"); }
                    else fields["remainingPct"]=100-fields.value("usedPct").toDouble();
                }
                entry["values"]=fields;
                safe.append(entry);
            }
            if (!safe.isEmpty()) result[group]=safe;
        }
        clean["readings"]=result;
        if (r["truncated"].toBool()) clean["truncated"]=true;
    }
    report=clean;
    return true;
}
// Roll up only known counters and weight CPU by reporting cores. Keep
// priced API traffic separate from hypothetical local inference costs.
inline QJsonObject resources(const QJsonArray &reports) {
    QJsonObject out;
    qint64 cores=0,jobs=0,records=0,priced=0;
    double cpu=0;
    for (QJsonValue r:reports) {
        if (!r["fresh"].toBool()) continue;
        if (r["aiCPUPercent"].isDouble()) {
            cores+=r["cores"].toInteger();
            cpu+=r["cores"].toDouble()*r["aiCPUPercent"].toDouble();
        }
        if (r["aiMemoryBytes"].isDouble()) out["memoryBytes"]=out.value("memoryBytes").toInteger()+r["aiMemoryBytes"].toInteger();
        if (r["writeBytesPerSecond"].isDouble()) out["writeBps"]=out.value("writeBps").toInteger()+r["writeBytesPerSecond"].toInteger();
        jobs+=r["jobs"].toInteger();
        for (QJsonValue t:r["tools"].toArray()) {
            records+=t["records"].toInteger();
            priced+=t["priced"].toInteger();
            if (t["estimatedUSD"].isDouble()) out["estimatedUSD"]=out.value("estimatedUSD").toDouble()+t["estimatedUSD"].toDouble();
        }
    }
    if (cores>0) out["aiCPUPercent"]=cpu/cores;
    out["jobs"]=jobs; out["records"]=records; out["priced"]=priced;
    return out;
}
inline QJsonObject read(const QString &path,const QString &directPath={},const QJsonArray &linked={}) {
    QJsonArray reports;
    int live=0, skipped=0, partial=0;
    qint64 agents=0, tokens=0;
    QJsonObject leaders,reporting;
    auto measure=[&](const QString &key,const QString &host,QJsonValue v) {
        if (!v.isDouble()) return;
        reporting[key]=reporting.value(key).toInt()+1;
        const auto old=leaders.value(key).toObject();
        if (v.toDouble()>0 && (old.isEmpty() || v.toDouble()>old["value"].toDouble() ||
            (v.toDouble()==old["value"].toDouble() && host<old["host"].toString())))
            leaders[key]=QJsonObject{{"host",host},{"value",v}};
    };
    const auto now=QDateTime::currentSecsSinceEpoch();
    if (directPath.isEmpty() && (path.isEmpty() || !QDir(path).exists())) return {};
    QMap<QString,QJsonObject> candidates;
    QJsonArray usage;
    int covered=0;
    for (const auto &folder : {directPath,path}) {
      if (folder.isEmpty()) continue;
      const bool direct=folder==directPath;
      const int maximum=direct ? 524288 : 16384;
      QDir dir(folder);
      for (const auto &name : dir.entryList({"*.agentmeter.json"},QDir::Files|QDir::NoSymLinks)) {
        if (candidates.size()>=128) break;
        QFile file(dir.filePath(name));
        if (file.size()>maximum || !file.open(QIODevice::ReadOnly)) { ++skipped; continue; }
        auto r=QJsonDocument::fromJson(file.read(maximum+1)).object();
        auto id=r["id"].toString();
        if (!valid(id) || id+".agentmeter.json"!=name || r["version"].toInt()!=1 ||
            r.value("tools").toArray().size()>32 || r["timestamp"].toInteger()<=0 || r["timestamp"].toInteger()>4102444800LL) {
            ++skipped; continue;
        }
        qint64 count=0, estimated=0;
        if (!decode(r,count,estimated,direct)) { ++skipped; continue; }
        const auto age=now-r["timestamp"].toInteger();
        const bool fresh=age>=-10 && age<=150;
        r["fresh"]=fresh; r["ageSeconds"]=age;
        r["connection"]=direct ? "ssh" : "folder";
        const auto prior=candidates.value(id.toLower());
        if (!prior.isEmpty()) ++skipped;
        if (prior.isEmpty() || (!prior["fresh"].toBool() && (fresh || prior["timestamp"].toInteger()<r["timestamp"].toInteger())))
            candidates[id.toLower()]=r;
      }
    }
    for (QJsonValue v:linked) {
        auto r=v.toObject();
        const auto id=r.value("id").toString().toLower();
        const auto age=now-r.value("timestamp").toInteger();
        r["fresh"]=age>=-10 && age<=150;
        r["ageSeconds"]=age;
        const auto prior=candidates.value(id);
        if (!prior.isEmpty()) ++skipped;
        if (prior.isEmpty() || (r.value("timestamp").toInteger()>prior["timestamp"].toInteger() &&
            (!prior["fresh"].toBool() || prior["connection"].toString().startsWith("hub:")))) candidates[id]=r;
    }
    for (const auto &r:std::as_const(candidates)) {
        if (reports.size()>=64) { ++skipped; continue; }
        const auto id=r["id"].toString();
        if (r["fresh"].toBool()) {
            qint64 count=0,estimated=0;
            auto copy=r;
            if (!decode(copy,count,estimated,r["connection"]=="ssh")) { ++skipped; continue; }
            if (r["localUsage"].isArray()) { usage=Savings::combine(usage,r["localUsage"].toArray()); ++covered; }
            ++live;
            measure("cpuPercent",id,r.value("aiCPUPercent"));
            measure("memoryBytes",id,r.value("aiMemoryBytes"));
            measure("writeBps",id,r.value("writeBytesPerSecond"));
            measure("runtimeCPUPercent",id,r.value("runtimeCPUPercent"));
            agents+=estimated;
            tokens+=count;
            if (r["tokensPartial"].toBool() || (!r.contains("tokens") && !r.contains("tools"))) ++partial;
        }
        reports.append(r);
    }
    auto result=resources(reports);
    const QJsonObject totals{{"localUsage",usage},{"savingsHosts",covered},{"leaders",leaders},{"reporting",reporting},{"machines",reports},{"hosts",live},{"tokens",tokens},{"partialHosts",partial},{"estimatedAgents",agents},{"ignored",skipped}};
    for (auto it=totals.begin();it!=totals.end();++it) result[it.key()]=it.value();
    return result;
}
}

namespace Fleet {
inline QJsonArray diagnostics(const QJsonObject &report,qint64 now,bool details) {
    int64_t points[60*5];
    int n=0;
    for (QJsonValue value : report.value("history").toArray()) {
        const auto p=value.toArray();
        if (n>=60 || p.size()!=5) continue;
        for (int i=0;i<5;i++) points[n*5+i]=p.at(i).toInteger(-1);
        ++n;
    }
    bool partial=report.value("truncated").toBool() || report.value("tokensPartial").toBool() ||
        (!report.value("tools").isArray() && !report.value("tokens").isArray());
    QJsonArray rows;
    for (int i=0;i<=4;i++) {
        const auto h=am_health(now,report.value("timestamp").toInteger(),points,n,i,partial,
                               report.value("platform")=="Windows");
        if (h.rank<0) continue;
        QJsonObject row{{"metric",QString::fromUtf8(h.metric)},{"unit",QString::fromUtf8(h.unit)},
            {"state",QString::fromUtf8(h.state)},{"rank",h.rank}};
        if (h.recent>=0) row["recentMedian"]=h.recent;
        if (h.baseline>=0) row["baselineMedian"]=h.baseline;
        if (details) {
            row["recentSamples"]=h.recentCount; row["baselineSamples"]=h.baselineCount;
            row["action"]=QString::fromUtf8(h.action);
        }
        int pos=0;
        while (pos<rows.size() && rows.at(pos)["rank"].toInt()>=h.rank) ++pos;
        rows.insert(pos,row);
    }
    return rows;
}
}
