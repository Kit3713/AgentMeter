#include "meter.h"
#if defined(Q_OS_WIN)
#include <qt_windows.h>
#include <tlhelp32.h>
#include <psapi.h>
#include "../SharedCore/ProcessOwner.h"
#include "../SharedCore/WindowsDiskCounter.h"
#elif defined(Q_OS_LINUX)
#include "testprofile.h"
#include <cerrno>
#include <dirent.h>
#include <sys/stat.h>
#include <unistd.h>
#elif defined(Q_OS_MACOS)
#include <libproc.h>
#include <sys/proc.h>
#include <IOKit/IOKitLib.h>
#include <CoreFoundation/CFNumber.h>
#include <mach/mach.h>
#include <mach/mach_time.h>
#include <unistd.h>
#endif

static bool validProcessName(const QString &name)
{
    if (name.isEmpty()) return false;
    for (const QChar ch : name)
        if (ch.category() == QChar::Other_Control) return false;
    return true;
}

// Build an adapter-local PID index. Swift's native sampler and this adapter
// use the same bounded walk, including the rules for idle desktop helpers.
Processes attributeProcesses(const Processes &all,qint64 monitor,bool children)
{
    Processes result;
    if (all.isEmpty() || all.size() > INT32_MAX) return result;
    const auto ids = all.keys();
    QHash<qint64,int32_t> indices;
    indices.reserve(ids.size());
    for (int32_t i = 0; i < ids.size(); ++i) indices.insert(ids.at(i), i);
    QVector<AMProcessNode> nodes;
    nodes.reserve(ids.size());
    for (const auto pid : ids) {
        const auto &sample = *all.constFind(pid);
        const auto name = sample.name.toUtf8();
        nodes.append(am_process_node(pid, indices.value(sample.parent, -1), sample.born,
                                     validProcessName(sample.name) ? name.constData() : "", false));
    }
    for (int32_t i = 0; i < ids.size(); ++i) {
        const auto route = am_process_route(nodes.constData(), size_t(nodes.size()), i, monitor, children);
        if (route.owner < 0) continue;
        const auto pid = ids.at(i);
        Sample row = all.value(pid);
        row.parentAI = route.ancestor < 0 ? 0 : ids.at(route.ancestor);
        row.inherited = route.owner == i ? QString{} : QString::fromUtf8(nodes.at(route.owner).provider);
        row.ownerBirth = route.owner == i ? 0 : nodes.at(route.owner).born;
        row.launchedBy = route.nested ? QString::fromUtf8(nodes.at(route.ancestor).provider) : QString{};
        result.insert(pid,row);
    }
    return result;
}

