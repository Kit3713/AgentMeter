#include "meter.h"
#if defined(Q_OS_WIN)
#include <qt_windows.h>
#include <tlhelp32.h>
#include <psapi.h>
#include <pdh.h>
#include <pdhmsg.h>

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
#include <IOKit/IOKitLib.h>
#include <CoreFoundation/CFNumber.h>
#include <mach/mach_time.h>
#include <unistd.h>
#endif

// Only named executables. A generic shell, Python or Node is never evidence.
static bool match(QString name)
{
    return am_client(name.toUtf8().constData()).provider != nullptr;
}

// Keep only proven same-account ancestry. A recognized nested runner owns its
// own work. Generic tools never become additional agents.
Processes attributeProcesses(const Processes &all,qint64 monitor,bool children)
{
    Processes result;
    for (auto [pid,p] : all.asKeyValueRange()) {
        const bool direct=match(p.name);
        if (!direct && !children) continue;
        Sample row=p;
        bool blocked=false;
        auto cursor=all.constFind(pid);
        int wrappers=0;
        for (int depth=0;depth<=48;++depth) {
            auto lower=cursor->name.toLower();
            if (lower.endsWith(".exe")) lower.chop(4);
            if (cursor.key()==monitor || lower=="agentmeter" || lower=="agentmeterdesktop") {
                blocked=true; break;
            }
            if (depth && !row.parentAI) {
                auto origin=am_client(cursor->name.toUtf8().constData()).provider;
                if (origin) {
                    row.parentAI=cursor.key();
                    if (!direct) row.inherited=QString::fromUtf8(origin);
                    else if (am_runner(p.name.toUtf8().constData())) {
                        auto tool=QString::fromUtf8(am_client(p.name.toUtf8().constData()).provider);
                        if (nestedRunner(QString::fromUtf8(origin),tool,depth-1-wrappers)) row.launchedBy=QString::fromUtf8(origin);
                    }
                }
            }
            if (depth && am_launch_wrapper(cursor->name.toUtf8().constData())) ++wrappers;
            const auto parent=all.constFind(cursor->parent);
            if (parent==all.cend() || !parent->born || parent->born>cursor->born) break;
            if (parent.key()==pid || parent.key()==cursor.key() || depth==48) { blocked=true; break; }
            cursor=parent;
        }
        if (!blocked && (direct || row.parentAI)) result.insert(pid,row);
    }
    return result;
}

Processes processes(Sample *self,bool children)
{
    Processes found;
    const auto me=QCoreApplication::applicationPid();
    QHash<qint64,qint64> parents;
    QHash<qint64,QString> names;
    auto candidate=[&](qint64 pid) {
        if (pid==me) return true;
        for (int i=0;i<49 && pid>0;++i) {
            if (match(names.value(pid))) return true;
            pid=parents.value(pid);
        }
        return false;
    };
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
            names[info.th32ProcessID]=name;
        } while (Process32NextW(list,&info));
        for (auto [pid,name] : names.asKeyValueRange()) {
            if (!candidate(pid)) continue;
            auto handle = OpenProcess(PROCESS_QUERY_LIMITED_INFORMATION,FALSE,DWORD(pid));
            if (!handle) continue;
            if (ownerSid(handle)!=owner) { CloseHandle(handle); continue; }
            FILETIME start,exit,kernel,user;
            if (GetProcessTimes(handle,&start,&exit,&kernel,&user)) {
                auto ticks = [](FILETIME t){ return (quint64(t.dwHighDateTime)<<32) | t.dwLowDateTime; };
                Sample p{name,ticks(start),(ticks(kernel)+ticks(user))/1e7};
                p.started=qint64(p.born/10000000)-11644473600LL;
                PROCESS_MEMORY_COUNTERS memory{};
                if (GetProcessMemoryInfo(handle,&memory,sizeof(memory)))
                    p.memory = qint64(memory.WorkingSetSize);
                IO_COUNTERS io{};
                if (GetProcessIoCounters(handle,&io)) {
                    p.read = qint64(io.ReadTransferCount);
                    p.written = qint64(io.WriteTransferCount);
                }
                found.insert(pid,p);
            }
            CloseHandle(handle);
        }
    }
    CloseHandle(list);
