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

// Request cancellation of this process's active, explicit disk write audit.
// Returns 0 if no such operation is running. Never controls an OS session by name.
int32_t am_engine_cancel_disk_audit(void);

// Each dashboard owns one reader. Calls on a reader are serialized. Never
// close it during a call. Buckets are emitted synchronously on the caller's
// thread. Discard pending buckets when the reply indicates an error.
void *am_engine_v1_reader(void);
void am_engine_v1_close(void *reader);
uint8_t *am_engine_v1_project(void *reader, const uint8_t *input, int64_t size,
    int64_t *output_size, void *owner, AMVisitBucketV1 visit);

// Scalar functions use -1 for unavailable values and allocate no buffers.
int64_t am_engine_v1_timed_rate(int64_t tokens, int64_t milliseconds);
// adjustment_ns is the signed total of native durations minus rounded ms.
int64_t am_engine_v1_timed_rate_precise(int64_t tokens, int64_t milliseconds, int64_t adjustment_ns);
int64_t am_engine_v1_reported_rate(int64_t milli_tokens_per_second, int64_t samples);
int64_t am_engine_v1_duration_ms(int64_t nanoseconds);
int64_t am_engine_v1_milli_units(double value);
int64_t am_engine_v1_prefill_tokens(int64_t explicit_count, int64_t fresh, int64_t cached);

// Scope names and labels are NUL-terminated UTF-8. Resolve a scope once per
// selection. A zero handle denotes an unsupported scope. State labels are
// borrowed static strings and must not be freed. Search consumes the display
// row only, using the caller's existing shortened session and helper labels.
int32_t am_engine_v1_agent_scope(const char *name);
int32_t am_engine_v1_agent_visible(int32_t scope, int64_t now, int64_t last,
    int32_t running, int32_t flagged, int32_t waiting, int32_t local, int32_t in_period);
const uint8_t *am_engine_v1_agent_state(int64_t now, int64_t last, int32_t running, int32_t waiting);
int32_t am_engine_v1_agent_matches(const char *key, const char *term, const uint8_t *row, int64_t size);

// Dashboard display slots use the v1 order. Detail slots start at 12.
// Return 1 for a detail key, 2 for a finish outcome, or 0 when unavailable.
int32_t am_engine_v1_detail_name(int32_t offset, char *output, int32_t capacity);
// Only numeric AMBucketV1 fields are read. cache_known = -1 denotes a legacy
// aggregate without observation counts. Missing results are always -1.
int64_t am_engine_v1_bucket_metric(const AMBucketV1 *bucket, int32_t slot,
    int64_t cache_known, int64_t sum, int64_t samples, int64_t duration_ms);
double am_engine_v1_cache_rate(int64_t fresh, int64_t cached, int64_t cache_known, int64_t records);
// 0 = unknown, 1 = partial, 2 = complete. Use -1 for an absent denominator.
int32_t am_engine_v1_cache_evidence(int64_t cached, int64_t cache_known, int64_t records);
#ifdef __cplusplus
}
#endif
