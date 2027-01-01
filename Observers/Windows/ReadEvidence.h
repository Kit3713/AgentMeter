#ifndef AGENTMETER_WINDOWS_READ_EVIDENCE_H
#define AGENTMETER_WINDOWS_READ_EVIDENCE_H

#include <stddef.h>
#include <stdint.h>

/* Offline only. No session, trace file, process lookup or command interface. */
enum { AM_ETW_BATCH_LIMIT = 512, AM_ETW_READ_LIMIT = 2, AM_ETW_OPEN_LIMIT = 32 };
typedef enum { AM_ETW_UNAVAILABLE, AM_ETW_PARTIAL, AM_ETW_COMPLETE } AMEtwCoverage;
enum { AM_ETW_DENIED = 1, AM_ETW_DROPPED = 2, AM_ETW_UNVERIFIED = 4,
       AM_ETW_UNSUPPORTED = 8, AM_ETW_LIMIT = 16 };

typedef struct { int32_t pid; uint64_t birth; } AMEtwTree;
typedef struct {
    AMEtwTree authorized, first, last;
    int64_t from, until, expires; /* Unix seconds, [from, until) */
    uint64_t epoch;
    uint32_t thread; /* a single retained, verified thread of this root */
    uint32_t attempted, eventsLost, realtimeBuffersLost, logBuffersLost;
    int consent, lifetimeVerified, lossKnown, synthetic;
} AMEtwWindow;

/* A scoped fixture projects classic FileIo v2 x64 UserData. Ordering is
 * assigned before fixture delivery, never inferred from wall seconds. */
typedef struct {
    uint64_t epoch;
    int64_t at;
    uint32_t sequence, headerPid, headerTid;
    uint8_t provider[16]; /* GUID in Windows memory order */
    uint8_t version, pointerBytes, opcode;
    const uint8_t *data;
    size_t length;
} AMEtwRecord;

typedef struct {
    int64_t at;
    char signal[16];
    int32_t pid;
    uint64_t birth;
} AMEtwReadSignal;

typedef struct {
    AMEtwCoverage coverage;
    unsigned reasons;
    size_t count;
    AMEtwReadSignal signals[AM_ETW_READ_LIMIT];
} AMEtwReport;

/* Latest witness per category, in completion order. Coverage applies solely
 * to the bounded synthetic batch. Real Windows coverage is absent. */
void am_reduce_windows_fixture(const AMEtwWindow *window, const AMEtwRecord *records,
                               size_t count, AMEtwReport *out);
#endif
