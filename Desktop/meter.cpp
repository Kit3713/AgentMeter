#include "engine.h"
#include "meter.h"
#include "limits.h"
#include <algorithm>

QJsonObject Bucket::distributions() const
{
    QJsonObject result;
    if (shape.isEmpty()) return result;
    const auto &p=shape.front();
    for (int d=0;d<AM_DIMENSIONS;++d) {
        if (!p.samples[d]) continue;
        QJsonArray counts, bounds, volume;
        for (int i=0;i<am_bin_count(d);++i) {
            counts.append(qint64(p.bins[d][i]));
            if (d<3) volume.append(qint64(p.volume[d][i]));
            if (i+1<am_bin_count(d)) bounds.append(qint64(am_bound(d,i)));
        }
        QJsonObject values{
            {"unit",QString::fromLatin1(am_dimension_unit(d))},{"samples",qint64(p.samples[d])},
            {"min",qint64(p.minimum[d])},{"max",qint64(p.maximum[d])},
            {"upperInclusive",bounds},{"counts",counts},{"p50Bin",am_percentile_bin(&p,d,50)},
            {"p90Bin",am_percentile_bin(&p,d,90)},{"p95Bin",am_percentile_bin(&p,d,95)},
            {"p99Bin",am_percentile_bin(&p,d,99)}};
        if (d<3) values["tokensByBin"]=volume;
        result[QString::fromLatin1(am_dimension(d))]=values;
    }
    return result;
}

void Bucket::combine(const Bucket &b)
{
    if (!b.shape.isEmpty()) {
        if (shape.isEmpty()) shape = b.shape;
        else am_merge_profile(&shape[0], &b.shape.front());
    }
    for (auto [key,n] : b.sums.asKeyValueRange()) {
        sums[key] += n;
        samples[key] += b.samples.value(key);
    }
    priced+=b.priced; assumed+=b.assumed;
    inputUSD+=b.inputUSD; cachedUSD+=b.cachedUSD; outputUSD+=b.outputUSD; writeUSD+=b.writeUSD;
    fresh += b.fresh; cached += b.cached; output += b.output; records += b.records;
    peak = qMax(peak,b.peak); last = qMax(last,b.last);
    write += b.write; thinking += b.thinking; longInput += b.longInput;
    writesKnown += b.writesKnown; thinkingKnown += b.thinkingKnown;
}

qint64 Bucket::metric(int index) const
{
    if (index==12+detailNames().size()) return priced ? qRound64(usd()*1e6) : -1;
    if (index>=12 && index-12<detailNames().size()) {
        const auto key = detailNames()[index-12];
        if (!samples.value(key)) return -1;
        if (key=="reported-tps") return am_engine_v1_reported_rate(sums.value(key),samples.value(key));
        if (key=="decode-tps" || key=="prefill-tps") {
            return am_engine_v1_timed_rate(sums.value(key),sums.value(key+"-duration"));
        }
        return key.endsWith("-ms") ? qRound64(double(sums.value(key))/samples.value(key)) : sums.value(key);
    }
    switch (index) {
    case 1: return fresh;
    case 2: return cached;
    case 3: return output;
    case 4: return fresh + output;
    case 5: return records;
    case 6: return writesKnown ? write : -1;
    case 7: return thinkingKnown ? thinking : -1;
    case 8: return peak;
    case 9: return longInput;
    case 10: return fresh + cached ? qRound64(am_cache_percent(fresh,cached)) : -1;
    case 11: return records ? qRound64(double(output)/records) : -1;
    default: return total();
    }
}

Metrics Metrics::slice(qint64 first, qint64 end) const
{
    Metrics out;
    for (auto it=minutes.lowerBound(first); it!=minutes.end() && it.key()<end; ++it) {
        out.combine(it.value());
        out.minutes.insert(it.key(),it.value());
    }
    return out;
}

