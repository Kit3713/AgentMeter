// Synthetic evidence only. No OS notification, clock, profile or network access.
#include <stdio.h>
#include "GlanceActivity.h"

#define CHECK(expr) do { if (!(expr)) { \
    fprintf(stderr, "Reminder check failed on line %d\n", __LINE__); \
    return 1; \
} } while (0)

static int run(int64_t start) {
    AMGlanceWait gate = {0};
    // Sweep all offsets through the 15-minute boundary. A pause forgets
    // the previous sample but cannot undo the previous notification.
    for (int delta = 3; delta <= 901; ++delta) {
        gate = (AMGlanceWait){0};
        CHECK(!am_glance_wait_update(&gate, 0, start-1, start+90, true));
        CHECK(am_glance_wait_update(&gate, 1, start, start+90, true));
        am_glance_wait_pause(&gate);
        int64_t now = start+delta;
        CHECK(!am_glance_wait_update(&gate, 0, now-1, now+90, true));
        CHECK(am_glance_wait_update(&gate, 1, now, now+90, true) == (delta >= 900));
    }

    gate = (AMGlanceWait){0};
    CHECK(!am_glance_wait_update(&gate, 2, start, start+90, true));
    CHECK(!am_glance_wait_update(&gate, 0, start+1, start+90, true));
    CHECK(!am_glance_wait_update(&gate, 1, start+90, start+180, true));
    CHECK(!am_glance_wait_update(&gate, -1, start+91, start+181, true));
    CHECK(!am_glance_wait_update(&gate, 1, start+92, start+182, true));
    CHECK(!am_glance_wait_update(&gate, 0, start+93, start+183, true));
    CHECK(am_glance_wait_update(&gate, 1, start+94, start+184, true));
    int64_t sent = start+94;
    for (int delta = 1; delta <= 3600; ++delta) {
        int64_t now = sent+delta;
        CHECK(am_glance_wait_update(&gate, 1, now, now+90, true) == (delta%1800 == 0));
    }
    for (int delta = 3601; delta <= 5500; ++delta) {
        int64_t now = sent+delta;
        CHECK(!am_glance_wait_update(&gate, 1, now, now+90, false));
    }

    // Quiet needs two distinct idle readings after sustained activity.
    // Re-reading the same cached sample cannot advance either duration.
    AMGlanceActivity work = {0};
    CHECK(!am_glance_activity_observe(&work, start, start+91, start, 1, 0));
    CHECK(!am_glance_activity_observe(&work, start+60, start+151, start+60, 1, 0));
    CHECK(!am_glance_activity_observe(&work, start+75, start+166, start+75, 0, 0));
    CHECK(!am_glance_activity_observe(&work, start+75, start+166, start+90, 0, 0));
    CHECK(am_glance_activity_observe(&work, start+90, start+181, start+90, 0, 0));
    CHECK(!am_glance_activity_observe(&work, start+105, start+196, start+105, 0, 0));
    return 0;
}

int main(void) {
    // Exercise both sides of the signed 32-bit timestamp boundary.
    if (run(1820000000LL) || run(2147483617LL) || run(3200000000LL)) return 1;
    puts("PASS waiting cooldown, expiry, repeat and quiet transitions on three timelines");
    return 0;
}