#if defined(AM_STORAGE_PROCESS_PROBE)
// The separately linked test executable accepts four fixture identities,
// then the three survivors after its build parent reaps the compiler.
// Never let the test inherit the actual agent running the build.
Processes storageProbeCounters(const QHash<qint64,QString> &fixtures)
#else
Processes processes(Sample *self,bool children)
#endif
{
    Processes found;
    QHash<qint64,qint64> parents;
#if !defined(AM_STORAGE_PROCESS_PROBE)
    // An earlier successful observation cannot cover a failed inventory.
    if (self) *self=Sample{};
#endif
#if defined(Q_OS_LINUX) && !defined(AM_STORAGE_PROCESS_PROBE)
    // Linux already has the complete process graph from stat. Route it
    // once before opening any task I/O counter.
    const auto me=QCoreApplication::applicationPid();
    const auto remember = [&](qint64 pid,qint64 parent,const QString &) { parents.insert(pid,parent); };
#else
    QHash<qint64,QString> names;
#if defined(AM_STORAGE_PROCESS_PROBE)
    if (fixtures.size()!=4 && fixtures.size()!=3) return {};
    const auto remember = [&](qint64 pid,qint64 parent,const QString &name) {
        if (!fixtures.contains(pid) || fixtures.value(pid)!=name) return;
        parents.insert(pid,parent);
        names.insert(pid,name);
    };
    const auto candidate = [&](qint64 pid) { return names.contains(pid); };
#else
    const auto me=QCoreApplication::applicationPid();
    QSet<qint64> roots{me};
    const auto remember = [&](qint64 pid, qint64 parent, const QString &name) {
        parents.insert(pid, parent);
        names.insert(pid, name);
        const auto raw = name.toUtf8();
        // Keep generic ancestors of the monitor's helpers so attribution can
        // follow the complete exclusion chain during an independent check.
        if (am_process_monitor(raw.constData()) || am_client(raw.constData()).provider)
            roots.insert(pid);
    };
    const auto candidate = [&](qint64 pid) {
        for (int i = 0; i <= AM_PROCESS_MAX_ANCESTORS && pid > 0; ++i) {
            if (roots.contains(pid)) return true;
            pid = parents.value(pid);
        }
        return false;
    };
#endif
#endif
#if defined(Q_OS_WIN)
    // A name or parent sampled in the Toolhelp snapshot belongs to the
    // process present then. Do not attach it to a PID already reused by the
    // time its handle opens. FILETIME is in 100 ns units since 1601 UTC.
    const auto ticks = [](FILETIME t) { return (quint64(t.dwHighDateTime) << 32) | t.dwLowDateTime; };
    FILETIME captured{};
    GetSystemTimeAsFileTime(&captured);
    auto list = CreateToolhelp32Snapshot(TH32CS_SNAPPROCESS,0);
    if (list == INVALID_HANDLE_VALUE) return found;
    [[maybe_unused]] bool complete=false;
    PROCESSENTRY32W info{};
    info.dwSize = sizeof(info);
    AMProcessOwner owner{};
    if (am_process_owner(GetCurrentProcess(),&owner) && Process32FirstW(list,&info)) {
        complete=true;
        do {
#if defined(AM_STORAGE_PROCESS_PROBE)
            if (!fixtures.contains(info.th32ProcessID)) continue;
#endif
            if (!info.th32ProcessID) continue; // System idle pseudo-process.
            const auto length=std::find(info.szExeFile,info.szExeFile+MAX_PATH,L'\0')-info.szExeFile;
            const auto name = QString::fromWCharArray(info.szExeFile,qsizetype(length));
            if (length>=MAX_PATH-1 || !validProcessName(name) || names.contains(info.th32ProcessID)) {
                complete=false;
                continue;
            }
            remember(info.th32ProcessID, info.th32ParentProcessID, name);
        } while (Process32NextW(list,&info));
        if (GetLastError()!=ERROR_NO_MORE_FILES) complete=false;
        for (auto [pid,name] : std::as_const(names).asKeyValueRange()) {
            if (!candidate(pid)) continue;
            auto handle = OpenProcess(PROCESS_QUERY_LIMITED_INFORMATION | SYNCHRONIZE,FALSE,DWORD(pid));
            if (!handle) { complete=false; continue; }
            // An identified process of another user is outside this scan.
            // An unreadable candidate might belong to the current account.
            AMProcessOwner observed{};
            if (!am_process_owner(handle,&observed)) { complete=false; CloseHandle(handle); continue; }
            if (!EqualSid(owner.token.User.Sid,observed.token.User.Sid)) { CloseHandle(handle); continue; }
            FILETIME start,exit,kernel,user;
            if (GetProcessTimes(handle,&start,&exit,&kernel,&user) && ticks(start) > 0 &&
                ticks(start) <= ticks(captured)) {
                Sample p;
                p.name = name;
                p.born = ticks(start);
                p.started = am_windows_started(p.born);
                p.seconds = (double(ticks(kernel)) + double(ticks(user))) / 1e7;
                PROCESS_MEMORY_COUNTERS memory{};
                if (GetProcessMemoryInfo(handle,&memory,sizeof(memory)))
                    p.memory = qint64(memory.WorkingSetSize);
                IO_COUNTERS io{};
                if (GetProcessIoCounters(handle,&io)) {
                    if (io.ReadTransferCount <= INT64_MAX) p.read = qint64(io.ReadTransferCount);
                    if (io.WriteTransferCount <= INT64_MAX) p.written = qint64(io.WriteTransferCount);
                }
                // An exited process can return STILL_ACTIVE (259) as its
                // exit code. Verify the held identity after reading its I/O.
                if (WaitForSingleObject(handle,0) == WAIT_TIMEOUT) found.insert(pid,p);
                else complete=false;
            } else complete=false;
            CloseHandle(handle);
        }
    }
    CloseHandle(list);
#elif defined(Q_OS_LINUX)
    const auto ticks = sysconf(_SC_CLK_TCK), page = sysconf(_SC_PAGESIZE);
    // Validate the owner of the opened file, not an earlier path lookup.
    bool complete = true;
    const auto owned = [&](QFile &file) {
        struct stat metadata{};
        if (!file.open(QIODevice::ReadOnly) || fstat(file.handle(), &metadata) != 0) {
            complete = false;
            return false;
        }
        return metadata.st_uid == geteuid();
    };
    qint64 boot=0;
    QFile kernel("/proc/stat");
    if (kernel.open(QIODevice::ReadOnly)) {
        const auto entries=kernel.read(4*1024*1024).split('\n');
        for (const auto &line : entries) if (line.startsWith("btime ")) boot=line.mid(6).toLongLong();
    }
    DIR *inventory = opendir("/proc");
    if (!inventory) return found;
    for (;;) {
        errno = 0;
        const auto entry = readdir(inventory);
        if (!entry) { if (errno) complete = false; break; }
        const auto id = QString::fromLatin1(entry->d_name);
        if (id.toInt() <= 0) continue;
#if defined(AM_STORAGE_PROCESS_PROBE)
        if (!fixtures.contains(id.toLongLong())) continue;
#endif
        const auto base = "/proc/" + id;
        QFile f(base + "/stat");
        if (!owned(f)) continue;
        const auto stat = f.read(4096);
        const auto start = stat.indexOf('('), end = stat.lastIndexOf(')');
        if (start < 0 || end <= start || !stat.startsWith(id.toLatin1()+" (")) { complete=false; continue; }
        const auto name = QString::fromUtf8(stat.mid(start+1,end-start-1));
        if (!validProcessName(name)) { complete=false; continue; }
        const auto fields = stat.mid(end+2).split(' ');
        if (fields.size() < 22 || fields[0] == "Z" || fields[0] == "X") { complete=false; continue; }
        // /proc/PID/stat field 22 is the raw start time in clock ticks since
        // boot. Preserve that value even when the wall clock is unavailable.
        Sample p;
        p.name = name;
        p.born = fields[19].toULongLong();
        p.started = am_linux_started(boot, p.born, ticks);
        bool userOK = false, kernelOK = false, rssOK = false;
        const auto user = fields[11].toULongLong(&userOK);
        const auto system = fields[12].toULongLong(&kernelOK);
        bool parentOK = false;
        const auto parent = fields[1].toLongLong(&parentOK);
        if (!userOK || !kernelOK || !parentOK || parent<0 || !p.born) complete=false;
        if (ticks>0 && userOK && kernelOK) p.seconds = (double(user) + double(system)) / ticks;
        const auto rss = fields[21].toLongLong(&rssOK);
        if (page>0 && rssOK && rss >= 0 && rss <= INT64_MAX / page) p.memory = rss * page;
        remember(id.toLongLong(),parent,name);
#if defined(AM_STORAGE_PROCESS_PROBE)
        if (!candidate(id.toLongLong())) continue;
#endif
        found.insert(id.toLongLong(),p);
    }
    closedir(inventory);
#elif defined(Q_OS_MACOS)
    const auto uid = geteuid();
    if (getuid() != uid) return found;
    [[maybe_unused]] bool complete=true;
    mach_timebase_info_data_t scale{};
    mach_timebase_info(&scale);
#if defined(AM_STORAGE_PROCESS_PROBE)
    // A fixture already knows its workers. Never inventory the test host.
    QVector<int> ids;
    for (auto id : fixtures.keys()) {
        if (id <= 0 || id > INT32_MAX) return {};
        ids.append(int(id));
    }
#else
    // Match the Swift sampler's effective-user filter and reject a
    // potentially truncated process graph before attributing children.
    const int estimate = proc_listpids(PROC_UID_ONLY,uid,nullptr,0) / int(sizeof(int));
    QVector<int> ids(qBound(2048,estimate+512,65536));
    const int bytes = proc_listpids(PROC_UID_ONLY,uid,ids.data(),int(ids.size()*sizeof(int)));
    const int n = bytes / int(sizeof(int));
    if (n <= 0 || n >= ids.size() || bytes % int(sizeof(int))) return found;
    ids.resize(n);
#endif
    QHash<qint64,quint64> births;
    // Match MacProbe's raw microsecond birth stamp. The unrounded value is
    // also the process identity supplied to GPU and terminal-job adapters.
    const auto birth = [](const proc_bsdinfo &info) {
        return quint64(info.pbi_start_tvsec) * 1000000 + info.pbi_start_tvusec;
    };
    const auto basename = [](const proc_bsdinfo &info) {
        if (info.pbi_name[0]) return QString::fromUtf8(info.pbi_name, strnlen(info.pbi_name, sizeof info.pbi_name));
        return QString::fromUtf8(info.pbi_comm, strnlen(info.pbi_comm, sizeof info.pbi_comm));
    };
    for (const auto pid : std::as_const(ids)) {
        if (pid <= 0 || births.contains(pid)) { complete=false; continue; }
        proc_bsdinfo info{};
        if (proc_pidinfo(pid,PROC_PIDTBSDINFO,0,&info,sizeof(info)) != sizeof(info) ||
            info.pbi_pid != uint32_t(pid) || info.pbi_uid != uid || !info.pbi_start_tvsec ||
            info.pbi_status == SZOMB) { complete=false; continue; }
        const auto name = basename(info);
        if (!validProcessName(name)) { complete=false; continue; }
        births.insert(pid, birth(info));
        remember(pid,info.pbi_ppid,name);
    }
    for (auto [pid,name] : std::as_const(names).asKeyValueRange()) {
        if (!candidate(pid)) continue;
        AMMacTaskCounters usage{};
        const bool measured = am_mac_task_counters(pid,true,&usage);
        proc_bsdinfo identity{};
        if (proc_pidinfo(pid,PROC_PIDTBSDINFO,0,&identity,sizeof(identity)) != sizeof(identity) ||
            identity.pbi_pid != uint32_t(pid) || identity.pbi_uid != uid || identity.pbi_status == SZOMB ||
            (measured && usage.ri_proc_exit_abstime != 0) ||
            birth(identity) != births.value(pid) || basename(identity) != name ||
            parents.value(pid) != identity.pbi_ppid) { complete=false; continue; }
        Sample p;
        p.name = name;
        p.born = birth(identity);
        p.started = qint64(identity.pbi_start_tvsec);
        if (measured) {
            if (scale.denom) p.seconds = (double(usage.ri_user_time) + double(usage.ri_system_time)) *
                                         scale.numer / scale.denom / 1e9;
            p.taskEnergyNJ=usage.ri_energy_nj;
            if (usage.ri_phys_footprint <= INT64_MAX) p.memory = qint64(usage.ri_phys_footprint);
            if (usage.ri_diskio_bytesread <= INT64_MAX) p.read = qint64(usage.ri_diskio_bytesread);
            if (usage.ri_diskio_byteswritten <= INT64_MAX) p.written = qint64(usage.ri_diskio_byteswritten);
        }
        found.insert(pid,p);
    }
#endif
    for (auto it=found.begin();it!=found.end();++it) it->parent=parents.value(it.key());
#if defined(Q_OS_LINUX)
    // Constrain task I/O to the monitor and already attributed processes.
    // Validate the original process identity again after reading task files.
    int32_t budget = AM_LINUX_IO_TASK_BUDGET;
    std::array<AMLinuxIOCounter, AM_LINUX_IO_PER_PROCESS> scratch;
    auto capture = [&](qint64 pid, Sample &row) {
        const auto data = am_linux_io_tasks(int32_t(pid),int32_t(row.parent),row.born,
            row.name.toUtf8().constData(),&budget,scratch.data(),int32_t(scratch.size()));
        row.taskSample = true;
        row.taskPartial = data.partial != 0;
        row.taskIO = QList<AMLinuxIOCounter>(scratch.begin(),scratch.begin()+data.count);
        row.read = data.read;
        row.written = data.written;
    };
#if defined(AM_STORAGE_PROCESS_PROBE)
    if (found.size()!=fixtures.size()) return {};
    auto selected = found;
#else
    if (self) {
        *self = found.value(me);
        self->processScopeComplete = complete && found.contains(me);
        self->visibleProcesses = found.size();
        if (self->born) capture(me,*self);
    }
    auto selected = attributeProcesses(found,me,children);
#endif
    auto ids = selected.keys();
    std::sort(ids.begin(),ids.end());
    for (auto pid : std::as_const(ids)) capture(pid,selected[pid]);
    return selected;
#else
#if defined(AM_STORAGE_PROCESS_PROBE)
    return found.size()==fixtures.size() ? found : Processes{};
#else
    if (self) {
        *self=found.value(me);
#if defined(Q_OS_WIN) || defined(Q_OS_MACOS)
        self->processScopeComplete=complete && self->born>0;
        // Report only lifetime-checked, same-account candidates and the
        // monitor. Other users' process counts never enter the projection.
        self->visibleProcesses=found.size();
#endif
    }
    return attributeProcesses(found,me,children);
#endif
#endif
}

