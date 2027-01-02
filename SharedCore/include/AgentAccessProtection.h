#ifndef AGENTMETER_AGENT_ACCESS_PROTECTION_H
#define AGENTMETER_AGENT_ACCESS_PROTECTION_H

#include <stddef.h>
#include <stdint.h>

#ifdef __cplusplus
extern "C" {
#endif

// Current user's Windows Local AppData. Returns UTF-16 code units excluding
// the trailing NUL, or zero if unavailable or the buffer is too small.
size_t am_access_local_data(uint16_t *output, size_t capacity);

// Windows current-user DPAPI for one hourly request-count bucket. Neither
// function opens files or prompts. Zero means unavailable or invalid input.
// A successful call returns the number of bytes written to output.
size_t am_access_bucket_seal(int32_t slot, const uint8_t *input, size_t length,
                             uint8_t *output, size_t capacity);
size_t am_access_bucket_open(int32_t slot, const uint8_t *input, size_t length,
                             uint8_t *output, size_t capacity);

#ifdef __cplusplus
}
#endif
#endif
