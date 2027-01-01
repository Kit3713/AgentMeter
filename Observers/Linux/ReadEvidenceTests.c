#include "ReadEvidence.h"
#include <stdio.h>
#include <stdlib.h>
#include <string.h>

/* No files, child processes, kernel APIs, credentials or wall clock. */
#define CHECK(test) do { if (!(test)) { fprintf(stderr, "ReadEvidenceTests line %d\n", __LINE__); exit(1); } } while (0)
#define COUNT(a) (sizeof(a) / sizeof((a)[0]))

static const AMReadRoot root = {404, UINT64_C(0x100000007)};
static const AMFixtureFile files[] = {
    {AM_FIXTURE_ORDINARY, 83}, {AM_FIXTURE_CLOUD, 25}, {AM_FIXTURE_ENVIRONMENT, 26},
    {AM_FIXTURE_SSH, 29}, {AM_FIXTURE_BROWSER, 19}
};

static AMReadWindow window(size_t count) {
    return (AMReadWindow){
        .granted = root, .first = root, .last = root,
        .from = 1800000000, .until = 1800000060, .now = 1800000061, .expires = 1800000100,
        .epoch = 93, .attempted = count, .source = AM_READ_COMPLETE, .authorized = 1
    };
}

static AMFixtureEvent event(uint64_t sequence, uint32_t slot, int seconds) {
    CHECK(slot < COUNT(files));
    return (AMFixtureEvent){
        .epoch = 93, .sequence = sequence, .started = root, .finished = root,
        .at = 1800000000 + seconds, .operation = AM_READ_COMPLETION,
        .slot = slot, .generation = files[slot].generation, .result = 1
    };
}

static AMReadSummary reduce(AMReadWindow w, const AMFixtureEvent *events, size_t n,
                            AMReadCoverage expected, size_t hits) {
    AMReadSummary out;
    memset(&out, 0xab, sizeof out);
    CHECK(am_reduce_linux_fixture(&w, files, COUNT(files), events, n, &out) == expected);
    CHECK(out.count == hits && hits <= AM_READ_SIGNAL_LIMIT);
    for (size_t i = 0; i < hits; ++i) {
        CHECK(out.signals[i].pid == root.pid && out.signals[i].birth == root.birth);
        CHECK(out.signals[i].at >= w.from && out.signals[i].at < w.until);
        CHECK(out.signals[i].signal[15] == 0);
    }
    for (size_t i = hits; i < AM_READ_SIGNAL_LIMIT; ++i) {
        const AMReadSignal *s = &out.signals[i];
        CHECK(!s->pid && !s->birth && !s->at && !s->signal[0]);
    }
    return out;
}

static void classification(void) {
    AMFixtureEvent data[] = {
        event(4, 2, 1), event(5, 3, 45), event(1, 1, 0), event(3, 4, 59),
        event(2, 3, 7), event(6, 0, 22), event(7, 3, 45)
    };
    AMReadSummary out = reduce(window(COUNT(data)), data, COUNT(data), AM_READ_COMPLETE, 4);
    const char *expected[] = {"sshRead", "browserRead", "cloudRead", "environmentRead"};
    const int seconds[] = {45, 59, 0, 1};
    for (size_t i = 0; i < COUNT(expected); ++i) {
        CHECK(strcmp(out.signals[i].signal, expected[i]) == 0);
        CHECK(out.signals[i].at == 1800000000 + seconds[i]);
    }
    AMFixtureEvent silent[] = {event(1, 3, 1), event(2, 2, 2), event(3, 4, 3), event(4, 1, 4)};
    silent[0].operation = AM_OPEN_ONLY;
    silent[1].operation = AM_WRITE_COMPLETION;
    silent[2].result = 0;
    silent[3].result = -1;
    reduce(window(4), silent, 4, AM_READ_COMPLETE, 0);
}

