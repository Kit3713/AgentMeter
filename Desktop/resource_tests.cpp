#include "engine.h"
#include "fleet.h"
#include "hub.h"
#include "live.h"
#include "quotaschedule.h"
#include <cstdio>
#ifdef Q_OS_WIN
#include <qt_windows.h>
#include "../SharedCore/ProcessOwner.h"
#endif

#define CHECK(expr) do { if (!(expr)) { qCritical()<<"Resource check failed on line"<<__LINE__<<#expr; return 1; } } while(false)

// Mirrors Tests/Portable/AgentPolicyTests.swift, including the original
// dashboard IDs and the old fallback format lacking an attention list.
static int agentPolicy(const QString &directory, bool standalone)
{
    Snapshot s;
    s.now=10000;
    s.preparedFindings=QJsonArray{};
    const QString job="Claude Code · short";
    const auto review=QJsonObject{{"flagged",true},{"failed",1}};
    s.lastSeen={{job,9880},{"quiet",9879},{"old",9100},{"just",9101},{"wait",9999},
                {"local",10000},{"future",10001},{"long",6000}};
    for (auto [key,last] : std::as_const(s.lastSeen).asKeyValueRange())
        s.activity[key]=QJsonObject{{"review",review},{"last",last}};
    s.busy["long"]=6000;
    s.activity["local"]["localSession"]=true;
    s.activity["wait"]["waiting"]=true;
    s.sessionNames[job]="Orchard";
    s.sessionModels[job]="Éclair";
    s.agentPIDs[job]=412;
    s.subagents[job]["alias"]=9999;
    s.jobs[job]=QJsonArray{QJsonObject{{"id","compiling"},{"pid",723},{"tools",QJsonArray{"Wrapper"}}}};
    s.activity[job]["childModels"]=QJsonObject{{"alias","mini"}};
    s.activity[job]["signal"]="Claude busy status";
    s.activity[job]["reviewSummary"]="1 failed";
    s.activity[job]["sourceKey"]="CC";
    s.sessions[job].records=1;
    s.sessions["local"].records=1;
    const auto recent=s.agents(), attention=s.agents("attention");
    CHECK(recent.size()==2 && recent.contains(job) && recent.contains("long"));
    CHECK(attention.size()==4 && attention.contains("quiet") && attention.contains("just"));
    CHECK(!attention.contains("old") && !attention.contains("local") && !attention.contains("wait"));
    CHECK(s.agents("running").keys()==QStringList{"long"});
    CHECK(s.agents("waiting").keys()==QStringList{"wait"});
    CHECK(s.agents("today").contains("local") && s.agents("all").contains(job));
    CHECK(s.agentState("wait")=="waiting" && s.agentState(job)=="recent" && s.agentState("long")=="busy");
    CHECK(s.agentState("quiet")=="quiet" && s.agentState("future")=="unknown");
    const auto info=s.agentInfo(job);
    for (const char *term : {"  ÉCLAIR  ","  ","cc","claude","412","723","orchard","alias","mini",
                             "compiling","wrapper","busy status","failed","short"})
        CHECK(Snapshot::matchesAgent(job,info,QString::fromUtf8(term)));
    CHECK(!Snapshot::matchesAgent(job,info,"unmatched"));
    CHECK(Snapshot::inScope("recent",s.now,info));
    CHECK(!Snapshot::inScope("attention",s.now,s.agentInfo("old")));
    s.engineMeter["updated"]=s.now;
    CHECK(s.agents("attention").keys()==attention.keys());

    Metrics m;
    m.fresh=12; m.output=5; m.records=2; m.peak=13; m.writesKnown=1;
    m.sums={{"cache-known",1},{"ttft-ms",5},{"reported-tps",23500},{"decode-tps",4},
            {"decode-tps-duration",100},{"limited",0}};
    m.samples={{"ttft-ms",2},{"reported-tps",1},{"decode-tps",1},{"limited",1}};
    m.priced=1;
    m.inputUSD=0.0000125;
    CHECK(detailNames().size()>=26 && detailNames()[4]=="turn-ms" && detailNames().contains("queue-ms"));
    CHECK(outcomes().contains("limited") && !outcomes().contains("queue-ms"));
    CHECK(m.metric(0)==17 && m.metric(2)==0 && m.metric(6)==0 && m.metric(7)==-1);
    CHECK(m.metric(8)==13 && m.metric(10)==0 && m.metric(11)==3);
    CHECK(m.metric(17)==3 && m.metric(22)==40 && m.metric(24)==24);
    CHECK(m.metric(12+detailNames().size())==13);
    // 2,327 separate half-microdollar readings sum to 1,163.5. Exercise
    // both incremental updates and the dashboard's time-range selection.
    const int priceMetric=12+int(detailNames().size());
    Bucket tiny;
    tiny.fresh=tiny.priced=tiny.records=1;
    tiny.inputUSD=0.5e-6;
    Metrics grouped;
    for (int minute=0;minute<2327;++minute) {
        grouped.minutes.insert(minute,tiny);
        grouped.combine(tiny);
    }
    CHECK(grouped.metric(priceMetric)==1164);
    CHECK(grouped.slice(0,41).metric(priceMetric)==21);
    CHECK(grouped.slice(1,2327).metric(priceMetric)==1163);
    auto combined=grouped.slice(0,41);
    const auto remainder=grouped.slice(41,2327);
    CHECK(remainder.metric(priceMetric)==1143);
    combined.combine(remainder);
    CHECK(combined.metric(priceMetric)==1164);
    Bucket increasing;
    for (int n=1;n<=5001;++n) {
        increasing.combine(tiny);
        CHECK(increasing.metric(priceMetric)==(n+1)/2);
    }
    CHECK(m.json()["limited"]==0 && !m.json().contains("blocked"));
    m.sums.remove("decode-tps-duration");
    CHECK(m.metric(22)==-1 && m.json()["decode-tps"].isNull());
    CHECK(Metrics{}.json()["peakUncached"].isNull());
    const auto path=directory+"/summary.json";
    if (standalone) {
        // Exercise the real fallback writer in a disposable home without
        // calling any process sampler, external provider or live collector.
        QFile marker(directory+"/.agentmeter-test");
        CHECK(marker.open(QIODevice::WriteOnly));
        marker.close();
        CHECK(qputenv("AGENTMETER_TEST_HOME",directory.toUtf8()) && TestProfile::initialize(false));
        CHECK(saveSummary(s,path));
        const auto saved=readSummary("attention","",path)["attention"].toObject();
        CHECK(saved.size()==4 && saved.contains("just") && saved.contains("quiet"));
        CHECK(readSummary("agents","mini",path)["agents"].toObject().size()==1);

        const auto stamp=QDateTime::currentDateTimeUtc().toString(Qt::ISODate);
        auto write=[&](const QString &name, const QJsonObject &row) {
            QFile file(directory+"/"+name);
            const auto data=QJsonDocument(row).toJson(QJsonDocument::Compact)+'\n';
            return QDir().mkpath(QFileInfo(file).absolutePath()) && file.open(QIODevice::WriteOnly) &&
                   file.write(data)==data.size();
        };
        const QJsonObject usage{{"input_tokens",20},{"cached_input_tokens",0},{"output_tokens",2}};
        const QJsonObject payload{{"response_id","private-request"},{"model","demo"},{"usage",usage}};
        CHECK(write(".codex/sessions/private-id.jsonl",{{"type","token_usage_record"},{"timestamp",stamp},{"payload",payload}}));
        CHECK(write("local/test.jsonl",{{"id","private-local"},{"model","local-demo"},{"timestamp",stamp},
                                       {"input",11},{"output",10}}));
        auto reader=Reader::usageFixture();
        const auto live=reader.scan(directory,directory+"/local",true);
        CHECK(live.collectionError.isEmpty() && live.engineMeter["recent"].toArray().size()==1);
        CHECK(live.agents().size()==1 && live.activity.size()==2);
        const auto projected=live.json("agents"," CX ");
        CHECK(live.activityTotals()["recentOnly"]==1 && live.activityTotals()["busy"]==0);
        CHECK(live.activityTotals()["recentSubagents"]==0 && live.activityTotals()["terminalJobs"]==0);
        CHECK(projected["activityTotals"]==live.activityTotals());
        CHECK(projected["agents"].toObject().size()==1);
        const auto codex=projected["agents"].toObject().constBegin().value().toObject();
        CHECK(codex["last15mCachePct"]==0 && codex["last15mCacheKnown"]==1);
        CHECK(codex["last15mCachePartial"].isBool() && !codex["last15mCachePartial"].toBool());
        CHECK(!QJsonDocument(projected).toJson().contains("private-"));
    }
    QJsonObject sessions;
    for (const auto &key : s.lastSeen.keys()) sessions[key]=s.agentInfo(key);
    const QJsonObject legacy{{"asOf",s.now},{"agents",QJsonObject{}},{"sessions",sessions},
                             {"testProfile",TestProfile::active()}};
    QFile old(path);
    CHECK(old.open(QIODevice::WriteOnly|QIODevice::Truncate));
    CHECK(old.write(QJsonDocument(legacy).toJson())>0);
    old.close();
    const auto restored=readSummary("attention","",path)["attention"].toObject();
    CHECK(restored.size()==4 && restored.contains(job) && !restored.contains("old"));
    qInfo()<<"PASS shared agent policy, legacy fallback and measured dashboard values";
    return 0;
}

