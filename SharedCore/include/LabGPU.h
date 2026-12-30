#ifndef AGENT_METER_LAB_GPU_H
#define AGENT_METER_LAB_GPU_H
#include <stdint.h>

#ifdef __cplusplus
extern "C" {
#endif

// Per-device sample, never a process or workload attribution. A negative field
// means unobserved. denied holds bits 1/2/4/8/16 for busy/memory/temperature/
// power/process memory.
typedef struct {
    int64_t usedBytes, totalBytes;
    int32_t index, busyPercent, temperatureC, powerMilliwatts, denied;
} AMLabDevice;

#define AM_LAB_GPU_LIMIT 32
#define AM_LAB_WORKER_LIMIT 256
// Callers supply only worker identities verified against the current user's
// process snapshot. Unrelated PIDs and driver process records stay in the adapter.
typedef struct {
    uint32_t pid;
    int64_t bytes[AM_LAB_GPU_LIMIT];
} AMLabWorker;
static inline int64_t am_lab_worker_bytes(const AMLabWorker *worker, int32_t device) {
    return worker && device >= 0 && device < AM_LAB_GPU_LIMIT ? worker->bytes[device] : -1;
}
#ifdef _WIN32
uint64_t am_lab_process_start(uint32_t pid);
// One present NVIDIA display adapter, started and last reported at D0.
int32_t am_lab_nvidia_active(void);
#endif

// On-demand, read-only NVML query. Returns the number of rows populated,
// -1 for no driver, -2 for access denied, -3 for an initialization error.
// reported includes inaccessible devices and devices over the caller's cap.
int32_t am_lab_nvidia(AMLabDevice *rows, int32_t capacity, int32_t *reported,
                      AMLabWorker *workers, int32_t workerCount);

#ifdef __cplusplus
}
#endif
#endif
