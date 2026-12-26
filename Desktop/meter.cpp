#include "prices.h"
#include "savings.h"
#include "meter.h"
#include "limits.h"
#include <QSqlDatabase>
#include <QSqlError>
#include <QSqlQuery>

void Bucket::detail(const QString &key, qint64 n)
{
    if (n<0) return;
    if (key=="finish-code") {
        for (int i=0; i<outcomes().size(); ++i) {
            sums[outcomes()[i]] += n==i+1;
            ++samples[outcomes()[i]];
        }
        return;
    }
    sums[key] += n;
    ++samples[key];
    if (!shape.isEmpty()) {
        if (key=="ttft-ms") am_observe(&shape[0],3,n);
        if (key=="turn-ms") am_observe(&shape[0],4,n);
        if (key=="total-ms") am_observe(&shape[0],5,n);
    }
}

QJsonObject Bucket::distributions() const
{
    QJsonObject result;
    if (shape.isEmpty()) return result;
    const auto &p=shape.front();
    for (int d=0;d<6;++d) {
        if (!p.samples[d]) continue;
        QJsonArray counts, bounds, volume;
        for (int i=0;i<am_bin_count(d);++i) {
            counts.append(qint64(p.bins[d][i]));
            if (d<3) volume.append(qint64(p.volume[d][i]));
            if (i+1<am_bin_count(d)) bounds.append(qint64(am_bound(d,i)));
        }
        QJsonObject values{
            {"unit",d<3 ? "tokens" : "ms"},{"samples",qint64(p.samples[d])},
            {"min",qint64(p.minimum[d])},{"max",qint64(p.maximum[d])},
            {"upperInclusive",bounds},{"counts",counts},{"p50Bin",am_percentile_bin(&p,d,50)},
            {"p90Bin",am_percentile_bin(&p,d,90)},{"p95Bin",am_percentile_bin(&p,d,95)},
            {"p99Bin",am_percentile_bin(&p,d,99)}};
        if (d<3) values["tokensByBin"]=volume;
        result[QString::fromLatin1(am_dimension(d))]=values;
    }
    return result;
}

void Bucket::add(const Event &e, bool profile)
{
    if (profile) {
        if (shape.isEmpty()) shape.append(AMModelProfile{});
        am_observe(&shape[0],0,e.fresh+e.cached);
        am_observe(&shape[0],1,e.output);
        am_observe(&shape[0],2,e.fresh+e.output);
    }
    for (auto [key,n] : e.details.asKeyValueRange()) {
        if (key=="eval-ms" && n>0) detail("decode-tps",e.output);
        if (key=="prefill-ms" && n>0) detail("prefill-tps",e.details.value("prefill-count",e.cached+e.fresh));
        detail(key,n);
    }
    last = qMax(last,e.at);
    ++records;
    priced+=e.cost.priced; assumed+=e.cost.assumed;
    inputUSD+=e.cost.input; cachedUSD+=e.cost.read; outputUSD+=e.cost.output; writeUSD+=e.cost.write;
    fresh += e.fresh;
    cached += e.cached;
    output += e.output;
    if (e.write >= 0) { ++writesKnown; write += e.write; }
    if (e.thinking >= 0) { ++thinkingKnown; thinking += e.thinking; }
    if (e.fresh + e.cached > AM_LONG_INPUT) longInput += e.fresh + e.cached;
    peak = qMax(peak, e.fresh + e.output);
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
        if (key=="reported-tps") return qRound64(double(sums.value(key))/samples.value(key)/1000.);
        if (key=="decode-tps" || key=="prefill-tps") {
            const auto ms=sums.value(key=="decode-tps" ? "eval-ms" : "prefill-ms");
            return ms>0 ? qRound64(1000.*sums.value(key)/ms) : -1;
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

void Metrics::add(const Event &e, bool profile)
{
    Bucket::add(e,profile);
    minutes[e.at/60].add(e,profile);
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
    qint64 failed=0, blocked=0, limited=0, reported=0;
    qint64 f0=0,c0=0,f1=0,c1=0;
    const auto session=sessions.constFind(key);
    if (session!=sessions.cend()) {
        const auto &buckets=session->minutes;
        for (auto b=buckets.lowerBound(now/60-29); b!=buckets.cend() && b.key()<=now/60; ++b) {
            if (b.key()<now/60-14) { f0+=b->fresh; c0+=b->cached; continue; }
            f1+=b->fresh; c1+=b->cached;
            failed+=b->sums.value("failed");
            blocked+=b->sums.value("blocked");
            limited+=b->sums.value("limited");
            reported+=b->samples.value("failed");
        }
    }
    const bool longRun=am_long_run(busy.contains(key),busy.value(key),now);
    QJsonObject review{{"failed",failed},{"blocked",blocked},{"limited",limited},{"reported",reported},
            {"longRun",longRun},{"flagged",am_needs_review(failed,blocked,limited,longRun)}};
    if (am_cache_drop(f0,c0,f1,c1)) {
        review["cacheBeforePct"]=qRound(100.0*c0/(double(f0)+c0));
        review["cacheAfterPct"]=qRound(100.0*c1/(double(f1)+c1));
        review["flagged"]=true;
    }
    return review;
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
    QMap<QString,int> sessions, subs, nested;
    QSet<QString> providersSeen;
    for (const auto &id : agents().keys()) {
        auto name=Accounts::base(id.section(" · ",0,0));
        if (name=="Claude Code") name="Claude";
        if (name.startsWith("AG ")) name="Antigravity";
        providersSeen.insert(name);
        if (name=="Local AI" || name.startsWith("API / ")) continue;
        auto cutoff=qMax(now-60,ended.value(id));
        for (auto t : subagents.value(id)) if (t>now-60) {
            subs[name]++;
            cutoff=qMax(cutoff,t);
        }
        if (busy.contains(id) || lastSeen.value(id)>cutoff) sessions[name]++;
    }
    for (QJsonValue row : impact["processes"].toArray()) if (row["launchedBy"].isString()) {
        auto name=row["provider"].toString();
        providersSeen.insert(name);
        nested[name]++;
    }
    QJsonObject result;
    for (const auto &name : providersSeen) {
        int n=am_active_estimate(sessions.value(name),subs.value(name),nested.value(name));
        if (n) result[name]=n;
    }
    return result;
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
            const auto end = now/60+1;
            const auto recent = m.slice(end-15,end);
            const auto prior = m.slice(end-30,end-15);
            row["last15mUncached"] = recent.fresh+recent.output;
            row["last15mOutput"] = recent.output;
            row["last15mRecords"] = recent.records;
            row["delta15mUncached"] = recent.fresh+recent.output-prior.fresh-prior.output;
        }
        groups[key] = row;
    }
    auto estimatesByTool=estimates();
    int estimated=0;
    for (const auto &n : std::as_const(estimatesByTool)) estimated+=n.toInt();
    return {{"profileKeys",Accounts::keys()},{"agentReviewVersion",1},{"estimatedAgents",estimated},{"estimatedByProvider",estimatesByTool},{"detected",QJsonArray::fromStringList(detected)},{"asOf",now},{"quotas",quotas},{"today",all.json()},{group,groups},{"impact",impact},
            {"localUsage",localUsage},{"firstLocal",firstLocal},{"diagnostics",diagnostics()},{"groupWindowMinutes",minutes},{"files",files},{"partial",partial || unreadable > 0},{"readErrors",unreadable}};
}