#elif defined(Q_OS_LINUX)
    const auto ticks = sysconf(_SC_CLK_TCK), page = sysconf(_SC_PAGESIZE);
    if (ticks <= 0 || page <= 0) return found;
    qint64 boot=0;
    QFile kernel("/proc/stat");
    if (kernel.open(QIODevice::ReadOnly)) {
        const auto entries=kernel.read(4*1024*1024).split('\n');
        for (const auto &line : entries) if (line.startsWith("btime ")) boot=line.mid(6).toLongLong();
    }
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
        names[id.toLongLong()]=name;
        found.insert(id.toLongLong(),{name,fields[19].toULongLong(),(fields[11].toDouble()+fields[12].toDouble())/ticks,
                 fields[21].toLongLong()*page});
    }
    for (auto it=found.begin();it!=found.end();++it) {
        if (!candidate(it.key())) continue;
        auto &p=it.value();
        if (boot>0) p.started=boot+qint64(p.born/quint64(ticks));
        const auto base="/proc/"+QString::number(it.key());
        QFile io(base + "/io");
        if (io.open(QIODevice::ReadOnly)) {
            for (const auto &line : io.read(2048).split('\n')) {
                if (line.startsWith("read_bytes:")) p.read = line.mid(11).trimmed().toLongLong();
                if (line.startsWith("write_bytes:")) p.written = line.mid(12).trimmed().toLongLong();
            }
        }
        // A process may exit between opening stat and io.
        QFile check(base+"/stat");
        if (!check.open(QIODevice::ReadOnly)) { p.read=p.written=-1; continue; }
        auto stat=check.read(4096);
        if (stat.mid(stat.lastIndexOf(')')+2).split(' ').value(19).toULongLong()!=p.born)
            p.read=p.written=-1;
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

        const auto name = QString::fromUtf8(info.pbi_name[0] ? info.pbi_name : info.pbi_comm);
        names[pid]=name;
    }
    for (auto [pid,name] : names.asKeyValueRange()) {
        if (!candidate(pid)) continue;
        rusage_info_v2 usage{};
        if (proc_pid_rusage(pid,RUSAGE_INFO_V2,reinterpret_cast<rusage_info_t*>(&usage))) continue;
        proc_bsdinfo identity{};
        if (proc_pidinfo(pid,PROC_PIDTBSDINFO,0,&identity,sizeof(identity)) != sizeof(identity) ||
            identity.pbi_uid != geteuid()) continue;
        found.insert(pid,{name,identity.pbi_start_tvsec*1000000+identity.pbi_start_tvusec,
            (usage.ri_user_time + usage.ri_system_time)*double(scale.numer)/scale.denom/1e9,
            qint64(usage.ri_phys_footprint),qint64(usage.ri_diskio_bytesread),qint64(usage.ri_diskio_byteswritten)});
        found[pid].started=qint64(identity.pbi_start_tvsec);
    }
#endif
    for (auto it=found.begin();it!=found.end();++it) it->parent=parents.value(it.key());
    if (self) *self=found.value(me);
    return attributeProcesses(found,me,children);
}

