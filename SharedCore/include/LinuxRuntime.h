#ifndef AM_LINUX_RUNTIME_H
#define AM_LINUX_RUNTIME_H

#include <stdint.h>
#include "LinuxStorageIO.h"

#ifdef __cplusplus
extern "C" {
#endif

// Only fixed unit names can become public identifiers. Do not add generic
// process names, template instances, container labels or user-supplied text.
#define AM_LINUX_SERVICE_COUNT 6
static inline const char *am_linux_service_name(int32_t index) {
    static const char *const names[AM_LINUX_SERVICE_COUNT] = {
        "whisper-api.service", "ollama.service", "llama.cpp.service",
        "llama-server.service", "vllm.service", "wyoming-whisper.service"
    };
    return index >= 0 && index < AM_LINUX_SERVICE_COUNT ? names[index] : 0;
}

#if defined(__linux__) || defined(AM_LINUX_RUNTIME_FIXTURE)
// Private comparison state for one live observer. Never serialize these
// identities or absolute counters. Compare only adjacent successful polls.
#define AM_LINUX_SERVICE_DISKS 16
typedef struct {
    uint64_t filesystem, inode;
    int64_t usec, memory;
    int32_t active, diskCount;
    AMLinuxIOCounter disks[AM_LINUX_SERVICE_DISKS];
} AMLinuxServiceSample;

typedef struct {
    AMLinuxServiceSample groups[AM_LINUX_SERVICE_COUNT];
    int32_t complete;
} AMLinuxServiceSet;

// CPU is percent of one logical core. The byte counters are interval
// deltas except for current memory. A negative field is unavailable.
typedef struct {
    double cpu;
    int64_t memory, read, written;
    int32_t index;
} AMLinuxServiceMetric;

void am_linux_service_capture(AMLinuxServiceSet *out, const AMLinuxIOCounter *disks, int32_t diskCount);
int32_t am_linux_service_metrics(const AMLinuxServiceSet *before, const AMLinuxServiceSet *after,
                                 double seconds, AMLinuxServiceMetric *out, int32_t capacity);
#endif

#ifdef __cplusplus
}
#endif
#endif
