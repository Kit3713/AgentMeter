// Optional headless benchmark. Only Tests/index_reader.py drives this helper.
// Keep one real Reader and its Swift projection alive between fixture changes.
#include "../Desktop/engine.h"
#include "../Desktop/meter.h"
#include "../Desktop/testprofile.h"
#include <QtCore>
#include <cstdio>
#ifdef Q_OS_WIN
#include <QtCore/qt_windows.h>
#include <psapi.h>
#else
#include <sys/resource.h>
#include <unistd.h>
#ifdef Q_OS_MACOS
#include <libproc.h>
#endif
#endif

namespace {
struct Usage {
    double cpuMs = -1;
    qint64 read = -1, written = -1, resident = -1, peak = -1;
};

Usage counters()
{
    Usage u;
#ifdef Q_OS_WIN
    const auto process = GetCurrentProcess();
    FILETIME creation{}, end{}, kernel{}, user{};
    if (GetProcessTimes(process, &creation, &end, &kernel, &user)) {
        const auto ticks = [](const FILETIME &t) {
            return (quint64(t.dwHighDateTime) << 32) | quint64(t.dwLowDateTime);
        };
        u.cpuMs = (ticks(kernel) + ticks(user)) / 10000.;
    }
    IO_COUNTERS io{};
    if (GetProcessIoCounters(process, &io)) {
        u.read = qint64(io.ReadTransferCount);
        u.written = qint64(io.WriteTransferCount);
    }
    PROCESS_MEMORY_COUNTERS memory{};
    memory.cb = sizeof(memory);
    if (GetProcessMemoryInfo(process, &memory, sizeof(memory))) {
        u.peak = qint64(memory.PeakWorkingSetSize);
        u.resident = qint64(memory.WorkingSetSize);
    }
#else
    rusage times{};
    if (getrusage(RUSAGE_SELF, &times) == 0) {
        const auto ms = [](const timeval &t) { return t.tv_sec * 1000. + t.tv_usec / 1000.; };
        u.cpuMs = ms(times.ru_utime) + ms(times.ru_stime);
        u.peak = times.ru_maxrss;
    }
#ifdef Q_OS_MACOS
    rusage_info_v2 info{};
    if (proc_pid_rusage(getpid(), RUSAGE_INFO_V2, reinterpret_cast<rusage_info_t *>(&info)) == 0) {
        u.read = qint64(info.ri_diskio_bytesread);
        u.written = qint64(info.ri_diskio_byteswritten);
        u.resident = qint64(info.ri_resident_size);
    }
#elif defined(Q_OS_LINUX)
    if (u.peak >= 0) u.peak *= 1024;
    QFile io("/proc/self/io");
    if (io.open(QIODevice::ReadOnly)) {
        const auto lines = io.readAll().split('\n');
        for (const auto &line : lines) {
            bool ok = false;
            const auto n = line.mid(line.indexOf(':') + 1).trimmed().toLongLong(&ok);
            if (!ok) continue;
            if (line.startsWith("read_bytes:")) u.read = n;
            if (line.startsWith("write_bytes:")) u.written = n;
        }
    }
    QFile statm("/proc/self/statm");
    if (statm.open(QIODevice::ReadOnly)) {
        bool ok = false;
        const auto pages = statm.readLine().simplified().split(' ').value(1).toLongLong(&ok);
        const auto size = sysconf(_SC_PAGESIZE);
        if (ok && size > 0) u.resident = pages * size;
    }
#endif
#endif
    return u;
}

template<class T> QJsonValue difference(T before, T after)
{
    if (before < 0 || after < before) return QJsonValue::Null;
    return QJsonValue(after - before);
}

// Use a different disposable process and profile from the timed workload.
// Keep the original display snapshot alive through every later correction.
int projectionChecks(const QString &home)
{
    const auto today=QDate::currentDate();
    const auto yesterday=today.addDays(-1);
    const auto old=yesterday.startOfDay().addSecs(12*3600).toSecsSinceEpoch();
    const auto quiet=qMax(today.startOfDay().toSecsSinceEpoch(),QDateTime::currentSecsSinceEpoch()-3600);
    const QString log=".codex/sessions/hidden-0123456789.jsonl";
    auto line=[](QJsonObject data) { return QJsonDocument(data).toJson(QJsonDocument::Compact)+'\n'; };
    auto at=[](qint64 t) { return QDateTime::fromSecsSinceEpoch(t).toUTC().toString(Qt::ISODate); };
    auto append=[&](const QString &name,const QByteArray &bytes) {
        QFile file(home+"/"+name);
        return QDir().mkpath(QFileInfo(file).absolutePath()) && file.open(QIODevice::Append)
            && file.write(bytes)==bytes.size() && file.flush();
    };
    auto title=[&](const QString &name) {
        return line({{"type","session_meta"},{"payload",QJsonObject{{"cwd","/private/fixture-owner/"+name}}}});
    };
    auto codex=[&](qint64 time,int n) {
        QJsonObject usage{{"input_tokens",10+n},{"cached_input_tokens",4},{"output_tokens",1+n%3}};
        QJsonObject payload{{"response_id",QString::number(n)},{"model","test-model"},{"usage",usage}};
        return line({{"type","token_usage_record"},{"timestamp",at(time)},{"payload",payload}});
    };
    auto claude=[&](qint64 time,const QString &id) {
        QJsonObject usage{{"input_tokens",7},{"output_tokens",4}};
        QJsonObject message{{"id",id},{"model",id},{"usage",usage}};
        return line({{"type","assistant"},{"timestamp",at(time)},{"message",message}});
    };
    auto scan=[&](Reader &reader) { return reader.scan(home,home+"/local",true); };
    auto full=[&] {
        auto fresh=Reader::usageFixture(yesterday,today);
        return scan(fresh);
    };
    auto named=[](const Snapshot &s,const QString &term) {
        for (auto it=s.sessionNames.cbegin();it!=s.sessionNames.cend();++it)
            if (Snapshot::matchesAgent(it.key(),s.agentInfo(it.key()),term)) return it.key();
        return QString();
    };
    QByteArray series=title("Quiet Birch");
    for (int i=0;i<120;++i) series+=codex(old-7200+i*60,i);
    series+=codex(quiet,120);
    const auto moved=claude(old+3600,"moves");
    if (!append(log,series) ||
        !append(".claude/projects/room.jsonl",claude(old,"stays")+moved)) return __LINE__;
    auto reader=Reader::usageFixture(yesterday,today);
    const auto initial=scan(reader);
    const auto id=named(initial,"quiet birch");
    if (initial.partial || !initial.collectionError.isEmpty()) return __LINE__;
    if (initial.all.records!=123) return __LINE__;
    if (initial.helpers.size()!=1) return __LINE__;
    if (id.isEmpty()) return __LINE__;
    if (!initial.sessions.contains(id)) return __LINE__;
    if (!QRegularExpression(R"(^Codex · [0-9a-f]{10}$)").match(id).hasMatch()) return __LINE__;
    const auto json=QJsonDocument(initial.json("sessions")).toJson(QJsonDocument::Compact);
    if (json.contains("0123456789") || json.contains("fixture-owner") || !json.contains("Quiet Birch")) return __LINE__;
    auto live=Reader::usageFixture();
    auto current=scan(live);
    if (named(current,"quiet birch")!=id || !current.agents("today").contains(id)) return __LINE__;
    if (current.now-quiet>1800 && current.activity.contains(id)) return __LINE__;
    current=scan(live);
    if (named(current,"quiet birch")!=id) return __LINE__;

    const auto parent=initial.helpers.firstKey();
    if (!parent.endsWith("/unattributed") || initial.helperModels.value(parent)!=QSet<QString>{"moves","stays"})
        return __LINE__;
    if (!append(".claude/projects/room/subagents/first.jsonl",moved)) return __LINE__;
    const auto linked=scan(reader);
    if (linked.all.records!=123 || linked.helpers.size()!=2 ||
        linked.helperModels.value(parent)!=QSet<QString>{"stays"}) return __LINE__;
    auto children=linked.helpers.keys();
    children.removeAll(parent);
    const auto child=children.first();
    if (linked.helperModels.value(child)!=QSet<QString>{"moves"} ||
        linked.helpers.value(parent).total()+linked.helpers.value(child).total()!=22) return __LINE__;
    const auto members=linked.json("helpers").value("helpers").toObject().value(parent).toObject();
    if (members.value("models").toArray()!=QJsonArray{"stays"}) return __LINE__;
    if (!append(".claude/projects/room/subagents/second.jsonl",moved)) return __LINE__;
    const auto conflicted=scan(reader);
    if (conflicted.helpers.size()!=1 || conflicted.helperModels.contains(child) ||
        conflicted.helperModels.value(parent)!=initial.helperModels.value(parent) ||
        conflicted.all.total()!=initial.all.total()) return __LINE__;

    // Repeated same-minute updates, an earlier correction, then a newer
    // append must all produce the same shape and sums as a clean projection.
    int n=121;
    for (const auto t : {old+7200,old+7201,old+7300,old+7301,old-1200,old+7302}) {
        if (!append(log,codex(t,n++))) return __LINE__;
        const auto incremental=scan(reader);
        const auto restored=full();
        const auto model=QString("Codex · test-model");
        if (incremental.partial || incremental.all.json()!=restored.all.json() ||
            incremental.sessions.value(id).json()!=restored.sessions.value(id).json() ||
            incremental.models.value(model).json()!=restored.models.value(model).json() ||
            incremental.helperModels!=restored.helperModels ||
            incremental.sessionNames!=restored.sessionNames || initial.all.records!=123 ||
            initial.helpers.size()!=1 || !linked.helperModels.contains(child)) return __LINE__;
    }
    if (!append(log,title("New Birch")) ||
        !append("secondary/sessions/hidden-0123456789.jsonl",title("Other Orchard")+codex(quiet,120))) return __LINE__;
    const auto updated=scan(reader);
    if (!named(updated,"Quiet Birch").isEmpty() || named(updated,"New Birch")!=id ||
        named(updated,"Other Orchard").isEmpty() || named(updated,"Other Orchard")==id ||
        named(initial,"Quiet Birch")!=id || updated.all.records!=130) return __LINE__;
    return 0;
}

bool sendResult(const QJsonObject &result)
{
    const auto bytes = QJsonDocument(result).toJson(QJsonDocument::Compact) + '\n';
    return std::fwrite(bytes.constData(), 1, size_t(bytes.size()), stdout) == size_t(bytes.size())
        && std::fflush(stdout) == 0;
}
}

