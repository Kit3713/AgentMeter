// Optional headless benchmark. Only Tests/index_reader.py drives this helper.
// Keep one real Reader and its Swift projection alive between fixture changes.
#include "../Desktop/engine.h"
#include "../Desktop/meter.h"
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
    QCoreApplication::setOrganizationName("AgentMeterTests");
    QCoreApplication::setApplicationName("IndexReader");
    const auto home = QDir::fromNativeSeparators(qEnvironmentVariable("AGENTMETER_TEST_HOME"));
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
    for (int command = std::getchar(); command != EOF; command = std::getchar()) {
        if (command == '\r' || command == '\n') continue;
        if (command == 'q') return 0;
        if (command != 's') return 1;
        const auto before = counters();
        QElapsedTimer timer;
        timer.start();
        // Exercise ordinary bounded collection, the C ABI, snapshot
        // serialization and Qt's bucket replacement in the same measurement.
        const auto snapshot = reader.scan(home, home + "/local", false, false, false, true);
        const auto elapsed = timer.nsecsElapsed() / 1e6;
        const auto after = counters();
        if (!snapshot.collectionError.isEmpty()) return 4;
        if (!sendResult({
                {"elapsedMs", elapsed}, {"cpuMs", difference(before.cpuMs, after.cpuMs)},
                {"readBytes", difference(before.read, after.read)},
                {"writtenBytes", difference(before.written, after.written)},
                {"residentBytes", difference(qint64(0), after.resident)},
                {"peakMemoryBytes", difference(qint64(0), after.peak)},
                {"files", snapshot.files}, {"partial", snapshot.partial},
                {"records", snapshot.all.records}, {"total", snapshot.all.total()},
                {"from", snapshot.periodStart},
            })) return 3;
    }
    return 0;
}
