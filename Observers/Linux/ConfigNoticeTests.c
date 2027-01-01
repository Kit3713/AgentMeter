#define _GNU_SOURCE
#include "ConfigNotice.h"
#include <fcntl.h>
#include <stdio.h>
#include <stdlib.h>
#include <string.h>
#include <sys/inotify.h>
#include <unistd.h>

#define CHECK(test) do { if (!(test)) { fprintf(stderr, "ConfigNoticeTests line %d\n", __LINE__); exit(1); } } while (0)

static void controls(void) {
    struct inotify_event e = {.wd = 1, .mask = IN_MOVED_TO, .len = 16};
    unsigned char bytes[sizeof e + 16 + sizeof e] = {0};
    size_t size = sizeof e + 16;
    memcpy(bytes, &e, sizeof e);
    memcpy(bytes + sizeof e, ".mcp.json", sizeof ".mcp.json");
    CHECK(am_config_batch(1, bytes, size) == AM_CONFIG_NOTICE);
    CHECK(am_config_batch(2, bytes, size) == AM_CONFIG_PARTIAL);
    for (size_t n = 0; n < size; ++n) CHECK(am_config_batch(1, bytes, n) == AM_CONFIG_PARTIAL);
    e.wd = -1;
    e.len = 0;
    e.mask = IN_Q_OVERFLOW;
    memcpy(bytes + size, &e, sizeof e);
    CHECK(am_config_batch(1, bytes, sizeof bytes) == AM_CONFIG_PARTIAL);
    CHECK(am_config_batch(1, bytes, 4097) == AM_CONFIG_PARTIAL);
}

static void write_dummy(int dir, const char *name) {
    int fd = openat(dir, name, O_WRONLY | O_CREAT | O_EXCL | O_NOFOLLOW | O_CLOEXEC, 0600);
    CHECK(fd >= 0 && write(fd, "{}", 2) == 2 && close(fd) == 0);
}

int main(void) {
    controls();
    char name[] = "config-XXXXXX";
    CHECK(mkdtemp(name));
    int dir = open(name, O_DIRECTORY | O_NOFOLLOW | O_RDONLY | O_CLOEXEC);
    CHECK(dir >= 0 && !am_config_begin(dir, 0));
    AMConfigWatch *w = am_config_begin(dir, 1);
    CHECK(w);
    write_dummy(dir, ".mcp.json.bak");
    CHECK(am_config_end(w, 1) == AM_CONFIG_NO_NOTICE);
    w = am_config_begin(dir, 1);
    write_dummy(dir, ".mcp.json");
    CHECK(am_config_end(w, 1) == AM_CONFIG_NOTICE);
    w = am_config_begin(dir, 1);
    CHECK(renameat(dir, ".mcp.json.bak", dir, ".mcp.json") == 0);
    CHECK(am_config_end(w, 1) == AM_CONFIG_NOTICE);
    w = am_config_begin(dir, 1);
    CHECK(unlinkat(dir, ".mcp.json", 0) == 0);
    CHECK(am_config_end(w, 0) == AM_CONFIG_UNAVAILABLE);
    CHECK(close(dir) == 0 && rmdir(name) == 0);
    puts("PASS Linux config notice creation, replacement, unrelated name, overflow and revocation");
    return 0;
}
