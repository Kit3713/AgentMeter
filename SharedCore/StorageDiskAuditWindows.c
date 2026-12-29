#include "StorageDiskAudit.h"

#ifndef _WIN32
int32_t am_disk_audit_run(int32_t seconds, int32_t foregroundCLI,
                          AMDiskAuditCancelled cancelled, AMDiskAuditTotals *totals) {
    (void)seconds; (void)foregroundCLI; (void)cancelled; (void)totals;
    return AM_DISK_AUDIT_UNAVAILABLE;
}
int32_t am_disk_audit_run_ranked(int32_t seconds, int32_t foregroundCLI,
    AMDiskAuditCancelled cancelled, AMDiskAuditTotals *totals,
    AMDiskAuditWriterSink sink, void *context) {
    (void)sink; (void)context;
    return am_disk_audit_run(seconds,foregroundCLI,cancelled,totals);
}
int32_t am_disk_audit_cancel(void) { return 0; }
#else
#ifndef _WIN32_WINNT
#define _WIN32_WINNT 0x0A00
#endif
#define WIN32_LEAN_AND_MEAN
#include <windows.h>
#include <evntrace.h>
#include <evntcons.h>
#include <tlhelp32.h>
#include <stdlib.h>
#include "AgentMeterCore.h"
#include "ProcessOwner.h"
#include "WindowsDiskCounter.h"

// A separate, fixed-name session. If that name is taken, return busy without
// opening, changing or stopping the existing session. All control operations
// use the handle returned by our successful StartTraceW call.
static WCHAR auditName[] = L"AgentMeter.DiskAudit";
static const GUID auditGuid = {0x5c594b68,0xc66d,0x4f6c,{0x8b,0x02,0x27,0x0e,0x95,0xd6,0x51,0x94}};
static const GUID diskGuid = {0x3d6fa8d4,0xfe05,0x11d0,{0x9d,0xda,0x00,0xc0,0x4f,0xd7,0xba,0x7c}};

enum { idle = 0, running, cancelling };
static volatile LONG auditState;

int32_t am_disk_audit_cancel(void) {
    return InterlockedCompareExchange(&auditState,cancelling,running) != idle;
}

static int cancelled(AMDiskAuditCancelled check) {
    return InterlockedCompareExchange(&auditState,idle,idle) == cancelling || (check && check());
}

static BOOL WINAPI on_console(DWORD kind) {
    if (!am_disk_audit_cancel()) return FALSE;
    if (kind == CTRL_C_EVENT || kind == CTRL_BREAK_EVENT) return TRUE;
    // Console closure gives the application a short cleanup window.
    for (int i = 0; i < 350 && InterlockedCompareExchange(&auditState,idle,idle) != idle; ++i)
        Sleep(10);
    return TRUE;
}

static int status_for(ULONG error) {
    switch (error) {
        case ERROR_ACCESS_DENIED:
        case ERROR_PRIVILEGE_NOT_HELD: return AM_DISK_AUDIT_DENIED;
        case ERROR_ALREADY_EXISTS:
        case ERROR_NO_SYSTEM_RESOURCES: return AM_DISK_AUDIT_BUSY;
        case ERROR_NOT_SUPPORTED:
        case ERROR_CALL_NOT_IMPLEMENTED: return AM_DISK_AUDIT_UNAVAILABLE;
        default: return AM_DISK_AUDIT_ERROR;
    }
}

enum { maxProcesses = AM_DISK_AUDIT_MAX_PROCESSES, maxInspectedThreads = 131072 };
typedef struct {
    DWORD tid;
    int32_t process;
    HANDLE thread;
    int survived;
} Target;
typedef struct {
    AMProcessNode nodes[maxProcesses];
    HANDLE processes[maxProcesses];
    uint8_t survived[maxProcesses];
    int32_t owners[maxProcesses];
    char names[maxProcesses][97];
    AMDiskAuditCount counts[maxProcesses];
    Target threads[AM_DISK_AUDIT_MAX_THREADS];
    int32_t count, targets, incomplete;
} Inventory;

static void release_inventory(Inventory *list) {
    if (!list) return;
    for (int i = 0; i < list->targets; ++i) CloseHandle(list->threads[i].thread);
    for (int i = 0; i < list->count; ++i)
        if (list->processes[i]) CloseHandle(list->processes[i]);
    SecureZeroMemory(list,sizeof *list);
    free(list);
}

