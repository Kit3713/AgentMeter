#include "Discovery.h"

#ifdef _WIN32
#ifndef UNICODE
#define UNICODE
#endif

#include <winsock2.h>
#include <windows.h>
#include <windns.h>
#include <string.h>

// Keep the OS cancellation handle and callback context valid even if the
// cancellation notification arrives after the bounded caller has returned.
// A second request cannot reuse this slot until Windows confirms cancellation.
enum { MaxRecords = 256 };
typedef struct {
    DNS_SERVICE_BROWSE_REQUEST request;
    DNS_SERVICE_CANCEL cancel;
    AMDiscoveryRecord records[MaxRecords];
    int count, state, owned, stopping, stopped;
} AMBrowse;

static SRWLOCK gate = SRWLOCK_INIT;
static AMBrowse browse;
static int pending;

static int copy_name(char *out, size_t capacity, const void *source, DWORD encoding) {
    if (!source) return 0;
    for (size_t i = 0; i < capacity; ++i) {
        unsigned value = (encoding == DnsCharSetUtf8 || encoding == DnsCharSetAnsi)
            ? ((const unsigned char *)source)[i] : ((const WCHAR *)source)[i];
        if (value > 127) return 0;
        out[i] = (char)value;
        if (!value) return i != 0;
    }
    return 0;
}

static VOID WINAPI on_result(DWORD status, PVOID context, PDNS_RECORD records) {
    AMBrowse *b = (AMBrowse *)context;
    AcquireSRWLockExclusive(&gate);
    if (status == ERROR_CANCELLED) {
        if (!b->stopping && b->state == 0) b->state = 1;
        b->stopped = 1;
        if (!b->owned) pending = 0;
    } else if (b->owned && !b->stopped) {
        if (status == DNS_INFO_NO_RECORDS) {
            // A successful local browse can return no matching advertisements.
        } else if (status != ERROR_SUCCESS) {
            b->state = status == ERROR_ACCESS_DENIED ? 3 : 2;
        } else {
            for (PDNS_RECORD p = records; p; p = p->pNext) {
                if (p->wType != DNS_TYPE_PTR) continue;
                char owner[64];
                if (!copy_name(owner, sizeof owner, p->pName, p->Flags.S.CharSet) ||
                    (_stricmp(owner, "_agentmeter._tcp.local") && _stricmp(owner, "_agentmeter._tcp.local."))) continue;
                if (b->count >= MaxRecords) {
                    if (b->state == 0) b->state = 1;
                    break;
                }
                AMDiscoveryRecord *item = &b->records[b->count];
                if (!copy_name(item->target, sizeof item->target, p->Data.PTR.pNameHost, p->Flags.S.CharSet)) continue;
                item->added = p->dwTtl != 0 && !p->Flags.S.Delete;
                ++b->count;
            }
        }
    }
    ReleaseSRWLockExclusive(&gate);
    if (records) DnsRecordListFree(records, DnsFreeRecordList);
}

int32_t am_discovery_windows(int32_t seconds, AMDiscoveryRecord *records,
                             int32_t capacity, int32_t *count) {
    if (!count || !records || capacity < 1 || seconds < 1 || seconds > 5) return 2;
    *count = 0;
    AcquireSRWLockExclusive(&gate);
    if (pending) {
        ReleaseSRWLockExclusive(&gate);
        return 2;
    }
    memset(&browse, 0, sizeof browse);
    pending = browse.owned = 1;
    browse.request.Version = DNS_QUERY_REQUEST_VERSION1;
    browse.request.QueryName = L"_agentmeter._tcp.local";
    browse.request.pBrowseCallback = on_result;
    browse.request.pQueryContext = &browse;
    ReleaseSRWLockExclusive(&gate);

    // Never hold the result lock across a call that may invoke the callback.
    DNS_STATUS status = DnsServiceBrowse(&browse.request, &browse.cancel);
    if (status != DNS_REQUEST_PENDING) {
        AcquireSRWLockExclusive(&gate);
        pending = browse.owned = 0;
        ReleaseSRWLockExclusive(&gate);
        return status == ERROR_ACCESS_DENIED ? 3 : 2;
    }
    Sleep((DWORD)seconds * 1000);
    AcquireSRWLockExclusive(&gate);
    browse.stopping = 1;
    int stopped = browse.stopped;
    ReleaseSRWLockExclusive(&gate);
    status = stopped ? ERROR_SUCCESS : DnsServiceBrowseCancel(&browse.cancel);
    AcquireSRWLockExclusive(&gate);
    if (status != ERROR_SUCCESS && !browse.stopped) browse.state = 2;
    if (browse.count > capacity && !browse.state) browse.state = 1;
    if (browse.state < 2) {
        *count = browse.count < capacity ? browse.count : capacity;
        memcpy(records, browse.records, (size_t)*count * sizeof *records);
    }
    int result = browse.state;
    memset(browse.records, 0, sizeof browse.records);
    browse.owned = 0;
    if (browse.stopped) pending = 0;
    ReleaseSRWLockExclusive(&gate);
    return result;
}
#endif
