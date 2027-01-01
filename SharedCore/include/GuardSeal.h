#ifndef AGENTMETER_GUARD_SEAL_H
#define AGENTMETER_GUARD_SEAL_H

#include <stddef.h>
#include <stdint.h>

#ifdef __cplusplus
extern "C" {
#endif

// The caller supplies the pinned, unsigned big-endian 384-byte RSA modulus.
// Exponent 65537, OAEP and MGF1 with SHA-256, empty label. Accepts 1..300
// bytes. Returns 1 after writing exactly 384 bytes, or 0 with output untouched.
int32_t am_guard_seal(const uint8_t *modulus, size_t modulus_size,
                      const uint8_t *input, size_t input_size,
                      uint8_t *output, size_t output_size);

#ifdef __cplusplus
}
#endif
#endif
