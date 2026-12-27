#pragma once
#include <stdint.h>
#include "EngineTypes.h"

// The in-process v1 bridge takes a bounded UTF-8 JSON document and returns
// one UTF-8 reply. Input memory is borrowed only for the duration of the call.
// Release a successful allocation exactly once with am_engine_v1_free.
// Neither a local socket nor the phone server accepts these requests.
#ifdef __cplusplus
extern "C" {
#endif
uint32_t am_engine_v1_version(void);
int32_t am_engine_v1_handles(const uint8_t *name, int64_t length);
uint8_t *am_engine_v1_request(const uint8_t *input, int64_t size, int64_t *output_size);
void am_engine_v1_free(uint8_t *buffer);

// Each dashboard owns one reader. Calls on a reader are serialized. Never
// close it during a call. Buckets are emitted synchronously on the caller's
// thread. Discard pending buckets when the reply indicates an error.
void *am_engine_v1_reader(void);
void am_engine_v1_close(void *reader);
uint8_t *am_engine_v1_project(void *reader, const uint8_t *input, int64_t size,
    int64_t *output_size, void *owner, AMVisitBucketV1 visit);

// Scalar functions use -1 for unavailable values and allocate no buffers.
int64_t am_engine_v1_timed_rate(int64_t tokens, int64_t milliseconds);
int64_t am_engine_v1_reported_rate(int64_t milli_tokens_per_second, int64_t samples);
int64_t am_engine_v1_duration_ms(int64_t nanoseconds);
int64_t am_engine_v1_milli_units(double value);
int64_t am_engine_v1_prefill_tokens(int64_t explicit_count, int64_t fresh, int64_t cached);
#ifdef __cplusplus
}
#endif