static int by_pid(const void *left, const void *right) {
    int64_t a = ((const AMProcessNode *)left)->pid;
    int64_t b = ((const AMProcessNode *)right)->pid;
    return (a > b) - (a < b);
}

static int32_t process_index(const Inventory *list, DWORD pid) {
    if (!pid) return -1;
    AMProcessNode key = {.pid = pid};
    const AMProcessNode *match = bsearch(&key,list->nodes,(size_t)list->count,sizeof key,by_pid);
    return match ? (int32_t)(match - list->nodes) : -1;
}

static uint64_t ticks(FILETIME time) {
    return ((uint64_t)time.dwHighDateTime << 32) | time.dwLowDateTime;
}

static int alive(HANDLE handle) {
    return handle && WaitForSingleObject(handle,0) == WAIT_TIMEOUT;
}

// No command lines or paths. Reduce executable basenames to the shared
// provider catalog, then use its normal process-tree and exclusion rules.
// The first pass admits only potential targets for ownership and birth
// checks. The second pass uses real lifetime data and current-user SIDs.
static int inventory(Inventory *list, AMDiskAuditCancelled check, int ranked) {
    AMProcessOwner mine;
    if (!am_process_owner(GetCurrentProcess(),&mine)) return AM_DISK_AUDIT_DENIED;
    const DWORD self = GetCurrentProcessId();
    const ULONGLONG started = GetTickCount64();
    FILETIME before;
    GetSystemTimeAsFileTime(&before);
    HANDLE snapshot = CreateToolhelp32Snapshot(TH32CS_SNAPPROCESS | TH32CS_SNAPTHREAD,0);
    if (snapshot == INVALID_HANDLE_VALUE) return status_for(GetLastError());
    int status = AM_DISK_AUDIT_ERROR;
    PROCESSENTRY32W process = {.dwSize = sizeof process};
    if (!Process32FirstW(snapshot,&process)) goto done;
    do {
        if (!process.th32ProcessID) continue;
        if (list->count == maxProcesses || process.th32ParentProcessID > INT32_MAX) goto done;
        char name[64];
        if (!WideCharToMultiByte(CP_UTF8,WC_ERR_INVALID_CHARS,process.szExeFile,-1,
                                  name,sizeof name,NULL,NULL)) name[0] = 0;
        list->nodes[list->count++] = am_process_node(process.th32ProcessID,
            (int32_t)process.th32ParentProcessID,1,name,false);
    } while (Process32NextW(snapshot,&process));
    if (GetLastError() != ERROR_NO_MORE_FILES) goto done;
    qsort(list->nodes,(size_t)list->count,sizeof list->nodes[0],by_pid);
    for (int i = 0; i < list->count; ++i) {
        AMProcessNode *node = &list->nodes[i];
        if (i && list->nodes[i-1].pid == node->pid) goto done;
        node->parent = process_index(list,(DWORD)node->parent);
    }
    for (int i = 0; i < list->count; ++i)
        list->owners[i] = am_process_route(list->nodes,(size_t)list->count,i,self,true).owner;
    for (int i = 0; i < list->count; ++i) {
        AMProcessNode *node = &list->nodes[i];
        node->born = 0;
        if (list->owners[i] < 0) continue;
        if (cancelled(check) || GetTickCount64() - started > 3000) goto done;
        HANDLE handle = OpenProcess(PROCESS_QUERY_LIMITED_INFORMATION | SYNCHRONIZE,FALSE,(DWORD)node->pid);
        FILETIME birth, end, kernel, user;
        if (handle && am_process_owned_by(handle,&mine) &&
            GetProcessTimes(handle,&birth,&end,&kernel,&user) && ticks(birth) &&
            ticks(birth) <= ticks(before) && alive(handle)) {
            node->born = ticks(birth);
            list->processes[i] = handle;
        } else {
            if (handle) CloseHandle(handle);
            list->incomplete = 1;
        }
    }
    for (int i = 0; i < list->count; ++i)
        list->owners[i] = list->processes[i] ?
            am_process_route(list->nodes,(size_t)list->count,i,self,true).owner : -1;

    // Revisit the SAME immutable snapshot. Copy only basenames belonging to
    // this account's verified AI tree. Never query paths or retain unowned
    // executables. Missing or oversized labels simply omit the ranking row.
    process.dwSize = sizeof process;
    if (ranked && Process32FirstW(snapshot,&process)) {
        do {
            int32_t i = process_index(list,process.th32ProcessID);
            if (i < 0 || list->owners[i] < 0 || wcspbrk(process.szExeFile,L"\\/:")) continue;
            if (!WideCharToMultiByte(CP_UTF8,WC_ERR_INVALID_CHARS,process.szExeFile,-1,
                                      list->names[i],sizeof list->names[i],NULL,NULL))
                list->names[i][0] = 0;
        } while (Process32NextW(snapshot,&process));
    }

    THREADENTRY32 entry = {.dwSize = sizeof entry};
    if (!Thread32First(snapshot,&entry)) goto done;
    int inspected = 0;
    do {
        if (++inspected > maxInspectedThreads) { list->incomplete = 1; break; }
        int32_t i = process_index(list,entry.th32OwnerProcessID);
        if (i < 0 || list->owners[i] < 0) continue;
        if (list->targets == AM_DISK_AUDIT_MAX_THREADS) { list->incomplete = 1; break; }
        if (cancelled(check) || GetTickCount64() - started > 3000) goto done;
        HANDLE thread = OpenThread(THREAD_QUERY_LIMITED_INFORMATION | SYNCHRONIZE,FALSE,entry.th32ThreadID);
        FILETIME birth, end, kernel, user;
        if (thread && GetProcessIdOfThread(thread) == entry.th32OwnerProcessID &&
            GetThreadTimes(thread,&birth,&end,&kernel,&user) && ticks(birth) &&
            ticks(birth) >= list->nodes[i].born && ticks(birth) <= ticks(before) && alive(thread)) {
            list->threads[list->targets++] = (Target){entry.th32ThreadID,i,thread,0};
        } else {
            if (thread) CloseHandle(thread);
            list->incomplete = 1;
        }
    } while (Thread32Next(snapshot,&entry));
    if (GetLastError() != ERROR_NO_MORE_FILES) list->incomplete = 1;
    status = list->targets ? AM_DISK_AUDIT_REPORTED : AM_DISK_AUDIT_NO_TARGETS;
done:
    CloseHandle(snapshot);
    SecureZeroMemory(&mine,sizeof mine);
    return status;
}

