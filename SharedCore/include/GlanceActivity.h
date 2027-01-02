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
#endif
