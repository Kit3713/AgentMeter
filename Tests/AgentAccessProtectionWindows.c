/* This fixture uses only bytes created in this process. It never opens
 * the access journal or reads, writes or displays an account path. */
#include "AgentAccessProtection.h"
#include <stdint.h>
#include <stdio.h>
#include <string.h>

#define CHECK(condition) do { if (!(condition)) { \
    fprintf(stderr, "Synthetic access journal check failed at line %d\n", __LINE__); \
    return 1; \
} } while (0)

int main(void) {
    uint8_t input[512], sealed[8192], result[512];
    for (size_t i = 0; i < sizeof input; ++i) input[i] = (uint8_t)((i * 7u + 3u) & 255u);
    for (int32_t slot = 0; slot < 24; ++slot) {
        size_t length = slot == 0 ? 1u : slot == 23 ? sizeof input : 307u;
        size_t used = am_access_bucket_seal(slot, input, length, sealed, sizeof sealed);
        CHECK(used > 0 && used <= sizeof sealed);
        CHECK(used != length || memcmp(sealed, input, length) != 0);
        memset(result, 0, sizeof result);
        size_t read = am_access_bucket_open(slot, sealed, used, result, sizeof result);
        CHECK(read == length && memcmp(result, input, length) == 0);
    }
    CHECK(am_access_bucket_seal(24, input, 1, sealed, sizeof sealed) == 0);
    CHECK(am_access_bucket_seal(-1, input, 1, sealed, sizeof sealed) == 0);
    CHECK(am_access_bucket_seal(0, input, 0, sealed, sizeof sealed) == 0);
    CHECK(am_access_bucket_seal(0, input, 1, sealed, sizeof sealed - 1) == 0);
    puts("PASS Windows DPAPI synthetic request counts in all 24 slots and input bounds");
    return 0;
}