// Capture liveness at the end of the measured interval. ProcessTrace can
// take seconds to drain. A compiler exiting during that drain is eligible
// if its original thread and entire chain survived the measured interval.
// Only this controller thread accesses the inventory. The consumer still
// owns the event reducer until its worker has completed.
static void finish_inventory(Inventory *list) {
    for (int i = 0; i < list->count; ++i)
        list->survived[i] = (uint8_t)alive(list->processes[i]);
    for (int i = 0; i < list->targets; ++i)
        list->threads[i].survived = alive(list->threads[i].thread);
}

// Verify the same chain for totals and ranking rows. Missing intermediates
// are never replaced with guessed or shortened chains.
static int chain_for(const Inventory *list, int index, const char **chain) {
    if (index < 0 || index >= list->count) return 0;
    int owner = list->owners[index];
    for (int depth = 0; depth <= AM_PROCESS_MAX_ANCESTORS; ++depth) {
        if (index < 0 || index >= list->count || !list->survived[index] ||
            !list->nodes[index].born || list->owners[index] != owner) return 0;
        if (chain) {
            if (!list->names[index][0] || strpbrk(list->names[index],"\\/:")) return 0;
            chain[depth] = list->names[index];
        }
        if (index == owner) {
            if (!list->nodes[index].provider) return 0;
            if (chain) for (int i = 0; i < (depth+1)/2; ++i) {
                const char *swap = chain[i];
                chain[i] = chain[depth-i];
                chain[depth-i] = swap;
            }
            return depth+1;
        }
        int parent = list->nodes[index].parent;
        if (parent < 0 || parent >= list->count || list->nodes[parent].born > list->nodes[index].born)
            return 0;
        index = parent;
    }
    return 0;
}

static void emit_writers(const Inventory *list, AMDiskAuditWriterSink sink, void *context) {
    if (!sink) return;
    for (int i = 0; i < list->count; ++i) {
        const AMDiskAuditCount *value = &list->counts[i];
        if (value->bytes <= 0 || value->completed <= 0) continue;
        const char *chain[AM_PROCESS_MAX_ANCESTORS+1];
        int depth = chain_for(list,i,chain);
        if (!depth) continue;
        int owner = list->owners[i];
        sink(context,list->nodes[owner].provider,chain,depth,
             owner == i ? AM_DISK_DIRECT : AM_DISK_CHILD,value->bytes,value->completed);
    }
}

