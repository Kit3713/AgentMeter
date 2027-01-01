#define _GNU_SOURCE
#if !defined(__linux__) || !defined(AM_LIVE_GUARD_TEST)
#error Run the Linux fixture with its synthetic system root
#endif
#include "LiveGuard.h"
#include <fcntl.h>
#include <ftw.h>
#include <stdio.h>
#include <stdlib.h>
#include <string.h>
#include <sys/stat.h>
#include <time.h>
#include <unistd.h>

#define CHECK(test) do { if (!(test)) { fprintf(stderr, "Linux guard line %d\n", __LINE__); exit(1); } } while (0)
static char root[] = "/tmp/am-guard-test-XXXXXX";
static char support[128];

static int erase(const char *path, const struct stat *attributes, int type, struct FTW *info) {
    (void)attributes; (void)type; (void)info;
    return remove(path);
}
static void cleanup(void) {
    if (chdir("/") || nftw(root, erase, 8, FTW_DEPTH | FTW_PHYS)) perror("fixture cleanup");
}

static void write_file(const char *relative) {
    int fd = open(relative, O_WRONLY | O_CREAT | O_CLOEXEC | O_NOFOLLOW | O_TRUNC, 0600);
    CHECK(fd >= 0 && write(fd, "{}", 2) == 2 && close(fd) == 0);
}

static AMLiveGuard *start(uint32_t mask) {
    AMLiveGuard *guard = am_live_guard_start(root, support, mask);
    CHECK(guard != NULL);
    return guard;
}

static void reading(AMLiveGuard *guard, uint32_t active, uint32_t changed, uint32_t lost) {
    AMLiveNotice n = {~0u, ~0u, ~0u};
    CHECK(am_live_guard_poll(guard, &n) == 1);
    if (n.active != active || n.changed != changed || n.lost != lost) {
        fprintf(stderr, "expected %x:%x:%x got %x:%x:%x\n", active, changed, lost, n.active, n.changed, n.lost);
        exit(1);
    }
}

static void invalid(void) {
    AMLiveNotice n = {~0u, ~0u, ~0u};
    CHECK(!am_live_guard_poll(NULL, &n) && !n.active && !n.changed && !n.lost);
    am_live_guard_stop(NULL);
    CHECK(!am_live_guard_start(root, support, 0));
    CHECK(!am_live_guard_start(root, support, AM_GUARD_ALL + 1u));
    const char *bad[] = {NULL, "", "/", "relative", "/a/../b", "/a/.", "/a//b",
        "/a/", "/\300\257", "/\355\240\200", "/\360\237", "/\364\220\200\200"};
    for (size_t i = 0; i < sizeof bad / sizeof bad[0]; ++i) {
        CHECK(!am_live_guard_start(bad[i], support, AM_GUARD_POLICY));
        CHECK(!am_live_guard_start(root, bad[i], AM_GUARD_CODEX));
    }
    char alias[128];
    int length = snprintf(alias, sizeof alias, "%s/alias", root);
    CHECK(length > 0 && (size_t)length < sizeof alias && symlink(".", alias) == 0);
    CHECK(!am_live_guard_start(alias, support, AM_GUARD_CODEX));
    CHECK(!am_live_guard_start(root, alias, AM_GUARD_POLICY));
    CHECK(!am_live_guard_start(root, support, AM_GUARD_POLICY));
    CHECK(mkdir("app", 0700) == 0);
    AMLiveGuard *guard = start(AM_GUARD_ALL);
    reading(guard, AM_GUARD_CLAUDE_MCP | AM_GUARD_POLICY, 0, 0);
    am_live_guard_stop(guard);
}

static void layout(void) {
    const char *dirs[] = {".codex", ".claude", ".gemini", ".grok", ".ollama",
        ".config", ".config/autostart", ".config/autostart/sub", "etc",
        "etc/pki", "etc/pki/ca-trust", "etc/pki/ca-trust/source", "etc/pki/ca-trust/source/anchors",
        "usr", "usr/local", "usr/local/share", "usr/local/share/ca-certificates"};
    for (size_t i = 0; i < sizeof dirs / sizeof dirs[0]; ++i) CHECK(mkdir(dirs[i], 0700) == 0);
}

