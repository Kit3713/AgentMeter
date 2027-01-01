#pragma once
#include <stdbool.h>
#include <stdint.h>
#include <string.h>

// Only synthetic roles under the fixed test directory. Never accept paths
// from the caller, inspect file contents, or return a path in evidence.
static const struct { const char *path, *signal; } am_canaries[] = {
    {"/private/tmp/AgentMeter-ES-Fixture/startup.test", "startupChange"},
    {"/private/tmp/AgentMeter-ES-Fixture/hosts.test", "hostsChange"},
    {"/private/tmp/AgentMeter-ES-Fixture/permissions.test", "agentPermissionChange"},
    {"/private/tmp/AgentMeter-ES-Fixture/mcp.test", "mcpChange"}
};
enum { AMCanaryCount = sizeof am_canaries / sizeof *am_canaries,
       AMEventLimit = 64, AMMessageLimit = 256, AMWindow = 5 };

typedef struct { int32_t pid; uint64_t birth; } AMTestProcess; // Unix microseconds
typedef struct {
    int64_t at; // Unix seconds
    const char *signal;
    int32_t pid;
    uint64_t birth;
} AMTestEvent;
typedef struct {
    AMTestEvent rows[AMEventLimit];
    size_t count;
    uint64_t dropped; // detected gaps only
    bool subscribed, partial, limited;
} AMFixtureReport;

typedef struct {
    AMTestProcess target;
    uint64_t start;
    uint64_t last;
    unsigned delivered;
    bool seen;
    AMFixtureReport report;
} AMFixture;

static inline uint64_t am_fixture_micros(int64_t seconds, int64_t usec) {
    if (seconds < 1 || seconds > 4102444800LL || usec < 0 || usec >= 1000000) return 0;
    return (uint64_t)seconds*1000000 + (uint64_t)usec;
}

static inline bool am_fixture_valid(AMTestProcess target, uint64_t start) {
    return target.pid > 1 && target.birth && target.birth <= start && start < 4102444801000000ULL;
}

// Guard the message version before accessing the process start timestamp.
static inline bool am_fixture_header(AMFixture *s, uint32_t version, bool notify, bool write) {
    if (s->delivered >= AMMessageLimit || s->report.count >= AMEventLimit) {
        s->report.limited = s->report.partial = true;
        return false;
    }
    ++s->delivered;
    if (version >= 3 && notify && write) return true;
    s->report.partial = true;
    return false;
}

// There is exactly one event subscription. Check its sequence before
// discarding events. A rejected event must not count as a dropped message.
static inline bool am_fixture_accept(AMFixture *s, uint64_t seq, AMTestProcess actor,
                                     bool sameToken, uint64_t stamp) {
    if (s->seen && seq <= s->last) {
        s->report.partial = true;
        return false;
    }
    if (s->seen) {
        uint64_t gap = seq - s->last - 1;
        if (gap) {
            s->report.partial = true;
            s->report.dropped += gap; // monotonic, bounded by last sequence
        }
    } else if (seq != 0) {
        s->report.partial = true; // no prior baseline to quantify loss
    }
    s->last = seq;
    s->seen = true;
    bool valid = sameToken && am_fixture_valid(s->target,s->start) && s->target.pid == actor.pid &&
                 s->target.birth == actor.birth && stamp >= s->start &&
                 stamp-s->start < AMWindow*1000000ULL;
    if (!valid) s->report.partial = true;
    return valid;
}

static inline void am_fixture_write(AMFixture *s, uint64_t stamp, const char *path, size_t length) {
    for (size_t i = 0; i < AMCanaryCount; ++i) {
        const char *expected = am_canaries[i].path;
        if (!path || length != strlen(expected) || memcmp(path,expected,length)) continue;
        AMFixtureReport *r = &s->report;
        if (r->count == AMEventLimit) {
            r->limited = r->partial = true;
            return;
        }
        r->rows[r->count++] = (AMTestEvent){(int64_t)(stamp/1000000),am_canaries[i].signal,
                                          s->target.pid,s->target.birth};
        return;
    }
    s->report.partial = true;
}

static inline AMFixtureReport am_fixture_finish(AMFixture *s, bool subscribed, bool drained, bool deleted) {
    if (!subscribed || !deleted) return (AMFixtureReport){.partial = true};
    s->report.subscribed = true;
    if (!drained || !s->report.count) s->report.partial = true;
    return s->report;
}