static void identity_and_scope(void) {
    AMFixtureEvent e = event(1, 3, 20);
    AMReadWindow w = window(1);
    w.authorized = 0;
    reduce(w, &e, 1, AM_READ_UNAVAILABLE, 0);
    w = window(1); w.first.birth++;
    reduce(w, &e, 1, AM_READ_UNAVAILABLE, 0);
    w = window(1); w.last.pid++;
    reduce(w, &e, 1, AM_READ_UNAVAILABLE, 0);
    w = window(1); w.first.birth = w.last.birth = w.granted.birth = 0;
    reduce(w, &e, 1, AM_READ_UNAVAILABLE, 0);
    w = window(1); w.now = w.expires;
    reduce(w, &e, 1, AM_READ_UNAVAILABLE, 0);
    w = window(1); w.now = w.until - 1;
    reduce(w, &e, 1, AM_READ_UNAVAILABLE, 0);
    w = window(1); w.source = AM_READ_UNAVAILABLE;
    reduce(w, &e, 1, AM_READ_UNAVAILABLE, 0);
    w = window(1); w.epoch = 0;
    reduce(w, &e, 1, AM_READ_UNAVAILABLE, 0);

    /* One valid event survives each bad neighbor. */
    AMFixtureEvent pair[] = {event(1, 1, 10), event(2, 3, 10)};
    for (int test = 0; test < 12; ++test) {
        AMFixtureEvent bad = event(2, 3, 10);
        switch (test) {
            case 0: bad.started.pid++; break;
            case 1: bad.finished.birth = 7; break; /* same low 32 bits */
            case 2: bad.generation++; break;
            case 3: bad.slot = UINT32_MAX; break;
            case 4: bad.at = 1799999999; break;
            case 5: bad.at = 1800000060; break;
            case 6: bad.epoch--; break;
            case 7: bad.sequence = 0; break;
            case 8: bad.sequence = UINT64_MAX; break;
            case 9: bad.operation = AM_OPERATION_UNKNOWN; break;
            case 10: bad.result = INT64_MAX; break;
            case 11: bad.finished.pid++; break;
        }
        pair[1] = bad;
        AMReadSummary out = reduce(window(2), pair, 2, AM_READ_PARTIAL, 1);
        CHECK(strcmp(out.signals[0].signal, "cloudRead") == 0);
    }
}

static void gaps_and_bounds(void) {
    reduce(window(0), NULL, 0, AM_READ_COMPLETE, 0);
    reduce(window(1), NULL, 0, AM_READ_PARTIAL, 0);
    reduce(window(1), NULL, 1, AM_READ_UNAVAILABLE, 0);
    AMReadWindow w = window(0);
    w.source = AM_READ_PARTIAL;
    reduce(w, NULL, 0, AM_READ_PARTIAL, 0);
    AMFixtureEvent e = event(1, 2, 10);
    w = window(1); w.lost = 1;
    reduce(w, &e, 1, AM_READ_PARTIAL, 1);
    reduce(window(2), &e, 1, AM_READ_PARTIAL, 1); /* trailing loss */
    e.sequence = 2;
    reduce(window(2), &e, 1, AM_READ_PARTIAL, 1); /* leading loss */
    AMFixtureEvent pair[] = {event(1, 3, 11), event(3, 2, 12)};
    reduce(window(3), pair, 2, AM_READ_PARTIAL, 2);
    pair[1].sequence = 1;
    reduce(window(2), pair, 2, AM_READ_PARTIAL, 0); /* contradictory replay */
    AMFixtureEvent full[AM_READ_BATCH_LIMIT];
    for (size_t i = 0; i < COUNT(full); ++i) full[i] = event(i+1, 3, 18);
    reduce(window(COUNT(full)), full, COUNT(full), AM_READ_COMPLETE, 1);
    reduce(window(COUNT(full)+1), full, COUNT(full)+1, AM_READ_PARTIAL, 0);
    AMReadSummary out;
    AMFixtureFile unknown = {AM_FIXTURE_UNKNOWN, 0};
    CHECK(am_reduce_linux_fixture(&w, &unknown, 1, NULL, 0, &out) == AM_READ_PARTIAL);
    CHECK(!out.count);
    CHECK(am_reduce_linux_fixture(&w, files, COUNT(files), NULL, 0, NULL) == AM_READ_UNAVAILABLE);
}

int main(void) {
    classification();
    identity_and_scope();
    gaps_and_bounds();
    puts("Linux synthetic read evidence tests passed");
    return 0;
}
