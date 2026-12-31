#include "engine.h"
#include "meter.h"
#include "limits.h"
#include "testprofile.h"
#include <algorithm>

namespace {
struct DetailColumns {
    QStringList names, outcomes;
    DetailColumns() {
        char buffer[96];
        for (int i=0; ; ++i) {
            const auto kind=am_engine_v1_detail_name(i,buffer,sizeof buffer);
            if (!kind) break;
            names.append(QString::fromUtf8(buffer));
            if (kind==2) outcomes.append(names.constLast());
        }
    }
};
const DetailColumns &columns()
{
    static const DetailColumns values;
    return values;
}
}

const QStringList &detailNames() { return columns().names; }
const QStringList &outcomes() { return columns().outcomes; }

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
    // Match APICost's compensated addition when joining separate minutes.
    // Keep the representable correction in the public component for slicing.
    const auto merge=[](double &sum,double &remainder,double next,double tail) {
        const double high=sum+next;
        const double low=qAbs(sum)>=qAbs(next) ? (sum-high)+next : (next-high)+sum;
        const double correction=low+(remainder+tail);
        sum=high+correction;
        remainder=correction-(sum-high);
    };
    merge(inputUSD,priceCarry[0],b.inputUSD,b.priceCarry[0]);
    merge(cachedUSD,priceCarry[1],b.cachedUSD,b.priceCarry[1]);
    merge(outputUSD,priceCarry[2],b.outputUSD,b.priceCarry[2]);
    merge(writeUSD,priceCarry[3],b.writeUSD,b.priceCarry[3]);
    fresh += b.fresh; cached += b.cached; output += b.output; records += b.records;
    peak = qMax(peak,b.peak); last = qMax(last,b.last);
    write += b.write; thinking += b.thinking; longInput += b.longInput;
    writesKnown += b.writesKnown; thinkingKnown += b.thinkingKnown;
}

qint64 Bucket::metric(int index) const
{
    AMBucketV1 row{};
    if (index>=12 && index-12<detailNames().size()) {
        const auto &key=detailNames().at(index-12);
        const auto count=samples.value(key);
        if (!count) return -1;
        if (const auto ns = sums.value(key+"-ns-adjustment"))
            return am_engine_v1_timed_rate_precise(sums.value(key),sums.value(key+"-duration"),ns);
        return am_engine_v1_bucket_metric(&row,index,0,sums.value(key),count,sums.value(key+"-duration"));
    }
    row.fresh=fresh; row.cached=cached; row.output=output; row.records=records;
    row.write=write; row.thinking=thinking; row.writesKnown=writesKnown; row.thinkingKnown=thinkingKnown;
    row.peak=peak; row.longInput=longInput; row.priced=priced; row.assumed=assumed;
    row.inputUSD=inputUSD; row.cachedUSD=cachedUSD; row.outputUSD=outputUSD; row.writeUSD=writeUSD;
    return am_engine_v1_bucket_metric(&row,index,sums.value("cache-known",-1),0,0,0);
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
            {"uncached",fresh + output}, {"records",records}, {"peakUncached",records ? QJsonValue(peak) : QJsonValue::Null},
            {"write",writesKnown ? QJsonValue(write) : QJsonValue::Null}, {"writeKnown",writesKnown},
            {"thinking",thinkingKnown ? QJsonValue(thinking) : QJsonValue::Null}, {"thinkingKnown",thinkingKnown},
            {"activeMinutes",qint64(minutes.size())}, {"peakMinute",minutes.isEmpty() ? QJsonValue::Null : QJsonValue(burst)},
            {"peakMinuteAt",burst ? QJsonValue(at) : QJsonValue::Null},
            {"longInput",longInput}, {"cacheKnown",cacheKnown()},
            {"cachePct",cacheRate() >= 0 ? QJsonValue(cacheRate()) : QJsonValue::Null}};
    for (int i=0;i<detailNames().size();++i) {
        const auto name = detailNames()[i];
        if (!samples.value(name)) continue;
        const auto value = metric(12+i);
        row[name] = value < 0 ? QJsonValue::Null : QJsonValue(value);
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
    const auto detail=activity.value(key);
    QJsonObject row{{"busy",busy.contains(key)},{"review",agentReview(key)},
                    {"recentSubagents",qint64(subagents.value(key).size())}};
    for (const auto *field : {"sourceKey","signal","reviewSummary","waiting","localSession","childModels"})
        if (detail.contains(field)) row[field]=detail.value(field);
    row["state"]=agentState(key);
    if (sessionNames.contains(key)) row["name"]=sessionNames.value(key);
    if (agentPIDs.contains(key)) row["pid"]=agentPIDs.value(key);
    if (busy.contains(key)) row["busySince"]=busy.value(key);
    if (lastSeen.contains(key)) row["lastActivity"]=lastSeen.value(key);
    if (sessionModels.contains(key)) row["lastModel"]=sessionModels.value(key);
    if (jobs.contains(key)) row["jobs"]=jobs.value(key);
    if (subagents.contains(key)) row["children"]=QJsonArray::fromStringList(subagents.value(key).keys());
    return row;
}

