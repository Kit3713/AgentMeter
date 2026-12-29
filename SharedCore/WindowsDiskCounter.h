#ifndef AGENTMETER_WINDOWS_DISK_COUNTER_H
#define AGENTMETER_WINDOWS_DISK_COUNTER_H

#ifdef _WIN32
#include <stdint.h>
#include <windows.h>
#include <winperf.h>
#include <pdh.h>
#include <pdhmsg.h>

// PhysicalDisk byte rates use a 64-bit cumulative numerator. A successful
// PDH call can still return a missing instance or an unusable sample.
static inline int64_t am_windows_disk_counter(PDH_HCOUNTER counter, uint64_t *stamp) {
    PDH_RAW_COUNTER raw = {0};
    DWORD type = 0;
    *stamp = 0;
    if (!counter || PdhGetRawCounterValue(counter,&type,&raw) != ERROR_SUCCESS ||
        type != PERF_COUNTER_BULK_COUNT || raw.FirstValue < 0 ||
        (raw.CStatus != PDH_CSTATUS_VALID_DATA && raw.CStatus != PDH_CSTATUS_NEW_DATA))
        return -1;
    *stamp = ((uint64_t)raw.TimeStamp.dwHighDateTime << 32) | raw.TimeStamp.dwLowDateTime;
    return *stamp ? raw.FirstValue : -1;
}

// A repeated collection time cannot establish a measured zero. The
// sampler's monotonic clock continues to supply the rate denominator.
static inline int am_windows_disk_advanced(uint64_t before, uint64_t after) {
    return before && after > before;
}
#endif
#endif
