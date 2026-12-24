#include "meter.h"
#if defined(Q_OS_WIN)
#include <qt_windows.h>
#include <tlhelp32.h>
#include <psapi.h>

// An SSH login may have a different session number from the desktop. Compare
// account SIDs instead. Skip processes whose owner cannot be established.
static QByteArray ownerSid(HANDLE process)
{
    HANDLE token=nullptr;
    if (!OpenProcessToken(process,TOKEN_QUERY,&token)) return {};
    DWORD size=0;
    GetTokenInformation(token,TokenUser,nullptr,0,&size);
    QByteArray user(size,0),sid;
    if (size && GetTokenInformation(token,TokenUser,user.data(),size,&size)) {
        const auto value=reinterpret_cast<TOKEN_USER*>(user.data())->User.Sid;
        if (IsValidSid(value)) sid=QByteArray(static_cast<const char*>(value),GetLengthSid(value));
    }
    CloseHandle(token);
    return sid;
}
#elif defined(Q_OS_LINUX)
#include <unistd.h>
#elif defined(Q_OS_MACOS)
#include <libproc.h>
#include <mach/mach_time.h>
#include <unistd.h>
#endif

// Only named executables. A generic shell, Python or Node is never evidence.
static bool match(QString name)
{
    return am_client(name.toUtf8().constData()).provider != nullptr;
}

Processes processes()
{
    Processes found;
    QHash<qint64,qint64> parents;
    QHash<qint64,quint64> births;
#if defined(Q_OS_WIN)
    auto list = CreateToolhelp32Snapshot(TH32CS_SNAPPROCESS,0);
    if (list == INVALID_HANDLE_VALUE) return found;
    PROCESSENTRY32W info{};
    info.dwSize = sizeof(info);
    const auto owner=ownerSid(GetCurrentProcess());
    if (!owner.isEmpty() && Process32FirstW(list,&info)) {
        do {
            const auto name = QString::fromWCharArray(info.szExeFile);

            parents[info.th32ProcessID]=info.th32ParentProcessID;
            if (!match(name)) continue;
            auto handle = OpenProcess(PROCESS_QUERY_LIMITED_INFORMATION,FALSE,info.th32ProcessID);
            if (!handle) continue;
            if (ownerSid(handle)!=owner) { CloseHandle(handle); continue; }
            FILETIME start,exit,kernel,user;
            if (GetProcessTimes(handle,&start,&exit,&kernel,&user)) {
                auto ticks = [](FILETIME t){ return (quint64(t.dwHighDateTime)<<32) | t.dwLowDateTime; };
                Sample p{name,ticks(start),(ticks(kernel)+ticks(user))/1e7};
                PROCESS_MEMORY_COUNTERS memory{};
                if (GetProcessMemoryInfo(handle,&memory,sizeof(memory)))
                    p.memory = qint64(memory.WorkingSetSize);
                IO_COUNTERS io{};
                if (GetProcessIoCounters(handle,&io)) {
                    p.read = qint64(io.ReadTransferCount);
                    p.written = qint64(io.WriteTransferCount);
                }
                found.insert(info.th32ProcessID,p);
            }
            CloseHandle(handle);
        } while (Process32NextW(list,&info));
    }
    CloseHandle(list);
#elif defined(Q_OS_LINUX)
    const auto ticks = sysconf(_SC_CLK_TCK), page = sysconf(_SC_PAGESIZE);
    if (ticks <= 0 || page <= 0) return found;
    for (const QString &id : QDir("/proc").entryList(QDir::Dirs | QDir::NoDotAndDotDot,QDir::Unsorted)) {
        if (id.toInt() <= 0) continue;
        const auto base = "/proc/" + id;
        QFile f(base + "/stat");
        if (QFileInfo(f).ownerId() != geteuid() || !f.open(QIODevice::ReadOnly)) continue;
        const auto stat = f.read(4096);
        const auto start = stat.indexOf('('), end = stat.lastIndexOf(')');
        if (start < 0 || end <= start) continue;
        const auto name = QString::fromLocal8Bit(stat.mid(start+1,end-start-1));
        const auto fields = stat.mid(end+2).split(' ');
        if (fields.size() < 22 || fields[0] == "Z") continue;
        parents[id.toLongLong()]=fields[1].toLongLong();
        births[id.toLongLong()]=fields[19].toULongLong();
        if (!match(name)) continue;
        Sample p{name,fields[19].toULongLong(),(fields[11].toDouble()+fields[12].toDouble())/ticks,
                 fields[21].toLongLong()*page};
        QFile io(base + "/io");
        if (io.open(QIODevice::ReadOnly)) {
            for (const auto &line : io.read(2048).split('\n')) {
                if (line.startsWith("read_bytes:")) p.read = line.mid(11).trimmed().toLongLong();
                if (line.startsWith("write_bytes:")) p.written = line.mid(12).trimmed().toLongLong();
            }
        }
        found.insert(id.toLongLong(),p);
    }
#elif defined(Q_OS_MACOS)
    mach_timebase_info_data_t scale{};
    mach_timebase_info(&scale);
    QVector<int> ids(qMax(2048,proc_listallpids(nullptr,0)+512));
    int n = proc_listallpids(ids.data(),int(ids.size()*sizeof(int)));
    for (int i = 0; i < n && i < ids.size(); ++i) {
        const auto pid = ids[i];
        proc_bsdinfo info{};
        if (proc_pidinfo(pid,PROC_PIDTBSDINFO,0,&info,sizeof(info)) != sizeof(info) ||
            info.pbi_uid != geteuid()) continue;
        parents[pid]=info.pbi_ppid;
        births[pid]=info.pbi_start_tvsec*1000000+info.pbi_start_tvusec;
        const auto name = QString::fromUtf8(info.pbi_name[0] ? info.pbi_name : info.pbi_comm);
        if (!match(name)) continue;
        rusage_info_v2 usage{};
        if (proc_pid_rusage(pid,RUSAGE_INFO_V2,reinterpret_cast<rusage_info_t*>(&usage))) continue;
        found.insert(pid,{name,usage.ri_proc_start_abstime,
            (usage.ri_user_time + usage.ri_system_time)*double(scale.numer)/scale.denom/1e9,
            qint64(usage.ri_phys_footprint),qint64(usage.ri_diskio_bytesread),qint64(usage.ri_diskio_byteswritten)});
    }
#endif
    for (auto it=found.begin();it!=found.end();++it) {
        const bool runner=am_runner(it->name.toUtf8().constData());
        auto pid=it.key();
        for (int depth=0;depth<48;++depth) {
            const auto parent=parents.value(pid);
            if (parent<=0 || parent==pid || parent==it.key() || births.value(parent)>births.value(pid)) break;
            if (found.contains(parent)) {
                const auto p=found.value(parent);
                if (p.born>it->born) break;
                auto origin=QString::fromUtf8(am_client(p.name.toUtf8().constData()).provider);
                auto tool=QString::fromUtf8(am_client(it->name.toUtf8().constData()).provider);
                it->parentAI=parent;
                if (runner && nestedRunner(origin,tool,depth)) it->launchedBy=origin;
                break;
            }
            pid=parent;
        }
    }
    return found;
}

