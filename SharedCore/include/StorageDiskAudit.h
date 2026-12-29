#ifndef AGENTMETER_STORAGE_DISK_AUDIT_H
#define AGENTMETER_STORAGE_DISK_AUDIT_H

#include <stdint.h>

#ifdef __cplusplus
extern "C" {
#endif

#define AM_DISK_AUDIT_MAX_SECONDS 30
#define AM_DISK_AUDIT_MAX_THREADS 4096
#define AM_DISK_AUDIT_MAX_PROCESSES 8192
enum {
    AM_DISK_AUDIT_REPORTED = 1, AM_DISK_AUDIT_UNAVAILABLE = 0,
    AM_DISK_AUDIT_DENIED = -1, AM_DISK_AUDIT_BUSY = -2, AM_DISK_AUDIT_CANCELLED = -3,
    AM_DISK_AUDIT_NO_TARGETS = -4, AM_DISK_AUDIT_ERROR = -5, AM_DISK_AUDIT_STOP_FAILED = -6
};

// A negative byte count means unavailable. Keep the totals-only API stable.
typedef struct {
    int64_t observedWriteBytes, directWriteBytes, childWriteBytes;
    int64_t completedWrites, unmatchedWrites, invalidEvents;
    int64_t eventsLost, buffersLost, hostBracketBytes;
    int32_t elapsedMs, partial, mismatch;
} AMDiskAuditTotals;
typedef int32_t (*AMDiskAuditCancelled)(void);
int32_t am_disk_audit_run(int32_t seconds, int32_t foregroundCLI,
                          AMDiskAuditCancelled cancelled, AMDiskAuditTotals *totals);
// Optional, synchronous in-process breakdown. The provider and basename
// chain (recognized owner through writer) are borrowed during the callback.
// No paths, arguments, process IDs, thread IDs or request keys are exposed.
typedef void (*AMDiskAuditWriterSink)(void *context, const char *provider,
    const char *const *chain, int32_t depth, int32_t role, int64_t bytes, int64_t completed);
int32_t am_disk_audit_run_ranked(int32_t seconds, int32_t foregroundCLI,
    AMDiskAuditCancelled cancelled, AMDiskAuditTotals *totals,
    AMDiskAuditWriterSink sink, void *context);
int32_t am_disk_audit_cancel(void);

// A portable streaming reducer, also used with synthetic input in tests.
// Only a bounded set of candidate issuer IDs and outstanding request keys
// are kept. The finish call consumes and clears the reducer.
typedef struct AMDiskAuditTracker AMDiskAuditTracker;
enum { AM_DISK_DIRECT = 1, AM_DISK_CHILD = 2 };
enum { AM_DISK_WRITE = 11, AM_DISK_WRITE_INIT = 13 };
typedef struct {
    uint64_t tick, request;
    uint32_t thread, bytes, opcode;
} AMDiskAuditEvent;
typedef struct {
    int64_t eventsLost, buffersLost, hostBracketBytes;
    int32_t elapsedMs, incomplete;
} AMDiskAuditQuality;
AMDiskAuditTracker *am_disk_audit_begin(uint64_t firstTick, uint64_t endTick);
int32_t am_disk_audit_target(AMDiskAuditTracker *tracker, uint32_t thread, int32_t role);
void am_disk_audit_event(AMDiskAuditTracker *tracker, AMDiskAuditEvent event);
// Decode only the documented DiskIo write payload fields. Kernel addresses
// are opaque request keys in this reducer and never leave the tracker.
void am_disk_audit_payload(AMDiskAuditTracker *tracker, uint64_t tick, uint32_t opcode,
                           uint32_t version, uint32_t pointerSize,
                           const uint8_t *data, uint32_t length);
void am_disk_audit_invalid(AMDiskAuditTracker *tracker);
void am_disk_audit_confirm(AMDiskAuditTracker *tracker, uint32_t thread);
typedef struct {
    int64_t bytes, completed;
} AMDiskAuditCount;
// Slots are local array indexes. Only confirmed pairs that pass the same
// quality checks as the totals are accumulated in the supplied output.
void am_disk_audit_confirm_writer(AMDiskAuditTracker *tracker, uint32_t thread, int32_t slot);
void am_disk_audit_finish_writers(AMDiskAuditTracker *tracker, AMDiskAuditQuality quality,
    AMDiskAuditTotals *totals, AMDiskAuditCount *counts, int32_t capacity);
void am_disk_audit_finish(AMDiskAuditTracker *tracker, AMDiskAuditQuality quality,
                          AMDiskAuditTotals *totals);

#ifdef __cplusplus
}
#endif
#endif