// Replay a local headless capture through the same adapter as Hub::Publisher.
// Do not open a watcher, provider, socket or OS process sampler.
static int storageWatchHistory(const QString &directory)
{
    const QJsonObject profile{{"home",directory},{"accounts",QJsonArray{}}};
    const QJsonObject empty{{"fresh",0},{"cached",0},{"output",0}};
    const QJsonArray totals{empty,empty,empty,empty,empty};
    constexpr qint64 born = 133456789012345670LL;
    const qint64 now = QDateTime::currentSecsSinceEpoch();
    for (const qint64 at : {now-60,now}) {
        Snapshot capture;
        const QJsonObject job{{"id","watch-private-job"},{"pid",12},{"start",now-90},
                              {"processBorn",born+1},{"tools",QJsonArray{}}};
        const QJsonObject agent{{"id","CC-watch-private"},{"provider",1},{"model","watch-private"},
            {"last",at},{"counts",empty},{"running",true},{"processID",11},{"processBorn",born},
            {"jobs",QJsonArray{job}}};
        capture.engineMeter={{"updated",at},{"today",totals},{"week",totals},{"recent",QJsonArray{agent}},
            {"perMinute",0},{"projectedHour",0},{"limits",QJsonArray{}},{"exhaust",QJsonObject{}},
            {"days",QJsonObject{}},{"models",QJsonObject{}},{"problems",QJsonArray{}}};
        const QJsonObject load{{"t",at},{"seconds",60},{"cores",4},{"physical",4096},{"thermal","Unknown"},
            {"visible",3},{"sampled",3},{"linked",3},{"written",900},{"direct",0},{"children",900}};
        QJsonArray rows;
        const QStringList names{"claude","sh","clang"};
        for (int i=0; i<3; ++i) {
            rows.append(QJsonObject{{"id",11+i},{"parent",10+i},{"root",11},{"born",born+i},
                {"name",names.at(i)},{"provider","Claude"},{"child",i!=0},{"written",i==2 ? 900 : 0}});
        }
        capture.engineImpact={{"load",load},{"rows",rows},{"notes",QJsonArray{}},{"includeChildren",true}};
        const auto simple=Hub::historyPayload(capture,false);
        CHECK(!simple.contains("meter") && !simple.contains("indexedPartial") && simple["localEvidence"].toBool());
        const auto full=Hub::historyPayload(capture,true);
        CHECK(!full.contains("localEvidence") && full["meter"].isObject());
        const auto saved=Engine::query({"manage"},full,profile);
        CHECK(saved["recorded"].toBool() && saved["timestamp"]==at && !saved["partial"].toBool());
        CHECK(!QJsonDocument(saved).toJson().contains("watch-private"));
    }
    for (const auto &group : QStringList{"session","job"}) {
        const auto report=Engine::query({"storage","writers","--since","1h","--by",group,"--json"},{},profile);
        const auto rows=report["rows"].toArray();
        CHECK(rows.size()==1 && rows[0]["writeBytes"]==900);
        CHECK(rows[0]["title"]==(group=="session" ? "Session 1" : "Job 1"));
        CHECK(!QJsonDocument(report).toJson().contains("watch-private"));
    }
    return 0;
}