QJsonObject Metrics::observedOutput(qint64 from, qint64 until) const
{
    if (from==0 || from==QDate(1970,1,1).startOfDay().toSecsSinceEpoch()) from=minutes.isEmpty() ? until : minutes.firstKey()*60;
    auto pace=am_pace_window(from,until);
    if (pace.end<=pace.start) return {};
    for (auto it=minutes.lowerBound(pace.start/60);it!=minutes.end() && it.key()<pace.end/60;++it)
        am_pace_add(&pace,it.key()*60,it.value().output);
    QJsonObject result{{"from",qint64(pace.start)},{"until",qint64(pace.end)},
        {"lastMinuteTPS",pace.last/60.},{"peakMinuteTPS",pace.peak/60.},
        {"averageTPS",double(pace.total)/(pace.end-pace.start)}};
    if (pace.peak>0) result["peakAt"]=qint64(pace.peakAt);
    return result;
}

QJsonObject Metrics::json() const
{
    qint64 burst = 0, at = 0;
    for (auto [minute, n] : minutes.asKeyValueRange())
        if (n.total() > burst) { burst = n.total(); at = minute * 60; }
    QJsonObject row{{"last",last},{"total",total()}, {"input",fresh}, {"cached",cached}, {"output",output},
            {"uncached",fresh + output}, {"records",records}, {"peakUncached",peak},
            {"write",writesKnown ? QJsonValue(write) : QJsonValue::Null}, {"writeKnown",writesKnown},
            {"thinking",thinkingKnown ? QJsonValue(thinking) : QJsonValue::Null}, {"thinkingKnown",thinkingKnown},
            {"activeMinutes",qint64(minutes.size())}, {"peakMinute",burst},
            {"peakMinuteAt",burst ? QJsonValue(at) : QJsonValue::Null},
            {"longInput",longInput}, {"cachePct",fresh + cached ?
             QJsonValue(am_cache_percent(fresh,cached)) : QJsonValue::Null}};
    for (int i=0;i<detailNames().size();++i) {
        const auto name = detailNames()[i];
        if (!samples.value(name)) continue;
        row[name] = metric(12+i);
        row[name+"Known"] = samples.value(name);
    }
    auto money = [this](double v){return priced ? QJsonValue(qRound64(v*1e9)/1e9) : QJsonValue(QJsonValue::Null);};
    row["estimatedUSD"]=money(usd()); row["inputUSD"]=money(inputUSD); row["cachedUSD"]=money(cachedUSD);
    row["outputUSD"]=money(outputUSD); row["writeUSD"]=money(writeUSD);
    row["pricedRecords"]=priced; row["assumedRecords"]=assumed;
    row["avgOutput"] = records ? QJsonValue(metric(11)) : QJsonValue::Null;
    if (!shape.isEmpty()) {
        row["distributions"] = distributions();
        for (const QString k : {"ttft-ms","turn-ms"})
            if (samples.value(k)) row[k+"Sum"]=sums.value(k);
    }
    return row;
}

QJsonObject Snapshot::agentReview(const QString &key) const
{
    return activity.value(key).value("review").toObject();
}

QJsonObject Snapshot::agentInfo(const QString &key) const
{
    QJsonObject row{{"busy",busy.contains(key)},{"review",agentReview(key)},
                    {"recentSubagents",qint64(subagents.value(key).size())}};
    if (sessionNames.contains(key)) row["name"]=sessionNames.value(key);
    if (agentPIDs.contains(key)) row["pid"]=agentPIDs.value(key);
    if (busy.contains(key)) row["busySince"]=busy.value(key);
    if (lastSeen.contains(key)) row["lastActivity"]=lastSeen.value(key);
    if (sessionModels.contains(key)) row["lastModel"]=sessionModels.value(key);
    if (jobs.contains(key)) row["jobs"]=jobs.value(key);
    if (subagents.contains(key)) row["children"]=QJsonArray::fromStringList(subagents.value(key).keys());
    return row;
}