static double microseconds(clockid_t clock) {
    struct timespec ts;
    CHECK(clock_gettime(clock, &ts) == 0);
    return (double)ts.tv_sec * 1000000.0 + (double)ts.tv_nsec / 1000.0;
}

static void idle_cost(void) {
    double start_wall = microseconds(CLOCK_MONOTONIC);
    AMLiveGuard *g = start(AM_GUARD_ALL);
    double setup = microseconds(CLOCK_MONOTONIC) - start_wall;
    reading(g, AM_GUARD_ALL, 0, 0);
    double start_cpu = microseconds(CLOCK_PROCESS_CPUTIME_ID);
    start_wall = microseconds(CLOCK_MONOTONIC);
    for (int i = 0; i < 512; ++i) reading(g, AM_GUARD_ALL, 0, 0);
    double wall = microseconds(CLOCK_MONOTONIC) - start_wall;
    double cpu = microseconds(CLOCK_PROCESS_CPUTIME_ID) - start_cpu;
    am_live_guard_stop(g);
    printf("Synthetic 11-category startup %.1f us. Mean of 512 idle polls %.1f us wall, %.1f us CPU.\n",
           setup, wall / 512.0, cpu / 512.0);
}

static void changes(void) {
    AMLiveGuard *g = start(AM_GUARD_ALL);
    reading(g, AM_GUARD_ALL, 0, 0);
    write_file(".config/autostart/sub/test.desktop");
    write_file(".config/autostart/test.desktop.bak");
    write_file("usr/local/share/ca-certificates/test.crt.bak");
    write_file(".codex/config.toml.bak");
    write_file(".claude.json.bak");
    write_file("app/other.json");
    write_file("etc/hosts.bak");
    reading(g, AM_GUARD_ALL, 0, 0);
    static const struct { const char *path; uint32_t bit; } samples[] = {
        {".codex/config.toml", AM_GUARD_CODEX}, {".claude/settings.json", AM_GUARD_CLAUDE},
        {".claude.json", AM_GUARD_CLAUDE_MCP}, {".gemini/settings.json", AM_GUARD_GEMINI},
        {".grok/config.toml", AM_GUARD_GROK}, {".ollama/server.json", AM_GUARD_OLLAMA},
        {"app/fleet-policy.json", AM_GUARD_POLICY}, {"etc/hosts", AM_GUARD_HOSTS},
        {"etc/environment", AM_GUARD_PROXY}, {".config/autostart/app.desktop", AM_GUARD_STARTUP},
        {"usr/local/share/ca-certificates/example.crt", AM_GUARD_TRUST},
        {"etc/pki/ca-trust/source/anchors/example", AM_GUARD_TRUST}
    };
    for (size_t i = 0; i < sizeof samples / sizeof samples[0]; ++i) {
        write_file(samples[i].path);
        reading(g, AM_GUARD_ALL, samples[i].bit, 0);
        reading(g, AM_GUARD_ALL, 0, 0);
    }
    CHECK(rename(".codex/config.toml.bak", ".codex/config.toml") == 0);
    reading(g, AM_GUARD_ALL, AM_GUARD_CODEX, 0);
    write_file(".codex/config.toml");
    write_file(".codex/config.toml");
    CHECK(unlink("etc/hosts") == 0);
    reading(g, AM_GUARD_ALL, AM_GUARD_CODEX | AM_GUARD_HOSTS, 0);
    write_file("etc/hosts");
    CHECK(chmod("etc/environment", 0400) == 0);
    reading(g, AM_GUARD_ALL, AM_GUARD_PROXY | AM_GUARD_HOSTS, 0);
    int fd = open(".codex/config.toml", O_RDONLY | O_CLOEXEC);
    char data;
    CHECK(fd >= 0 && read(fd, &data, 1) == 1 && close(fd) == 0);
    reading(g, AM_GUARD_ALL, 0, 0);
    am_live_guard_stop(g);

    g = start(AM_GUARD_HOSTS);
    CHECK(chmod("etc/environment", 0600) == 0);
    write_file(".claude/settings.json");
    reading(g, AM_GUARD_HOSTS, 0, 0);
    am_live_guard_stop(g);
}