static int resourceBridge(const QString &directory)
{
    const QJsonObject profile{{"home",directory},{"accounts",QJsonArray{}}};
    const auto plan = Engine::query({"resource-bridge","prepare","impact","--since","1h"},{},profile);
    CHECK(plan["historical"].toBool() && !plan["sample"].toBool());
    const auto empty = Engine::query({"resource-bridge","cache","impact"},{},profile);
    CHECK(empty.contains("ready") && !empty["ready"].toBool());
    const QJsonObject parent{{"pid",1},{"parent",0},{"born","133456789012345670"},
        {"name","codex"},{"provider","Codex"},{"cpuPct",5},{"writeBps",0}};
    // A filtered wrapper is absent but the observed AI ancestor is still known.
    const QJsonObject child{{"pid",3},{"parent",2},{"parentAI",1},{"child",true},{"born","133456789012345672"},
        {"name","make"},{"provider","Codex"},{"cpuPct",20},{"writeBps",100}};
    const QJsonObject impact{{"processes",QJsonArray{parent,child}},{"sampleSeconds",2},{"cpuPct",25},{"writeBps",100}};
    const auto now = QDateTime::currentSecsSinceEpoch();
    QJsonObject data{{"impact",impact},{"liveDashboard",true},{"asOf",now},{"cores",8}};
    const QStringList args{"resource-bridge","dashboard","impact","--tree","--pid","1","--json"};
    const auto answer = Engine::query(args,data,profile);
    CHECK(answer["ready"].toBool());
    const auto report = QJsonDocument::fromJson(answer["text"].toString().toUtf8()).object();
    const auto items = report["processes"].toArray();
    CHECK(report["liveDashboard"].toBool() && report["matches"]==2 && items.size()==2);
    CHECK(items.at(0)["pid"]==1 && items.at(1)["depth"]==1 && items.at(1)["born"]==child["born"]);
    CHECK(items.at(1)["written"]==200 && items.at(1)["readBps"].isNull() && report["load"]["cpuCores"]==2);
    data["asOf"] = now-91;
    const auto stale = Engine::query(args,data,profile);
    CHECK(stale.contains("ready") && !stale["ready"].toBool());
    return 0;
}