static QByteArray digest(const QString &value)
{
    return QCryptographicHash::hash(value.toUtf8(), QCryptographicHash::Sha256).left(16);
}

bool Reader::add(QString id, Event e, const QString &split)
{
    const bool comparison=e.provider=="Local AI" && !since.isValid();
    if (e.at<=0 || (!comparison && e.at < result.periodStart) || e.at > windowEnd || id.isEmpty()
        || e.total() <= 0 || e.fresh < 0 || e.cached < 0 || e.output < 0) return false;
    const auto key = digest(e.provider + "|" + id);
    if (seen.contains(key)) return false;
    seen.insert(key);
    if (comparison) {
        if (!result.firstLocal || result.firstLocal>e.at) result.firstLocal=e.at;
        // Classify by each request's input before merging. The calendar widget
        // uses Monday and month boundaries, which can occur in either order.
        auto addBucket=[&](QJsonArray &periods,int i,bool include) {
            if (i>=periods.size()) {
                QJsonObject zero;
                for (const auto &key:Savings::fields) zero[key]=0;
                periods.append(zero);
            }
            if (!include) return;
            const qint64 amounts[]={e.fresh,e.cached,e.output,1};
            auto bucket=periods[i].toObject();
            for (int j=0;j<(e.fresh+e.cached>100000 ? 8 : 4);++j) {
                const auto &k=Savings::fields[j];
                bucket[k]=bucket.value(k).toInteger()+amounts[j%4];
            }
            periods[i]=bucket;
        };
        addBucket(result.localUsage,0,e.at>=result.periodStart);
        addBucket(result.localUsage,1,e.at>=sevenStart);
        addBucket(result.localUsage,2,true);
        addBucket(result.calendarUsage,0,e.at>=monday);
        addBucket(result.calendarUsage,1,e.at>=monthStart);
        if (e.at<result.periodStart) return true;
    }
    if (e.model.isEmpty()) e.model = "Unknown";
    e.model = e.model.left(96).simplified();
    if (e.provider!="Local AI" && !e.model.contains(QChar::Null))
        e.cost=Prices::estimate(e.model.toUtf8().constData(),e.at,e.fresh,e.cached,e.output,qMax<qint64>(0,e.write),
            qMax<qint64>(0,e.details.value("cache-5m")),qMax<qint64>(0,e.details.value("cache-1h")));
    result.all.add(e);
    result.providers[e.provider].add(e);
    result.models[e.provider + " · " + e.model].add(e,true);
    const auto session = e.provider + " · " + e.session;
    result.sessions[session].add(e);
    if (!split.isEmpty()) {
        result.helpers[split].add(e);
        result.helperModels[split].insert(e.model);
    }
    if (e.at >= result.lastSeen.value(session)) {
        result.lastSeen[session] = e.at;
        result.sessionModels[session] = e.model;
    }
    return true;
}

