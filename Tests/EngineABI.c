#include <AgentMeterEngine.h>
#include <stdint.h>
#include <stdio.h>
#include <string.h>

static void count_bucket(void *context, const AMBucketV1 *bucket) {
    if (context && bucket) ++*(int *)context;
}

/* Use a C compiler and the public header on every host. Return a failure even
 * in optimized builds if the loaded binary has the wrong ABI or scalar widths. */
int main(void) {
    static const uint8_t query[] = "query";
    static const uint8_t session[] = "{\"lastModel\":\"example\"}";
    const int32_t attention = am_engine_v1_agent_scope("attention");
    AMBucketV1 bucket = {0};
    bucket.fresh = 9;
    bucket.output = 5;
    bucket.records = 2;
    char detail[64];
    if (!attention || am_engine_v1_agent_scope("invalid") ||
        !am_engine_v1_agent_visible(attention, 1000, 101, 0, 1, 0, 0, 0) ||
        am_engine_v1_agent_visible(attention, 1000, 100, 0, 1, 0, 0, 0) ||
        strcmp((const char *)am_engine_v1_agent_state(1000, 900, 0, 0), "recent") ||
        !am_engine_v1_agent_matches("alias", " EXAMPLE ", session, sizeof session-1) ||
        am_engine_v1_agent_matches("alias", "EXAMPLE", session, INT64_MAX) ||
        !am_engine_v1_detail_name(4,detail,sizeof detail) || strcmp(detail,"turn-ms") ||
        am_engine_v1_detail_name(4,detail,1) ||
        am_engine_v1_bucket_metric(&bucket,11,0,0,0,0) != 3 ||
        am_engine_v1_bucket_metric(&bucket,16,0,5,2,0) != 3 ||
        am_engine_v1_bucket_metric(NULL,0,0,0,0,0) != -1 ||
        am_engine_v1_cache_evidence(0,0,1) != 0 ||
        am_engine_v1_cache_evidence(4,-1,-1) != 1 ||
        am_engine_v1_cache_evidence(0,1,1) != 2 ||
        am_engine_v1_cache_rate(10,0,0,1) != -1 ||
        am_engine_v1_cache_rate(10,0,1,1) != 0) {
        fputs("AgentMeterEngine activity and measurement ABI mismatch\n", stderr);
        return 1;
    }
    if (am_engine_v1_version() != 1 ||
        am_engine_v1_handles(query, sizeof query - 1) != 1 ||
        am_engine_v1_handles(NULL, 0) != 0 ||
        am_engine_v1_timed_rate(100, 4000) != 25 ||
        am_engine_v1_timed_rate(0, 1) != 0 ||
        am_engine_v1_timed_rate(1, 0) != -1 ||
        am_engine_v1_timed_rate(INT64_MAX, INT64_MAX) != 1000 ||
        am_engine_v1_timed_rate_precise(1, 0, 400000) != 2500 ||
        am_engine_v1_timed_rate_precise(2, 1, -400000) != 3333 ||
        am_engine_v1_timed_rate_precise(40, 2, -875000) != 35556 ||
        am_engine_v1_reported_rate(23750, 1) != 24 ||
        am_engine_v1_milli_units(0.125) != 125 ||
        am_engine_v1_duration_ms(500000) != 1 ||
        am_engine_v1_prefill_tokens(-1, 20, 30) != -1) {
        fputs("AgentMeterEngine ABI v1 mismatch\n", stderr);
        return 1;
    }

    /* Invalid lengths must fail before dereferencing any input bytes. Bad
     * JSON returns an owned reply, so this also checks cross-language free. */
    int64_t length = -1;
    if (am_engine_v1_request(NULL, 1, &length) || length ||
        am_engine_v1_request(query, INT64_MAX, &length) || length ||
        am_engine_v1_request(query, sizeof query - 1, NULL)) return 1;
    uint8_t *error = am_engine_v1_request(query, sizeof query - 1, &length);
    const int valid = error && length > 1 && length < 1024 &&
                      error[0] == '{' && error[length - 1] == '}';
    am_engine_v1_free(error);
    am_engine_v1_free(NULL);
    if (!valid) return 1;

    void *reader = am_engine_v1_reader();
    if (!reader) return 1;
    int visits = 0;
    length = -1;
    uint8_t *missing = am_engine_v1_project(reader, query, sizeof query - 1,
                                           &length, &visits, NULL);
    const int rejected = !missing && length == 0;
    am_engine_v1_free(missing);
    /* A malformed rendering request must never publish partial buckets. */
    error = am_engine_v1_project(reader, query, sizeof query - 1,
                                 &length, &visits, count_bucket);
    const int no_buckets = error && length > 1 && !visits;
    am_engine_v1_free(error);
    am_engine_v1_close(reader);
    am_engine_v1_close(NULL);
    if (!rejected || !no_buckets) return 1;
    return 0;
}
