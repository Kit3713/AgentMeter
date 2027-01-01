#define _GNU_SOURCE
#include "AccessRecord.h"
#include <errno.h>
#include <stdio.h>
#include <stdlib.h>
#include <string.h>
#include <sys/wait.h>
#include <time.h>
#include <unistd.h>

#define CHECK(test) do { if (!(test)) { fprintf(stderr, "AccessProbeTests line %d\n", __LINE__); exit(1); } } while (0)

#ifdef AM_PROBE_ENGINE
extern void am_linux_test_signal(int32_t pid, uint64_t birth, int64_t at, int64_t now,
                                 const char *signal);
#endif

static AMAccessProbe *begin(int fd) {
    AMAccessProbe *p = am_linux_probe_begin(fd);
    CHECK(p != NULL);
    return p;
}

static void decoder_controls(void) {
    /* Synthesize loss rather than filling a real kernel queue. */
    struct fanotify_event_metadata m = {.vers = FANOTIFY_METADATA_VERSION,
        .metadata_len = sizeof m, .pid = 41, .mask = FAN_ACCESS, .fd = FAN_NOFD};
    struct fanotify_event_info_fid fid = {0};
    const fsid_t fs = {0};
    struct file_handle *key = calloc(1, sizeof *key + 4);
    CHECK(key != NULL);
    key->handle_bytes = 4;
    key->handle_type = 1;
    key->f_handle[0] = 5;
    fid.hdr.info_type = FAN_EVENT_INFO_TYPE_FID;
    fid.hdr.len = sizeof fid + sizeof *key + 4;
    unsigned char bytes[sizeof m + sizeof fid + sizeof *key + 4];
    m.event_len = sizeof bytes;
    memcpy(bytes, &m, sizeof m);
    memcpy(bytes + sizeof m, &fid, sizeof fid);
    memcpy(bytes + sizeof m + sizeof fid, key, sizeof *key + 4);
    CHECK(am_linux_access_record(41, &fs, key, bytes, sizeof bytes) == AM_PROBE_SELF_ACCESS);
    for (size_t n = 0; n < sizeof bytes; ++n)
        CHECK(am_linux_access_record(41, &fs, key, bytes, n) == AM_PROBE_PARTIAL);
    key->f_handle[0]++;
    CHECK(am_linux_access_record(41, &fs, key, bytes, sizeof bytes) == AM_PROBE_PARTIAL);
    key->f_handle[0]--;
    m.pid = 0;
    memcpy(bytes, &m, sizeof m);
    CHECK(am_linux_access_record(41, &fs, key, bytes, sizeof bytes) == AM_PROBE_PARTIAL);
    m.pid = 41;
    m.mask = FAN_Q_OVERFLOW;
    memcpy(bytes, &m, sizeof m);
    CHECK(am_linux_access_record(41, &fs, key, bytes, sizeof bytes) == AM_PROBE_PARTIAL);
    m.mask = FAN_ACCESS;
    memcpy(bytes, &m, sizeof m);
    struct file_handle invalid = {.handle_bytes = UINT32_MAX, .handle_type = 1};
    memcpy(bytes + sizeof m + sizeof fid, &invalid, sizeof invalid);
    CHECK(am_linux_access_record(41, &fs, key, bytes, sizeof bytes) == AM_PROBE_PARTIAL);
    free(key);
    puts("PASS Linux decoder controls for truncation, binding mismatch, hidden PID, overflow and length");
}

