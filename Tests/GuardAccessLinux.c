#define _GNU_SOURCE
#if !defined(__linux__) || !defined(AM_LIVE_GUARD_TEST)
#error This synthetic Linux-only test requires AM_LIVE_GUARD_TEST
#endif
#include "LiveGuard.h"
#include <fcntl.h>
#include <stdio.h>
#include <stdlib.h>
#include <string.h>
#include <sys/stat.h>
#include <sys/wait.h>
#include <time.h>
#include <unistd.h>

#define CHECK(test) do { if (!(test)) { fprintf(stderr, "Linux access fixture line %d\n", __LINE__); exit(1); } } while (0)
#define COUNT(a) (sizeof(a) / sizeof((a)[0]))
static char root[] = "/tmp/am-access-fixture.XXXXXXXX";
static const char *dirs[] = {
    ".ssh", ".aws", ".config", ".config/gcloud", ".config/google-chrome",
    ".config/google-chrome/Default", ".config/chromium", ".config/chromium/Default"
};
static const struct {
    const char *path;
    uint32_t bit;
} cases[] = {
    {".ssh/id_ed25519", AM_ACCESS_SSH}, {".ssh/id_rsa", AM_ACCESS_SSH},
    {".aws/credentials", AM_ACCESS_CLOUD},
    {".config/gcloud/application_default_credentials.json", AM_ACCESS_CLOUD},
    {".env", AM_ACCESS_ENVIRONMENT}, {".config/google-chrome/Default/Cookies", AM_ACCESS_BROWSER},
    {".config/chromium/Default/Cookies", AM_ACCESS_BROWSER}
};

static void cleanup(void) {
    /* Only known, disposable entries in the directory we just created. */
    (void)unlink("older/.env");
    (void)rmdir("older");
    (void)rmdir("profile");
    (void)unlink("alias");
    (void)unlink("scratch");
    (void)unlink(".env.example");
    (void)rename("moved", ".aws");
    for (size_t i = 0; i < COUNT(cases); ++i) (void)unlink(cases[i].path);
    for (size_t i = COUNT(dirs); i > 0; --i) (void)rmdir(dirs[i-1]);
    if (chdir("/") || rmdir(root)) perror("fixture cleanup");
}

static AMAccessWatch *begin(void) {
    AMAccessWatch *w = am_access_watch_start(root);
    CHECK(w);
    return w;
}

static void check(AMAccessWatch *w, uint32_t active, uint32_t observed, uint32_t lost) {
    AMLiveNotice n = {~0u, ~0u, ~0u};
    CHECK(am_access_watch_poll(w, &n) == 1);
    if (n.active != active || n.changed != observed || n.lost != lost) {
        fprintf(stderr, "expected %x:%x:%x got %x:%x:%x\n",
                active, observed, lost, n.active, n.changed, n.lost);
        exit(1);
    }
}

/* No input path is accepted by the test program. Only read bytes that this
 * test created on its own, in an ordinary user's isolated directory. */
static void create(const char *name) {
    int fd = open(name, O_CREAT | O_EXCL | O_NOFOLLOW | O_WRONLY | O_CLOEXEC, 0600);
    CHECK(fd >= 0 && write(fd, "x", 1) == 1 && close(fd) == 0);
}
static void fixture_reader(AMAccessWatch *watch, const char *name, int burst) {
    pid_t child = fork();
    CHECK(child >= 0);
    if (!child) {
        am_access_watch_stop(watch); /* no inherited observer in the reader */
        char value = 0;
        int fd = open(name, O_RDONLY | O_NOFOLLOW | O_CLOEXEC);
        if (fd < 0) _exit(1);
        if (burst) {
            int other = open(".env", O_RDONLY | O_NOFOLLOW | O_CLOEXEC);
            if (other < 0) _exit(1);
            /* Exceed only our own small drain budget. */
            for (int i = 0; i < 300; ++i) {
                if (pread(i % 2 ? fd : other, &value, 1, 0) != 1 || value != 'x') _exit(1);
            }
            _exit(0);
        }
        _exit(read(fd, &value, 1) == 1 && value == 'x' ? 0 : 1);
    }
    int status;
    CHECK(waitpid(child, &status, 0) == child && WIFEXITED(status) && WEXITSTATUS(status) == 0);
}