static qint64 number(QJsonValue v, qint64 missing = 0)
{
    const auto n = v.toInteger(-1);
    return n >= 0 && n <= 1000000000 ? n : missing;
}

static void enrich(Event &e,const QJsonObject &row)
{
    const auto choice=row["choices"].toArray().at(0).toObject();
    const auto candidate=row["candidates"].toArray().at(0).toObject();
    for (const QJsonValue &v : QList<QJsonValue>{row["stop_reason"],row["finish_reason"],choice["finish_reason"],
         candidate["finishReason"],row["done_reason"],row["incomplete_details"]["reason"],row["status"]}) {
        if (v.toString().isEmpty()) continue;
        e.details["finish-code"]=am_finish(v.toString().toLower().toUtf8().constData());
        break;
    }
    const auto tools=choice["message"]["tool_calls"];
    const auto content=row.contains("content") ? row["content"] : row["output"];
    if (tools.isArray()) e.details["tool-calls"]=tools.toArray().size();
    else if (content.isArray()) {
        qint64 n=0;
        for (QJsonValue item : content.toArray()) {
            const QString type=item["type"].toString();
            if (type=="tool_use" || type=="server_tool_use" || type=="function_call") ++n;
        }
        e.details["tool-calls"]=n;
    }
    if (!e.details.contains("total-ms")) e.details["total-ms"]=number(row["duration_ms"],-1);
    if (!e.details.contains("ttft-ms")) e.details["ttft-ms"]=number(row["time_to_first_token_ms"],-1);
}

static void anthropic(Event &e,const QJsonObject &usage)
{
    e.write = number(usage["cache_creation_input_tokens"], -1);
    e.fresh = number(usage["input_tokens"]) + qMax<qint64>(0, e.write);
    e.cached = number(usage["cache_read_input_tokens"]);
    e.output = number(usage["output_tokens"]);
    e.thinking = number(usage["output_tokens_details"]["thinking_tokens"], -1);
    e.details = {{"cache-5m",number(usage["cache_creation"]["ephemeral_5m_input_tokens"],-1)},
                 {"cache-1h",number(usage["cache_creation"]["ephemeral_1h_input_tokens"],-1)},
                 {"searches",number(usage["server_tool_use"]["web_search_requests"],-1)},
                 {"fetches",number(usage["server_tool_use"]["web_fetch_requests"],-1)}};
}