typedef struct {
    EVENT_TRACE_PROPERTIES settings;
    WCHAR logger[128];
    WCHAR unusedFile[1025];
} TraceProperties;

typedef struct {
    EVENT_TRACE_LOGFILEW log;
    TRACEHANDLE consumer;
    AMDiskAuditTracker *tracker;
    volatile LONG refs, abort;
} Reader;

// The consumer retains its own reference through ProcessTrace. A slow OS
// teardown cannot access the caller's stack after a timeout or cancellation.
static void release_reader(Reader *reader) {
    if (InterlockedDecrement(&reader->refs) != 0) return;
    am_disk_audit_finish(reader->tracker,(AMDiskAuditQuality){0},NULL);
    SecureZeroMemory(reader,sizeof *reader);
    free(reader);
}

static ULONG WINAPI keep_reading(PEVENT_TRACE_LOGFILEW log) {
    Reader *reader = (Reader *)log->Context;
    return reader && !InterlockedCompareExchange(&reader->abort,0,0);
}

static VOID WINAPI on_record(PEVENT_RECORD record) {
    Reader *reader = (Reader *)record->UserContext;
    const EVENT_HEADER *header = &record->EventHeader;
    const uint32_t opcode = header->EventDescriptor.Opcode;
    if (!reader || (opcode != AM_DISK_WRITE && opcode != AM_DISK_WRITE_INIT) ||
        memcmp(&header->ProviderId,&diskGuid,sizeof diskGuid)) return;
    ULONG flags = header->Flags & (EVENT_HEADER_FLAG_32_BIT_HEADER | EVENT_HEADER_FLAG_64_BIT_HEADER);
    uint32_t width = flags == EVENT_HEADER_FLAG_64_BIT_HEADER ? 8 :
                     flags == EVENT_HEADER_FLAG_32_BIT_HEADER ? 4 :
                     flags == 0 ? reader->log.LogfileHeader.PointerSize : 0;
    if (!(header->Flags & EVENT_HEADER_FLAG_CLASSIC_HEADER)) width = 0;
    am_disk_audit_payload(reader->tracker,(uint64_t)header->TimeStamp.QuadPart,opcode,
                          header->EventDescriptor.Version,width,
                          (const uint8_t *)record->UserData,record->UserDataLength);
}

static DWORD WINAPI read_events(void *data) {
    Reader *reader = data;
    TRACEHANDLE consumer = reader->consumer;
    ULONG result = ProcessTrace(&consumer,1,NULL,NULL);
    release_reader(reader);
    return result;
}

static int64_t physical_bytes(PDH_HQUERY query, PDH_HCOUNTER counter, uint64_t *stamp) {
    if (!query || !counter || PdhCollectQueryData(query) != ERROR_SUCCESS) return -1;
    return am_windows_disk_counter(counter,stamp);
}