QString Snapshot::agentState(const QString &key) const
{
    const auto label=am_engine_v1_agent_state(now,lastSeen.value(key),busy.contains(key),
                                              activity.value(key).value("waiting").toBool());
    return QString::fromUtf8(reinterpret_cast<const char *>(label));
}

bool Snapshot::matchesAgent(const QString &key,const QJsonObject &row,const QString &text)
{
    if (text.isEmpty()) return true;
    const auto fields=QJsonDocument(row).toJson(QJsonDocument::Compact);
    return am_engine_v1_agent_matches(key.toUtf8().constData(),text.toUtf8().constData(),
        reinterpret_cast<const uint8_t *>(fields.constData()),fields.size());
}

bool Snapshot::inScope(const QString &view,qint64 now,const QJsonObject &row)
{
    const auto scope=am_engine_v1_agent_scope(view.toUtf8().constData());
    return am_engine_v1_agent_visible(scope,now,row["lastActivity"].toInteger(row["last"].toInteger()),
        row["busy"].toBool(),row["review"]["flagged"].toBool(),row["waiting"].toBool(),
        row["localSession"].toBool(),row["records"].toInteger()>0);
}

QMap<QString,Metrics> Snapshot::agents(const QString &view) const
{
    QMap<QString,Metrics> list;
    const auto scope=am_engine_v1_agent_scope(view.toUtf8().constData());
    if (!scope) return list;
    if (scope==am_engine_v1_agent_scope("all")) list=sessions;
    auto include=[&](const QString &id,qint64 last,bool running) {
        const auto detail=activity.value(id);
        if (am_engine_v1_agent_visible(scope,now,last,running,detail["review"]["flagged"].toBool(),
                                      detail["waiting"].toBool(),detail["localSession"].toBool(),false))
            list.insert(id,sessions.value(id));
    };
    if (engineMeter.contains("updated")) {
        // The Swift live projection already bounded this list to current
        // evidence. Avoid rescanning every historical session on each edit.
        for (auto [id,row] : activity.asKeyValueRange())
            include(id,row.value("last").toInteger(),busy.contains(id));
    } else {
        for (auto [id,t] : lastSeen.asKeyValueRange()) include(id,t,busy.contains(id));
    }
    for (auto [id,t] : busy.asKeyValueRange()) {
        if (!lastSeen.contains(id)) include(id,t,true);
    }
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
        if (!filter.isEmpty()) {
            if (group=="agents" || group=="attention") {
                if (!matchesAgent(key,agentInfo(key),filter)) continue;
            } else if (!key.contains(filter,Qt::CaseInsensitive)) continue;
        }
        QJsonObject row = (minutes ? m.slice(now/60+1-minutes,now/60+1) : m).json();
        if (group=="helpers") {
            if (!row["records"].toInteger()) continue;
            row["session"]=key.section('/',0,-2);
            row["helper"]=key.section('/',-1);
            QSet<QString> used;
            if (!minutes) used=helperModels.value(key);
            else {
                const auto &membership=m.helperModelsByMinute;
                for (auto it=membership.lowerBound(now/60+1-minutes);it!=membership.cend() && it.key()<=now/60;++it)
                    used.unite(it.value());
            }
            auto names=used.values();
            names.sort();
            row["models"]=QJsonArray::fromStringList(names);
        }
        if (group=="models") {
            const auto from=minutes ? qMax(periodStart,(now/60+1-minutes)*60) : periodStart;
            row["observedOutput"]=m.observedOutput(from,periodEnd);
        }
        if (group=="agents" || group=="sessions" || group=="attention") {
            const auto info=agentInfo(key);
            for (auto i=info.begin();i!=info.end();++i) row[i.key()]=i.value();
            const auto detail = activity.value(key);
            for (const auto *name : {"last15mUncached","last15mOutput","last15mRecords","delta15mUncached",
                                     "last15mCachePct","last15mCacheKnown","last15mCachePartial"})
                row[name] = detail.contains(name) ? detail.value(name) : QJsonValue::Null;
        }
        groups[key] = row;
    }
    auto estimatesByTool=estimates();
    int estimated=0;
    for (const auto &n : std::as_const(estimatesByTool)) estimated+=n.toInt();
    return {{"profileKeys",Accounts::keys()},{"agentReviewVersion",1},{"estimatedAgents",estimated},{"estimatedByProvider",estimatesByTool},{"detected",QJsonArray::fromStringList(detected)},{"asOf",now},{"quotas",quotas},{"today",all.json()},{group,groups},{"impact",impact},
            {"localUsage",localUsage},{"firstLocal",firstLocal},{"diagnostics",diagnostics()},{"groupWindowMinutes",minutes},
            {"activityTotals",activityTotals()},{"attentionCount",agents("attention").size()},{"usageIncrease",engineMeter.value("usageIncrease")},
            {"forecasts",engineMeter.value("exhaust")},{"problems",engineMeter.value("problems")},{"files",files},{"partial",partial || unreadable > 0},{"readErrors",unreadable}};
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
        auto &series=pending.helpers[child];
        combineMinute(series,input->minute,b);
        series.helperModelsByMinute[input->minute].insert(model);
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
    if (from<=existing.minutes.lastKey()) {
        // Rebuild only the retained prefix on a correction. A subsequent
        // update of the same minute reuses its immutable aggregate, including
        // histogram shape, missing counters, maximums and cost estimates.
        const auto &minutes=std::as_const(existing.minutes);
        Bucket retained;
        auto begin=minutes.cbegin();
        if (existing.prefix && existing.prefix->until<=from) {
            retained=existing.prefix->totals;
            begin=minutes.lowerBound(existing.prefix->until);
        }
        for (auto it=begin;it!=minutes.cend() && it.key()<from;++it) retained.combine(it.value());
        static_cast<Bucket &>(existing)=std::move(retained);
        existing.minutes.erase(existing.minutes.lowerBound(from),existing.minutes.end());
        auto &membership=existing.helperModelsByMinute;
        if (!membership.isEmpty()) membership.erase(membership.lowerBound(from),membership.end());
    }
    if (existing.minutes.size()>=8 && (!existing.prefix || existing.prefix->until!=from))
        existing.prefix=std::make_shared<const Metrics::Prefix>(Metrics::Prefix{from,existing});
    else if (existing.minutes.size()<8) existing.prefix.reset();
    existing.combine(next);
    existing.minutes.insert(next.minutes);
    if (!next.helperModelsByMinute.isEmpty()) existing.helperModelsByMinute.insert(next.helperModelsByMinute);
}

