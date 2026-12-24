#ifndef AM_PHONE_SERVER_H
#define AM_PHONE_SERVER_H
#include <stdint.h>
#include <stddef.h>
#ifdef __cplusplus
extern "C" {
#endif
// A single read-only resource behind the operator's private HTTPS proxy.
// No filenames, routing, uploads, commands, cookies or public bind option.
int am_claim_watcher(const char *path);
intptr_t am_phone_open(uint16_t port);
intptr_t am_phone_accept(intptr_t listener, const char *key);
void am_phone_reply(intptr_t client, const void *json, size_t count);
void am_phone_close(intptr_t listener);
#ifdef __cplusplus
}
#endif
#endif