// No system probes, user files or dashboard settings are needed here.
static int performanceCounterFixtures()
{
    const QJsonObject reference{{"cores",16}};
    CHECK(sampledCores(reference)==16);
    Processes before{{10,{"codex",1,1,800}},{11,{"tool",2,2,800}}};
    before[11].parent=10;
    before=attributeProcesses(before,900,true);
    auto current=before;
    current[10].seconds+=1;
    current[11].seconds+=3;
    const auto sum=rates(before,current,2,sampledCores(reference));
    CHECK(sum["cpuPctRaw"]==12.5 && sum["memoryBytes"]==1600);
    CHECK(pairedProcess(before[11],current[11],2));
    current[11].ownerBirth++;
    CHECK(!pairedProcess(before[11],current[11],2));
    CHECK(rates(before,current,2,16)["cpuPctRaw"]==3.125);
    current[11].memory=INT64_MAX;
    CHECK(rates(before,current,2,16)["memoryBytes"].isNull());
    HostCounters start,end;
    start.cpuBusy=100;
    start.cpuTotal=200;
    start.logicalCores=end.logicalCores=16;
    end.cpuBusy=125;
    end.cpuTotal=300;
    end.physical=1024;
    end.available=0;
    auto values=sum;
    attachHost(values,start,end,2);
    CHECK(values["systemCPUPercent"]==25 && values["availableBytes"]==0);
    end.logicalCores=8;
    attachHost(values,start,end,2);
    CHECK(!values.contains("systemCPUPercent"));
    end.logicalCores=16;
    end.cpuBusy=201;
    end.available=1025;
    attachHost(values,start,end,2);
    CHECK(!values.contains("systemCPUPercent") && !values.contains("availableBytes"));
    CHECK(am_mac_vm_available(5,3,2,2,16384,16*16384)==8*16384);
    CHECK(am_mac_vm_available(5,3,2,UINT64_MAX,16384,16*16384)==-1);
    CHECK(am_mac_vm_available(5,3,UINT64_MAX,2,16384,16*16384)==-1);
    CHECK(am_process_interval(.7,-1)==0 && am_process_interval(.7,0)==.7);
    CHECK(am_cpu_divisor(16,8)==0 && am_cpu_divisor(8,8)==8);
    Processes six;
    for (int i=1;i<=6;++i) {
        Sample p;
        p.name="codex";
        p.born=quint64(i);
        p.seconds=1;
        six.insert(i,p);
    }
    auto used=six;
    for (auto &p : used) p.seconds+=1;
    const auto full=rates(six,used,1,6);
    CHECK(full["cpuPctRaw"]==100 && !full["sampleSkew"].toBool());
    const auto changed=rates(before,before,2,am_cpu_divisor(16,8));
    CHECK(changed["cpuPct"].isNull() && changed["cpuSamples"]==0 && changed["memoryBytes"]==1600);
    const auto oldTicks=am_linux_host_ticks("cpu 100 0 0 100 20 0 0 0 100 0");
    const auto normal=am_linux_host_ticks("cpu 130 0 0 170 20 0 0 0 130 0");
    const auto broken=am_linux_host_ticks("cpu 130 0 0 175 15 0 0 0 130 0");
    CHECK(am_linux_host_percent(oldTicks,normal)==30 && am_linux_host_percent(oldTicks,broken)==-1);
    CHECK(am_linux_meminfo_bytes("524288 kB")==536870912 && am_linux_meminfo_bytes("524288 MB")==-1);
    const uint64_t q1[]={100000000,10000000},q2[]={300000000,50000000},reset[]={1000000,250000000};
    uint64_t observed=0;
    CHECK(am_gpu_queue_delta(q1,2,q2,2,&observed) && am_gpu_rate(observed,0,2)==120);
    CHECK(!am_gpu_queue_delta(q1,2,reset,2,&observed));
#ifdef Q_OS_LINUX
    start.linuxCPU=oldTicks;
    end.linuxCPU=broken;
    attachHost(values,start,end,2);
    CHECK(!values.contains("systemCPUPercent"));
    end.linuxCPU=normal;
    attachHost(values,start,end,2);
    CHECK(values["systemCPUPercent"]==30);
#endif
    return 0;
}

