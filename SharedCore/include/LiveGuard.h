#ifndef AGENT_METER_LIVE_GUARD_H
#define AGENT_METER_LIVE_GUARD_H
#include <stdint.h>
#include <stddef.h>
#ifdef __cplusplus
extern "C" {
#endif

/* Internal, single-owner interface to a bounded opt-in watch. A bit describes
 * a fixed category, never a PID, a filename or a successful operation.
 * Only the reporter selects fixed local roots. No path comes from Fleet. */
enum {
    AM_GUARD_CODEX      = 1 << 0, /* ~/.codex/config.toml */
    AM_GUARD_CLAUDE     = 1 << 1, /* ~/.claude/settings.json */
    AM_GUARD_CLAUDE_MCP = 1 << 2, /* ~/.claude.json */
    AM_GUARD_GEMINI     = 1 << 3, /* ~/.gemini/settings.json */
    AM_GUARD_GROK       = 1 << 4, /* ~/.grok/config.toml */
    AM_GUARD_OLLAMA     = 1 << 5, /* ~/.ollama/server.json */
    AM_GUARD_POLICY     = 1 << 6, /* support/fleet-policy.json */
    AM_GUARD_HOSTS      = 1 << 7, /* system hosts file */
    AM_GUARD_STARTUP    = 1 << 8, /* user startup configuration */
    AM_GUARD_PROXY      = 1 << 9, /* supported proxy settings */
    AM_GUARD_TRUST      = 1 << 10, /* local trust configuration */
    AM_GUARD_AI         = (1 << 6) - 1,
    AM_GUARD_ALL        = (1 << 11) - 1
};

typedef struct AMLiveGuard AMLiveGuard;
typedef struct {
    uint32_t active;  /* requested categories currently armed */
    uint32_t changed; /* one or more relevant notices in this interval */
    uint32_t lost;    /* gap, ambiguous delivery or invalidated target */
} AMLiveNotice;

/* Input paths are absolute UTF-8 directories for the local user. Copy if
 * needed. Reject zero/unknown mask bits and invalid paths. NULL on failure.
 * Never open a target for content, spawn a process or ask for elevation. */
AMLiveGuard *am_live_guard_start(const char *home, const char *support, uint32_t mask);
/* No waiting for new events. Initialize all output fields on every call.
 * Return 1 on success, including partial or no coverage, 0 on fatal error.
 * A batch may coalesce events and is not a count of underlying changes.
 * Losing an armed category must surface as lost. Never recover silently. */
int32_t am_live_guard_poll(AMLiveGuard *guard, AMLiveNotice *notice);
/* Accepts NULL. Close all resources. No concurrent calls for one handle. */
void am_live_guard_stop(AMLiveGuard *guard);

/* Additional user-consented, limited file-access notices. Never inspect
 * file contents. Reads and audit rights are not proof of data transfer or
 * a particular actor. These four bits are in a separate namespace.
 * A category may have several fixed targets. Mark it lost if incomplete.
 * Return no source, rather than broadening scope or requesting privileges. */
enum {
    AM_ACCESS_SSH          = 1 << 0,
    AM_ACCESS_CLOUD        = 1 << 1,
    AM_ACCESS_ENVIRONMENT  = 1 << 2,
    AM_ACCESS_BROWSER      = 1 << 3,
    AM_ACCESS_ALL          = 15
};
typedef struct AMAccessWatch AMAccessWatch;
AMAccessWatch *am_access_watch_start(const char *home);
int32_t am_access_watch_poll(AMAccessWatch *watch, AMLiveNotice *notice);
void am_access_watch_stop(AMAccessWatch *watch);

/* Private desktop integration. Not an EngineRouter/CLI tool. The caller
 * owns the interactive OS identity check and keeps handles process-local. */
int32_t am_guard_desktop_v1(const uint8_t *input, size_t inputSize, uint8_t *output, size_t capacity);

#ifdef __cplusplus
}
#endif
#endif