template<class F>
void eachGroup(const QMap<QString,Metrics> &items,F visit)
{
    for (auto [key,m] : items.asKeyValueRange()) visit(key,m);
}

template<class F>
void eachGroup(const SessionGroups &items,F visit)
{
    items.each(visit);
}

template<class Groups>
void indexGroups(GroupEnds::Index &index,const Groups &groups)
{
    index.clear();
    eachGroup(groups,[&](const QString &key,const Metrics &m) {
        index[m.minutes.lastKey()].insert(key);
    });
}

// Visit the new suffix and groups which previously ended inside it. A late
// helper assignment can remove a group even if it has no replacement rows.
template<class Groups>
QSet<QString> replaceGroups(Groups &existing,const Groups &next,GroupEnds::Index &index,qint64 from)
{
    QSet<QString> touched;
    for (auto it=index.lowerBound(from);it!=index.end();) {
        touched.unite(it.value());
        it=index.erase(it);
    }
    eachGroup(next,[&](const QString &key,const Metrics &m) {
        auto &series=existing[key];
        if (!series.minutes.isEmpty() && series.minutes.lastKey()<from) {
            auto previous=index.find(series.minutes.lastKey());
            if (previous!=index.end()) {
                previous->remove(key);
                if (previous->isEmpty()) index.erase(previous);
            }
        }
        replaceSeries(series,m,from);
        index[series.minutes.lastKey()].insert(key);
        touched.insert(key);
    });
    for (const auto &key : std::as_const(touched)) {
        if (next.contains(key)) continue;
        auto &series=existing[key];
        replaceSeries(series,{},from);
        if (series.minutes.isEmpty()) existing.remove(key);
        else index[series.minutes.lastKey()].insert(key);
    }
    return touched;
}

