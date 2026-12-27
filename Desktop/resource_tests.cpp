#include "engine.h"
#include "fleet.h"
#include "quotaschedule.h"
#include <cstdio>
#ifdef Q_OS_WIN
#include <qt_windows.h>
#include "../SharedCore/ProcessOwner.h"
#endif

#define CHECK(expr) do { if (!(expr)) { qCritical()<<"Resource check failed on line"<<__LINE__<<#expr; return 1; } } while(false)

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
    QTemporaryDir dir;
    CHECK(dir.isValid());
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
