#ifndef AGENTMETER_FLEET_PRIVACY_H
#define AGENTMETER_FLEET_PRIVACY_H
#include <stddef.h>
#include <stdint.h>

#ifdef __cplusplus
extern "C" {
#endif

// One-shot platform HMAC-SHA256. Returns 1 only for a full 32-byte result.
// An unsupported platform or a missing provider returns 0.
int32_t am_fleet_hmac_sha256(const uint8_t *key, size_t key_count,
                             const uint8_t *input, size_t input_count,
                             uint8_t *output, size_t output_count);

// Return 1 only after writing a complete SHA-256 digest of a non-empty release file.
int32_t am_update_sha256(const uint8_t *input, size_t size, uint8_t *output, size_t capacity);

#ifdef __cplusplus
}
#endif
#endif
