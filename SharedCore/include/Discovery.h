#ifndef AGENT_METER_DISCOVERY_H
#define AGENT_METER_DISCOVERY_H

#include <stdint.h>

#ifdef __cplusplus
extern "C" {
#endif

#ifdef _WIN32
// Browser transport only. The Swift engine validates and deduplicates names.
typedef struct {
    char target[80];
    int32_t added;
} AMDiscoveryRecord;

// A bounded one-shot browse. 0 completed, 1 partial, 2 unavailable, 3 denied.
// No service resolution, address queries, sockets or retained result pointers.
int32_t am_discovery_windows(int32_t seconds, AMDiscoveryRecord *records,
                             int32_t capacity, int32_t *count);
#endif

#ifdef __cplusplus
}
#endif
#endif