bool Snapshot::matchesAgent(const QString &key,const QJsonObject &row,const QString &text)
{
    const auto term=text.trimmed();
    auto hit=[&](const QString &s){ return s.contains(term,Qt::CaseInsensitive); };
    if (hit(key) || hit(row["name"].toString()) || hit(row["lastModel"].toString()) || hit(row["pid"].toVariant().toString())) return true;
    for (const auto &id : row["children"].toArray()) if (hit(id.toString())) return true;
    for (QJsonValue job : row["jobs"].toArray()) {
        if (hit(job["id"].toString()) || hit(job["pid"].toVariant().toString())) return true;
        for (const auto &tool : job["tools"].toArray()) if (hit(tool.toString())) return true;
    }
    return false;
}

QMap<QString,Metrics> Snapshot::agents(const QString &view) const
{
    QMap<QString,Metrics> list;
    if (view=="today") list=sessions;
    if (view!="running") {
        for (auto [id,t] : lastSeen.asKeyValueRange())
            if (view=="attention" ? t>=now-900 && agentReview(id)["flagged"].toBool() : t>=now-120)
                list.insert(id,sessions.value(id));
    }
    for (const auto &id : busy.keys())
        if (view!="attention" || agentReview(id)["flagged"].toBool()) list.insert(id,sessions.value(id));
    return list;
}

QJsonObject Snapshot::estimates() const
{
    return estimated;
}

QJsonObject Snapshot::json(QString group, QString filter, int minutes) const
{
    const auto items = group=="helpers" ? helpers : group=="attention" ? agents("attention") : group=="agents" ? agents() : group=="sessions" ? sessions :
                       group=="models" ? models : providers;
    QJsonObject groups;
    for (auto [key,m] : items.asKeyValueRange()) {
        if (!filter.isEmpty() && !key.contains(filter,Qt::CaseInsensitive)) continue;
        QJsonObject row = (minutes ? m.slice(now/60+1-minutes,now/60+1) : m).json();
        if (group=="helpers") {
            if (!row["records"].toInteger()) continue;
            row["session"]=key.section('/',0,-2);
            row["helper"]=key.section('/',-1);
            if (!minutes) {
                auto names=helperModels.value(key).values();
                names.sort();
                row["models"]=QJsonArray::fromStringList(names);
            }
        }
        if (group=="models") {
            const auto from=minutes ? qMax(periodStart,(now/60+1-minutes)*60) : periodStart;
            row["observedOutput"]=m.observedOutput(from,periodEnd);
        }
        if (group=="agents" || group=="sessions" || group=="attention") {
            const auto info=agentInfo(key);
            for (auto i=info.begin();i!=info.end();++i) row[i.key()]=i.value();
            const auto detail = activity.value(key);
            for (const auto *name : {"last15mUncached","last15mOutput","last15mRecords","delta15mUncached"})
                row[name] = detail.value(name).toInteger();
        }
        groups[key] = row;
    }
    auto estimatesByTool=estimates();
    int estimated=0;
    for (const auto &n : std::as_const(estimatesByTool)) estimated+=n.toInt();
    return {{"profileKeys",Accounts::keys()},{"agentReviewVersion",1},{"estimatedAgents",estimated},{"estimatedByProvider",estimatesByTool},{"detected",QJsonArray::fromStringList(detected)},{"asOf",now},{"quotas",quotas},{"today",all.json()},{group,groups},{"impact",impact},
            {"localUsage",localUsage},{"firstLocal",firstLocal},{"diagnostics",diagnostics()},{"groupWindowMinutes",minutes},{"files",files},{"partial",partial || unreadable > 0},{"readErrors",unreadable}};
}