static void missing(void) {
    AMLiveNotice empty = {~0u, ~0u, ~0u};
    CHECK(!am_access_watch_poll(NULL, &empty) && !empty.active && !empty.changed && !empty.lost);
    am_access_watch_stop(NULL);
    CHECK(!am_access_watch_start(NULL) && !am_access_watch_start("."));
    char path[128];
    CHECK(symlink(".", "alias") == 0);
    const char *bad[] = {"/alias", "/.", "/..", "//bad", "/\300\257", "/\355\240\200", "/\360\237"};
    for (size_t i = 0; i < COUNT(bad); ++i) {
        int n = snprintf(path, sizeof path, "%s%s", root, bad[i]);
        CHECK(n > 0 && (size_t)n < sizeof path && !am_access_watch_start(path));
    }
    CHECK(unlink("alias") == 0);
    AMAccessWatch *w = begin();
    check(w, 0, 0, 0);
    create(cases[0].path);
    check(w, 0, 0, AM_ACCESS_SSH);
    am_access_watch_stop(w);
    w = begin();
    check(w, AM_ACCESS_SSH, 0, 0);
    fixture_reader(w, cases[0].path, 0);
    check(w, AM_ACCESS_SSH, AM_ACCESS_SSH, 0);
    am_access_watch_stop(w);
}

static void signals(void) {
    for (size_t i = 1; i < COUNT(cases); ++i) create(cases[i].path);
    create(".env.example");
    AMAccessWatch *w = begin();
    check(w, AM_ACCESS_ALL, 0, 0);
    fixture_reader(w, ".env.example", 0);
    int fd = open(".env", O_RDONLY | O_NOFOLLOW | O_CLOEXEC);
    CHECK(fd >= 0 && close(fd) == 0);
    fd = open(".env", O_WRONLY | O_NOFOLLOW | O_CLOEXEC);
    CHECK(fd >= 0 && write(fd, "x", 1) == 1 && close(fd) == 0);
    check(w, AM_ACCESS_ALL, 0, 0);
    for (size_t i = 0; i < COUNT(cases); ++i) {
        fixture_reader(w, cases[i].path, 0);
        check(w, AM_ACCESS_ALL, cases[i].bit, 0);
        check(w, AM_ACCESS_ALL, 0, 0);
    }
    fixture_reader(w, cases[0].path, 0);
    fixture_reader(w, cases[1].path, 0);
    fixture_reader(w, cases[2].path, 0);
    check(w, AM_ACCESS_ALL, AM_ACCESS_SSH | AM_ACCESS_CLOUD, 0);
    am_access_watch_stop(w);
}