QJsonObject rates(const Processes &before, const Processes &now, double seconds, int cores)
{
    double cpu = 0;
    qint64 ram = 0, read = 0, write = 0;
    int nCpu = 0, nRam = 0, nRead = 0, nWrite = 0, children=0;
    qint64 directWrite=0, childWrite=0;
    int directSamples=0, childSamples=0;
    for (auto [pid,p] : now.asKeyValueRange()) {
        const bool child=!p.inherited.isEmpty();
        if (child) ++children;
        if (p.memory >= 0) { ram += p.memory; ++nRam; }
        const auto it = before.constFind(pid);
        if (it == before.cend() || it->born != p.born || it->name != p.name || it->inherited!=p.inherited || (child && it->parentAI!=p.parentAI)
            || seconds < 0.1 || seconds > 95) continue;
        if (cores > 0 && it->seconds >= 0 && p.seconds >= it->seconds) {
            cpu += (p.seconds - it->seconds) * 100 / seconds / cores;
            ++nCpu;
        }
        if (it->read >= 0 && p.read >= it->read) { read += p.read - it->read; ++nRead; }
        if (it->written >= 0 && p.written >= it->written) {
            auto delta=p.written-it->written;
            write+=delta; ++nWrite;
            if (child) { childWrite+=delta; ++childSamples; }
            else { directWrite+=delta; ++directSamples; }
        }
    }
    return {{"directProcesses",qint64(now.size()-children)},{"linkedProcesses",qint64(now.size())},{"childProcesses",children},
            {"directWriteBps",directSamples ? QJsonValue(directWrite/seconds) : QJsonValue::Null},
            {"childWriteBps",childSamples ? QJsonValue(childWrite/seconds) : QJsonValue::Null},{"cpuSamples",nCpu},{"memorySamples",nRam},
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

HostCounters hostCounters()
{
    HostCounters h;
#ifdef Q_OS_WIN
    FILETIME idle{},kernel{},user{};
    if (GetSystemTimes(&idle,&kernel,&user)) {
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
        qint64 raw(PDH_HCOUNTER counter) {
            PDH_RAW_COUNTER value{};
            if (!counter || PdhGetRawCounterValue(counter,nullptr,&value)!=ERROR_SUCCESS ||
                (value.CStatus!=PDH_CSTATUS_VALID_DATA && value.CStatus!=PDH_CSTATUS_NEW_DATA)) return -1;
            return value.FirstValue;
        }
    };
    static thread_local Disk disk;
    if (disk.query && PdhCollectQueryData(disk.query)==ERROR_SUCCESS) {
        h.read=disk.raw(disk.reads);
        h.written=disk.raw(disk.writes);
        h.devices="PhysicalDisk";
    }
#elif defined(Q_OS_LINUX)
    QFile cpu("/proc/stat");
    if (cpu.open(QIODevice::ReadOnly)) {
        auto fields=cpu.readLine(1024).simplified().split(' ');
        if (fields.size()>=9 && fields[0]=="cpu") {
            double total=0,idle=0;
            for (int i=1;i<=8;++i) {
                bool ok=false;
                double ticks=double(fields[i].toULongLong(&ok));
                if (!ok) { total=0; break; }
                total+=ticks;
                if (i==4 || i==5) idle+=ticks;
            }
            if (total>0) { h.cpuBusy=total-idle; h.cpuTotal=total; }
        }
    }
    QFile mem("/proc/meminfo");
    if (mem.open(QIODevice::ReadOnly)) for (auto line : mem.read(16384).split('\n')) {
        if (line.startsWith("MemTotal:")) h.physical=line.simplified().split(' ').value(1).toLongLong()*1024;
        if (line.startsWith("MemAvailable:")) h.available=line.simplified().split(' ').value(1).toLongLong()*1024;
    }
    // Select whole, device-backed disks. Do not sum partitions, loop devices,
    // device-mapper volumes or software RAID on top of their backing devices.
    const QDir block("/sys/block");
    for (const auto &dev : block.entryList(QDir::Dirs|QDir::NoDotAndDotDot,QDir::Name)) {
        if (!QFileInfo::exists(block.filePath(dev+"/device")) || dev.startsWith("sr")) continue;
        QFile stat(block.filePath(dev+"/stat"));
        if (!stat.open(QIODevice::ReadOnly)) continue;
        const auto fields=stat.read(1024).simplified().split(' ');
        bool r=false,w=false;
        auto reads=fields.value(2).toLongLong(&r), writes=fields.value(6).toLongLong(&w);
        if (!r || !w || reads<0 || writes<0 || reads>(LLONG_MAX-qMax<qint64>(0,h.read))/512 ||
            writes>(LLONG_MAX-qMax<qint64>(0,h.written))/512) continue;
        h.devices+=dev+" ";
        h.read=qMax<qint64>(0,h.read)+reads*512;
        h.written=qMax<qint64>(0,h.written)+writes*512;
    }
#elif defined(Q_OS_MACOS)
    h.physical=sysconf(_SC_PHYS_PAGES)*qint64(sysconf(_SC_PAGESIZE));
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
                h.devices="disk0";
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
        if (seconds<0.1 || seconds>95 || h.devices.isEmpty() || h.devices!=old.devices ||
            a<0 || b<a) return QJsonValue::Null;
        return (b-a)/seconds;
    };
    out["sampleSeconds"]=seconds;
    if (seconds>=0.1 && seconds<=95 && old.cpuBusy>=0 && h.cpuBusy>=old.cpuBusy && h.cpuTotal>old.cpuTotal)
        out["systemCPUPercent"]=qMin(100.,100*(h.cpuBusy-old.cpuBusy)/(h.cpuTotal-old.cpuTotal));
    else out.remove("systemCPUPercent");
    out["diskReadBps"]=rate(old.read,h.read);
    out["diskWriteBps"]=rate(old.written,h.written);
    if (h.physical>0) out["physicalBytes"]=h.physical;
    if (h.available>=0) out["availableBytes"]=h.available;
#if defined(Q_OS_WIN)
    out["ioSource"]="Windows process transfers (file, network and device)";
    out["diskSource"]="Windows PhysicalDisk total";
#elif defined(Q_OS_LINUX)
    out["ioSource"]="Linux process storage counters";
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
