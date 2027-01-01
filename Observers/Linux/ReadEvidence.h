#ifndef AGENTMETER_LINUX_READ_EVIDENCE_H
#define AGENTMETER_LINUX_READ_EVIDENCE_H

#include <stddef.h>
#include <stdint.h>

/* Offline fixture contract. These in-memory values are neither a kernel ABI
 * nor an input format for untrusted callers. No path, payload or name fields. */
enum { AM_READ_BATCH_LIMIT = 128, AM_READ_SIGNAL_LIMIT = 4 };

typedef struct {
    int32_t pid;
    uint64_t birth; /* Linux process start ticks within one simulated boot */
} AMReadRoot;

typedef enum {
    AM_READ_UNAVAILABLE = 0,
    AM_READ_PARTIAL,
    AM_READ_COMPLETE
} AMReadCoverage;

/* Each grant covers exactly one closed, synthetic observation window.
 * The source assigns a fresh nonzero epoch and closes the sequence even
 * when the last event was lost. Absence of a source is the default. */
typedef struct {
    AMReadRoot granted, first, last;
    int64_t from, until, now, expires; /* [from, until), publication and grant deadline in Unix seconds */
    uint64_t epoch, attempted, lost;
    AMReadCoverage source;
    int authorized;
} AMReadWindow;

/* Slots are local to the fixture. A descriptor number, pathname or resource
 * label supplied by a monitored program would not establish this binding. */
typedef enum {
    AM_FIXTURE_UNKNOWN = 0,
    AM_FIXTURE_ORDINARY,
    AM_FIXTURE_SSH,
    AM_FIXTURE_BROWSER,
    AM_FIXTURE_CLOUD,
    AM_FIXTURE_ENVIRONMENT
} AMFixtureClass;

typedef struct {
    AMFixtureClass kind;
    uint64_t generation;
} AMFixtureFile;

typedef enum {
    AM_OPERATION_UNKNOWN = 0,
    AM_OPEN_ONLY,
    AM_READ_COMPLETION,
    AM_WRITE_COMPLETION
} AMFixtureOperation;

typedef struct {
    uint64_t epoch, sequence; /* 1 through attempted, assigned before delivery */
    AMReadRoot started, finished;
    int64_t at; /* completion, Unix seconds */
    AMFixtureOperation operation;
    uint32_t slot; /* zero-based index into the synthetic file bindings */
    uint64_t generation;
    int64_t result; /* positive bytes, zero, or a negative error */
} AMFixtureEvent;

/* Only these four fields are eligible for projection. Internal counters,
 * epochs and file bindings never enter the output. */
typedef struct {
    int64_t at;
    char signal[16];
    int32_t pid;
    uint64_t birth;
} AMReadSignal;

typedef struct {
    size_t count;
    AMReadSignal signals[AM_READ_SIGNAL_LIMIT];
} AMReadSummary;

/* Latest confirmed completion per category. Coverage is separate, applies
 * only to this window and scope, and must accompany any interpretation. */
AMReadCoverage am_reduce_linux_fixture(const AMReadWindow *window,
                                      const AMFixtureFile *files, size_t file_count,
                                      const AMFixtureEvent *events, size_t event_count,
                                      AMReadSummary *out);
#endif