void Reader::parse(const QByteArray &line, const QString &source, const QString &session, const QString &helper)
{
    if ((Accounts::base(source)=="Claude Code" && !line.contains("\"assistant\""))
        || (Accounts::base(source)=="Codex" && !line.contains("\"session_meta\"") && !line.contains("\"turn_context\"") && !line.contains("\"token_usage_record\"") && !line.contains("\"token_count\"") && !line.contains("\"task_") && !line.contains("\"turn_aborted\""))
        || (source == "Grok" && !line.contains("turn_completed"))) return;
    const auto row = QJsonDocument::fromJson(line).object();
    if (Accounts::base(source)=="Codex" && (row["type"]=="session_meta" || row["type"]=="turn_context")) {
        auto path=row["payload"]["cwd"].toString();
        if (path.size()>4096 || path.contains("://")) return;
        const auto parts=path.replace('\\','/').split('/',Qt::SkipEmptyParts);
        const auto label=parts.value(parts.size()-1);
        if (label.isEmpty() || label=="." || label==".." || label.endsWith(':')) return;
        for (QChar c : std::as_const(label))
            if (c.category()==QChar::Other_Control || c.category()==QChar::Other_Format) return;
        result.sessionNames[source+" · "+session]=label.left(80).trimmed();
        return;
    }
    const auto timestamp = row["timestamp"].toString(row["created_at"].toString(row["createTime"].toString()));
    Event e{QDateTime::fromString(timestamp, Qt::ISODateWithMs).toSecsSinceEpoch(), source, {}, session};
    if (Accounts::base(source)=="Codex" && row["type"] == "event_msg" && e.at <= windowEnd && e.at >= day.startOfDay().toSecsSinceEpoch()) {
        const auto type = row["payload"]["type"].toString();
        const auto key = source + " · " + session;
        if (type=="token_count") Limits::codex(result.quotas,row["payload"]["rate_limits"].toObject(),e.at,false,Accounts::index(source));
        const auto id=row["payload"]["turn_id"].toString();
        if (type=="task_started" && e.at>=result.ended.value(key) && e.at>=result.busy.value(key)) {
            if (!id.isEmpty() && result.busy.contains(key) && activeTurns.value(key)==id) return;
            activeTurns[key]=id.left(256);
            result.busy[key]=e.at;
        }
        if (type=="task_complete" && turns.contains(key)) {
            const auto turn = turns.value(key);
            if (!turn.id.isEmpty() && turn.id == id) {
                turns.remove(key);
                for (auto *m : {&result.all,&result.providers[source],&result.models[turn.model],&result.sessions[key]}) {
                    for (auto *b : {static_cast<Bucket*>(m),&m->minutes[turn.minute]}) {
                        b->detail("turn-ms",number(row["payload"]["duration_ms"],-1));
                        b->detail("ttft-ms",number(row["payload"]["time_to_first_token_ms"],-1));
                    }
                }
            }
        }
        if (type=="turn_aborted" || type=="task_complete") {
            if (e.at<result.busy.value(key) || e.at<result.ended.value(key)) return;
            if (!id.isEmpty() && !activeTurns.value(key).isEmpty() && activeTurns.value(key)!=id) return;
            activeTurns.remove(key);
            result.busy.remove(key);
            result.ended[key]=e.at;
        }
        return;
    }
    if (Accounts::base(source)=="Claude Code" && row["type"] == "assistant") {
        const auto message = row["message"].toObject(), usage = message["usage"].toObject();
        e.model = message["model"].toString();
        anthropic(e,usage);
        enrich(e,message);
        const auto id=message["id"].toString();
        if (id.isEmpty()) return;
        const auto key=digest(source+"|"+id);
        QSet<QByteArray> calls;
        int anonymous=0;
        for (QJsonValue block : message["content"].toArray()) {
            const auto type=block["type"].toString();
            if (type!="tool_use" && type!="server_tool_use" && type!="function_call") continue;
            const auto call=block["id"].toString();
            if (!call.isEmpty()) calls.insert(digest(call));
            else ++anonymous;
        }
        const bool reported=e.details.contains("tool-calls");
        if (reported) e.details["tool-calls"]=calls.size()+anonymous;
        const auto split=source+" · "+session+"/"+(helper.isEmpty() ? QString("unattributed") : helper);
        if (add(id,e,split)) {
            const auto model=e.model.isEmpty() ? QString("Unknown") : e.model.left(96).simplified();
            fragments.insert(key,Fragment{source+" · "+model,source+" · "+session,e.at/60,reported,calls,split});
        } else if (!calls.isEmpty() && fragments.contains(key)) {
            auto &first=fragments[key];
            const auto prior=first.calls.size();
            first.calls.unite(calls);
            if (first.calls.size()==prior) return;
            // Late calls belong to the original response minute. Never charge the response twice.
            for (auto *m : {&result.all,&result.providers[source],&result.models[first.model],&result.sessions[first.session],&result.helpers[first.helper]}) {
                for (auto *b : {static_cast<Bucket*>(m),&m->minutes[first.minute]}) {
                    b->sums["tool-calls"]+=first.calls.size()-prior;
                    if (!first.reported) ++b->samples["tool-calls"];
                }
            }
            first.reported=true;
        }
    } else if (Accounts::base(source)=="Codex" && row["type"] == "token_usage_record") {
        const auto p = row["payload"].toObject(), u = p["usage"].toObject();
        e.model = p["model"].toString();
        const auto input = number(u["input_tokens"]);
        e.cached = qMin(input, number(u["cached_input_tokens"]));
        e.fresh = input - e.cached;
        e.output = number(u["output_tokens"]);
        e.write = number(u["cache_write_input_tokens"], -1);
        e.thinking = number(u["reasoning_output_tokens"], -1);
        if (add(p["response_id"].toString(session + timestamp),e)) {
            const auto model = e.model.isEmpty() ? QString("Unknown") : e.model.left(96).simplified();
            turns[source+" · "+session] = {p["turn_id"].toString(),source+" · "+model,e.at/60};
        }
    } else if (source == "Grok") {
        const auto params = row["params"].toObject(), update = params["update"].toObject();
        if (update["sessionUpdate"] != "turn_completed") return;
        e.at = row["timestamp"].toInteger();
        if (e.at > 10000000000LL) e.at /= 1000;
        const auto usage = update["usage"].toObject();
        auto models = usage["modelUsage"].toObject();
        if (models.isEmpty()) models["Grok"] = usage;
        for (const auto &name : models.keys()) {
            const auto u = models[name].toObject();
            e.model = name;
            const auto input = number(u["inputTokens"]);
            e.cached = qMin(input, number(u["cachedReadTokens"]));
            e.fresh = input - e.cached;
            e.output = number(u["outputTokens"]);
            e.write = number(u["cacheCreationTokens"], -1);
            e.thinking = number(u["reasoningTokens"], -1);
            auto id = params["_meta"]["eventId"].toVariant().toString();
            add(session + (id.isEmpty() ? row["timestamp"].toVariant().toString() : id) + name, e);
        }
    } else if (source == "Local AI" || source.startsWith("API / ")) {
        const auto explicitSession=row["session"].toString();
        if (!explicitSession.isEmpty()) e.session=QString::fromLatin1(digest(explicitSession).toHex().left(10));
        auto id = row["id"].toString(row["responseId"].toString(row["response_id"].toString()));
        e.model = row["model"].toString(row["modelVersion"].toString(row["model_instance_id"].toString()));
        if (e.model.isEmpty()) return;
        if (timestamp.isEmpty()) e.at = row["created"].toInteger(row["created_at"].toInteger());
        if (row["done"].toBool() && row.contains("eval_count")) {
            e.cached = number(row["prompt_eval_cached_count"]);
            e.fresh = number(row["prompt_eval_count"], -1) - e.cached;
            e.output = number(row["eval_count"], -1);
            const QMap<QString,QString> timings{{"load-ms","load_duration"},{"eval-ms","eval_duration"},
                {"prefill-ms","prompt_eval_duration"},{"total-ms","total_duration"}};
            for (auto [key,field] : timings.asKeyValueRange()) {
                const auto ns = row[field].toInteger(-1);
                if (ns>=0 && ns<=86400000000000LL) e.details[key] = qRound64(ns/1e6);
            }
            if (e.details.contains("prefill-ms")) e.details["prefill-count"]=e.fresh;
            if (id.isEmpty() && !timestamp.isEmpty()) id = e.model + timestamp;
        } else if (row["stats"].isObject() && row["model_instance_id"].isString()) {
            const auto stats=row["stats"].toObject();
            e.fresh=number(stats["input_tokens"],-1);
            e.output=number(stats["total_output_tokens"],-1);
            e.thinking=number(stats["reasoning_output_tokens"],-1);
            if (id.isEmpty() || e.thinking>e.output) return;
            const QMap<QString,QString> fields{{"reported-tps","tokens_per_second"},
                {"ttft-ms","time_to_first_token_seconds"},{"load-ms","model_load_time_seconds"}};
            for (auto [name,key] : fields.asKeyValueRange()) {
                const auto n=stats.value(key).toDouble(-1);
                if (n>=0 && n<=86400) e.details[name]=qRound64(n*1000);
            }
        } else if (row["usageMetadata"].isObject()) {
            const auto u = row["usageMetadata"].toObject();
            e.cached = number(u["cachedContentTokenCount"]);
            e.fresh = number(u["promptTokenCount"],-1)-e.cached;
            e.thinking = number(u["thoughtsTokenCount"],-1);
            const auto out = number(u["candidatesTokenCount"],-1);
            if (out<0) return;
            e.output = out+qMax<qint64>(0,e.thinking);
            e.details["tool-prompt"]=number(u["toolUsePromptTokenCount"],-1);
        } else if (row["usage"]["tokens"].isObject()) {
            const auto u=row["usage"]["tokens"].toObject();
            e.fresh=number(u["input_tokens"],-1);
            e.output=number(u["output_tokens"],-1);
        } else if (row["usage"].toObject().contains("inputTokens")) {
            const auto u=row["usage"].toObject();
            const auto input=number(u["inputTokens"],-1), total=number(u["totalTokens"],-1);
            e.output=number(u["outputTokens"],-1);
            e.cached=u.contains("cacheReadInputTokens")?number(u["cacheReadInputTokens"],-1):0;
            e.write=number(u["cacheWriteInputTokens"],-1);
            const auto write=qMax<qint64>(0,e.write);
            if (input<0 || e.output<0 || e.cached<0 || (u.contains("cacheWriteInputTokens") && e.write<0) ||
                (total!=input+e.output+e.cached+write && total!=input+e.output) || total<e.output+e.cached+write) return;
            e.fresh=total-e.output-e.cached;
        } else if (row["usage"].isObject()) {
            const auto u = row["usage"].toObject();
            if (u.contains("input_tokens") && (u.contains("cache_creation_input_tokens") || u.contains("cache_read_input_tokens") || u.contains("server_tool_use"))) {
                if (number(u["input_tokens"],-1)<0 || number(u["output_tokens"],-1)<0) return;
                anthropic(e,u);
            } else {
                const auto in=u.contains("prompt_tokens_details") ? u["prompt_tokens_details"] : u["input_tokens_details"];
                const auto out=u.contains("completion_tokens_details") ? u["completion_tokens_details"] : u["output_tokens_details"];
                e.cached=number(in["cached_tokens"],number(u["prompt_cache_hit_tokens"],number(u["cached_tokens"])));
                e.fresh=number(u["prompt_tokens"],number(u["input_tokens"],-1))-e.cached;
                e.output=number(u["completion_tokens"],number(u["output_tokens"],-1));
                e.thinking=number(out["reasoning_tokens"],-1);
                e.write=number(u["cache_write_input_tokens"],-1);
                e.details["audio-input"]=number(in["audio_tokens"],-1);
                e.details["audio-output"]=number(out["audio_tokens"],-1);
                e.details["accepted-prediction"]=number(out["accepted_prediction_tokens"],-1);
                e.details["rejected-prediction"]=number(out["rejected_prediction_tokens"],-1);
            }
        } else {
            e.fresh = number(row["input"],-1);
            e.cached = number(row["cached"]);
            e.output = number(row["output"],-1);
        }
        if (row["timings"].isObject() && !row.contains("eval_count")) {
            const auto timing=row["timings"].toObject();
            const auto out=number(timing["predicted_n"],-1), in=number(timing["prompt_n"],-1);
            const auto cached=timing.contains("cache_n")?number(timing["cache_n"],-1):0;
            const auto decode=timing["predicted_ms"].toDouble(-1), prompt=timing["prompt_ms"].toDouble(-1);
            if (out>=0 && out==e.output && decode>=0.5 && decode<=86400000)
                e.details["eval-ms"]=qRound64(decode);
            if (in>=0 && cached>=0 && e.fresh>=0 && in+cached==e.fresh+e.cached &&
                (e.cached==cached || !e.cached) && e.write<0 && prompt>=0.5 && prompt<=86400000) {
                e.fresh=in;
                e.cached=cached;
                e.details["prefill-count"]=in;
                e.details["prefill-ms"]=qRound64(prompt);
            }
        }
        enrich(e,row);
        add(id, e);
    }
}