static int processAttribution()
{
#ifdef Q_OS_WIN
    AMProcessOwner owner{};
    CHECK(am_process_owner(GetCurrentProcess(), &owner));
    CHECK(am_process_owned_by(GetCurrentProcess(), &owner));
    CHECK(!am_process_owned_by(nullptr, &owner));
    // Verify a different owner without opening another user's process.
    AMProcessOwner different{};
    CHECK(!am_process_owned_by(GetCurrentProcess(), &different));
    DWORD length = sizeof different.storage;
    CHECK(CreateWellKnownSid(WinNullSid,nullptr,different.storage,&length));
    different.token.User.Sid = different.storage;
    CHECK(!am_process_owned_by(GetCurrentProcess(), &different));
#endif
    // Feed the same platform-independent snapshot and expectations to both
    // adapters. See Tests/Portable/ProcessAttributionTests.swift.
#ifdef PROCESS_ATTRIBUTION_FIXTURE
    QFile fixture(QString::fromUtf8(PROCESS_ATTRIBUTION_FIXTURE));
#else
    QFile fixture(QFileInfo(QString::fromUtf8(__FILE__)).dir().absoluteFilePath("../Tests/process-attribution.tsv"));
#endif
    CHECK(fixture.open(QIODevice::ReadOnly));
    CHECK(fixture.readLine().startsWith("pid\tparent\tborn\tname"));
    Processes raw;
    QHash<qint64,QList<QByteArray>> expected;
    while (!fixture.atEnd()) {
        const auto columns = fixture.readLine().trimmed().split('\t');
        CHECK(columns.size() == 8);
        const auto pid = columns[0].toLongLong();
        CHECK(pid > 0 && !raw.contains(pid));
        Sample row;
        row.parent = columns[1].toLongLong();
        row.born = columns[2].toULongLong();
        row.name = QString::fromUtf8(columns[3]);
        row.seconds = 1;
        row.memory = 500;
        row.read = 20;
        row.written = 30;
        raw.insert(pid,row);
        expected.insert(pid,columns);
    }
    CHECK(raw.size() > 35);
#if defined(Q_OS_LINUX)
    // The same helper chain must be excluded with Linux's 15-byte comm.
    CHECK(am_process_monitor("AgentMeterDesktop.exe"));
    CHECK(!am_process_monitor("AgentMeterDesktX"));
    raw[40].name = QStringLiteral("AgentMeterDeskt");
#endif
    for (bool children : {true,false}) {
        const auto observed = attributeProcesses(raw,900,children);
        for (auto [pid,columns] : std::as_const(expected).asKeyValueRange()) {
            const auto owner = columns[5].toLongLong();
            const bool included = columns[4] != "-" && (children || pid == owner);
            CHECK(observed.contains(pid) == included);
            if (!included) continue;
            const auto row = observed.value(pid);
            const auto provider = row.inherited.isEmpty()
                ? QString::fromUtf8(am_client(row.name.toUtf8().constData()).provider) : row.inherited;
            CHECK(provider == QString::fromUtf8(columns[4]));
            CHECK((row.inherited.isEmpty() ? pid : row.parentAI) == owner);
            CHECK(row.ownerBirth == (owner == pid ? 0 : raw.value(owner).born));
            CHECK(row.parentAI == columns[6].toLongLong());
            CHECK(row.launchedBy == (columns[7] == "-" ? QString{} : QString::fromUtf8(columns[7])));
        }
        const Processes unknown{{33,observed.value(33)}};
        const auto stale = rates(unknown,unknown,2,4);
        CHECK(stale["cpuPct"].isNull() && stale["writeBps"].isNull() && stale["memoryBytes"] == 500);
    }

    // A tool can outlive its original owner. Even if both belong to the
    // same provider, the interval crossing that change is unavailable.
    Processes graph{{1,{"codex",10}},{2,{"codex",12}},{3,{"builder",30,1,500,20,30}}};
    graph[3].parent = 1;
    auto from = attributeProcesses(graph,900,true);
    graph[3].written = 40;
    auto to = attributeProcesses(graph,900,true);
    CHECK(rates(from,to,2,4)["childWriteBps"] == 5);
    from = to;
    graph[1].born = 21;
    graph[3].written = 45;
    to = attributeProcesses(graph,900,true);
    auto changed = rates(from,to,2,4);
    CHECK(changed["childWriteBps"].isNull() && changed["memoryBytes"] == 500);
    CHECK(changed["cpuPct"].isNull() && changed["readBps"].isNull());
    CHECK(rates(to,to,2,4)["childWriteBps"] == 0);
#if defined(Q_OS_LINUX)
    // A waited-on compiler increases the parent's inclusive PID counter.
    // Only the parent's own surviving thread pairs can increase its total.
    Processes first{{10,{"codex",77,0,100,0,0}}};
    first[10].taskSample=true;
    first[10].taskIO={{10,77,0,0,10},{12,81,0,0,100}};
    auto second=first;
    second[10].written=65536;
    second[10].taskIO[1].written=110;
    CHECK(rates(first,second,2,4)["writeBps"] == 5);
    second[10].taskIO[1].generation=90;
    CHECK(rates(first,second,2,4)["taskIOPartial"].toBool());
    CHECK(rates(first,second,2,4)["writeBps"] == 0);
    second[10].taskIO.clear();
    CHECK(rates(first,second,2,4)["writeBps"].isNull());
    HostCounters zero, latest;
    zero.diskSample=latest.diskSample=true;
    zero.disks={{1,81,42,0,100},{2,82,51,0,100}};
    latest.disks={{1,81,42,0,0},{2,82,51,0,220}};
    QJsonObject disk;
    attachHost(disk,zero,latest,2);
    CHECK(disk["diskWriteBps"].isNull());
    latest.disks[0].written=100;
    attachHost(disk,zero,latest,2);
    CHECK(disk["diskWriteBps"]==60);
    latest.disks[0].generation=91;
    attachHost(disk,zero,latest,2);
    CHECK(disk["diskWriteBps"].isNull());
    // A public service reading covers the entire unit. Do not include
    // its CPU or memory in the user's linked-process fields.
    auto &group=zero.services.groups[0];
    group.active=1;
    group.filesystem=1;
    group.inode=32;
    group.usec=1000000;
    group.memory=4096;
    latest.services=zero.services;
    latest.services.groups[0].usec+=3000000;
    attachHost(disk,zero,latest,2);
    const auto services=disk["serviceMetrics"].toArray();
    CHECK(services.size()==1 && services.at(0)["id"]=="whisper-api.service");
    CHECK(services.at(0)["cpu"]==150 && services.at(0)["memory"]==4096);
    CHECK(services.at(0).toObject().size()==3 && !disk.contains("cpuPct") && !disk.contains("memoryBytes"));
    latest.services.groups[0].inode++;
    attachHost(disk,zero,latest,2);
    CHECK(disk["serviceMetrics"].toArray().at(0)["cpu"].isUndefined());
    latest.services={};
    attachHost(disk,zero,latest,2);
    CHECK(!disk.contains("serviceMetrics"));
#endif
    from = to;
    graph[3].parent = 2;
    to = attributeProcesses(graph,900,true);
    CHECK(rates(from,to,2,4)["childWriteBps"].isNull());
    from = to;
    graph[2].name = "claude";
    to = attributeProcesses(graph,900,true);
    CHECK(to[3].inherited == "Claude" && rates(from,to,2,4)["childWriteBps"].isNull());
    CHECK(am_windows_started(116444736010000001ULL) == 1 && am_windows_started(0) == 0);
    CHECK(am_linux_started(100,299,100) == 102 && am_linux_started(100,299,0) == 0);
    CHECK(am_linux_started(INT64_MAX,299,100) == 0);
    CHECK(am_process_interval(0.1,0) == 0.1 && am_process_interval(95,97) == 95);
    CHECK(am_process_interval(5,3) == 5 && am_process_interval(5,8) == 0);
    CHECK(am_process_interval(0.099,0) == 0 && am_process_interval(96,96) == 0);
    from = to;
    to[3].seconds += 9;
    auto over = rates(from,to,1,8);
    CHECK(over["cpuPct"] == 100 && over["cpuPctRaw"] == 112.5 && over["sampleSkew"].toBool());
    CHECK(rates(from,to,0.099,8)["cpuPctRaw"].isNull() && rates(from,to,96,8)["sampleSkew"].isNull());
    HostCounters previous, current;
    previous.cpuBusy = previous.cpuTotal = 0;
    current.cpuBusy = 40;
    current.cpuTotal = 100;
    over["cpuPctRaw"] = 43;
    attachHost(over,previous,current,1);
    CHECK(!over["sampleSkew"].toBool());
    over["cpuPctRaw"] = 43.01;
    attachHost(over,previous,current,1);
    CHECK(over["sampleSkew"].toBool());
    current.physical=32768;
    current.available=am_mac_available_memory(1,2,4096,current.physical);
    attachHost(over,previous,current,1);
    CHECK(over["availableBytes"]==12288 && over["physicalBytes"]==32768);
    current.available=current.physical+1;
    attachHost(over,previous,current,1);
    CHECK(!over.contains("availableBytes") && over["physicalBytes"]==32768);
    current.available=0;
    attachHost(over,previous,current,1);
    CHECK(over["availableBytes"]==0);
    attachHost(over,current,HostCounters{},1);
    CHECK(!over.contains("physicalBytes") && !over.contains("availableBytes"));
    return 0;
}

