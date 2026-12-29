#include "StorageDiskAudit.h"
#include <limits.h>
#include <stdlib.h>
#include <string.h>

// Both tables are bounded, independent of disk traffic. Only requests issued
// by a candidate thread have a key here. Other completions affect totals only.
enum { issuerCount = 2 * AM_DISK_AUDIT_MAX_THREADS, buckets = 4096, ways = 4 };
typedef struct {
    uint32_t thread;
    int32_t role, confirmed, slot;
    int64_t bytes, completed;
} Issuer;
typedef struct {
    uint64_t request, tick;
    Issuer *issuer;
} Pending;
struct AMDiskAuditTracker {
    uint64_t first, end;
    Issuer candidates[issuerCount];
    Pending pending[buckets][ways];
    int64_t observed, completed, unmatched, invalid;
    int32_t count, limited, overflow, sawStart, sawIssuer;
};

AMDiskAuditTracker *am_disk_audit_begin(uint64_t first, uint64_t end) {
    if (!first || first >= end) return NULL;
    AMDiskAuditTracker *tracker = calloc(1, sizeof *tracker);
    if (tracker) {
        tracker->first = first;
        tracker->end = end;
    }
    return tracker;
}

static Issuer *issuer(AMDiskAuditTracker *tracker, uint32_t thread) {
    if (!thread || thread == UINT32_MAX) return NULL;
    uint32_t start = (thread * 2654435761u) >> 19;
    for (uint32_t i = 0; i < 64; ++i) {
        Issuer *entry = &tracker->candidates[(start + i) % issuerCount];
        if (!entry->thread || entry->thread == thread) return entry;
    }
    return NULL;
}

int32_t am_disk_audit_target(AMDiskAuditTracker *tracker, uint32_t thread, int32_t role) {
    if (!tracker || (role != AM_DISK_DIRECT && role != AM_DISK_CHILD)) return 0;
    Issuer *entry = issuer(tracker, thread);
    if (!entry || entry->thread || tracker->count >= AM_DISK_AUDIT_MAX_THREADS) {
        // Never prefer the first role if a thread ID appears twice.
        if (entry && entry->thread) entry->role = 0;
        tracker->limited = 1;
        return 0;
    }
    entry->thread = thread;
    entry->role = role;
    ++tracker->count;
    return 1;
}

void am_disk_audit_confirm(AMDiskAuditTracker *tracker, uint32_t thread) {
    am_disk_audit_confirm_writer(tracker,thread,-1);
}

void am_disk_audit_confirm_writer(AMDiskAuditTracker *tracker, uint32_t thread, int32_t slot) {
    Issuer *entry = tracker ? issuer(tracker, thread) : NULL;
    if (entry && entry->thread == thread) {
        if (entry->confirmed && entry->slot != slot) {
            entry->role = 0;
            tracker->limited = 1;
        }
        entry->confirmed = 1;
        entry->slot = slot;
    }
}

void am_disk_audit_invalid(AMDiskAuditTracker *tracker) {
    if (tracker && tracker->invalid < INT64_MAX) ++tracker->invalid;
}

// Windows DiskIo_TypeGroup2 (WriteInit) and DiskIo_TypeGroup1 (Write).
// Read only the payload's IssuingThreadId. The CPU completing a request
// may be running a completely unrelated thread in the event header.
void am_disk_audit_payload(AMDiskAuditTracker *tracker, uint64_t tick, uint32_t opcode,
                           uint32_t version, uint32_t pointerSize,
                           const uint8_t *data, uint32_t length) {
    if (!tracker || (opcode != AM_DISK_WRITE_INIT && opcode != AM_DISK_WRITE)) return;
    if (tick < tracker->first || tick >= tracker->end) return;
    const uint32_t issuerOffset = opcode == AM_DISK_WRITE_INIT ? pointerSize : 32 + 2*pointerSize;
    // Accept the packed v3 fields and the same record padded to eight
    // bytes. A partial trailer cannot establish a supported layout.
    const uint32_t packed = issuerOffset + 4;
    if (version != 3 || (pointerSize != 4 && pointerSize != 8) || !data ||
        (length != packed && length != ((packed + 7u) & ~7u))) {
        am_disk_audit_invalid(tracker);
        return;
    }
    const uint32_t irpOffset = opcode == AM_DISK_WRITE_INIT ? 0 : 24 + pointerSize;
    AMDiskAuditEvent event = {.tick = tick, .opcode = opcode};
    memcpy(&event.request, data + irpOffset, pointerSize);
    memcpy(&event.thread, data + issuerOffset, sizeof event.thread);
    if (opcode == AM_DISK_WRITE) memcpy(&event.bytes, data + 8, sizeof event.bytes);
    am_disk_audit_event(tracker,event);
}