namespace {
// Preserve the short opaque session labels used by the Qt compatibility
// commands. The workspace and portable commands use the engine's source keys.
QString opaqueLabel(const QString &name)
{
    const auto hash = QCryptographicHash::hash(name.toUtf8(),QCryptographicHash::Sha256);
    return QString::fromLatin1(hash.toHex().left(10));
}

void combineMinute(Metrics &m, qint64 minute, const Bucket &bucket)
{
    m.combine(bucket);
    m.minutes[minute].combine(bucket);
}

void receiveBucket(void *state, const AMBucketV1 *input)
{
    auto &pending = *static_cast<Snapshot *>(state);
    const auto provider = QString::fromUtf8(input->provider);
    const auto model = QString::fromUtf8(input->model);
    const auto session = provider + " · " + opaqueLabel(QString::fromUtf8(input->session));
    const auto helper = QString::fromUtf8(input->helper);
    Bucket b;
    b.fresh=input->fresh; b.cached=input->cached; b.output=input->output; b.records=input->records;
    b.write=input->write; b.thinking=input->thinking;
    b.writesKnown=input->writesKnown; b.thinkingKnown=input->thinkingKnown;
    b.peak=input->peak; b.longInput=input->longInput; b.last=input->last;
    b.priced=input->priced; b.assumed=input->assumed;
    b.inputUSD=input->inputUSD; b.cachedUSD=input->cachedUSD;
    b.outputUSD=input->outputUSD; b.writeUSD=input->writeUSD;
    for (int32_t i=0; i<input->detailCount; ++i) {
        const auto &field=input->details[i];
        const auto name=QString::fromUtf8(field.key);
        b.sums.insert(name,field.sum);
        if (field.samples) b.samples.insert(name,field.samples);
    }
    combineMinute(pending.all,input->minute,b);
    combineMinute(pending.providers[provider],input->minute,b);
    combineMinute(pending.sessions[session],input->minute,b);
    if (b.last>=pending.lastSeen.value(session)) {
        pending.lastSeen.insert(session,b.last);
        pending.sessionModels.insert(session,model);
    }
    if (!helper.isEmpty()) {
        const auto child = session + "/" + (helper=="unattributed" ? helper : opaqueLabel(helper));
        combineMinute(pending.helpers[child],input->minute,b);
        pending.helperModels[child].insert(model);
    }
    if (input->shape) b.shape.append(*input->shape);
    combineMinute(pending.models[provider+" · "+model],input->minute,b);
}

void replaceSeries(Metrics &existing, const Metrics &next, qint64 from)
{
    if (existing.minutes.isEmpty() || from<=existing.minutes.firstKey()) {
        existing=next;
        return;
    }
    if (from<=existing.minutes.lastKey()) existing=existing.slice(existing.minutes.firstKey(),from);
    existing.combine(next);
    for (auto [minute,b] : next.minutes.asKeyValueRange()) existing.minutes.insert(minute,b);
}

void replaceGroups(QMap<QString,Metrics> &existing, const QMap<QString,Metrics> &next, qint64 from)
{
    for (auto it=existing.begin();it!=existing.end();) {
        const auto fresh=next.constFind(it.key());
        if (fresh!=next.cend()) replaceSeries(it.value(),fresh.value(),from);
        else if (!it->minutes.isEmpty() && it->minutes.lastKey()>=from) replaceSeries(it.value(),{},from);
        if (it->minutes.isEmpty()) it=existing.erase(it);
        else ++it;
    }
    for (auto [key,m] : next.asKeyValueRange()) if (!existing.contains(key)) existing.insert(key,m);
}

void mergeBuckets(Snapshot &target, Snapshot &&pending, qint64 from)
{
    if (from<=target.periodStart/60) {
        target.all=std::move(pending.all);
        target.providers=std::move(pending.providers);
        target.models=std::move(pending.models);
        target.sessions=std::move(pending.sessions);
        target.helpers=std::move(pending.helpers);
        target.helperModels=std::move(pending.helperModels);
        target.sessionModels=std::move(pending.sessionModels);
    } else {
        replaceSeries(target.all,pending.all,from);
        replaceGroups(target.providers,pending.providers,from);
        replaceGroups(target.models,pending.models,from);
        replaceGroups(target.sessions,pending.sessions,from);
        replaceGroups(target.helpers,pending.helpers,from);
        for (auto [key,models] : std::as_const(pending.helperModels).asKeyValueRange())
            target.helperModels[key].unite(models);
        for (auto [key,model] : std::as_const(pending.sessionModels).asKeyValueRange())
            target.sessionModels.insert(key,model);
    }
}

void refreshActivity(Snapshot &target, const QJsonArray &rows)
{
    target.busy.clear();
    target.ended.clear();
    target.activity.clear();
    target.jobs.clear();
    target.agentPIDs.clear();
    target.subagents.clear();
    target.sessionNames.clear();
    target.lastSeen.clear();
    for (auto [key,m] : std::as_const(target.sessions).asKeyValueRange()) target.lastSeen[key]=m.last;
    for (const auto &item : rows) {
        const auto row=item.toObject();
        const auto key=row.value("provider").toString()+" · "+opaqueLabel(row.value("id").toString());
        target.activity.insert(key,row);
        target.lastSeen[key]=row.value("last").toInteger();
        target.sessionModels[key]=row.value("model").toString();
        if (row.contains("name")) target.sessionNames[key]=row.value("name").toString();
        if (row.value("busy").toBool()) target.busy[key]=row.value("since").toInteger(target.now);
        if (row.value("ended").toBool()) target.ended[key]=target.lastSeen.value(key);
        if (row.contains("pid")) target.agentPIDs[key]=row.value("pid").toInteger();
        if (row.contains("jobs")) target.jobs[key]=row.value("jobs").toArray();
        for (const QJsonValue child : row.value("children").toArray())
            target.subagents[key][opaqueLabel(child["id"].toString())]=child["time"].toInteger();
    }
}

// The sampler supplies a platform start identity. Wall time is used only to
// reject a stale status file predating the observed process.
QJsonArray claudeSignals(const QString &home, const Processes &current, qint64 now)
{
    QJsonArray result;
    const bool personal = home==QDir::homePath();
    const auto &profiles = Accounts::all();
    for (const auto &profile : profiles) {
        if (profile.kind!=1 || (!personal && profile.key!="CC")) continue;
        const QDir dir((personal ? QFileInfo(profile.folder).absolutePath() : home+"/.claude")+"/sessions");
        const auto names = dir.entryList({"*.json"},QDir::Files|QDir::NoSymLinks);
        for (const auto &name : names) {
            QFile file(dir.filePath(name));
            if (file.size()>131072 || !file.open(QIODevice::ReadOnly)) continue;
            const auto document = QJsonDocument::fromJson(file.read(131073));
            if (!document.isObject()) continue;
            const auto status = document.object();
            const auto id = status.value("sessionId").toString();
            const auto pid = status.value("pid").toInteger();
            const auto process = current.constFind(pid);
            if (id.isEmpty() || id.size()>256 || id.contains(QChar::Null) || process==current.cend() ||
                !process->inherited.isEmpty() || !process->name.startsWith("claude",Qt::CaseInsensitive)) continue;
            auto at = status.value("statusUpdatedAt").toInteger();
            if (at>10000000000LL) at/=1000;
            if (at>now+5) continue;
            QJsonArray jobs;
#ifdef Q_OS_MACOS
            AMJob list[256];
            int partial=0;
            uint64_t owner=0;
            const int n=am_claude_jobs_snapshot(qint32(pid),id.toUtf8().constData(),list,256,&partial,&owner);
            if (n<0 || owner!=process->born) continue;
            const QStringList labels{"Codex","Antigravity","Claude","Other AI"};
            for (int i=0;i<n;i++) {
                QJsonArray tools;
                for (int j=0;j<4;j++) if (list[i].tools&(1<<j)) tools.append(labels[j]);
                jobs.append(QJsonObject{{"id",QString::fromLatin1(list[i].key)},{"pid",list[i].pid},
                    {"start",qint64(list[i].start)},{"born",QString::number(qulonglong(list[i].born))},{"tools",tools}});
            }
#endif
            if (jobs.isEmpty() && at>0 && process->started>at) continue;
            const auto state=status.value("status").toString();
            if (state.size()>64) continue;
            const bool verified=!jobs.isEmpty() || (process->started>0 && at>=process->started);
            result.append(QJsonObject{{"key",profile.key},{"session",id.right(10)},{"pid",pid},
                {"verified",verified},{"at",at},{"status",state},{"jobs",jobs}});
        }
    }
    return result;
}
}

