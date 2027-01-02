#ifndef AM_GLANCE_ACTIVITY_H
#define AM_GLANCE_ACTIVITY_H
#include <stdint.h>
#include <stdbool.h>

/* Desktop-only, opt-in transition. The engine supplies activityAt only
   with complete coverage. Require different source samples, no evidence
   gap and two non-waiting idle reports spanning at least 15 seconds. An
   unchanged cache, a quit or a sleep never counts as finished work. */
typedef struct {
    int64_t at, until, began, idle;
    bool qualified;
} AMGlanceActivity;
static inline bool am_glance_activity_observe(AMGlanceActivity *g, int64_t at,
        int64_t until, int64_t now, int busy, int waiting) {
    const AMGlanceActivity empty = {0, 0, 0, 0, false};
    if (!g) return false;
    if (now <= 0 || now > 4102444800LL || at <= 0 || at > now + 10 ||
        at < now - 150 || until <= now || until > now + 161 ||
        busy < 0 || waiting != 0) {
        *g = empty;
        return false;
    }
    if (now >= g->until || at < g->at || at > g->at + 150) *g = empty;
    if (at == g->at) {
        /* A pinned host can have a newer reading than the oldest one
           in a Fleet. Don't extend an episode from an unchanged minimum. */
        if (until < g->until) g->until = until;
        if (busy > 0) g->idle = 0;
        return false;
    }
    g->at = at;
    g->until = until;
    if (busy > 0) {
        if (!g->began) g->began = at;
        if (at - g->began >= 60) g->qualified = true;
        g->idle = 0;
    } else if (!g->qualified) {
        g->began = 0;
    } else if (!g->idle) {
        g->idle = at;
    } else if (at - g->idle >= 15) {
        *g = empty;
        return true;
    }
    return false;
}
/* One reminder for the transition from no confirmed waits to waiting,
   never merely because a pin opened. Optional reminders are bounded by
   both continuous current evidence and the last actual notification. */
typedef struct {
    int64_t observed, until, sent;
    bool waiting, announced;
} AMGlanceWait;

static inline void am_glance_wait_pause(AMGlanceWait *state) {
    if (!state) return;
    state->observed = state->until = 0;
    state->waiting = state->announced = false;
}

static inline bool am_glance_wait_update(AMGlanceWait *state, int count,
        int64_t now, int64_t until, bool remind) {
    if (!state) return false;
    if (now <= 0 || now > 4102444800LL || until <= now || count < 0) {
        am_glance_wait_pause(state);
        return false;
    }
    if (now < state->sent) state->sent = 0;
    if (state->observed == 0 || now < state->observed || now >= state->until ||
        now - state->observed > 150) {
        state->observed = now;
        state->until = until;
        state->announced = false;
        state->waiting = count > 0;
        return false;
    }
    const bool wasWaiting = state->waiting;
    state->observed = now;
    state->until = until;
    state->waiting = count > 0;
    if (!state->waiting) {
        state->announced = false;
        return false;
    }
    if (wasWaiting && (!remind || !state->announced || now - state->sent < 1800)) return false;
    if (state->sent && now - state->sent < 900) return false;
    state->sent = now;
    state->announced = true;
    return true;
}
#endif
