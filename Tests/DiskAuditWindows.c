// Simulate Windows' ETW and PDH entry points. Exercise the real controller,
// consumer thread and cleanup paths, with only in-memory targets and events.
// No real trace, performance counters or process inventory are opened.
#define WIN32_LEAN_AND_MEAN
#ifndef _WIN32_WINNT
#define _WIN32_WINNT 0x0A00
#endif
#include <windows.h>
#include <evntrace.h>
#include <evntcons.h>
#include <pdh.h>
#include <pdhmsg.h>
#include <stdio.h>
#include <stdlib.h>

#define CHECK(expr) do { if (!(expr)) { \
    fprintf(stderr,"Windows disk audit fixture failed at line %d: %s\n",__LINE__,#expr); \
    exit(1); } } while (0)

enum Mode { normal, denied, taken, noConsumer, failedStop, cancelledAtOpen,
            cancelledInFlight, failedConsumer, lostEvents, mismatchedHost };
static enum Mode mode;
static HANDLE stopped;
static PEVENT_TRACE_LOGFILEW active;
static int starts, opens, stops, closes, reads, queriesClosed;
static volatile LONG delivered;

static ULONG fakeStart(TRACEHANDLE *,LPCWSTR,PEVENT_TRACE_PROPERTIES);
static ULONG fakeStop(TRACEHANDLE,LPCWSTR,PEVENT_TRACE_PROPERTIES,ULONG);
static TRACEHANDLE fakeOpen(PEVENT_TRACE_LOGFILEW);
static ULONG fakeClose(TRACEHANDLE);
static ULONG fakeRead(TRACEHANDLE *,ULONG,LPFILETIME,LPFILETIME);

static PDH_STATUS fakeQuery(LPCWSTR file, DWORD_PTR tag, PDH_HQUERY *query) {
    CHECK(!file && !tag);
    *query = (PDH_HQUERY)(ULONG_PTR)19;
    return ERROR_SUCCESS;
}
static PDH_STATUS fakeCounter(PDH_HQUERY query, LPCWSTR path, DWORD_PTR tag, PDH_HCOUNTER *out) {
    CHECK((ULONG_PTR)query == 19 && !tag && !wcscmp(path,L"\\PhysicalDisk(_Total)\\Disk Write Bytes/sec"));
    *out = (PDH_HCOUNTER)(ULONG_PTR)20;
    return ERROR_SUCCESS;
}
static PDH_STATUS fakeCollect(PDH_HQUERY query) {
    CHECK((ULONG_PTR)query == 19);
    return ERROR_SUCCESS;
}
static PDH_STATUS fakeValue(PDH_HCOUNTER counter, LPDWORD type, PPDH_RAW_COUNTER out) {
    CHECK((ULONG_PTR)counter == 20 && !type);
    out->CStatus = PDH_CSTATUS_VALID_DATA;
    out->FirstValue = reads++ ? (mode == mismatchedHost ? 1100 : 5200) : 1000;
    return ERROR_SUCCESS;
}
static PDH_STATUS fakeEnd(PDH_HQUERY query) {
    CHECK((ULONG_PTR)query == 19);
    ++queriesClosed;
    return ERROR_SUCCESS;
}
static BOOL fakeFrequency(LARGE_INTEGER *ticks) {
    ticks->QuadPart = 1000;
    return TRUE;
}
static BOOL fakeClock(LARGE_INTEGER *ticks) {
    ticks->QuadPart = InterlockedCompareExchange(&delivered,0,0) ? 11000 : 10000;
    return TRUE;
}

#define StartTraceW fakeStart
#define ControlTraceW fakeStop
#define OpenTraceW fakeOpen
#define CloseTrace fakeClose
#define ProcessTrace fakeRead
#define PdhOpenQueryW fakeQuery
#define PdhAddEnglishCounterW fakeCounter
#define PdhCollectQueryData fakeCollect
#define PdhGetRawCounterValue fakeValue
#define PdhCloseQuery fakeEnd
#define QueryPerformanceFrequency fakeFrequency
#define QueryPerformanceCounter fakeClock
#include "../SharedCore/StorageDiskAuditWindows.c"

static ULONG fakeStart(TRACEHANDLE *controller, LPCWSTR name, PEVENT_TRACE_PROPERTIES config) {
    CHECK(++starts == 1 && !wcscmp(name,L"AgentMeter.DiskAudit"));
    CHECK(config->Wnode.ClientContext == 1 && !config->LogFileNameOffset);
    CHECK(config->EnableFlags == (EVENT_TRACE_FLAG_DISK_IO | EVENT_TRACE_FLAG_DISK_IO_INIT |
                                  EVENT_TRACE_FLAG_NO_SYSCONFIG));
    CHECK((config->LogFileMode & EVENT_TRACE_SYSTEM_LOGGER_MODE) != 0);
    CHECK((config->LogFileMode & EVENT_TRACE_REAL_TIME_MODE) != 0);
    if (mode == denied) return ERROR_ACCESS_DENIED;
    if (mode == taken) return ERROR_ALREADY_EXISTS;
    *controller = 91;
    return ERROR_SUCCESS;
}

static TRACEHANDLE fakeOpen(PEVENT_TRACE_LOGFILEW input) {
    CHECK(++opens == 1 && !wcscmp(input->LoggerName,L"AgentMeter.DiskAudit"));
    CHECK(!input->LogFileName && input->EventRecordCallback && input->Context);
    if (mode == noConsumer || mode == failedStop) {
        SetLastError(ERROR_ACCESS_DENIED);
        return INVALID_PROCESSTRACE_HANDLE;
    }
    if (mode == cancelledAtOpen) CHECK(am_disk_audit_cancel() == 1);
    active = input;
    return 92;
}

