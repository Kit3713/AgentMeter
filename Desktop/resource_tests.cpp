#include "fleet.h"
#include <cstdio>

#define CHECK(expr) do { if (!(expr)) { qCritical()<<"Resource check failed on line"<<__LINE__<<#expr; return 1; } } while(false)

int main(int argc,char **argv)
{
    QCoreApplication app(argc,argv);
    QTemporaryDir dir;
    CHECK(dir.isValid());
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
    s.impact["cpuPct"]=80; s.impact["writeBps"]=30000000; s.impact["memoryBytes"]=500;
    QSet<QString> checks;
    for (QJsonValue warning:s.diagnostics()) checks.insert(warning["target"].toString());
    CHECK(checks.contains("cpu") && checks.contains("ram") && checks.contains("disk"));
    const auto now=QDateTime::currentSecsSinceEpoch();
    QJsonObject fast{{"version",1},{"id","fast"},{"platform","Linux"},{"sampleSeconds",1},
                     {"timestamp",now},{"linked",1},{"measured",1},{"runtimes",QJsonArray{}},
                     {"cores",8},{"aiCPUPercent",25},{"aiMemoryBytes",120}};
    auto small=fast;
    small["id"]="small"; small["cores"]=2; small["aiCPUPercent"]=100;
    small.remove("aiMemoryBytes"); small["writeBytesPerSecond"]=12;
    auto stale=small; stale["id"]="stale"; stale["timestamp"]=now-151;
    const auto fixtures=dir.filePath("fleet");
    CHECK(QDir().mkpath(fixtures) && Fleet::write(fixtures,fast) && Fleet::write(fixtures,small) && Fleet::write(fixtures,stale));
    const auto fleet=Fleet::read(fixtures);
    CHECK(fleet["aiCPUPercent"]==40 && fleet["writeBps"]==12 && fleet["memoryBytes"]==120);
    CHECK(!fleet.contains("estimatedUSD") && fleet["hosts"]==2 && fleet["stale"]==1);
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
    CHECK(Savings::valid(snapshot.localUsage) && snapshot.localUsage.at(0)["longPrompts"]==1);
    auto summary=Savings::estimate(snapshot.localUsage);
    CHECK(snapshot.calendarUsage.size()==2 && snapshot.calendarUsage.at(0)["records"]==2);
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
    CHECK(qAbs(Savings::estimate(rollup.value("localUsage").toArray()).value("periods")[0]["cost"]["Claude Haiku 5.5"].toDouble()-.1152001)<1e-10);
    qInfo()<<"PASS native counters, child attribution, coverage, warnings, local costs, SSH and folder fallback";
}