template<class T>
void updateIfChanged(QMap<QString,T> &values,const QString &key,const T &value)
{
    const auto old=values.constFind(key);
    if (old==values.cend() || old.value()!=value) values.insert(key,value);
}

void mergeBuckets(Snapshot &target,Snapshot &&pending,qint64 from,GroupEnds &ends)
{
    if (from<=target.periodStart/60) {
        target.all=std::move(pending.all);
        target.providers=std::move(pending.providers);
        target.models=std::move(pending.models);
        target.sessions=std::move(pending.sessions);
        target.helpers=std::move(pending.helpers);
        target.helperModels=std::move(pending.helperModels);
        target.lastSeen=std::move(pending.lastSeen);
        target.sessionModels=std::move(pending.sessionModels);
        target.sessionNames=std::move(pending.sessionNames);
        indexGroups(ends.providers,target.providers);
        indexGroups(ends.models,target.models);
        indexGroups(ends.sessions,target.sessions);
        indexGroups(ends.helpers,target.helpers);
        return;
    }
    replaceSeries(target.all,pending.all,from);
    replaceGroups(target.providers,pending.providers,ends.providers,from);
    replaceGroups(target.models,pending.models,ends.models,from);
    const auto sessions=replaceGroups(target.sessions,pending.sessions,ends.sessions,from);
    const auto helpers=replaceGroups(target.helpers,pending.helpers,ends.helpers,from);
    for (const auto &key : helpers) {
        const auto series=target.helpers.constFind(key);
        if (series==target.helpers.cend()) {
            target.helperModels.remove(key);
            continue;
        }
        QSet<QString> models;
        for (const auto &names : series->helperModelsByMinute) models.unite(names);
        updateIfChanged(target.helperModels,key,models);
    }
    for (const auto &key : sessions) {
        if (!target.sessions.contains(key)) {
            target.sessionNames.remove(key);
            target.lastSeen.remove(key);
            target.sessionModels.remove(key);
            continue;
        }
        updateIfChanged(target.lastSeen,key,target.sessions.value(key).last);
        if (pending.sessionModels.contains(key))
            updateIfChanged(target.sessionModels,key,pending.sessionModels.value(key));
        if (pending.sessionNames.contains(key))
            updateIfChanged(target.sessionNames,key,pending.sessionNames.value(key));
    }
}

