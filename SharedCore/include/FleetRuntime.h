#ifndef AGENTMETER_FLEET_RUNTIME_H
#define AGENTMETER_FLEET_RUNTIME_H

#include <stddef.h>
#include <stdint.h>

#ifdef __cplusplus
extern "C" {
#endif

typedef enum {
    AM_LMSTUDIO_LIST = 1,
    AM_LMSTUDIO_LOAD,
    AM_LMSTUDIO_UNLOAD
} AMRuntimeOperation;

// Linux only. No caller-supplied address or headers. Returns the number of
// bytes of a complete response, or zero on failure or unavailable transport.
int32_t am_lmstudio_request(AMRuntimeOperation op, const uint8_t *body, size_t length,
                            uint8_t *response, size_t capacity);

#if defined(__linux__)
// Bounded HTTPS release reads, with no dependency on Swift FoundationNetworking.
// The caller supplies either a metadata buffer or a new private staging file.
int32_t am_release_read(const char *url, uint8_t *response, size_t capacity, int32_t fd);
#endif

#ifdef __cplusplus
}
#endif
#endif