void Reader::warmUp()
{
    previous=processes(&previousSelf,QSettings().value("includeChildren",true).toBool());
    previousHost=hostCounters();
    clock.start();
}

Snapshot Reader::scan(const QString &home, const QString &local, bool unlimited,
                      bool resourcesOnly, bool localOnly, bool collect)
{
    const auto day = since.isValid() ? since : QDate::currentDate();
    result.now = QDateTime::currentSecsSinceEpoch();
    result.periodStart = (std::max)(qint64(0),day.startOfDay().toSecsSinceEpoch());
    result.periodEnd = until.isValid()
        ? (std::min)(result.now+1,until.addDays(1).startOfDay().toSecsSinceEpoch())
        : result.now+1;
    result.partial = false;
    result.collectionError.clear();
    result.unreadable = result.files = 0;
    Sample self;
    QSettings prefs;
    const bool children=prefs.value("includeChildren",true).toBool();
    const auto current = sampleHost ? processes(&self,children) : Processes{};
    const auto host = sampleHost ? hostCounters() : HostCounters{};
    const auto elapsed = clock.isValid() ? clock.elapsed()/1000.0 : 0;
    result.sampleSeconds = elapsed;
    result.impact = rates(previous,current,elapsed,QThread::idealThreadCount());
    clock.start();
    attachHost(result.impact,previousHost,host,elapsed);
    previousHost=host;
    auto own=rates({{1,previousSelf}},{{1,self}},elapsed,QThread::idealThreadCount());
    previousSelf=self;
    result.impact["monitor"]=QJsonObject{{"cpuPct",own["cpuPct"]},{"memoryBytes",own["memoryBytes"]},{"writeBps",own["writeBps"]}};
    result.impact["includeChildren"]=children;
    result.impact["thresholds"]=QJsonObject{
        {"cpuPct",qBound(1,prefs.value("warnCPU",60).toInt(),100)},
        {"ramPct",qBound(1,prefs.value("warnRAM",25).toInt(),100)},
        {"writeMBps",qBound(1,prefs.value("warnWrite",25).toInt(),1000)}};
    QJsonArray clients;
    const auto ids = current.keys();
    AMGPUStats stats{};
#ifdef Q_OS_MACOS
    QVector<AMGPUProcess> gpuRows;
    gpuRows.reserve(ids.size());
    for (auto pid : ids) gpuRows.append({qint32(pid),current.value(pid).born,-1});
    const auto busy = sampleHost ? am_gpu_sample(gpu.get(),gpuRows.data(),size_t(gpuRows.size()),elapsed) : -1;
    if (busy>=0) result.impact["systemGPUPercent"] = busy;
#endif
    for (qsizetype i=0; i<ids.size(); ++i) {
        const auto pid = ids[i];
        const auto p = current.value(pid);
        const auto client = am_client(p.name.toUtf8().constData());
        QJsonObject row = rates(previous,Processes{{pid,p}},elapsed,QThread::idealThreadCount());
        if (p.parentAI>0) row["parentAI"]=p.parentAI;
        if (!p.launchedBy.isEmpty()) row["launchedBy"]=p.launchedBy;
        row["pid"] = pid;
        row["parent"] = p.parent;
        if (p.born) row["born"] = QString::number(p.born);
        row["name"] = p.name;
        const auto provider=p.inherited.isEmpty() ? QString::fromUtf8(client.provider) : p.inherited;
        row["provider"]=provider;
        row["child"]=!p.inherited.isEmpty();
        row["local"]=am_local_provider(provider.toUtf8().constData());
        row["gpuScope"] = p.inherited.isEmpty() ? QString::fromUtf8(client.role) : QString("child");
        double rate = -1;
#ifdef Q_OS_MACOS
        rate = gpuRows[i].rate;
#endif
        am_gpu_add(&stats,client.role,rate);
        if (rate>=0) row["gpuMsPerSecond"] = rate;
        clients.append(row);
    }
    if (stats.measured) result.impact["aiGPUMsPerSecond"] = stats.linked;
    if (stats.measuredWorkers) result.impact["runtimeGPUMsPerSecond"] = stats.workers;
    result.impact["runtimeGPUProcesses"] = stats.measuredWorkers;
    result.impact["workerProcesses"] = stats.workerCount;
    result.impact["processes"] = clients;
    previous = current;
    result.engineContext=Engine::context(home,local);
    const auto coreCount=(std::max)(1,QThread::idealThreadCount());
    QJsonObject payload = {{"now",result.now},{"from",result.periodStart},{"until",result.periodEnd},
        {"live",!since.isValid()},{"cores",coreCount},{"impact",result.impact},{"localOnly",localOnly},
        {"resourcesOnly",resourcesOnly},{"collect",collect},{"unlimited",unlimited}};
    if (!resourcesOnly && !localOnly && !since.isValid()) {
        payload["signals"]=claudeSignals(home,current,result.now);
        payload["quotas"]=result.quotas;
    }
    Snapshot changed;
    int status=0;
    const auto answer=Engine::request({"project"},payload,result.engineContext,false,&status,
                                      session.get(),&changed,receiveBucket);
    if (status) {
        // Never leave a previous account's measurements on a failed refresh.
        result.partial=true;
        result.collectionError=answer.value("error").toString();
        result.engineMeter={};
        result.engineImpact={};
        result.quotas={};
        result.estimated={};
        result.localUsage={};
        result.localComparison = {};
        result.widgetComparison = {};
        result.localRates={};
        mergeBuckets(result,Snapshot{},0);
        refreshActivity(result,{});
        session.reset(am_engine_v1_reader());
        return result;
    }
    result.engineImpact=answer.value("impact").toObject();
    if (resourcesOnly) return result;
    const auto update=answer.value("index").toObject();
    result.files=update.value("files").toInt();
    result.unreadable=update.value("unreadable").toInt();
    result.partial=update.value("partial").toBool() || answer.value("truncated").toBool() ||
                   answer.value("cacheError").toBool();
    result.localUsage=answer.value("localUsage").toArray();
    result.firstLocal=answer.value("firstLocal").toInteger();
    result.localComparison = answer.value("localComparison").toObject();
    result.widgetComparison = answer.value("widgetComparison").toObject();
    if (localOnly) return result;
    if (answer.contains("replaceFrom")) mergeBuckets(result,std::move(changed),answer.value("replaceFrom").toInteger());
    result.engineMeter=answer.value("meter").toObject();
    result.quotas=answer.value("quotas").toObject();
    result.estimated=answer.value("estimates").toObject();
    result.localRates=answer.value("localRates").toObject();
    refreshActivity(result,answer.value("active").toArray());
    result.detected=result.providers.keys();
    for (const QJsonValue proc : std::as_const(clients)) {
        const auto name=proc["provider"].toString();
        if (name=="Codex" || name=="Claude" || name=="Grok")
            result.detected.append(name=="Claude" ? QString("Claude Code") : name);
    }
    const auto &profiles=Accounts::all();
    for (const auto &profile : profiles) {
        if (profile.kind>1) continue;
        const auto path=home==QDir::homePath() ? QFileInfo(profile.folder).absolutePath()
            : home+(profile.kind==0 ? "/.codex" : "/.claude");
        if (profile.key.startsWith("P") || QFileInfo(path).isDir()) result.detected.append(profile.name());
    }
    if (QFileInfo(home+"/.grok/sessions").isDir()) result.detected.append("Grok");
    if (QFileInfo(home+"/.gemini/antigravity-cli/conversations").isDir() ||
        QFileInfo(home+"/.gemini/antigravity/conversations").isDir()) result.detected << "AG Gemini" << "AG Claude/GPT";
    if (!local.isEmpty() && QFileInfo(local).isDir()) result.detected.append("Local AI");
    const QDir feeds(home+"/.agentmeter/feeds");
    const auto names=feeds.entryList(QDir::Dirs|QDir::NoDotAndDotDot|QDir::NoSymLinks);
    for (const auto &name : names)
        if (name.size()<=48 && !name.contains(" · ")) result.detected.append("API / "+name);
    result.detected.removeDuplicates();
    return result;
}