static void gaps(void) {
    const uint32_t bits = AM_GUARD_HOSTS | AM_GUARD_PROXY;
    AMLiveGuard *g = start(bits);
    CHECK(unlink("etc/hosts") == 0 && symlink("environment", "etc/hosts") == 0);
    reading(g, AM_GUARD_PROXY, 0, AM_GUARD_HOSTS);
    write_file("etc/environment");
    reading(g, AM_GUARD_PROXY, AM_GUARD_PROXY, AM_GUARD_HOSTS);
    am_live_guard_stop(g);
    g = start(bits);
    reading(g, AM_GUARD_PROXY, 0, 0);
    am_live_guard_stop(g);
    CHECK(unlink("etc/hosts") == 0);
    CHECK(link("etc/environment", "etc/hosts") == 0);
    g = start(bits);
    reading(g, 0, 0, 0);
    am_live_guard_stop(g);
    CHECK(unlink("etc/hosts") == 0);

    g = start(AM_GUARD_CODEX | AM_GUARD_CLAUDE);
    CHECK(rename(".codex", ".detached") == 0 && mkdir(".codex", 0700) == 0);
    write_file(".detached/config.toml");
    write_file(".codex/config.toml");
    reading(g, AM_GUARD_CLAUDE, 0, AM_GUARD_CODEX);
    write_file(".claude/settings.json");
    reading(g, AM_GUARD_CLAUDE, AM_GUARD_CLAUDE, AM_GUARD_CODEX);
    am_live_guard_stop(g);

    g = start(AM_GUARD_STARTUP);
    CHECK(rename(".config", ".previous") == 0 && symlink(".previous", ".config") == 0);
    reading(g, 0, 0, AM_GUARD_STARTUP);
    am_live_guard_stop(g);
    g = start(AM_GUARD_STARTUP);
    reading(g, 0, 0, 0);
    am_live_guard_stop(g);

    CHECK(chmod(".codex", 0000) == 0);
    g = start(AM_GUARD_CODEX);
    reading(g, 0, 0, 0);
    am_live_guard_stop(g);
    CHECK(chmod(".codex", 0700) == 0);
    g = start(AM_GUARD_CODEX);
    reading(g, AM_GUARD_CODEX, 0, 0);
    CHECK(chmod(".codex", 0000) == 0);
    reading(g, 0, 0, AM_GUARD_CODEX);
    am_live_guard_stop(g);
    CHECK(chmod(".codex", 0700) == 0);
}

static void bounded(void) {
    /* A small local burst exceeds the user-space batch cap. No attempt to
     * overflow a system queue. No large files or credential fixtures. */
    AMLiveGuard *g = start(AM_GUARD_POLICY);
    for (int i = 0; i < 150; ++i) {
        CHECK(rename("app/fleet-policy.json", "app/scratch") == 0);
        CHECK(rename("app/scratch", "app/fleet-policy.json") == 0);
    }
    reading(g, 0, 0, AM_GUARD_POLICY);
    reading(g, 0, 0, AM_GUARD_POLICY);
    am_live_guard_stop(g);
    int before = dup(STDERR_FILENO);
    CHECK(before >= 0 && close(before) == 0);
    for (int i = 0; i < 16; ++i) {
        g = start(AM_GUARD_POLICY);
        reading(g, AM_GUARD_POLICY, 0, 0);
        am_live_guard_stop(g);
    }
    int after = dup(STDERR_FILENO);
    CHECK(after == before && close(after) == 0);
}

int main(void) {
    CHECK(getuid() && geteuid() == getuid());
    CHECK(mkdtemp(root) && atexit(cleanup) == 0 && chdir(root) == 0);
    int n = snprintf(support, sizeof support, "%s/app", root);
    CHECK(n > 0 && (size_t)n < sizeof support);
    invalid();
    layout();
    changes();
    idle_cost();
    gaps();
    bounded();
    puts("PASS Linux live guard, 11 categories, replacement, loss, permissions, bounded queue and clean stop");
    return 0;
}
