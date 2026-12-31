#ifndef AM_AI_CONNECTIONS_H
#define AM_AI_CONNECTIONS_H
#include <stdint.h>
#ifdef __cplusplus
extern "C" {
#endif

// A one-shot check of a bounded selection of current AI process lifetimes.
// No address, port, DNS name, traffic or payload leaves an OS adapter.
enum {
    AM_AI_TCP_LOCAL = 1,        // established, peer is loopback
    AM_AI_TCP_OTHER = 2,        // established, peer is not loopback
    AM_AI_LISTEN_LOCAL = 4,     // listening only on a loopback interface
    AM_AI_LISTEN_OTHER = 8,     // listening on a non-loopback or wildcard interface
    AM_AI_TCP_LIMIT = 128
};
typedef struct {
    int32_t pid;
    int32_t parent;
    uint64_t born;
    char name[64];
    int32_t flags;
    // 0 unavailable or lifetime mismatch, 1 complete, 2 partial (positive
    // evidence may be used, but absence must not be inferred).
    int32_t coverage;
} AMAIConnection;

// Input rows belong to the local collection only. Never accept caller-supplied
// identifiers over the wire, run programs or poll the network.
void am_ai_connections(AMAIConnection *rows, int32_t count);

#ifdef __cplusplus
}
#endif
#endif