int main(int argc, char **argv)
{
    QCoreApplication app(argc, argv);
    if (!TestProfile::initialize(false) || !TestProfile::active()) return 2;
    QCoreApplication::setOrganizationName("AgentMeterTests");
    QCoreApplication::setApplicationName("IndexReader");
    const auto home = TestProfile::home();
    if (argc != 1 || !QDir::isAbsolutePath(home) || !QFileInfo(home + "/.agentmeter-test").isFile())
        return 2;
    QSettings::setDefaultFormat(QSettings::IniFormat);
    QSettings::setPath(QSettings::IniFormat, QSettings::UserScope, home);
    QSettings::setPath(QSettings::IniFormat, QSettings::SystemScope, home);
    const auto status = Engine::query({"index", "status", "--json"});
    if (!status.value("testProfile").toBool() || !status.contains("exists")) return 2;
    const auto now = QDateTime::currentDateTime();
    if (!sendResult({{"ready", true}, {"now", now.toSecsSinceEpoch()},
                     {"dayStart", now.date().startOfDay().toSecsSinceEpoch()}})) return 3;

    Reader reader;
    Snapshot displayed;
    for (int command = std::getchar(); command != EOF; command = std::getchar()) {
        if (command == '\r' || command == '\n') continue;
        if (command == 'q') return 0;
        if (command == 't') {
            const int failure=projectionChecks(home);
            if (!sendResult({{"failure",failure},{"from",now.date().startOfDay().toSecsSinceEpoch()}})) return 3;
            continue;
        }
        if (command != 's' && command != 'd') return 1;
        if (command == 'd') displayed = {};
        const auto priorTotal = displayed.all.total();
        const auto priorRecords = displayed.all.records;
        const auto before = counters();
        QElapsedTimer timer;
        timer.start();
        // Exercise ordinary bounded collection, the C ABI, snapshot
        // serialization and Qt's bucket replacement in the same measurement.
        const auto snapshot = reader.scan(home, home + "/local", false, false, false, true);
        const auto elapsed = timer.nsecsElapsed() / 1e6;
        const auto after = counters();
        if (!snapshot.collectionError.isEmpty()) return 4;
        if (displayed.all.total() != priorTotal || displayed.all.records != priorRecords) return 5;
        // The GUI holds the previous result while its worker builds the next.
        if (command == 's') displayed = snapshot;
        if (!sendResult({
                {"elapsedMs", elapsed}, {"cpuMs", difference(before.cpuMs, after.cpuMs)},
                {"readBytes", difference(before.read, after.read)},
                {"writtenBytes", difference(before.written, after.written)},
                {"residentBytes", difference(qint64(0), after.resident)},
                {"peakMemoryBytes", difference(qint64(0), after.peak)},
                {"files", snapshot.files}, {"partial", snapshot.partial}, {"coverage", snapshot.coverage},
                {"records", snapshot.all.records}, {"total", snapshot.all.total()},
                {"from", snapshot.periodStart},
            })) return 3;
    }
    return 0;
}