static int refreshPolicy()
{
    // Withdrawn checks cannot start. A started check still consumes only its
    // own profile's cooldown, even when its result must be discarded.
    QuotaSchedule checks;
    const auto start=QuotaSchedule::Clock::now();
    auto waiting=checks.queue("CX",0);
    CHECK(waiting && !checks.idle());
    checks.revoke(0);
    CHECK(!waiting->begin(start) && checks.finished().isEmpty() && !checks.last("CX"));
    auto launched=checks.queue("CX",0);
    CHECK(launched && launched->begin(start) && !launched->begin(start));
    checks.revoke(1);
    CHECK(checks.finished()=="CX");
    CHECK(!checks.eligible("CX",start+std::chrono::seconds(179)));
    CHECK(checks.eligible("CX",start+std::chrono::seconds(180)) && checks.eligible("CC",start));
    auto ignored=checks.queue("CC",1);
    CHECK(ignored && ignored->begin(start));
    checks.revoke(1);
    CHECK(checks.finished().isEmpty() && !checks.eligible("CC",start));
    auto last=checks.queue("AGG",2);
    checks.stop();
    CHECK(last && !last->begin(start) && checks.finished().isEmpty() && !checks.eligible("P01",start));
    Snapshot partial;
    partial.partial=true;
    for (const auto *key : {"offline","unreadable","unfinished","oversized","truncated","cacheError","busy"}) {
        partial.coverage={{key,1}};
        CHECK(!partial.indexing() && partial.nextPollSeconds(true,15)==30 && partial.nextPollSeconds(false,24)==24);
        CHECK(partial.coverageMessage().contains("Partial"));
    }
    partial.coverage={{"budgetExhausted",true}};
    CHECK(partial.indexing() && partial.nextPollSeconds(false,60)==2);
    partial.collectionError="No history";
    CHECK(!partial.indexing() && partial.nextPollSeconds(true,60)==60 && partial.coverageMessage()=="No history");
    return 0;
}

