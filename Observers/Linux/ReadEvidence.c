#include "ReadEvidence.h"
#include <string.h>

static int same_root(AMReadRoot a, AMReadRoot b) {
    return a.pid > 0 && a.birth != 0 && a.pid == b.pid && a.birth == b.birth;
}

AMReadCoverage am_reduce_linux_fixture(const AMReadWindow *w,
                                      const AMFixtureFile *files, size_t file_count,
                                      const AMFixtureEvent *events, size_t event_count,
                                      AMReadSummary *out) {
    static const char names[AM_READ_SIGNAL_LIMIT][16] = {
        "sshRead", "browserRead", "cloudRead", "environmentRead"
    };
    if (!out) return AM_READ_UNAVAILABLE;
    memset(out, 0, sizeof *out);
    if (!w || w->authorized != 1 || !w->epoch ||
        (w->source != AM_READ_COMPLETE && w->source != AM_READ_PARTIAL) ||
        !same_root(w->granted, w->first) || !same_root(w->granted, w->last) ||
        w->from < 1 || w->until <= w->from || w->until > w->now || w->now >= w->expires ||
        !files || !file_count || file_count > AM_READ_BATCH_LIMIT ||
        (event_count && !events)) return AM_READ_UNAVAILABLE;

    /* Never scan an unbounded buffer or silently accept just its prefix. */
    if (event_count > AM_READ_BATCH_LIMIT) return AM_READ_PARTIAL;
    AMReadCoverage coverage = w->source;
    if (w->lost || w->attempted != event_count) coverage = AM_READ_PARTIAL;
    for (size_t i = 0; i < file_count; ++i) {
        if (!files[i].generation || files[i].kind < AM_FIXTURE_ORDINARY ||
            files[i].kind > AM_FIXTURE_ENVIRONMENT) coverage = AM_READ_PARTIAL;
    }

    int64_t latest[AM_READ_SIGNAL_LIMIT] = {0};
    for (size_t i = 0; i < event_count; ++i) {
        const AMFixtureEvent *e = events + i;
        if (e->epoch != w->epoch || !e->sequence || e->sequence > w->attempted ||
            e->at < w->from || e->at >= w->until ||
            !same_root(w->granted, e->started) || !same_root(w->granted, e->finished)) {
            coverage = AM_READ_PARTIAL;
            continue;
        }

        /* Duplicates can conflict. Neither copy can support a signal. The
         * bounded scan also works with sparse, out-of-order sequence IDs. */
        int unique = 1;
        for (size_t j = 0; j < event_count; ++j) {
            if (i != j && events[j].epoch == w->epoch && events[j].sequence == e->sequence) {
                unique = 0;
                break;
            }
        }
        if (!unique) {
            coverage = AM_READ_PARTIAL;
            continue;
        }
        if (e->operation == AM_OPEN_ONLY || e->operation == AM_WRITE_COMPLETION) continue;
        if (e->operation != AM_READ_COMPLETION) {
            coverage = AM_READ_PARTIAL;
            continue;
        }
        if (e->result <= 0) continue;
        if (e->result > INT64_C(0x7ffff000) || e->slot >= file_count ||
            !e->generation || files[e->slot].generation != e->generation) {
            coverage = AM_READ_PARTIAL;
            continue;
        }
        size_t index;
        switch (files[e->slot].kind) {
            case AM_FIXTURE_ORDINARY: continue;
            case AM_FIXTURE_SSH: index = 0; break;
            case AM_FIXTURE_BROWSER: index = 1; break;
            case AM_FIXTURE_CLOUD: index = 2; break;
            case AM_FIXTURE_ENVIRONMENT: index = 3; break;
            default:
                coverage = AM_READ_PARTIAL;
                continue;
        }
        if (e->at > latest[index]) latest[index] = e->at;
    }

    for (size_t i = 0; i < AM_READ_SIGNAL_LIMIT; ++i) {
        if (!latest[i]) continue;
        AMReadSignal *signal = &out->signals[out->count++];
        signal->at = latest[i];
        memcpy(signal->signal, names[i], sizeof signal->signal);
        signal->pid = w->granted.pid;
        signal->birth = w->granted.birth;
    }
    return coverage;
}