// QPC bounds and raw ETW timestamps describe exactly the same [start,end)
// window. Ignore setup/stop events. Discard interrupted or suspended windows.
static int sample(Reader *reader, Inventory *list, int32_t seconds, AMDiskAuditCancelled check,
                  HANDLE *worker) {
    reader->log.LoggerName = auditName;
    reader->log.ProcessTraceMode = PROCESS_TRACE_MODE_REAL_TIME | PROCESS_TRACE_MODE_EVENT_RECORD |
                                   PROCESS_TRACE_MODE_RAW_TIMESTAMP;
    reader->log.EventRecordCallback = on_record;
    reader->log.BufferCallback = keep_reading;
    reader->log.Context = reader;
    reader->consumer = OpenTraceW(&reader->log);
    if (reader->consumer == INVALID_PROCESSTRACE_HANDLE) return status_for(GetLastError());
    LARGE_INTEGER frequency, begin, now;
    if (!QueryPerformanceFrequency(&frequency) || frequency.QuadPart < 1 ||
        !QueryPerformanceCounter(&begin) || begin.QuadPart <= 0 ||
        frequency.QuadPart > (INT64_MAX - begin.QuadPart) / seconds) return AM_DISK_AUDIT_ERROR;
    const int64_t end = begin.QuadPart + seconds * frequency.QuadPart;
    const ULONGLONG wall = GetTickCount64();
    reader->tracker = am_disk_audit_begin((uint64_t)begin.QuadPart,(uint64_t)end);
    if (!reader->tracker) return AM_DISK_AUDIT_ERROR;
    int targets = 0;
    for (int i = 0; i < list->targets; ++i) {
        Target *target = &list->threads[i];
        int role = list->owners[target->process] == target->process ? AM_DISK_DIRECT : AM_DISK_CHILD;
        targets += am_disk_audit_target(reader->tracker,target->tid,role);
    }
    if (!targets) return AM_DISK_AUDIT_ERROR;
    if (cancelled(check)) return AM_DISK_AUDIT_CANCELLED;
    InterlockedIncrement(&reader->refs);
    *worker = CreateThread(NULL,0,read_events,reader,0,NULL);
    if (!*worker) { release_reader(reader); return AM_DISK_AUDIT_ERROR; }
    for (;;) {
        if (cancelled(check)) return AM_DISK_AUDIT_CANCELLED;
        if (!QueryPerformanceCounter(&now) || now.QuadPart < begin.QuadPart ||
            GetTickCount64() - wall > (ULONGLONG)seconds * 1000 + 500) return AM_DISK_AUDIT_ERROR;
        if (now.QuadPart >= end) return now.QuadPart - end <= frequency.QuadPart / 2 ?
            AM_DISK_AUDIT_REPORTED : AM_DISK_AUDIT_ERROR;
        if (WaitForSingleObject(*worker,20) != WAIT_TIMEOUT) return AM_DISK_AUDIT_ERROR;
    }
}

static int capture(Reader *reader, Inventory *list, int32_t seconds,
                   AMDiskAuditCancelled check, AMDiskAuditTotals *totals) {
    PDH_HQUERY query = NULL;
    PDH_HCOUNTER counter = NULL;
    if (PdhOpenQueryW(NULL,0,&query) == ERROR_SUCCESS &&
        PdhAddEnglishCounterW(query,L"\\PhysicalDisk(_Total)\\Disk Write Bytes/sec",
                              0,&counter) != ERROR_SUCCESS) counter = NULL;
    uint64_t firstStamp = 0, lastStamp = 0;
    int64_t before = physical_bytes(query,counter,&firstStamp), after = -1;
    TraceProperties properties = {0};
    EVENT_TRACE_PROPERTIES *config = &properties.settings;
    config->Wnode.BufferSize = sizeof properties;
    config->Wnode.Guid = auditGuid;
    config->Wnode.Flags = WNODE_FLAG_TRACED_GUID;
    config->Wnode.ClientContext = 1; // QPC
    config->BufferSize = 32; // KiB per ETW buffer
    config->MinimumBuffers = 4;
    config->MaximumBuffers = 64;
    config->FlushTimer = 1;
    config->LogFileMode = EVENT_TRACE_SYSTEM_LOGGER_MODE | EVENT_TRACE_REAL_TIME_MODE |
        EVENT_TRACE_INDEPENDENT_SESSION_MODE | EVENT_TRACE_STOP_ON_HYBRID_SHUTDOWN |
        EVENT_TRACE_NO_PER_PROCESSOR_BUFFERING;
    config->EnableFlags = EVENT_TRACE_FLAG_NO_SYSCONFIG | EVENT_TRACE_FLAG_DISK_IO |
                          EVENT_TRACE_FLAG_DISK_IO_INIT;
    config->LoggerNameOffset = offsetof(TraceProperties,logger);
    // LogFileNameOffset stays zero. No file I/O names, stacks or process events.
    TRACEHANDLE controller = 0;
    int status = AM_DISK_AUDIT_CANCELLED;
    if (!cancelled(check)) {
        ULONG started = StartTraceW(&controller,auditName,config);
        if (started != ERROR_SUCCESS) status = status_for(started);
        else {
            HANDLE worker = NULL;
            status = sample(reader,list,seconds,check,&worker);
            if (status == AM_DISK_AUDIT_REPORTED) finish_inventory(list);
            // The only path after a successful StartTrace. Close this exact
            // controller handle even if consumer startup or sampling failed.
            config->Wnode.Flags = WNODE_FLAG_TRACED_GUID;
            config->LogFileNameOffset = 0;
            ULONG stopped = ControlTraceW(controller,NULL,config,EVENT_TRACE_CONTROL_STOP);
            if (stopped != ERROR_SUCCESS) {
                status = stopped == ERROR_MORE_DATA || stopped == ERROR_WMI_INSTANCE_NOT_FOUND ?
                    AM_DISK_AUDIT_ERROR : AM_DISK_AUDIT_STOP_FAILED;
            }
            if (worker && status == AM_DISK_AUDIT_REPORTED) {
                after = physical_bytes(query,counter,&lastStamp);
                DWORD exitCode = 0;
                if (WaitForSingleObject(worker,5000) != WAIT_OBJECT_0 ||
                    !GetExitCodeThread(worker,&exitCode) || exitCode != ERROR_SUCCESS)
                    status = AM_DISK_AUDIT_ERROR;
            }
            if (status != AM_DISK_AUDIT_REPORTED) InterlockedExchange(&reader->abort,1);
            if (reader->consumer != INVALID_PROCESSTRACE_HANDLE) {
                ULONG closed = CloseTrace(reader->consumer);
                if (closed != ERROR_SUCCESS && status == AM_DISK_AUDIT_REPORTED)
                    status = AM_DISK_AUDIT_ERROR;
            }
            if (worker) {
                if (status != AM_DISK_AUDIT_REPORTED) WaitForSingleObject(worker,500);
                CloseHandle(worker);
            }
        }
    }
    if (status == AM_DISK_AUDIT_REPORTED && cancelled(check)) status = AM_DISK_AUDIT_CANCELLED;
    if (status == AM_DISK_AUDIT_REPORTED) {
        AMDiskAuditQuality quality = {
            .eventsLost = config->EventsLost,
            .buffersLost = (int64_t)config->RealTimeBuffersLost + config->LogBuffersLost,
            .hostBracketBytes = am_windows_disk_advanced(firstStamp,lastStamp) ?
                am_process_bytes(before,after) : -1,
            .elapsedMs = seconds * 1000,
            .incomplete = list->incomplete
        };
        for (int i = 0; i < list->targets; ++i) {
            Target *target = &list->threads[i];
            int32_t pid = target->process;
            if (target->survived && chain_for(list,pid,NULL))
                am_disk_audit_confirm_writer(reader->tracker,target->tid,pid);
        }
        am_disk_audit_finish_writers(reader->tracker,quality,totals,list->counts,list->count);
        reader->tracker = NULL;
    }
    if (query) PdhCloseQuery(query);
    return status;
}