void am_disk_audit_event(AMDiskAuditTracker *tracker, AMDiskAuditEvent event) {
    if (!tracker || (event.opcode != AM_DISK_WRITE_INIT && event.opcode != AM_DISK_WRITE)) return;
    if (event.tick < tracker->first || event.tick >= tracker->end) return;
    Issuer *candidate = issuer(tracker, event.thread);
    if (candidate && !candidate->role) candidate = NULL;
    Pending *match = NULL, *available = NULL;
    if (event.request) {
        uint64_t hash = (event.request >> 4) ^ (event.request >> 16) ^ (event.request >> 28);
        Pending *set = tracker->pending[hash % buckets];
        for (int i = 0; i < ways; ++i) {
            if (set[i].request == event.request) { match = &set[i]; break; }
            if (!set[i].request) available = &set[i];
        }
    }
    if (event.opcode == AM_DISK_WRITE_INIT) {
        if (event.request && event.thread && event.thread != UINT32_MAX) tracker->sawStart = 1;
        if (match) {
            // A second start before completion makes this key ambiguous. Do
            // not let a later completion take credit for either request.
            match->issuer = NULL;
            tracker->limited = 1;
        } else if (candidate && available) {
            *available = (Pending){event.request, event.tick, candidate};
        } else if (candidate) {
            tracker->limited = 1;
        }
        return;
    }
    Pending previous = {0};
    if (match) {
        previous = *match;
        *match = (Pending){0}; // IRPs can be reused immediately.
    }
    if (!event.bytes || tracker->overflow) return;
    if (tracker->observed > INT64_MAX - event.bytes) {
        tracker->overflow = 1;
        return;
    }
    ++tracker->completed;
    tracker->observed += event.bytes;
    const int identifiable = event.request && event.thread && event.thread != UINT32_MAX;
    if (identifiable) tracker->sawIssuer = 1;
    // QPC timestamps can tie across CPUs. Delivery order alone cannot
    // establish that a completion with a reused key followed this start.
    if (candidate && previous.issuer == candidate && event.tick > previous.tick) {
        candidate->bytes += event.bytes;
        ++candidate->completed;
    } else if (!identifiable || candidate || previous.issuer) {
        // Other traffic with valid IDs must not turn a masked completion
        // into apparent evidence of zero writes by the target processes.
        ++tracker->unmatched;
    }
}

void am_disk_audit_finish(AMDiskAuditTracker *tracker, AMDiskAuditQuality quality,
                          AMDiskAuditTotals *totals) {
    am_disk_audit_finish_writers(tracker,quality,totals,NULL,0);
}

void am_disk_audit_finish_writers(AMDiskAuditTracker *tracker, AMDiskAuditQuality quality,
    AMDiskAuditTotals *totals, AMDiskAuditCount *counts, int32_t capacity) {
    if (capacity <= 0 || capacity > AM_DISK_AUDIT_MAX_PROCESSES) counts = NULL;
    if (counts) memset(counts,0,(size_t)capacity * sizeof *counts);
    if (!tracker) return;
    if (totals) {
        int32_t stable = 0;
        int64_t direct = 0, child = 0;
        for (size_t i = 0; i < issuerCount; ++i) {
            const Issuer *entry = &tracker->candidates[i];
            if (!entry->confirmed || !entry->role) continue;
            ++stable;
            if (entry->role == AM_DISK_DIRECT) direct += entry->bytes;
            else child += entry->bytes;
        }
        // Host PDH readings enclose the trace. They cannot supply a process
        // denominator, but a smaller host delta contradicts this assignment.
        const int mismatch = quality.hostBracketBytes >= 0 && tracker->observed > quality.hostBracketBytes;
        const int observed = !tracker->overflow && tracker->completed > 0;
        // A measured zero requires evidence that both event types included
        // usable issuers and that no eligible request was left unresolved.
        // If only some links survive, a positive subtotal is still useful.
        const int incomplete = quality.incomplete || tracker->limited || tracker->unmatched ||
                               stable != tracker->count;
        const int usable = observed && tracker->sawStart && tracker->sawIssuer &&
            (!incomplete || direct || child) && stable > 0 && !mismatch && !tracker->invalid &&
            !quality.eventsLost && !quality.buffersLost && quality.elapsedMs > 0 &&
            direct <= tracker->observed && child <= tracker->observed - direct;
        if (usable && counts) {
            for (size_t i = 0; i < issuerCount; ++i) {
                const Issuer *entry = &tracker->candidates[i];
                if (!entry->confirmed || !entry->role || entry->slot < 0 || entry->slot >= capacity) continue;
                counts[entry->slot].bytes += entry->bytes;
                counts[entry->slot].completed += entry->completed;
            }
        }
        *totals = (AMDiskAuditTotals){
            .observedWriteBytes = observed ? tracker->observed : -1,
            .directWriteBytes = usable ? direct : -1,
            .childWriteBytes = usable ? child : -1,
            .completedWrites = tracker->completed,
            .unmatchedWrites = tracker->unmatched,
            .invalidEvents = tracker->invalid,
            .eventsLost = quality.eventsLost,
            .buffersLost = quality.buffersLost,
            .hostBracketBytes = quality.hostBracketBytes,
            .elapsedMs = quality.elapsedMs,
            .mismatch = mismatch,
            .partial = !usable || incomplete || quality.hostBracketBytes < 0
        };
    }
    // No retained identifiers after this call, including on error or cancel.
    volatile unsigned char *bytes = (volatile unsigned char *)tracker;
    for (size_t i = 0; i < sizeof *tracker; ++i) bytes[i] = 0;
    free(tracker);
}