int main(void) {
    decoder_controls();
    const AMReadRoot actor = am_linux_self();
    CHECK(actor.pid > 0 && actor.birth != 0);
    char name[] = "am-canary-XXXXXX";
    int fd = mkstemp(name);
    CHECK(fd >= 0 && unlink(name) == 0);
    CHECK(am_linux_probe_begin(fd) == NULL && errno == EACCES);
    CHECK(am_linux_probe_end(NULL, actor) == AM_PROBE_UNAVAILABLE);
    CHECK(write(fd, "x", 1) == 1);

    AMAccessProbe *p = am_linux_probe_begin(fd);
    if (!p) {
        const int reason = errno;
        printf("UNAVAILABLE Linux private-inode fanotify probe (errno %d)\n", reason);
        close(fd);
        return reason == EPERM || reason == EACCES || reason == ENOSYS || reason == EINVAL ||
            reason == EOPNOTSUPP || reason == ENODEV || reason == EOVERFLOW ? 77 : 1;
    }
    CHECK(am_linux_probe_end(p, actor) == AM_PROBE_NO_ACCESS);

    char value;
    p = begin(fd);
    CHECK(pread(fd, &value, 1, 1) == 0);
    CHECK(am_linux_probe_end(p, actor) == AM_PROBE_NO_ACCESS);

    p = begin(fd);
    CHECK(pwrite(fd, "x", 1, 0) == 1);
    CHECK(am_linux_probe_end(p, actor) == AM_PROBE_NO_ACCESS);

    p = begin(fd);
    CHECK(pread(fd, &value, 1, 0) == 1);
    AMReadRoot reused = actor;
    reused.birth++;
    CHECK(am_linux_probe_end(p, reused) == AM_PROBE_UNAVAILABLE);

    /* Read our synthetic byte from a second process. Its access cannot be
     * attributed to the listener, even if a restricted kernel hides its PID. */
    p = begin(fd);
    pid_t child = fork();
    CHECK(child >= 0);
    if (!child) _exit(pread(fd, &value, 1, 0) == 1 ? 0 : 1);
    int status;
    CHECK(waitpid(child, &status, 0) == child && WIFEXITED(status) && WEXITSTATUS(status) == 0);
    CHECK(am_linux_probe_end(p, actor) == AM_PROBE_PARTIAL);

    /* For this cooperative helper only, the successful byte count comes
     * from its own syscall. A normal fanotify event contains no byte count. */
    struct timespec before, after;
    CHECK(clock_gettime(CLOCK_MONOTONIC, &before) == 0);
    p = begin(fd);
    AMFixtureEvent e = {.epoch = 1, .sequence = 1, .generation = 1, .operation = AM_READ_COMPLETION};
    e.started = am_linux_self();
    int64_t start = time(NULL);
    e.result = pread(fd, &value, 1, 0);
    e.at = time(NULL);
    e.finished = am_linux_self();
    CHECK(e.result == 1 && value == 'x');
    CHECK(am_linux_probe_end(p, actor) == AM_PROBE_SELF_ACCESS);
    CHECK(clock_gettime(CLOCK_MONOTONIC, &after) == 0);
    CHECK(close(fd) == 0);

    /* The reducer only accepts closed windows in integer Unix seconds. */
    struct timespec deadline = {.tv_sec = e.at + 1}, now;
    CHECK(clock_nanosleep(CLOCK_REALTIME, TIMER_ABSTIME, &deadline, NULL) == 0);
    CHECK(clock_gettime(CLOCK_REALTIME, &now) == 0);
    AMReadWindow w = {.granted = actor, .first = actor, .last = am_linux_self(),
        .from = start, .until = e.at + 1, .now = now.tv_sec, .expires = start + 10,
        .epoch = 1, .attempted = 1, .source = AM_READ_COMPLETE, .authorized = 1};
    AMFixtureFile synthetic = {AM_FIXTURE_CLOUD, 1};
    AMReadSummary out;
    CHECK(am_reduce_linux_fixture(&w, &synthetic, 1, &e, 1, &out) == AM_READ_COMPLETE);
    CHECK(out.count == 1 && strcmp(out.signals[0].signal, "cloudRead") == 0);
    CHECK(out.signals[0].pid == actor.pid && out.signals[0].birth == actor.birth);
#ifdef AM_PROBE_ENGINE
    am_linux_test_signal(out.signals[0].pid, out.signals[0].birth, out.signals[0].at,
                         w.now, out.signals[0].signal);
#endif
    synthetic.kind = AM_FIXTURE_ORDINARY;
    CHECK(am_reduce_linux_fixture(&w, &synthetic, 1, &e, 1, &out) == AM_READ_COMPLETE && !out.count);
    puts("PASS Linux private-inode FAN_ACCESS, one-byte self read, file ID, PID and birth");
    puts("PASS empty queue, EOF, write, wrong birth, other reader, ordinary class, unavailable");
    printf("Single positive probe (setup through close of event queue) %.3f ms\n",
           (double)(after.tv_sec - before.tv_sec) * 1000.0 +
           (double)(after.tv_nsec - before.tv_nsec) / 1000000.0);
    return 0;
}