QJsonObject rates(const Processes &before, const Processes &now, double seconds, int cores)
{
    double cpu = 0;
    qint64 ram = 0, read = 0, write = 0;
    int nCpu = 0, nRam = 0, nRead = 0, nWrite = 0;
    for (auto [pid,p] : now.asKeyValueRange()) {
        if (p.memory >= 0) { ram += p.memory; ++nRam; }
        const auto it = before.constFind(pid);
        if (it == before.cend() || it->born != p.born || it->name != p.name
            || seconds < 0.1 || seconds > 95) continue;
        if (cores > 0 && it->seconds >= 0 && p.seconds >= it->seconds) {
            cpu += (p.seconds - it->seconds) * 100 / seconds / cores;
            ++nCpu;
        }
        if (it->read >= 0 && p.read >= it->read) { read += p.read - it->read; ++nRead; }
        if (it->written >= 0 && p.written >= it->written) { write += p.written - it->written; ++nWrite; }
    }
    return {{"directProcesses",qint64(now.size())},{"cpuSamples",nCpu},{"memorySamples",nRam},
            {"readSamples",nRead},{"writeSamples",nWrite},
            {"cpuPct",nCpu ? QJsonValue(qMin(100.0,cpu)) : QJsonValue::Null},
            {"memoryBytes",nRam ? QJsonValue(ram) : QJsonValue::Null},
            {"readBps",nRead ? QJsonValue(read / seconds) : QJsonValue::Null},
            {"writeBps",nWrite ? QJsonValue(write / seconds) : QJsonValue::Null}};
}

// Directly recognized AI processes only. parentAI can bridge intermediate shells.
// Always include orphans and break cycles in incomplete or stale samples.
QJsonArray processTree(const QJsonArray &rows,const QString &rank,qint64 root)
{
    QMap<qint64,QJsonObject> byPid;
    QHash<qint64,QList<qint64>> children;
    for (QJsonValue item : rows) {
        const auto pid=item["pid"].toInteger();
        if (pid>0) byPid.insert(pid,item.toObject());
    }
    auto ids=byPid.keys();
    std::stable_sort(ids.begin(),ids.end(),[&](qint64 a,qint64 b){
        return byPid.constFind(a)->value(rank).toDouble(-1)>byPid.constFind(b)->value(rank).toDouble(-1);
    });
    QList<qint64> starts;
    for (auto id : ids) {
        auto parent=byPid.value(id)["parentAI"].toInteger();
        if (parent!=id && byPid.contains(parent)) children[parent].append(id);
        else starts.append(id);
    }
    if (root>0) {
        if (!byPid.contains(root)) return {};
        starts={root};
    } else starts.append(ids);
    QJsonArray result;
    QSet<qint64> seen;
    for (auto id : starts) {
        if (seen.contains(id)) continue;
        QList<QPair<qint64,int>> stack{{id,0}};
        while (!stack.isEmpty()) {
            auto [pid,depth]=stack.takeLast();
            if (seen.contains(pid)) continue;
            seen.insert(pid);
            auto row=byPid.value(pid);
            row["depth"]=depth;
            result.append(row);
            const auto group=children.value(pid);
            for (auto it=group.crbegin();it!=group.crend();++it) stack.append({*it,depth+1});
        }
    }
    return result;
}
