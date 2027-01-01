#if defined(__linux__) && !defined(_GNU_SOURCE)
#define _GNU_SOURCE
#endif
#include "LiveGuard.h"

#if defined(__linux__)
#include <errno.h>
#include <fcntl.h>
#include <limits.h>
#include <stdio.h>
#include <stdlib.h>
#include <string.h>
#include <sys/inotify.h>
#include <sys/stat.h>
#include <unistd.h>

/* This opt-in source watches individual inodes. Never subscribe to directory
 * access, inspect a file's contents or choose a name from a notification.
 * O_PATH pins identities but cannot read data. Keep this list finite. */
static const struct {
    uint32_t bit;
    const char *relative;
} targets[] = {
    { AM_ACCESS_SSH, ".ssh/id_ed25519" },
    { AM_ACCESS_SSH, ".ssh/id_rsa" },
    { AM_ACCESS_CLOUD, ".aws/credentials" },
    { AM_ACCESS_CLOUD, ".config/gcloud/application_default_credentials.json" },
    { AM_ACCESS_ENVIRONMENT, ".env" },
    { AM_ACCESS_BROWSER, ".config/google-chrome/Default/Cookies" },
    { AM_ACCESS_BROWSER, ".config/chromium/Default/Cookies" }
};
#define COUNT (sizeof targets / sizeof targets[0])
#define INVALID (IN_ATTRIB | IN_DELETE_SELF | IN_MOVE_SELF | IN_IGNORED | IN_UNMOUNT)

typedef struct {
    int fd, wd;
    int absent, seen;
} File;

struct AMAccessWatch {
    int queue, home;
    uid_t owner;
    uint32_t lost;
    File files[COUNT];
    char path[PATH_MAX];
};

static int utf8(const char *path) {
    if (!path || path[0] != '/') return 0;
    size_t n = strnlen(path, PATH_MAX);
    if (n < 2 || n >= PATH_MAX || path[n-1] == '/') return 0;
    const unsigned char *s = (const unsigned char *)path;
    for (size_t i = 1; i < n; ) {
        unsigned c = s[i++];
        if (c < 0x80) continue;
        if (c < 0xc2 || c > 0xf4) return 0;
        size_t extra = c < 0xe0 ? 1 : c < 0xf0 ? 2 : 3;
        if (extra > n - i || (c == 0xe0 && s[i] < 0xa0) || (c == 0xed && s[i] >= 0xa0) ||
            (c == 0xf0 && s[i] < 0x90) || (c == 0xf4 && s[i] >= 0x90)) return 0;
        for (size_t j = 0; j < extra; ++j) if ((s[i++] & 0xc0) != 0x80) return 0;
    }
    return 1;
}

/* The absolute home and fixed relative components are walked without
 * following even intermediate symlinks. Only ENOENT means initially absent.
 * Reject unowned subdirectories, special files, aliases and unreadable files. */
static int pin(int root, const char *path, uid_t owner, int home) {
    const int flags = O_PATH | O_NOFOLLOW | O_CLOEXEC;
    int current = home ? open("/", flags | O_DIRECTORY) : fcntl(root, F_DUPFD_CLOEXEC, 0);
    if (current < 0) return -1;
    for (int depth = 0; depth < 64; ++depth) {
        size_t n = strcspn(path, "/");
        if (n == 0 || n > NAME_MAX || (n == 1 && path[0] == '.') ||
            (n == 2 && !memcmp(path, "..", 2))) break;
        char component[NAME_MAX + 1];
        memcpy(component, path, n);
        component[n] = 0;
        int last = path[n] == 0;
        int dir = home || !last;
        int fd = openat(current, component, flags | (dir ? O_DIRECTORY : 0));
        int error = errno;
        close(current);
        if (fd < 0) { errno = error; return -1; }
        current = fd;
        struct stat s;
        if (fstat(fd, &s) || !s.st_nlink ||
            ((!home || last) && (s.st_uid != owner || (s.st_mode & S_IWOTH)))) break;
        if (last) {
            if (home || (S_ISREG(s.st_mode) && s.st_nlink == 1 && (s.st_mode & S_IRUSR))) return fd;
            break;
        }
        path += n + 1;
    }
    close(current);
    errno = EACCES;
    return -1;
}

static int same(int pinned, int fresh) {
    if (fresh < 0) return 0;
    struct stat a, b;
    int ok = !fstat(pinned, &a) && !fstat(fresh, &b) && a.st_dev == b.st_dev && a.st_ino == b.st_ino;
    close(fresh);
    return ok;
}

static void retire(AMAccessWatch *w, size_t i) {
    File *f = &w->files[i];
    w->lost |= targets[i].bit;
    f->absent = f->seen = 0;
    if (f->fd >= 0) {
        if (f->wd >= 0 && w->queue >= 0) (void)inotify_rm_watch(w->queue, f->wd);
        close(f->fd);
        f->fd = -1;
    }
    /* Keep the wd for trailing IN_IGNORED. No new marks within a handle. */
}