// One set of observations for the dashboard badge, inspector and CLI.
QJsonArray Snapshot::diagnostics() const
{
    QJsonArray items;
    auto add=[&](QString name,QString reading,QString hint,QString target,QString severity="warning"){
        items.append(QJsonObject{{"check",name},{"reading",reading},{"hint",hint},{"target",target},{"severity",severity}});
    };
    auto leader=[&](const QString &field) {
        QJsonObject best;
        for (QJsonValue row : impact["processes"].toArray())
            if (row[field].toDouble(-1)>best.value(field).toDouble(0)) best=row.toObject();
        if (best.isEmpty()) return QString();
        return QString("Largest contributor is %1 (PID %2). ").arg(best["name"].toString()).arg(best["pid"].toInteger());
    };
    const auto limits=impact["thresholds"].toObject();
    const auto cpu=impact["cpuPct"].toDouble(-1), ram=impact["physicalBytes"].toDouble(-1);
    if (cpu>=limits["cpuPct"].toInt(60))
        add("High AI CPU",QString::number(cpu,'f',1)+"%",leader("cpuPct")+"Inspect the busiest process tree.","cpu");
    if (ram>0 && impact["memoryBytes"].toDouble(-1)*100/ram>=limits["ramPct"].toInt(25))
        add("High AI memory",byteLabel(impact["memoryBytes"]),leader("memoryBytes")+"Compare with installed memory. Shared pages can overlap.","ram");
    if (impact["writeBps"].toDouble(-1)>=limits["writeMBps"].toInt(25)*1e6)
        add("High AI writes",byteLabel(impact["writeBps"],true),leader("writeBps")+"Compare child tools and host disk activity.","disk");
    if (unreadable) add("Unreadable logs",QString::number(unreadable),"Check account access and source locations.","settings");
    if (partial) add("Indexing","Partial","Wait for collection to finish before comparing totals.","history","info");
    const auto attention=agents("attention").size();
    if (attention) add("Agents to review",QString::number(attention),"Inspect stop reasons, long runs and cache changes.","agents");
    const int count=impact["linkedProcesses"].toInt();
    if (impact["sampleSeconds"].toDouble()<0.1 || impact["sampleSeconds"].toDouble()>95)
        add("Rate sampling","Warming up","Two nearby samples are needed for rates.","disk","info");
    else {
        if (!impact["diskWriteBps"].isDouble() || !impact["diskReadBps"].isDouble())
            add("Host disk","Unavailable","Check storage counter access. Virtual hosts can hide devices.","disk");
        if (count && (impact["readSamples"].toInt()<count || impact["writeSamples"].toInt()<count))
            add("Process I/O",QString("%1/%2 writers").arg(impact["writeSamples"].toInt()).arg(count),
                "New or restricted processes may be missing. Recheck after the next refresh.","disk","info");
    }
    const auto current=Limits::fresh(quotas,now);
    for (int i=0;i<Accounts::all().size();++i) {
        const auto provider=Limits::providers()[i];
        bool reported=false;
        for (int minutes : {300,10080}) {
            auto q=current.value(Limits::key(i,minutes));
            auto left=q["remainingPct"].toDouble(-1);
            if (left<0) continue;
            reported=true;
            if (left<=10) add(provider+(minutes==300 ? " · 5h" : " · 7d"),QString::number(left,'f',1)+"% left",
                "Check the reset time and other windows.","quotas");
        }
        if (!reported && providers.contains(provider))
            add(provider,"Quota unknown","Check the signed-in account and usage connection.","quotas","info");
    }
    for (const auto &name : detected) if (!providers.contains(name))
        add(name,"No logs today","Check the log location or run a reporter inside WSL.","settings","info");
    return items;
}
