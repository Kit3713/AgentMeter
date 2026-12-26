#ifndef AGENT_METER_LAB_GPU_H
#define AGENT_METER_LAB_GPU_H
#include <stdint.h>

#ifdef __cplusplus
extern "C" {
#endif

// Per-device sample, never a process or workload attribution. A negative field
// means unobserved. denied holds bits 1/2/4/8 for busy/memory/temperature/power.
typedef struct {
    int64_t usedBytes, totalBytes;
    int32_t index, busyPercent, temperatureC, powerMilliwatts, denied;
} AMLabDevice;

// On-demand, read-only NVML query. Returns the number of rows populated,
// -1 for no driver, -2 for access denied, -3 for an initialization error.
// reported includes inaccessible devices and devices over the caller's cap.
int32_t am_lab_nvidia(AMLabDevice *rows, int32_t capacity, int32_t *reported);

#ifdef __cplusplus
}
#endif
#endif