void refreshActivity(Snapshot &target, const QJsonArray &rows)
{
    target.busy.clear();
    target.ended.clear();
    const auto previous=std::move(target.activity);
    target.activity={};
    target.jobs.clear();
    target.agentPIDs.clear();
    target.subagents.clear();
    for (const auto &item : rows) {
        auto row=item.toObject();
        const auto key=row.value("provider").toString()+" · "+opaqueLabel(row.value("id").toString());
        updateIfChanged(target.lastSeen,key,row.value("last").toInteger());
        updateIfChanged(target.sessionModels,key,row.value("model").toString());
        if (row.contains("name")) updateIfChanged(target.sessionNames,key,row.value("name").toString());
        if (row.value("busy").toBool()) target.busy[key]=row.value("since").toInteger(target.now);
        if (row.value("ended").toBool()) target.ended[key]=target.lastSeen.value(key);
        if (row.contains("pid")) target.agentPIDs[key]=row.value("pid").toInteger();
        if (row.contains("jobs")) target.jobs[key]=row.value("jobs").toArray();
        QJsonObject models;
        for (const QJsonValue child : row.value("children").toArray()) {
            const auto alias=opaqueLabel(child["id"].toString());
            target.subagents[key][alias]=child["time"].toInteger();
            models[alias]=child["model"];
        }
        if (!models.isEmpty()) row["childModels"]=models;
        row.remove("id");
        row.remove("children");
        target.activity.insert(key,row);
    }
    // Expire transient signals without clearing searchable names and models
    // from the projected period or walking every inactive session.
    for (auto it=previous.cbegin();it!=previous.cend();++it) {
        const auto &key=it.key();
        if (target.activity.contains(key)) continue;
        if (target.sessions.contains(key)) {
            updateIfChanged(target.lastSeen,key,target.sessions.value(key).last);
        } else {
            target.lastSeen.remove(key);
            target.sessionModels.remove(key);
            target.sessionNames.remove(key);
        }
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

QJsonObject Reader::prepareReport(const QStringList &arguments, int *status)
{
    // Prepare the per-invocation token reader before the OS interval starts.
    // Its offsets remain inside this reader's engine session.
    reportCommand = QJsonArray::fromStringList(arguments);
    Snapshot unused;
    return Engine::request({"project"}, {{"reportCommand",reportCommand},{"prepare",true}},
                           {},false,status,session.get(),&unused,receiveBucket);
}

void Reader::warmUp()
{
    const bool children=!reportCommand.isEmpty() || QSettings().value("includeChildren",true).toBool();
    priorSampleWall=QDateTime::currentSecsSinceEpoch();
    clock.start();
    previousHost=hostCounters();
    previous=processes(&previousSelf,children);
#ifdef Q_OS_MACOS
    // The on-demand reader has just one subsequent poll. Give the GPU
    // client counters the same baseline as the native two-sample reader.
    if (sampleHost && !previous.isEmpty()) {
        QVector<AMGPUProcess> clients;
        clients.reserve(previous.size());
        for (auto [pid,item] : std::as_const(previous).asKeyValueRange())
            clients.append({qint32(pid),item.born,-1});
        am_gpu_sample(gpu.get(),clients.data(),size_t(clients.size()),0);
    }
#endif
}

Snapshot Reader::scan(const QString &requestedHome, const QString &requestedLocal, bool unlimited,
                      bool resourcesOnly, bool localOnly, bool collect, bool notifyTimers)
{
    encodedReport.clear();
    if (!reportCommand.isEmpty()) resourcesOnly = true;
    const auto home = TestProfile::active() ? TestProfile::home() : requestedHome;
    const auto local = TestProfile::active() ? home + "/local" : requestedLocal;
    result.partial = false;
    result.timers = {};
    result.timerEvents = {};
    result.collectionError.clear();
    result.coverage = {};
    result.preparedFindings = QJsonValue::Undefined;
    result.unreadable = result.files = 0;
    Sample self;
    QSettings prefs;
    const bool children=!reportCommand.isEmpty() || prefs.value("includeChildren",true).toBool();
    // Pair the wall clock with the monotonic interval after settings and
    // previous-result cleanup, immediately before reading the counters.
    result.now = QDateTime::currentSecsSinceEpoch();
    const auto elapsed = clock.isValid()
        ? am_process_interval(clock.nsecsElapsed()/1e9, double(result.now) - double(priorSampleWall)) : 0;
    priorSampleWall = result.now;
    clock.start();
    const auto host = sampleHost ? hostCounters() : HostCounters{};
    const auto current = sampleHost ? processes(&self,children) : Processes{};
    const auto day = since.isValid() ? since : QDateTime::fromSecsSinceEpoch(result.now).date();
    result.periodStart = (std::max)(qint64(0),day.startOfDay().toSecsSinceEpoch());
    result.periodEnd = until.isValid()
        ? (std::min)(result.now+1,until.addDays(1).startOfDay().toSecsSinceEpoch())
        : result.now+1;
    result.sampleSeconds = elapsed;
    const auto coreCount=host.logicalCores>0 ? host.logicalCores : sampledCores({});
    const int cpuDivisor=am_cpu_divisor(previousHost.logicalCores,host.logicalCores);
    result.impact = rates(previous,current,elapsed,cpuDivisor);
    result.impact["cores"]=coreCount;
    attachHost(result.impact,previousHost,host,elapsed);
    if (sampleHost) {
        result.impact["processScopeComplete"] = self.processScopeComplete;
        result.impact["visibleProcesses"] = self.visibleProcesses;
    }
    previousHost=host;
    auto own=rates({{1,previousSelf}},{{1,self}},elapsed,cpuDivisor);
    previousSelf=self;
    result.impact["monitor"]=QJsonObject{{"cpuPct",own["cpuPct"]},{"cpuPctRaw",own["cpuPctRaw"]},
        {"memoryBytes",own["memoryBytes"]},{"writeBps",own["writeBps"]}};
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
        QJsonObject row = rates(previous,Processes{{pid,p}},elapsed,cpuDivisor);
        if (p.parentAI>0) row["parentAI"]=p.parentAI;
        if (!p.launchedBy.isEmpty()) row["launchedBy"]=p.launchedBy;
        row["pid"] = pid;
        row["parent"] = p.parent;
        if (p.born) row["born"] = QString::number(p.born);
        const auto provider=p.inherited.isEmpty() ? QString::fromUtf8(client.provider) : p.inherited;
        // Keep the native counters, without publishing executable names from
        // unrelated workloads in a disposable profile.
        row["name"] = TestProfile::active() ? provider : p.name;
        row["provider"]=provider;
        row["child"]=!p.inherited.isEmpty();
        row["local"]=am_local_provider(provider.toUtf8().constData());
        row["gpuScope"] = p.inherited.isEmpty() ? QString::fromUtf8(client.role) : QString("child");
        double rate = -1;
#ifdef Q_OS_MACOS
        // Keep the baseline for a new owner. Only a matching process and
        // owner lifetime may receive the driver's interval delta.
        const auto prior = previous.constFind(pid);
        if (prior!=previous.cend() && pairedProcess(*prior,p,elapsed)) {
            rate = gpuRows[i].rate;
            const auto energy = am_mac_energy_delta(prior->taskEnergyNJ,p.taskEnergyNJ,elapsed);
            if (energy >= 0) row["taskEnergyNJ"] = qint64(energy);
        }
#endif
        am_gpu_add(&stats,p.inherited.isEmpty() ? client.role : "child",rate);
        if (rate>=0) row["gpuMsPerSecond"] = rate;
        clients.append(row);
    }
    if (stats.measured) result.impact["aiGPUMsPerSecond"] = stats.linked;
    if (stats.measuredWorkers) result.impact["runtimeGPUMsPerSecond"] = stats.workers;
    result.impact["runtimeGPUProcesses"] = stats.measuredWorkers;
    result.impact["workerProcesses"] = stats.workerCount;
    result.impact["processes"] = clients;
    previous = current;
    result.engineContext=TestProfile::active() ? QJsonObject{} : Engine::context(home,local);
    QJsonObject payload = {{"now",result.now},{"from",result.periodStart},{"until",result.periodEnd},
        {"live",!since.isValid()},{"cores",coreCount},{"impact",result.impact},{"localOnly",localOnly},
        {"resourcesOnly",resourcesOnly},{"collect",collect},{"unlimited",unlimited},{"archiveOnly",archiveOnly}};
    if (collect && notifyTimers) payload["notifyTimers"] = true;
    if (!reportCommand.isEmpty()) payload["reportCommand"] = reportCommand;
    if (!resourcesOnly && !localOnly && !since.isValid()) {
        if (!TestProfile::active()) payload["signals"]=claudeSignals(home,current,result.now);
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
        result.firstLocal=0;
        result.detected.clear();
        result.engineMeter={};
        result.engineImpact={};
        result.quotas={};
        result.estimated={};
        result.activityCounters={};
        result.localUsage={};
        result.localComparison = {};
        result.widgetComparison = {};
        result.localRates={};
        mergeBuckets(result,Snapshot{},0,groupEnds);
        refreshActivity(result,{});
        session.reset(am_engine_v1_reader());
        return result;
    }
    if (!reportCommand.isEmpty()) {
        encodedReport = answer.value("text").toString();
        return result;
    }
    result.engineImpact=answer.value("impact").toObject();
    result.timers=answer.value("timers").toObject();
    result.timerEvents=answer.value("timerEvents").toArray();
    const auto power=result.engineImpact.value("load").toObject().value("power");
    if (power.isObject()) result.impact["power"]=power;
    const auto empty=answer.value("noAIDetected");
    if (empty.isBool()) result.impact["noAIDetected"]=empty;
    if (resourcesOnly) return result;
    const auto update=answer.value("index").toObject();
    result.files=update.value("files").toInt();
    result.unreadable=update.value("unreadable").toInt();
    result.coverage=update;
    result.coverage["truncated"]=answer.value("truncated").toBool();
    result.coverage["cacheError"]=answer.value("cacheError").toBool();
    result.partial=update.value("partial").toBool() || answer.value("truncated").toBool() ||
                   answer.value("cacheError").toBool();
    result.localUsage=answer.value("localUsage").toArray();
    result.firstLocal=answer.value("firstLocal").toInteger();
    result.localComparison = answer.value("localComparison").toObject();
    result.widgetComparison = answer.value("widgetComparison").toObject();
    if (localOnly) return result;
    if (answer.contains("replaceFrom")) {
        // Session IDs are local to the in-process bridge. Only the opaque
        // compatibility key may enter the snapshot used by CLI and IPC.
        const auto labels=answer.value("sessionNames").toObject();
        for (auto provider=labels.constBegin();provider!=labels.constEnd();++provider) {
            const auto titles=provider.value().toObject();
            for (auto it=titles.constBegin();it!=titles.constEnd();++it) {
                const auto key=provider.key()+" · "+opaqueLabel(it.key());
                if (changed.sessions.contains(key)) changed.sessionNames.insert(key,it.value().toString());
            }
        }
        mergeBuckets(result,std::move(changed),answer.value("replaceFrom").toInteger(),groupEnds);
    }
    result.engineMeter=answer.value("meter").toObject();
    result.quotas=answer.value("quotas").toObject();
    result.estimated=answer.value("estimates").toObject();
    result.activityCounters=answer.value("activityTotals").toObject();
    result.localRates=answer.value("localRates").toObject();
    // Waiting rows stay out of the engine's active list. Keep their UI
    // evidence for the Waiting and All views, with the shared scope flag.
    auto displayRows=answer.value("active").toArray();
    for (const auto &row : answer.value("waiting").toArray()) displayRows.append(row);
    refreshActivity(result,displayRows);
    result.detected=result.providers.keys();
    for (const QJsonValue proc : std::as_const(clients)) {
        const auto name=proc["provider"].toString();
        if (name=="Codex" || name=="Claude" || name=="Grok")
            result.detected.append(name=="Claude" ? QString("Claude Code") : name);
    }
    const auto &profiles=Accounts::all();
    for (const auto &profile : profiles) {
        if (profile.kind>1) continue;
        const auto path=!TestProfile::active() && home==QDir::homePath() ? QFileInfo(profile.folder).absolutePath()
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
    // The immutable sample is consumed by the inspector, status badge,
    // live CLI and fallback summary. Compute diagnostics on the reader queue.
    if (collect) result.preparedFindings=result.diagnostics();
    return result;
}

QString Snapshot::coverageMessage() const
{
    if (!collectionError.isEmpty()) return collectionError;
    QStringList notes;
    if (indexing()) notes << "Indexing…";
    if (coverage.value("busy").toBool()) notes << "Collector busy";
    if (coverage.value("truncated").toBool()) notes << "Display limit reached · narrow the range";
    if (coverage.value("cacheError").toBool()) notes << "Could not save CLI snapshot";
    if (unreadable) notes << (unreadable==1 ? QString("1 read error") : QString("%1 read errors").arg(unreadable));
    for (const auto *key : {"offline","oversized","unfinished"}) {
        const auto n = coverage.value(key).toInt();
        if (n) notes << QString::number(n) + " " + key;
    }
    if (partial && !indexing()) notes.prepend("Partial");
    return notes.join(" · ");
}

int Snapshot::nextPollSeconds(bool hidden, int interval) const
{
    if (indexing()) return 2;
    return (std::max)(hidden ? 30 : 5,std::clamp(interval,5,60));
}

// The dashboard badge and inspector use the same findings as diagnose.
QJsonArray Snapshot::diagnostics() const
{
    if (preparedFindings.isArray()) return preparedFindings.toArray();
    const QJsonObject fields = {{"impact",impact},{"asOf",now},{"cores",sampledCores(impact)},
        {"attention",agents("attention").size()},{"readErrors",unreadable},{"partial",partial},
        {"detected",QJsonArray::fromStringList(detected)},{"reported",QJsonArray::fromStringList(providers.keys())},
        {"usageIncrease",engineMeter.value("usageIncrease")},{"quotas",quotas},
        {"forecasts",engineMeter.value("exhaust")},{"problems",engineMeter.value("problems")}};
    auto profile = engineContext;
    if (profile.isEmpty()) profile = {{"home",TestProfile::home()},{"accounts",QJsonArray{}}};
    const auto result = Engine::query({"resource-bridge","findings"},fields,profile);
    if (result.value("diagnostics").isArray()) return result.value("diagnostics").toArray();
    return {QJsonObject{{"check","Diagnostics"},{"reading","Unavailable"},{"target","settings"},
                        {"hint","Check account settings and collection status."},{"severity","warning"}}};
}