// Same numeric metadata fields as src/Antigravity.swift. Ignore unknown layouts.
namespace {
struct Wire {
    QHash<int,qint64> nums;
    QHash<int,QByteArray> blobs;
    static qint64 next(const QByteArray &bytes, qsizetype &pos)
    {
        quint64 n = 0;
        for (int shift = 0; shift <= 56 && pos < bytes.size(); shift += 7) {
            auto byte = quint8(bytes.at(pos++));
            n |= quint64(byte & 127) << shift;
            if (!(byte & 128)) return qint64(n);
        }
        return -1;
    }
    explicit Wire(const QByteArray &bytes)
    {
        qsizetype pos = 0;
        while (pos < bytes.size()) {
            auto tag = next(bytes,pos);
            if (tag <= 0 || tag > INT_MAX) break;
            int field = int(tag >> 3);
            switch (tag & 7) {
            case 0: nums[field] = next(bytes,pos); break;
            case 1: pos += 8; break;
            case 2: {
                const auto size = next(bytes,pos);
                if (size < 0 || size > bytes.size() - pos) return;
                blobs[field] = bytes.mid(pos,size);
                pos += size;
                break;
            }
            case 5: pos += 4; break;
            default: return;
            }
        }
    }
};
}

void Reader::antigravity(const QString &path, int &rows)
{
    const auto uid = QFileInfo(path).completeBaseName();
    if (QUuid(uid).isNull()) return;
    const auto connection = QUuid::createUuid().toString();
    auto cleanup = qScopeGuard([&]{ QSqlDatabase::removeDatabase(connection); });
    auto db = QSqlDatabase::addDatabase("QSQLITE",connection);
    db.setDatabaseName(path);
    db.setConnectOptions("QSQLITE_OPEN_READONLY;QSQLITE_BUSY_TIMEOUT=50");
    if (!db.open()) { ++result.unreadable; return; }
    QSqlQuery q(db), step(db);
    q.setForwardOnly(true);
    q.prepare("SELECT idx,data FROM gen_metadata WHERE idx > ? ORDER BY idx LIMIT ?");
    q.addBindValue(offsets.value(path,-1));
    q.addBindValue(rows);
    if (!q.exec() || !step.prepare("SELECT metadata FROM steps WHERE idx = ?")) {
        ++result.unreadable;
        return;
    }
    while (q.next()) {
        --rows;
        const auto idx = q.value(0).toLongLong();
        const Wire row(q.value(1).toByteArray()), meta(row.blobs.value(1)), u(meta.blobs.value(4));
        qsizetype pos = 0;
        const auto first = Wire::next(row.blobs.value(2),pos);
        if (u.nums.contains(2) && u.nums.contains(3) && first >= 0) {
            step.bindValue(0,first);
            if (!step.exec() || !step.next()) { ++result.unreadable; return; }
            auto at = Wire(Wire(step.value(0).toByteArray()).blobs.value(1)).nums.value(1);
            step.finish();
            auto model = QString::fromUtf8(meta.blobs.value(19,meta.blobs.value(21)));
            const auto provider = model.contains("gemini",Qt::CaseInsensitive) ? "AG Gemini" : "AG Claude/GPT";
            Event e{at,provider,model,uid.right(10),u.nums.value(2),u.nums.value(5),u.nums.value(3),
                    u.nums.value(4,-1),u.nums.value(9,-1)};
            if (std::max({e.fresh,e.cached,e.output,e.write,e.thinking}) <= 100000000)
                add(uid + "/" + QString::number(idx),e);
        }
        offsets[path] = idx;
    }
    if (q.lastError().isValid()) ++result.unreadable;
}