static void gaps(void) {
    AMAccessWatch *w = begin();
    create("scratch");
    fixture_reader(w, ".env", 0);
    CHECK(rename("scratch", ".env") == 0);
    check(w, AM_ACCESS_ALL ^ AM_ACCESS_ENVIRONMENT, 0, AM_ACCESS_ENVIRONMENT);
    fixture_reader(w, ".env", 0);
    check(w, AM_ACCESS_ALL ^ AM_ACCESS_ENVIRONMENT, 0, AM_ACCESS_ENVIRONMENT);
    am_access_watch_stop(w);
    w = begin();
    fixture_reader(w, ".env", 0);
    check(w, AM_ACCESS_ALL, AM_ACCESS_ENVIRONMENT, 0);
    CHECK(chmod(cases[0].path, 0000) == 0);
    fixture_reader(w, cases[1].path, 0);
    check(w, AM_ACCESS_ALL, AM_ACCESS_SSH, AM_ACCESS_SSH);
    am_access_watch_stop(w);
    w = begin();
    check(w, AM_ACCESS_ALL, 0, AM_ACCESS_SSH);
    CHECK(chmod(cases[0].path, 0600) == 0);
    CHECK(rename(".aws", "moved") == 0 && symlink("moved", ".aws") == 0);
    check(w, AM_ACCESS_ALL, 0, AM_ACCESS_SSH | AM_ACCESS_CLOUD);
    am_access_watch_stop(w);
    CHECK(unlink(".aws") == 0 && rename("moved", ".aws") == 0);

    CHECK(unlink(".env") == 0 && symlink(".env.example", ".env") == 0);
    CHECK(link(cases[6].path, "alias") == 0);
    w = begin();
    fixture_reader(w, ".env.example", 0);
    check(w, AM_ACCESS_ALL ^ AM_ACCESS_ENVIRONMENT, 0, AM_ACCESS_ENVIRONMENT | AM_ACCESS_BROWSER);
    am_access_watch_stop(w);
    CHECK(unlink(".env") == 0 && unlink("alias") == 0 && mkfifo(".env", 0600) == 0);
    w = begin();
    check(w, AM_ACCESS_ALL ^ AM_ACCESS_ENVIRONMENT, 0, AM_ACCESS_ENVIRONMENT);
    am_access_watch_stop(w);
    CHECK(unlink(".env") == 0);
    create(".env");
    w = begin();
    fixture_reader(w, cases[0].path, 1);
    check(w, 0, 0, AM_ACCESS_ALL);
    check(w, 0, 0, AM_ACCESS_ALL);
    am_access_watch_stop(w);
}

static void home_replacement(void) {
    char home[128];
    int length = snprintf(home, sizeof home, "%s/profile", root);
    CHECK(length > 0 && (size_t)length < sizeof home && mkdir("profile", 0700) == 0);
    create("profile/.env");
    AMAccessWatch *w = am_access_watch_start(home);
    CHECK(w);
    check(w, AM_ACCESS_ENVIRONMENT, 0, 0);
    fixture_reader(w, "profile/.env", 0);
    CHECK(rename("profile", "older") == 0 && mkdir("profile", 0700) == 0);
    AMLiveNotice n;
    CHECK(!am_access_watch_poll(w, &n));
    CHECK(n.active == 0 && n.changed == 0 && n.lost == AM_ACCESS_ENVIRONMENT);
    am_access_watch_stop(w);
}

static void resources(void) {
    int first = dup(STDERR_FILENO);
    CHECK(first >= 0 && close(first) == 0);
    for (size_t i = 0; i < 12; ++i) {
        AMAccessWatch *w = begin();
        check(w, AM_ACCESS_ALL, 0, 0);
        am_access_watch_stop(w);
    }
    int after = dup(STDERR_FILENO);
    CHECK(first == after && close(after) == 0);
    AMAccessWatch *w = begin();
    struct timespec start, finish;
    CHECK(clock_gettime(CLOCK_PROCESS_CPUTIME_ID, &start) == 0);
    for (int i = 0; i < 512; ++i) check(w, AM_ACCESS_ALL, 0, 0);
    CHECK(clock_gettime(CLOCK_PROCESS_CPUTIME_ID, &finish) == 0);
    am_access_watch_stop(w);
    double us = (double)(finish.tv_sec-start.tv_sec)*1000000. + (double)(finish.tv_nsec-start.tv_nsec)/1000.;
    printf("Mean CPU for 512 idle access polls %.1f us per poll\n", us / 512.);
}

int main(void) {
    CHECK(getuid() && geteuid() == getuid());
    CHECK(mkdtemp(root) && chdir(root) == 0 && atexit(cleanup) == 0);
    for (size_t i = 0; i < COUNT(dirs); ++i) CHECK(mkdir(dirs[i], 0700) == 0);
    missing();
    signals();
    gaps();
    home_replacement();
    resources();
    puts("PASS Linux opt-in metadata-only file access, 7 synthetic targets, 4 categories, loss and shutdown");
    return 0;
}
