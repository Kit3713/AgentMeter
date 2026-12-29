// Test-only observer. Emit only role-specific deltas and elapsed time.
// Raw PIDs, start stamps, process names and machine counters stay local.
#include "../Desktop/meter.h"
#include <algorithm>
#include <cstdio>

Processes storageProbeCounters(const QHash<qint64,QString> &fixtures);

using Ids = std::array<qint64,4>;
enum Role { Agent, Build, Compiler, Other };
static const QStringList roles{"agent","build","compiler","other"};

static bool marked(const QString &name)
{
    const QFileInfo file(name);
    return file.isFile() && !file.isSymLink() && file.size()==0;
}

static bool tree(const Processes &nodes, const Ids &pids)
{
    if (nodes.size()!=4) return false;
    for (auto id : pids)
        if (!nodes.contains(id) || !nodes.value(id).born) return false;
    const auto parent = nodes.value(pids[Agent]).parent;
    return parent>0 && !nodes.contains(parent) &&
           nodes.value(pids[Other]).parent==parent &&
           nodes.value(pids[Build]).parent==pids[Agent] &&
           nodes.value(pids[Compiler]).parent==pids[Build];
}

static bool attribute(Processes &rows, const Ids &pids)
{
    if (!tree(rows,pids)) return false;
    // Only the synthetic root gets a provider label, in memory, after
    // checking its basename and ancestry. No provider program is launched.
    rows[pids[Agent]].name = "codex";
    const auto probe = QCoreApplication::applicationPid();
    const auto direct = attributeProcesses(rows,probe,false);
    const auto linked = attributeProcesses(rows,probe,true);
    if (direct.size()!=1 || !direct.contains(pids[Agent]) ||
        linked.size()!=3 || linked.contains(pids[Other]) ||
        !linked.value(pids[Agent]).inherited.isEmpty()) return false;
    for (const int index : {Build,Compiler}) {
        const auto &item = linked.value(pids[index]);
        if (item.parentAI!=pids[Agent] || item.inherited!="Codex" ||
            item.ownerBirth!=rows.value(pids[Agent]).born) return false;
    }
    const auto control = rows.value(pids[Other]);
    rows = linked;
    rows.insert(pids[Other],control);
    return true;
}

static qint64 measured(const QJsonValue &rate,double seconds)
{
    return rate.isDouble() && rate.toDouble()>=0 ? qRound64(rate.toDouble()*seconds) : -1;
}

int main(int argc, char **argv)
{
    QCoreApplication app(argc,argv);
    const auto home = qEnvironmentVariable("AGENTMETER_TEST_HOME");
    if (argc!=2 || app.arguments().last()!="--fixture" || home.isEmpty() ||
        QDir(home).canonicalPath()!=QDir::current().canonicalPath() ||
        !marked(".agentmeter-test") || QFileInfo::exists("begin")) return 2;
    Ids pids{};
    QHash<qint64,QString> fixtures;
    for (size_t i=0; i<pids.size(); ++i) {
        QFile input(roles[i]+".pid");
        if (QFileInfo(input).isSymLink() || !input.open(QIODevice::ReadOnly)) return 3;
        const auto bytes = input.read(16);
        const auto id = bytes.toLongLong();
        if (id<=0 || id>UINT32_MAX || QByteArray::number(id)!=bytes || fixtures.contains(id)) return 3;
        pids[i] = id;
        QString image = i==Agent ? "amqa-agent" : i==Build ? "amqa-build" : "amqa-compile";
#ifdef Q_OS_WIN
        image += ".exe";
#endif
        fixtures.insert(id,image);
    }
    auto before = storageProbeCounters(fixtures);
    if (!attribute(before,pids)) return 4;
    QElapsedTimer clock;
    clock.start();
    QFile begin("begin");
    if (!begin.open(QIODevice::NewOnly | QIODevice::WriteOnly)) return 5;
    begin.close();
    while (clock.elapsed()<1000 ||
           !std::all_of(roles.cbegin(),roles.cend(),[](const auto &role) { return marked(role+".done"); })) {
        if (clock.elapsed()>10000) return 6;
        QThread::msleep(10);
    }
    auto after = storageProbeCounters(fixtures);
    const double seconds = double(clock.nsecsElapsed())/1e9;
    if (!am_process_seconds(seconds) || !attribute(after,pids)) return 7;
    QJsonObject result{{"seconds",seconds}};
    for (size_t i=0; i<pids.size(); ++i) {
        const auto id = pids[i];
        if (before.value(id).born!=after.value(id).born) return 8;
        const auto item = rates({{id,before.value(id)}},{{id,after.value(id)}},seconds,1);
        const auto bytes = measured(item["writeBps"],seconds);
        if (bytes<=0) return 9;
        result[roles[i]] = bytes;
    }
    // Check the independent writer was really active, then exclude it
    // from aggregate deltas just as the routing step did at both endpoints.
    before.remove(pids[Other]);
    after.remove(pids[Other]);
    const auto all = rates(before,after,seconds,1);
    if (all["directProcesses"].toInt()!=1 || all["childProcesses"].toInt()!=2 ||
        all["writeSamples"].toInt()!=3) return 10;
    result["direct"] = measured(all["directWriteBps"],seconds);
    result["children"] = measured(all["childWriteBps"],seconds);
    result["total"] = measured(all["writeBps"],seconds);
#if defined(Q_OS_LINUX)
    // Linux can add waited-for child writes to /proc/PID/io. The adapter's
    // paired task counters must not charge that payload to the builder again.
    clock.restart();
    QFile reap("reap");
    if (!reap.open(QIODevice::NewOnly | QIODevice::WriteOnly)) return 12;
    reap.close();
    while (clock.elapsed()<250 || !marked("reaped")) {
        if (clock.elapsed()>3000) return 13;
        QThread::msleep(10);
    }
    fixtures.remove(pids[Compiler]);
    auto survivors = storageProbeCounters(fixtures);
    if (survivors.size()!=3 || survivors.value(pids[Build]).parent!=pids[Agent]) return 14;
    survivors[pids[Agent]].name = "codex";
    const auto remaining = attributeProcesses(survivors,app.applicationPid(),true);
    const double following = double(clock.nsecsElapsed())/1e9;
    const auto prior = rates(after,remaining,following,1);
    const auto extra = measured(prior["childWriteBps"],following);
    if (remaining.size()!=2 || !remaining.contains(pids[Build]) ||
        prior["writeSamples"].toInt()!=2 || extra<0 || extra>65536) return 15;
#endif
    const auto output = QJsonDocument(result).toJson(QJsonDocument::Compact);
    return std::fwrite(output.constData(),1,size_t(output.size()),stdout)==size_t(output.size()) ? 0 : 11;
}