int main(int argc,char **argv)
{
    QCoreApplication app(argc,argv);
    CHECK(performanceCounterFixtures()==0);
    if (app.arguments().contains("--counter-fixtures")) return 0;
    QTemporaryDir dir;
    CHECK(dir.isValid());
    if (app.arguments().contains("--watch-history")) return storageWatchHistory(dir.path());
    const bool policyOnly=app.arguments().contains("--agent-policy");
    CHECK(agentPolicy(dir.path(),policyOnly)==0);
    if (policyOnly) return 0;
    CHECK(resourceBridge(dir.path())==0);
    CHECK(refreshPolicy()==0);
    CHECK(processAttribution() == 0);
    // Exercise the real process counters on each CI runner. No secrets, AI
    // credentials, shell commands or user logs are needed to test attribution.
    Sample first,last;
    auto h0=hostCounters();
    processes(&first);
    QFile file(dir.filePath("probe"));
    CHECK(file.open(QIODevice::WriteOnly));
    CHECK(file.write(QByteArray(65536,'x'))==65536 && file.flush());
    file.close();
    QThread::msleep(220);
    processes(&last);
    auto h1=hostCounters();
    CHECK(first.born && first.born==last.born);
    CHECK(first.started > 0 && first.started == last.started &&
          first.started <= QDateTime::currentSecsSinceEpoch() + 5);
#if defined(Q_OS_WIN) || defined(Q_OS_LINUX)
    CHECK(first.written>=0 && last.written>first.written);
    CHECK(h0.read>=0 && h0.written>=0 && h1.read>=h0.read && h1.written>=h0.written);
#endif
    Processes all{{1,{"Claude.exe",10,1,50,0,50}},{2,{"sh",11,1,20,5,10}},
                  {3,{"clang",12,1,4,0,30}},{4,{"codex",12,2,20,12,35}},
                  {5,{"other",5,0,0,0,0}},{6,{"agentmeter",14}},{7,{"agy",15}}};
    all[2].parent=1; all[3].parent=2; all[4].parent=2;
    all[5].parent=1; all[6].parent=1; all[7].parent=6;
    auto base=attributeProcesses(all,6,true);
    CHECK(base.size()==4 && base[3].inherited=="Claude" && base[4].launchedBy=="Claude");
    CHECK(attributeProcesses(all,6,false).size()==2);
    // Sessions opened by the Claude app are not nested agents. One started from a session's shell is.
    Processes desk{{1,{"Claude",10}},{2,{"disclaimer",11}},{3,{"claude",12}},{4,{"zsh",13}},{5,{"claude",14}}};
    for (int i=2;i<=5;++i) desk[i].parent=i-1;
    auto opened=attributeProcesses(desk,99,true);
    CHECK(opened[3].launchedBy.isEmpty() && opened[5].launchedBy=="Claude");
    // #7: two idle Windows desktop helpers still consume resources but must
    // not inflate the active estimate. A shell-launched runner is independent.
    Processes codexDesk{{11,{"ChatGPT.exe",10}},{12,{"codex.exe",11}},
                        {13,{"codex.exe",12}},{14,{"powershell.exe",13}},{15,{"codex.exe",14}}};
    codexDesk[12].parent=codexDesk[13].parent=codexDesk[14].parent=11;
    codexDesk[15].parent=14;
    const auto clients=attributeProcesses(codexDesk,99,true);
    CHECK(clients.size()==5 && clients[12].launchedBy.isEmpty() && clients[13].launchedBy.isEmpty());
    CHECK(clients[15].launchedBy=="ChatGPT");
    all[1].written+=10; all[2].written+=4; all[3].written+=8; all[4].written+=20;
    auto next=attributeProcesses(all,6,true);
    auto impact=rates(base,next,2,4);
    CHECK(impact["writeBps"]==21 && impact["childWriteBps"]==6 && impact["directWriteBps"]==15);
    CHECK(impact["directProcesses"]==2 && impact["linkedProcesses"]==4);
    CHECK(rates(next,next,2,4)["writeBps"]==0);
    CHECK(rates(base,next,96,4)["writeBps"].isNull());
    next[2].born++; next[3].written=-1;
    CHECK(rates(base,next,2,4)["childWriteBps"].isNull());
    HostCounters a{100,900,1024,512,"disk0"},b{104,940,1024,512,"disk0"};
    a.cpuBusy=100; a.cpuTotal=200; b.cpuBusy=110; b.cpuTotal=240;
    attachHost(impact,a,b,2);
    CHECK(impact["systemCPUPercent"]==25);
    CHECK(impact["diskWriteBps"]==20 && impact["diskReadBps"]==2);
    b.devices="different";
    attachHost(impact,a,b,2);
    CHECK(impact["diskReadBps"].isNull());
    Snapshot s;
    s.impact=impact;
    s.impact["cpuPct"]=80; s.impact["cpuPctRaw"]=80;
    s.impact["writeBps"]=30000000; s.impact["memoryBytes"]=500;
    QSet<QString> checks;
    for (QJsonValue warning:s.diagnostics()) checks.insert(warning["target"].toString());
    CHECK(checks.contains("cpu") && checks.contains("ram") && checks.contains("disk"));
    const auto now=QDateTime::currentSecsSinceEpoch();
    QJsonObject fast{{"version",1},{"id","fast"},{"platform","Linux"},{"sampleSeconds",1},
                     {"timestamp",now},{"linked",1},{"measured",1},{"runtimes",QJsonArray{}},
                     {"cores",8},{"aiCPUPercent",25},{"aiMemoryBytes",120}};
    auto smallHost=fast;
    smallHost["id"]="small"; smallHost["cores"]=2; smallHost["aiCPUPercent"]=100;
    smallHost.remove("aiMemoryBytes"); smallHost["writeBytesPerSecond"]=12;
    auto stale=smallHost; stale["id"]="stale"; stale["timestamp"]=now-151;
    const auto fixtures=dir.filePath("fleet");
    CHECK(QDir().mkpath(fixtures) && Fleet::write(fixtures,fast) && Fleet::write(fixtures,smallHost) && Fleet::write(fixtures,stale));
    const auto fleet=Fleet::read(fixtures);
    CHECK(fleet["aiCPUPercent"]==40 && fleet["writeBps"]==12 && fleet["memoryBytes"]==120);
    CHECK(!fleet.contains("estimatedUSD") && fleet["hosts"]==2 && fleet["stale"]==1);
    // A single synthetic watcher tick requires no SSH registration or hub.
    const QJsonObject watcherProfile{{"home",fixtures},{"accounts",QJsonArray{}}};
    const QJsonObject observed{{"t",now},{"seconds",2.0},{"cores",4},{"physical",2048},
                               {"thermal","Unknown"},{"visible",1},{"sampled",1},{"memory",512}};
    const QJsonObject tick{{"fleetAction","watchHistory"},{"load",observed}};
    const auto recorded = Engine::query({"manage"},tick,watcherProfile);
    CHECK(recorded["recorded"].toBool() && recorded["timestamp"]==now);
    CHECK(Engine::query({"manage"},tick,watcherProfile).value("state")=="already-sampled");
    CHECK(storageWatchHistory(dir.filePath("writer-watch"))==0);
    QFile log(dir.filePath("usage.jsonl"));
    CHECK(log.open(QIODevice::WriteOnly));
    auto emitRow=[&](int id,int cached,qint64 at) {
        QJsonObject row{{"id",QString::number(id)},{"model","local"},{"created",at},{"input",90000},{"cached",cached},{"output",1000}};
        log.write(QJsonDocument(row).toJson(QJsonDocument::Compact)+"\n");
    };
    emitRow(1,10000,now); emitRow(1,10000,now); emitRow(2,10001,now); emitRow(3,10000,now-10*86400);
    log.close();
    Reader reader;
    auto snapshot=reader.scan(dir.path(),dir.path(),true,false,false);
    CHECK(snapshot.all.records==2 && snapshot.localUsage.at(2)["records"]==3);
    CHECK(snapshot.all.cacheKnown()==2 && snapshot.all.metric(10)==10);
    CHECK(snapshot.all.json()["cacheKnown"]==2);
    Metrics missing;
    missing.records=1;
    missing.fresh=20000;
    CHECK(missing.metric(10)==-1 && missing.json()["cachePct"].isNull());
    CHECK(missing.cacheLabel()=="—");
    CHECK(missing.metric(2)==-1 && missing.cacheReadsLabel()=="—");
    auto inconsistent = missing;
    inconsistent.cached=3;
    CHECK(inconsistent.cacheReadsLabel("3")=="3*");
    inconsistent.sums["cache-known"]=0;
    CHECK(inconsistent.metric(2)==-1 && inconsistent.cacheReadsLabel()=="—");
    auto reported = missing;
    reported.sums["cache-known"]=1;
    CHECK(reported.metric(2)==0 && reported.cacheReadsLabel("0")=="0");
    reported.combine(missing);
    CHECK(reported.metric(2)==0 && reported.cacheReadsLabel("0")=="0*");
    CHECK(reported.cacheCoverage().contains("1 of 2"));
    const QJsonObject legacy{{"cached",0}};
    CHECK(Fleet::cacheReadsLabel(legacy)=="—");
    CHECK(Fleet::cacheReadsLabel({{"cached",5}},"5")=="5*");
    CHECK(Fleet::cacheReadsLabel({{"cached",5},{"cacheKnown",0},{"records",1}})=="—");
    CHECK(Fleet::cacheReadsLabel({{"cached",0},{"cacheKnown",1},{"records",1}},"0")=="0");
    CHECK(Fleet::cacheReadsLabel({{"values",legacy},{"cacheKnown",1},{"records",2}},"0")=="0*");
    CHECK(Fleet::cacheReadsLabel({{"values",legacy},{"cacheKnown",0},{"records",2}})=="—");
    CHECK(Fleet::cacheReadsLabel({{"values",QJsonObject{{"running",0}}}})=="—");
    missing.combine(snapshot.all);
    CHECK(missing.cacheKnown()==2 && missing.records==3 && missing.cacheLabel()=="9.1%*");
    CHECK(missing.cacheReadsLabel("20K")=="20K*");
    CHECK(snapshot.localUsage.size()==3 && snapshot.localUsage.at(0)["longPrompts"]==1);
    const auto summary = snapshot.localComparison;
    CHECK(snapshot.widgetComparison["periods"].toArray().size()==4 && snapshot.widgetComparison["totals"][1]==202001);
    CHECK(snapshot.widgetComparison["rows"][2]["labels"][0]=="$0.06");
    CHECK(summary.value("periods")[0]["total"]==202001);
    CHECK(qAbs(summary.value("periods")[0]["cost"]["Claude Haiku 5.5"].toDouble()-.05760005)<1e-10);
    snapshot.engineImpact={}; // The first scan has no paired resource interval.
    auto report=Fleet::report(snapshot,"lab",1.0);
    report["linked"]=0;report["measured"]=0;
    CHECK(QDir().mkpath(dir.filePath("ssh")) && QDir().mkpath(dir.filePath("share")));
    CHECK(Fleet::write(dir.filePath("share"),report));
    report["timestamp"]=now-180;
    CHECK(Fleet::write(dir.filePath("ssh"),report));
    auto rollup=Fleet::read(dir.filePath("share"),dir.filePath("ssh"));
    CHECK(rollup["hosts"]==1 && rollup["savingsHosts"]==1 && rollup.value("machines")[0]["connection"]=="folder");
    report["timestamp"]=now;
    CHECK(Fleet::write(dir.filePath("ssh"),report));
    rollup=Fleet::read(dir.filePath("share"),dir.filePath("ssh"));
    CHECK(rollup["hosts"]==1 && rollup["savingsHosts"]==1 && rollup.value("machines")[0]["connection"]=="ssh");
    CHECK(rollup.value("localUsage")[0]["records"]==2);
    report["id"]="lab2";
    CHECK(Fleet::write(dir.filePath("share"),report));
    rollup=Fleet::read(dir.filePath("share"),dir.filePath("ssh"));
    CHECK(rollup["savingsHosts"]==2 && rollup.value("localUsage")[0]["records"]==4);
    CHECK(!rollup.contains("localComparison"));
    const auto view = Engine::query({"manage"}, {{"fleetAction","read"}, {"decorated",true},
        {"folder",dir.filePath("share")}, {"direct",dir.filePath("ssh")}});
    CHECK(qAbs(view["localComparison"]["periods"][0]["cost"]["Claude Haiku 5.5"].toDouble()-.1152001)<1e-10);
    CHECK(view["machines"][0]["localComparison"]["periods"][0]["labels"]["Claude Haiku 5.5"]=="$0.06");
    qInfo()<<"PASS native counters, child attribution, coverage, warnings, local costs, SSH and folder fallback";
}