QJsonObject rates(const Processes &before, const Processes &now, double seconds, int cores)
{
    double cpu = 0;
    qint64 ram = 0, read = 0, write = 0;
    bool memoryOverflow=false;
    int nCpu = 0, nRam = 0, nRead = 0, nWrite = 0, children=0;
    qint64 directWrite=0, childWrite=0;
    int directSamples=0, childSamples=0;
    bool taskIOPartial=false;
    for (auto [pid,p] : now.asKeyValueRange()) {
        const bool child=!p.inherited.isEmpty();
        if (child) ++children;
        if (p.memory >= 0) {
            if (ram>INT64_MAX-p.memory) memoryOverflow=true;
            else ram+=p.memory;
            ++nRam;
        }
        const auto it = before.constFind(pid);
        if (it == before.cend() || !pairedProcess(*it,p,seconds)) {
#if defined(Q_OS_LINUX)
            if (p.taskSample) taskIOPartial = true;
#endif
            continue;
        }
        const auto corePercent = am_process_cpu(it->seconds, p.seconds, seconds);
        if (cores > 0 && corePercent >= 0) { cpu += corePercent; ++nCpu; }
        qint64 reads = am_process_bytes(it->read, p.read);
        qint64 delta = am_process_bytes(it->written, p.written);
#if defined(Q_OS_LINUX)
        if (p.taskSample || it->taskSample) {
            const auto io = am_linux_io_delta(it->taskIO.constData(),int32_t(it->taskIO.size()),
                                               p.taskIO.constData(),int32_t(p.taskIO.size()),0);
            taskIOPartial |= p.taskPartial || it->taskPartial || io.partial != 0;
            reads = io.read;
            delta = io.written;
        }
#endif
        if (reads >= 0) { read += reads; ++nRead; }
        if (delta >= 0) {
            write+=delta; ++nWrite;
            if (child) { childWrite+=delta; ++childSamples; }
            else { directWrite+=delta; ++directSamples; }
        }
    }
    // Sum in the same one-core units as Swift, then normalize once.
    // Adding six separately rounded 100/6 values can falsely trip skew.
    if (nCpu) cpu/=cores;
    QJsonObject result{{"directProcesses",qint64(now.size()-children)},{"linkedProcesses",qint64(now.size())},{"childProcesses",children},
            {"directWriteBps",directSamples ? QJsonValue(directWrite/seconds) : QJsonValue::Null},
            {"childWriteBps",childSamples ? QJsonValue(childWrite/seconds) : QJsonValue::Null},{"cpuSamples",nCpu},{"memorySamples",nRam},
            {"readSamples",nRead},{"writeSamples",nWrite},
            // Preserve the measured sum for history when counters sampled
            // at different instants slightly exceed the display's 100% scale.
            {"cpuPctRaw",nCpu ? QJsonValue(cpu) : QJsonValue::Null},
            {"cpuPct",nCpu ? QJsonValue(qMin(100.0,cpu)) : QJsonValue::Null},
            {"sampleSkew",nCpu ? QJsonValue(am_process_skew(cpu,-1)) : QJsonValue::Null},
            {"memoryBytes",nRam && !memoryOverflow ? QJsonValue(ram) : QJsonValue::Null},
            {"readBps",nRead ? QJsonValue(read / seconds) : QJsonValue::Null},
            {"writeBps",nWrite ? QJsonValue(write / seconds) : QJsonValue::Null}};
    if (taskIOPartial) result["taskIOPartial"] = true;
    return result;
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

HostCounters hostCounters()
{
    HostCounters h;
    // Match the native machine denominator. Thread affinity can limit
    // QThread::idealThreadCount() to only the calling worker's CPUs.
#if defined(Q_OS_WIN)
    const auto online=GetActiveProcessorCount(ALL_PROCESSOR_GROUPS);
#elif defined(Q_OS_LINUX) || defined(Q_OS_MACOS)
    const auto online=sysconf(_SC_NPROCESSORS_ONLN);
#else
    const int online=0;
#endif
    if (online>0 && online<=65536) h.logicalCores=int(online);
#ifdef Q_OS_WIN
    FILETIME idle{},kernel{},user{};
    // On larger systems this API reports just one processor group.
    if (h.logicalCores>0 && h.logicalCores<=64 && GetSystemTimes(&idle,&kernel,&user)) {
        auto ticks=[](FILETIME t) { return double(t.dwHighDateTime)*4294967296.0+t.dwLowDateTime; };
        h.cpuTotal=ticks(kernel)+ticks(user);
        h.cpuBusy=h.cpuTotal-ticks(idle);
    }
    MEMORYSTATUSEX memory{};
    memory.dwLength=sizeof(memory);
    if (GlobalMemoryStatusEx(&memory)) {
        h.physical=qint64(memory.ullTotalPhys);
        h.available=qint64(memory.ullAvailPhys);
    }
    // Raw cumulative bytes from PhysicalDisk, independent of process transfers.
    // Reuse PDH handles on the collector thread. Never require an elevated token.
    struct Disk {
        PDH_HQUERY query=nullptr;
        PDH_HCOUNTER reads=nullptr,writes=nullptr;
        Disk() {
            if (PdhOpenQueryW(nullptr,0,&query)!=ERROR_SUCCESS) return;
            PdhAddEnglishCounterW(query,L"\\PhysicalDisk(_Total)\\Disk Read Bytes/sec",0,&reads);
            PdhAddEnglishCounterW(query,L"\\PhysicalDisk(_Total)\\Disk Write Bytes/sec",0,&writes);
        }
        ~Disk() { if (query) PdhCloseQuery(query); }
    };
    static thread_local Disk disk;
    if (disk.query && PdhCollectQueryData(disk.query)==ERROR_SUCCESS) {
        h.read=am_windows_disk_counter(disk.reads,&h.readStamp);
        h.written=am_windows_disk_counter(disk.writes,&h.writeStamp);
        h.devices="PhysicalDisk";
    }
#elif defined(Q_OS_LINUX)
    QFile cpu("/proc/stat");
    if (cpu.open(QIODevice::ReadOnly)) {
        const auto line=cpu.readLine(1024);
        if (!line.contains('\0')) h.linuxCPU=am_linux_host_ticks(line.constData());
        if (h.linuxCPU.valid) {
            h.cpuBusy=h.linuxCPU.busy;
            h.cpuTotal=h.linuxCPU.total;
        }
    }
    QFile mem("/proc/meminfo");
    const auto kilobytes=[](const QByteArray &line) -> qint64 {
        const auto colon=line.indexOf(':');
        if (colon<0 || line.contains('\0')) return -1;
        return am_linux_meminfo_bytes(line.constData()+colon+1);
    };
    if (mem.open(QIODevice::ReadOnly)) for (auto line : mem.read(16384).split('\n')) {
        if (line.startsWith("MemTotal:")) h.physical=kilobytes(line);
        if (line.startsWith("MemAvailable:")) h.available=kilobytes(line);
    }
    if (h.physical<=0) {
        const auto pages=sysconf(_SC_PHYS_PAGES), size=sysconf(_SC_PAGESIZE);
        if (pages>0 && size>0 && pages<=INT64_MAX/size) h.physical=pages*qint64(size);
    }
    std::array<AMLinuxIOCounter, AM_LINUX_IO_DISKS> scratch;
    const auto sample = am_linux_io_disks(scratch.data(),int32_t(scratch.size()));
    h.diskSample = true;
    h.disks = QList<AMLinuxIOCounter>(scratch.begin(),scratch.begin()+sample.count);
    h.read = sample.read;
    h.written = sample.written;
#if !defined(AM_STORAGE_PROCESS_PROBE)
    if (!TestProfile::active())
        am_linux_service_capture(&h.services,h.disks.constData(),int32_t(h.disks.size()));
#endif
#elif defined(Q_OS_MACOS)
    const auto pages=sysconf(_SC_PHYS_PAGES), size=sysconf(_SC_PAGESIZE);
    if (pages>0 && size>0 && pages<=INT64_MAX/size) h.physical=pages*qint64(size);
    const auto host=mach_host_self();
    // Match MacProbe's host-wide tick basis. Promote before adding the
    // 32-bit counters and leave the sample unknown if Mach cannot read it.
    host_cpu_load_info_data_t cpu{};
    mach_msg_type_number_t cpuCount=HOST_CPU_LOAD_INFO_COUNT;
    if (host_statistics(host,HOST_CPU_LOAD_INFO,reinterpret_cast<host_info_t>(&cpu),&cpuCount)==KERN_SUCCESS &&
        cpuCount==HOST_CPU_LOAD_INFO_COUNT) {
        const auto &ticks=cpu.cpu_ticks;
        h.cpuBusy=double(ticks[CPU_STATE_USER])+ticks[CPU_STATE_SYSTEM]+ticks[CPU_STATE_NICE];
        h.cpuTotal=h.cpuBusy+ticks[CPU_STATE_IDLE];
    }
    vm_statistics64_data_t memory{};
    vm_size_t pageSize=0;
    mach_msg_type_number_t count=HOST_VM_INFO64_COUNT;
    if (host_page_size(host,&pageSize)==KERN_SUCCESS &&
        host_statistics64(host,HOST_VM_INFO64,reinterpret_cast<host_info64_t>(&memory),&count)==KERN_SUCCESS &&
        count==HOST_VM_INFO64_COUNT)
        h.available=am_mac_vm_available(memory.free_count,memory.inactive_count,memory.wire_count,
                                       memory.compressor_page_count,pageSize,h.physical);
    mach_port_deallocate(mach_task_self(),host);
    io_service_t disk=IOServiceGetMatchingService(kIOMainPortDefault,IOBSDNameMatching(kIOMainPortDefault,0,"disk0"));
    if (disk) {
        io_registry_entry_t parent=0;
        if (IORegistryEntryGetParentEntry(disk,kIOServicePlane,&parent)==KERN_SUCCESS) {
            auto stats=IORegistryEntryCreateCFProperty(parent,CFSTR("Statistics"),kCFAllocatorDefault,0);
            if (stats && CFGetTypeID(stats)==CFDictionaryGetTypeID()) {
                auto bytes=[&](CFStringRef key) {
                    auto n=CFDictionaryGetValue(static_cast<CFDictionaryRef>(stats),key);
                    qint64 amount=-1;
                    if (n && CFGetTypeID(n)==CFNumberGetTypeID())
                        CFNumberGetValue(static_cast<CFNumberRef>(n),kCFNumberSInt64Type,&amount);
                    return amount;
                };
                h.read=bytes(CFSTR("Bytes (Read)")); h.written=bytes(CFSTR("Bytes (Write)"));
                uint64_t identity=0;
                if (IORegistryEntryGetRegistryEntryID(parent,&identity)==KERN_SUCCESS && identity)
                    h.devices=QString::number(qulonglong(identity)); // pairing only, never exported
            }
            if (stats) CFRelease(stats);
            IOObjectRelease(parent);
        }
        IOObjectRelease(disk);
    }
#endif
    return h;
}

void attachHost(QJsonObject &out,const HostCounters &old,const HostCounters &h,double seconds)
{
    auto rate=[&](qint64 a,qint64 b)->QJsonValue {
        if (!am_process_seconds(seconds) || h.devices.isEmpty() || h.devices!=old.devices ||
            a<0 || b<a) return QJsonValue::Null;
        return (b-a)/seconds;
    };
    out["sampleSeconds"]=seconds;
    const auto system=
#if defined(Q_OS_LINUX)
        old.linuxCPU.valid || h.linuxCPU.valid ? am_linux_host_percent(old.linuxCPU,h.linuxCPU) :
#endif
        am_host_cpu_percent(old.cpuBusy,old.cpuTotal,h.cpuBusy,h.cpuTotal);
    if (am_process_seconds(seconds) && old.logicalCores==h.logicalCores && system>=0)
        out["systemCPUPercent"]=system;
    else out.remove("systemCPUPercent");
    if (out.value("cpuPctRaw").isDouble())
        out["sampleSkew"]=am_process_skew(out.value("cpuPctRaw").toDouble(),out.value("systemCPUPercent").toDouble(-1));
    out["diskReadBps"]=rate(old.read,h.read);
    out["diskWriteBps"]=rate(old.written,h.written);
#if defined(Q_OS_WIN)
    if (h.devices=="PhysicalDisk") {
        if (!am_windows_disk_advanced(old.readStamp,h.readStamp)) out["diskReadBps"]=QJsonValue::Null;
        if (!am_windows_disk_advanced(old.writeStamp,h.writeStamp)) out["diskWriteBps"]=QJsonValue::Null;
    }
#elif defined(Q_OS_LINUX)
    std::array<AMLinuxServiceMetric, AM_LINUX_SERVICE_COUNT> metrics{};
    const int32_t count=am_linux_service_metrics(&old.services,&h.services,seconds,metrics.data(),
                                                int32_t(metrics.size()));
    if (count>=0) {
        QJsonArray services;
        for (int32_t i=0;i<count;++i) {
            const auto &metric=metrics[size_t(i)];
            QJsonObject row{{"id",QString::fromLatin1(am_linux_service_name(metric.index))}};
            if (metric.cpu>=0 && old.logicalCores==h.logicalCores) row["cpu"]=metric.cpu;
            if (metric.memory>=0) row["memory"]=qint64(metric.memory);
            if (metric.read>=0) row["read"]=qint64(metric.read);
            if (metric.written>=0) row["written"]=qint64(metric.written);
            services.append(row);
        }
        out["serviceMetrics"]=services;
    } else out.remove("serviceMetrics");
    if (old.diskSample || h.diskSample) {
        const auto disk = am_linux_io_delta(old.disks.constData(),int32_t(old.disks.size()),
                                             h.disks.constData(),int32_t(h.disks.size()),1);
        if (disk.count > 0 && am_process_seconds(seconds)) {
            out["diskReadBps"] = disk.read/seconds;
            out["diskWriteBps"] = disk.written/seconds;
        }
    }
#endif
    if (h.physical>0) out["physicalBytes"]=h.physical;
    else out.remove("physicalBytes");
    if (h.available>=0 && (h.physical<=0 || h.available<=h.physical)) out["availableBytes"]=h.available;
    else out.remove("availableBytes");
#if defined(Q_OS_WIN)
    out["ioSource"]="Windows process transfers (file, network and device)";
    out["diskSource"]="Windows PhysicalDisk total";
#elif defined(Q_OS_LINUX)
    out["ioSource"]="Linux paired task storage counters";
    out["diskSource"]="Linux whole block devices";
#else
    out["ioSource"]="macOS process storage counters";
    out["diskSource"]="macOS disk0";
#endif
}

QString byteLabel(const QJsonValue &value,bool rate)
{
    if (!value.isDouble() || value.toDouble()<0) return "—";
    const QStringList units{"B","KB","MB","GB","TB","PB"};
    int unit=0;
    double amount=value.toDouble();
    while (amount>=1000 && unit+1<units.size()) { amount/=1000; ++unit; }
    return QString::number(amount,'f',!unit ? 0 : amount>=100 ? 1 : 2)+" "+units[unit]+(rate ? "/s" : "");
}
