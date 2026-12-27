#ifndef AGENTMETER_ENGINE_TYPES_H
#define AGENTMETER_ENGINE_TYPES_H
#include <stdint.h>
#include "ModelProfile.h"

// Borrowed for the duration of one callback. The producer owns all storage.
// Keys are local UI labels, never event IDs, tool arguments or transcript text.
typedef struct {
    const char *key;
    int64_t sum;
    int64_t samples;
} AMDetailV1;

typedef struct {
    int64_t minute;
    const char *provider;
    const char *model;
    const char *session;
    const char *helper;
    int64_t fresh, cached, output, records;
    int64_t write, thinking, writesKnown, thinkingKnown;
    int64_t peak, longInput, last;
    int64_t priced, assumed;
    double inputUSD, cachedUSD, outputUSD, writeUSD;
    const AMModelProfile *shape;
    const AMDetailV1 *details;
    int32_t detailCount;
} AMBucketV1;

typedef void (*AMVisitBucketV1)(void *owner, const AMBucketV1 *bucket);
#endif
