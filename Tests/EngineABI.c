#include <AgentMeterEngine.h>
#include <stdint.h>
#include <stdio.h>

static void count_bucket(void *context, const AMBucketV1 *bucket) {
    if (context && bucket) ++*(int *)context;
}

/* Use a C compiler and the public header on every host. Return a failure even
 * in optimized builds if the loaded binary has the wrong ABI or scalar widths. */
int main(void) {
    static const uint8_t query[] = "query";
    if (am_engine_v1_version() != 1 ||
        am_engine_v1_handles(query, sizeof query - 1) != 1 ||
        am_engine_v1_handles(NULL, 0) != 0 ||
        am_engine_v1_timed_rate(100, 4000) != 25 ||
        am_engine_v1_timed_rate(0, 1) != 0 ||
        am_engine_v1_timed_rate(1, 0) != -1 ||
        am_engine_v1_timed_rate(INT64_MAX, INT64_MAX) != 1000 ||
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