void Reader::warmUp()
{
    previous=processes(&previousSelf,QSettings().value("includeChildren",true).toBool());
    previousHost=hostCounters();
    clock.start();
}

Snapshot Reader::scan(const QString &home, const QString &local, bool unlimited,bool resourcesOnly,bool localOnly)
{
    const auto first = since.isValid() ? since : QDate::currentDate();
    if (day != first || localRoot != local) {
        localRoot=local;
        day = first;
        sevenStart=day.addDays(-6).startOfDay().toSecsSinceEpoch();
        monday=day.addDays(1-day.dayOfWeek()).startOfDay().toSecsSinceEpoch();
        monthStart=QDate(day.year(),day.month(),1).startOfDay().toSecsSinceEpoch();
        result = {};
        offsets.clear();
        oversized.clear();
        seen.clear();
        fragments.clear();
        checkpoints.clear();
        modified.clear();
        turns.clear();
        activeTurns.clear();
    }
    result.now = QDateTime::currentSecsSinceEpoch();
    windowEnd = until.isValid() ? qMin(result.now,until.addDays(1).startOfDay().toSecsSinceEpoch()-1) : result.now;
    result.periodStart=day.startOfDay().toSecsSinceEpoch();
    result.periodEnd=windowEnd+1;
    result.partial = false;
    result.unreadable = result.files = 0;
    Sample self;
    QSettings prefs;
    const bool children=prefs.value("includeChildren",true).toBool();
    const auto current = processes(&self,children);
    const auto host=hostCounters();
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
    const auto busy = am_gpu_sample(gpu.get(),gpuRows.data(),size_t(gpuRows.size()),elapsed);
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
    if (resourcesOnly) return result;
    const bool personal=home==QDir::homePath();
    const auto &profiles=Accounts::all();
    const auto claudeRoot=personal ? QFileInfo(profiles[1].folder).absolutePath() : home+"/.claude";
    const auto codexRoot=personal ? QFileInfo(profiles[0].folder).absolutePath() : home+"/.codex";
    QList<QPair<QString,QString>> roots{
        {"Claude Code",claudeRoot+"/projects"}, {"Codex",codexRoot+"/sessions"},
        {"Grok",home + "/.grok/sessions"}, {"AG",home + "/.gemini/antigravity-cli/conversations"},
        {"AG",home + "/.gemini/antigravity/conversations"}};
    if (!local.isEmpty()) roots.append({"Local AI",local});
    const QDir feeds(home + "/.agentmeter/feeds");
    for (const QString &name : feeds.entryList(QDir::Dirs|QDir::NoDotAndDotDot|QDir::NoSymLinks)) {
        if (name.size() <= 48 && !name.contains(" · ")) roots.append({"API / "+name,feeds.filePath(name)});
    }
    qint64 budget = unlimited ? LLONG_MAX : 16*1024*1024;
    int rows = unlimited ? INT_MAX : 512;
    result.detected.clear();
    if (personal) for (int i=4;i<profiles.size();++i) {
        const auto &a=profiles[i];
        result.detected.append(a.name());
        if (!QFileInfo(a.folder).isReadable()) { ++result.unreadable; continue; }
        roots.append({a.name(),a.folder});
    }
    QSet<QString> visited;
    for (QJsonValue proc : clients) {
        const auto name=proc["provider"].toString();
        if (name=="Codex" || name=="Claude" || name=="Grok")
            result.detected.append(name=="Claude" ? QString("Claude Code") : name);
    }
    if (QFileInfo(codexRoot).isDir()) result.detected.append("Codex");
    if (QFileInfo(claudeRoot).isDir()) result.detected.append("Claude Code");
    for (auto [source, root] : roots) {
        if (localOnly && source!="Local AI") continue;
        if (!QFileInfo::exists(root)) continue;
        if (source=="AG") result.detected << "AG Gemini" << "AG Claude/GPT";
        else result.detected.append(source);
        if (!QFileInfo(root).isReadable()) { ++result.unreadable; continue; }
        const auto filter = source == "AG" ? "*.db" : source == "Grok" ? "updates.jsonl" : "*.jsonl";
        QDirListing files(root,{QString::fromLatin1(filter)},QDirListing::IteratorFlag::FilesOnly |
                          QDirListing::IteratorFlag::Recursive);
        for (const auto &file : files) {
            const auto path = file.filePath();
            if (file.isSymLink() || visited.contains(path)) continue;
            visited.insert(path);
            if (source!="Local AI" && file.fileInfo().lastModified().date() < day && (source != "AG" ||
                 QFileInfo(path+"-wal").lastModified().date() != day)) continue;
            ++result.files;
            if (source == "AG") {
                if (rows <= 0) { result.partial = true; continue; }
                antigravity(path,rows);
                if (!rows) result.partial = true;
                continue;
            }
            auto &pos = offsets[path];
            if (file.size() < pos) { pos = 0; oversized.remove(path); }
            const auto stamp=file.fileInfo().lastModified().toMSecsSinceEpoch();
            if (file.size()==pos && modified.value(path,-1)==stamp) continue;
            if (budget <= 0) { result.partial = true; continue; }
            QFile stream(path);
            if (!stream.open(QIODevice::ReadOnly)) { ++result.unreadable; continue; }
            auto checkpoint=[&] {
                const auto bytes=qMin<qint64>(pos,512);
                if (!stream.seek(pos-bytes)) return QByteArray{};
                return QCryptographicHash::hash(stream.read(bytes),QCryptographicHash::Sha256);
            };
            if (pos && checkpoints.contains(path) && checkpoint()!=checkpoints[path]) {
                pos=0;
                oversized.remove(path);
            }
            if (!stream.seek(pos)) { ++result.unreadable; continue; }
            const auto folder = QFileInfo(path).dir();
            QString session = file.completeBaseName();
            QString helper;
            if (Accounts::base(source)=="Claude Code" && path.contains("/subagents/")) {
                helper=QString::fromLatin1(digest(session).toHex().left(10));
                session = path.section("/subagents/",0,0).section('/',-1);
            }
            if (source == "Grok") session = folder.dirName();
            session = QString::fromLatin1(digest(session).toHex().left(10));
            while (!stream.atEnd() && budget > 0) {
                constexpr int maxLine = 16 * 1024 * 1024;
                const auto line = stream.readLine(maxLine+1);
                if (line.isEmpty()) break;
                budget -= line.size();
                if (!line.endsWith('\n')) {
                    if (line.size() < maxLine) break; // retry a pending append
                    oversized.insert(path);
                } else if (!oversized.remove(path)) {
                    if (Accounts::base(source)=="Claude Code" && path.contains("/subagents/") && line.contains("\"assistant\"")) {
                        const auto row=QJsonDocument::fromJson(line).object();
                        const auto when=QDateTime::fromString(row["timestamp"].toString(),Qt::ISODateWithMs).toSecsSinceEpoch();
                        if (row["type"]=="assistant" && when>result.now-120 && when<=result.now)
                            result.subagents[source+" · "+session][QString::fromLatin1(digest(file.completeBaseName()).toHex().left(10))]=when;
                    }
                    parse(line,source,session,helper);
                }
                pos = stream.pos();
            }
            if (budget <= 0 && !stream.atEnd()) result.partial = true;
            checkpoints[path]=checkpoint();
            if (stream.error()!=QFileDevice::NoError) ++result.unreadable;
            else modified[path]=stamp;
        }
    }
    if (localOnly) return result;
    for (auto it=result.busy.begin(); it!=result.busy.end();) {
        if (qMax(it.value(),result.lastSeen.value(it.key())) < result.now-900) it=result.busy.erase(it);
        else ++it;
    }
    result.detected.removeDuplicates();
    if (home == QDir::homePath()) Limits::local(result.quotas,home,result.now);
    // A busy Claude status must be backed by a live matching process.
    for (auto &rows : result.subagents) rows.removeIf([&](auto it){return it.value()<=result.now-120;});
    result.jobs.clear();
    result.agentPIDs.clear();

    for (auto it=result.busy.begin();it!=result.busy.end();) {
        if (Accounts::base(it.key().section(" · ",0,0))=="Claude Code") it=result.busy.erase(it);
        else ++it;
    }
    for (int i=1;i<profiles.size();++i) {
    if (profiles[i].kind!=1 || (!personal && i!=1)) continue;
    const QDir claude((i==1 ? claudeRoot : QFileInfo(profiles[i].folder).absolutePath())+"/sessions");
    for (const auto &name : claude.entryList({"*.json"},QDir::Files|QDir::NoSymLinks)) {
        QFile file(claude.filePath(name));
        if (!file.open(QIODevice::ReadOnly) || file.size()>131072) continue;
        const auto status = QJsonDocument::fromJson(file.readAll()).object();
        const auto id = status["sessionId"].toString();
        const auto process = current.value(status["pid"].toInteger()).name.toLower();
        if (id.isEmpty() || !process.startsWith("claude")) continue;
        const auto key = profiles[i].name()+" · "+QString::fromLatin1(digest(id).toHex().left(10));
#ifdef Q_OS_MACOS
        AMJob list[256];
        int partial=0;
        const int n=am_claude_jobs(status["pid"].toInt(),id.toUtf8().constData(),list,256,&partial);
        if (n<0) continue;
        if (partial) result.impact["jobsPartial"]=true;
        const QStringList labels{"Codex","Antigravity","Claude","Other AI"};
        for (int i=0;i<n;i++) {
            QJsonArray tools;
            for (int j=0;j<4;j++) if (list[i].tools&(1<<j)) tools.append(labels[j]);
            result.jobs[key].append(QJsonObject{{"id",QString::fromLatin1(list[i].key)},{"pid",list[i].pid},
                {"start",qint64(list[i].start)},{"tools",tools}});
        }
#endif
        if (status["status"]!="busy" && !result.jobs.contains(key)) continue;
        auto at = status["statusUpdatedAt"].toInteger();
        if (at>10000000000LL) at/=1000;
        result.agentPIDs[key] = status["pid"].toInteger();
        result.busy[key] = at>0 && at<=result.now ? at : result.now;
    }
    }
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