int32_t am_disk_audit_run(int32_t seconds, int32_t foregroundCLI,
                          AMDiskAuditCancelled check, AMDiskAuditTotals *totals) {
    return am_disk_audit_run_ranked(seconds,foregroundCLI,check,totals,NULL,NULL);
}

int32_t am_disk_audit_run_ranked(int32_t seconds, int32_t foregroundCLI,
    AMDiskAuditCancelled check, AMDiskAuditTotals *totals, AMDiskAuditWriterSink sink, void *context) {
    if (!totals || seconds < 1 || seconds > AM_DISK_AUDIT_MAX_SECONDS) return AM_DISK_AUDIT_ERROR;
    if (InterlockedCompareExchange(&auditState,running,idle) != idle) return AM_DISK_AUDIT_BUSY;
    int status = AM_DISK_AUDIT_ERROR;
    BOOL handler = foregroundCLI && SetConsoleCtrlHandler(on_console,TRUE);
    Inventory *list = calloc(1,sizeof *list);
    Reader *reader = calloc(1,sizeof *reader);
    if (reader) {
        reader->refs = 1;
        reader->consumer = INVALID_PROCESSTRACE_HANDLE;
        if (list && (!foregroundCLI || handler) && !cancelled(check)) {
            status = inventory(list,check,sink != NULL);
            if (status == AM_DISK_AUDIT_REPORTED) status = capture(reader,list,seconds,check,totals);
            if (status == AM_DISK_AUDIT_REPORTED && !cancelled(check)) emit_writers(list,sink,context);
        }
        release_reader(reader);
    }
    release_inventory(list);
    if (handler) SetConsoleCtrlHandler(on_console,FALSE);
    int requested = check && check();
    if ((InterlockedExchange(&auditState,idle) == cancelling || requested) &&
        status != AM_DISK_AUDIT_STOP_FAILED) status = AM_DISK_AUDIT_CANCELLED;
    if (status != AM_DISK_AUDIT_REPORTED) SecureZeroMemory(totals,sizeof *totals);
    return status;
}
#endif