static ULONG fakeStop(TRACEHANDLE controller, LPCWSTR name, PEVENT_TRACE_PROPERTIES config, ULONG operation) {
    CHECK(++stops == 1 && controller == 91 && !name && operation == EVENT_TRACE_CONTROL_STOP);
    if (mode == failedStop) return ERROR_ACCESS_DENIED;
    if (mode == lostEvents) config->EventsLost = 4;
    CHECK(SetEvent(stopped));
    return ERROR_SUCCESS;
}

static ULONG fakeRead(TRACEHANDLE *handle, ULONG count, LPFILETIME first, LPFILETIME end) {
    CHECK(count == 1 && *handle == 92 && !first && !end);
    if (mode == failedConsumer) return ERROR_INVALID_HANDLE;
    if (mode == cancelledInFlight) CHECK(am_disk_audit_cancel() == 1);
    else {
        EVENT_RECORD record = {0};
        record.UserContext = active->Context;
        record.EventHeader.ProviderId = diskGuid;
        record.EventHeader.Flags = EVENT_HEADER_FLAG_CLASSIC_HEADER | EVENT_HEADER_FLAG_64_BIT_HEADER;
        record.EventHeader.ThreadId = 100; // deliberately different from issuing TID
        record.EventHeader.EventDescriptor.Version = 3;
        record.EventHeader.EventDescriptor.Opcode = 13;
        record.EventHeader.TimeStamp.QuadPart = 10100;
        BYTE begin[12] = {57,0,0,0,0,0,0,0,23};
        record.UserData = begin;
        record.UserDataLength = sizeof begin;
        active->EventRecordCallback(&record);
        BYTE complete[52] = {0};
        complete[9] = 16; // 4096 bytes
        complete[32] = 57;
        complete[48] = 23;
        record.EventHeader.EventDescriptor.Opcode = 11;
        record.EventHeader.TimeStamp.QuadPart = 10500;
        record.UserData = complete;
        record.UserDataLength = sizeof complete;
        active->EventRecordCallback(&record);
        InterlockedExchange(&delivered,1);
    }
    CHECK(WaitForSingleObject(stopped,3000) == WAIT_OBJECT_0);
    return ERROR_SUCCESS;
}

static ULONG fakeClose(TRACEHANDLE consumer) {
    CHECK(++closes == 1 && consumer == 92 && stops == 1);
    return ERROR_SUCCESS;
}

static void exercise(enum Mode scenario, int expected) {
    mode = scenario;
    starts = opens = stops = closes = reads = queriesClosed = 0;
    active = NULL;
    InterlockedExchange(&delivered,0);
    CHECK(InterlockedExchange(&auditState,running) == idle);
    stopped = CreateEventW(NULL,TRUE,FALSE,NULL);
    Inventory *list = calloc(1,sizeof *list);
    Reader *reader = calloc(1,sizeof *reader);
    CHECK(stopped && list && reader);
    list->count = list->targets = 1;
    list->owners[0] = 0;
    // An unsignalled event stands in for a live handle throughout the check.
    list->processes[0] = CreateEventW(NULL,TRUE,FALSE,NULL);
    list->threads[0].thread = CreateEventW(NULL,TRUE,FALSE,NULL);
    list->threads[0].tid = 23;
    CHECK(list->processes[0] && list->threads[0].thread);
    reader->refs = 1;
    reader->consumer = INVALID_PROCESSTRACE_HANDLE;
    AMDiskAuditTotals totals = {0};
    CHECK(am_disk_audit_run(1,0,NULL,&totals) == AM_DISK_AUDIT_BUSY);
    CHECK(capture(reader,list,1,NULL,&totals) == expected);
    CHECK(starts == 1 && queriesClosed == 1);
    CHECK(stops == (mode != denied && mode != taken));
    CHECK(opens == stops && closes == !!active && reader->refs == 1);
    if (expected == AM_DISK_AUDIT_REPORTED) {
        CHECK(reads == 2 && totals.completedWrites == 1 && totals.observedWriteBytes == 4096);
        CHECK(totals.directWriteBytes == (scenario == normal ? 4096 : -1));
        CHECK(totals.partial == (scenario != normal));
        CHECK(totals.mismatch == (scenario == mismatchedHost));
        CHECK(totals.eventsLost == (scenario == lostEvents ? 4 : 0));
    } else CHECK(!totals.completedWrites);
    InterlockedExchange(&auditState,idle);
    release_reader(reader);
    release_inventory(list);
    CloseHandle(stopped);
}

int main(void) {
    CHECK(!am_disk_audit_cancel());
    exercise(denied,AM_DISK_AUDIT_DENIED);
    exercise(taken,AM_DISK_AUDIT_BUSY);
    exercise(noConsumer,AM_DISK_AUDIT_DENIED);
    exercise(failedStop,AM_DISK_AUDIT_STOP_FAILED);
    exercise(cancelledAtOpen,AM_DISK_AUDIT_CANCELLED);
    exercise(cancelledInFlight,AM_DISK_AUDIT_CANCELLED);
    exercise(failedConsumer,AM_DISK_AUDIT_ERROR);
    exercise(normal,AM_DISK_AUDIT_REPORTED);
    exercise(lostEvents,AM_DISK_AUDIT_REPORTED);
    exercise(mismatchedHost,AM_DISK_AUDIT_REPORTED);
    CHECK(!am_disk_audit_cancel());
    puts("PASS - synthetic Windows disk audit permissions, lifecycle and totals");
    return 0;
}