static void lose_all(AMAccessWatch *w) {
    if (w->queue >= 0) { close(w->queue); w->queue = -1; }
    for (size_t i = 0; i < COUNT; ++i)
        if (w->files[i].fd >= 0) retire(w, i);
}

static void arm(AMAccessWatch *w, size_t i) {
    File *f = &w->files[i];
    f->fd = pin(w->home, targets[i].relative, w->owner, 0);
    if (f->fd < 0) {
        if (errno == ENOENT) f->absent = 1;
        else w->lost |= targets[i].bit;
        return;
    }
    char ref[64];
    int n = snprintf(ref, sizeof ref, "/proc/self/fd/%d", f->fd);
    if (n > 0 && (size_t)n < sizeof ref)
        f->wd = inotify_add_watch(w->queue, ref, IN_ACCESS | IN_ATTRIB | IN_DELETE_SELF | IN_MOVE_SELF);
    if (f->wd < 0) { retire(w, i); return; }
    /* Never infer which alias was accessed if two bindings resolve to the
     * same kernel watch. A hard link already fails the single-link test. */
    for (size_t j = 0; j < i; ++j) {
        if (w->files[j].wd == f->wd) {
            retire(w, j);
            retire(w, i);
            return;
        }
    }
}

AMAccessWatch *am_access_watch_start(const char *home) {
    uid_t uid = getuid();
    if (!uid || uid != geteuid() || !utf8(home)) return NULL;
    int dir = pin(-1, home + 1, uid, 1);
    if (dir < 0) return NULL;
    AMAccessWatch *w = calloc(1, sizeof *w);
    if (!w) { close(dir); return NULL; }
    w->home = dir;
    w->owner = uid;
    strcpy(w->path, home);
    w->queue = inotify_init1(IN_NONBLOCK | IN_CLOEXEC);
    if (w->queue < 0) { close(dir); free(w); return NULL; }
    for (size_t i = 0; i < COUNT; ++i) {
        w->files[i].wd = -1;
        arm(w, i);
    }
    return w;
}

/* Each mark is on a regular file. Any filename, unknown descriptor or
 * overflow means the batch is ambiguous. Never count coalesced events. */
static int consume(AMAccessWatch *w, const unsigned char *data, size_t count) {
    while (count) {
        struct inotify_event e;
        if (count < sizeof e) return 0;
        memcpy(&e, data, sizeof e);
        if (e.len || e.wd < 0 || !e.mask || (e.mask & ~(uint32_t)(IN_ACCESS | INVALID))) return 0;
        size_t i;
        for (i = 0; i < COUNT; ++i) if (w->files[i].wd == e.wd) break;
        if (i == COUNT) return 0;
        if (e.mask & INVALID) retire(w, i);
        else if (w->files[i].fd >= 0) w->files[i].seen = 1;
        count -= sizeof e;
        data += sizeof e;
    }
    return 1;
}

static int drain(AMAccessWatch *w) {
    unsigned char buf[4096];
    ssize_t n = read(w->queue, buf, sizeof buf);
    if (n < 0 && errno == EAGAIN) return 1;
    if (n <= 0) return 0;
    if (!consume(w, buf, (size_t)n)) { lose_all(w); return 1; }
    if ((size_t)n == sizeof buf) {
        n = read(w->queue, buf, sizeof buf);
        if (n < 0 && errno == EAGAIN) return 1;
        if (n <= 0) return 0;
        lose_all(w);
    }
    return 1;
}

int32_t am_access_watch_poll(AMAccessWatch *w, AMLiveNotice *notice) {
    if (!notice) return 0;
    *notice = (AMLiveNotice){0};
    if (!w) return 0;
    int ok = 1;
    if (w->queue >= 0 && (w->owner != getuid() || w->owner != geteuid() ||
        !same(w->home, pin(-1, w->path + 1, w->owner, 1)) || !drain(w))) {
        lose_all(w);
        ok = 0;
    }
    for (size_t i = 0; i < COUNT && w->queue >= 0; ++i) {
        File *f = &w->files[i];
        if (f->fd < 0 && !f->absent) continue;
        int check = pin(w->home, targets[i].relative, w->owner, 0);
        if (f->absent) {
            int missing = check < 0 && errno == ENOENT;
            if (check >= 0) close(check);
            if (!missing) retire(w, i);
            continue;
        }
        if (!same(f->fd, check)) { retire(w, i); continue; }
        notice->active |= targets[i].bit;
        if (f->seen) notice->changed |= targets[i].bit;
        f->seen = 0;
    }
    /* We resolve targets against the pinned directory. Before reporting
     * an access, also reject a home relocation during that verification. */
    if (notice->changed && !same(w->home, pin(-1, w->path + 1, w->owner, 1))) {
        lose_all(w);
        notice->active = notice->changed = 0;
        ok = 0;
    }
    notice->lost = w->lost;
    return ok;
}

void am_access_watch_stop(AMAccessWatch *w) {
    if (!w) return;
    if (w->queue >= 0) close(w->queue);
    close(w->home);
    for (size_t i = 0; i < COUNT; ++i) if (w->files[i].fd >= 0) close(w->files[i].fd);
    free(w);
}
#endif
