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

/* A watch is on a parent directory so a rename over a file cannot detach
 * monitoring. Only exact leaf names or the explicit direct-entry classes
 * below are projected. No event path is ever opened, returned or logged. */
enum Scope { HOME, SUPPORT, SYSTEM };
enum Match { EXACT, DESKTOP, ANCHOR, CRT };

typedef struct {
    uint32_t bit;
    enum Scope scope;
    const char *directory;
    const char *leaf;
    enum Match match;
} Rule;

static const Rule rules[] = {
    {AM_GUARD_CODEX,      HOME,    "/.codex", "config.toml", EXACT},
    {AM_GUARD_CLAUDE,     HOME,    "/.claude", "settings.json", EXACT},
    {AM_GUARD_CLAUDE_MCP, HOME,    "", ".claude.json", EXACT},
    {AM_GUARD_GEMINI,     HOME,    "/.gemini", "settings.json", EXACT},
    {AM_GUARD_GROK,       HOME,    "/.grok", "config.toml", EXACT},
    {AM_GUARD_OLLAMA,     HOME,    "/.ollama", "server.json", EXACT},
    {AM_GUARD_POLICY,     SUPPORT, "", "fleet-policy.json", EXACT},
    {AM_GUARD_HOSTS,      SYSTEM,  "/etc", "hosts", EXACT},
    {AM_GUARD_PROXY,      SYSTEM,  "/etc", "environment", EXACT},
    {AM_GUARD_STARTUP,    HOME,    "/.config/autostart", NULL, DESKTOP},
    {AM_GUARD_TRUST,      SYSTEM,  "/etc/pki/ca-trust/source/anchors", NULL, ANCHOR},
    {AM_GUARD_TRUST,      SYSTEM,  "/usr/local/share/ca-certificates", NULL, CRT}
};
#define RULES (sizeof rules / sizeof rules[0])
#define CHANGES (IN_MODIFY | IN_ATTRIB | IN_CREATE | IN_DELETE | IN_MOVED_FROM | IN_MOVED_TO)
#define INVALIDATED (IN_MOVE_SELF | IN_DELETE_SELF | IN_UNMOUNT | IN_IGNORED)

typedef struct {
    int wd;
    dev_t dev;
    ino_t ino;
    int retired;
} Registration;

struct AMLiveGuard {
    int queue;
    uid_t owner;
    uint32_t active, lost;
    Registration entries[RULES];
    char home[PATH_MAX], support[PATH_MAX];
};

/* Reject non-canonical inputs before walking directories. A byte string
 * valid on a local filesystem need not be a valid UTF-8 controller input. */
static int valid_root(const char *path) {
    if (!path || path[0] != '/') return 0;
    size_t n = strnlen(path, PATH_MAX);
    if (n < 2 || n >= PATH_MAX || path[n - 1] == '/') return 0;
    const unsigned char *p = (const unsigned char *)path;
    size_t component = 1;
    for (size_t i = 1; i <= n; ) {
        if (i == n || p[i] == '/') {
            size_t length = i - component;
            if (!length || length > NAME_MAX || (length == 1 && p[component] == '.') ||
                (length == 2 && p[component] == '.' && p[component + 1] == '.')) return 0;
            component = ++i;
            continue;
        }
        unsigned c = p[i++];
        if (c < 0x80) continue;
        if (c < 0xc2 || c > 0xf4) return 0;
        size_t more = c < 0xe0 ? 1 : c < 0xf0 ? 2 : 3;
        if (more > n - i || (c == 0xe0 && p[i] < 0xa0) || (c == 0xed && p[i] >= 0xa0) ||
            (c == 0xf0 && p[i] < 0x90) || (c == 0xf4 && p[i] >= 0x90)) return 0;
        for (size_t j = 0; j < more; ++j) if ((p[i++] & 0xc0) != 0x80) return 0;
    }
    return 1;
}

/* Resolve every component relative to the preceding pinned directory.
 * Following only the final component with O_NOFOLLOW would allow a symlink
 * in an ancestor to move the scope. No directory enumeration is needed. */
static int directory(const AMLiveGuard *g, const Rule *rule, struct stat *s) {
    const char *root = rule->scope == SUPPORT ? g->support : g->home;
    uid_t owner = g->owner;
#ifndef AM_LIVE_GUARD_TEST
    if (rule->scope == SYSTEM) { root = ""; owner = 0; }
#endif
    char path[PATH_MAX];
    int length = snprintf(path, sizeof path, "%s%s", root, rule->directory);
    if (length <= 1 || (size_t)length >= sizeof path) return -1;
    const int flags = O_PATH | O_NOFOLLOW | O_DIRECTORY | O_CLOEXEC;
    int current = open("/", flags);
    char *next = path + 1;
    for (int i = 0; current >= 0 && i < 64; ++i) {
        char *end = strchr(next, '/');
        if (end) *end = 0;
        int child = openat(current, next, flags);
        close(current);
        current = child;
        if (!end) {
            if (current < 0) return -1;
            if (fstat(current, s) == 0 && s->st_uid == owner && s->st_nlink &&
                !(s->st_mode & S_IWOTH) && faccessat(current, ".", R_OK | X_OK, 0) == 0) {
                if (!rule->leaf) return current;
                struct stat leaf;
                if (fstatat(current, rule->leaf, &leaf, AT_SYMLINK_NOFOLLOW) < 0) {
                    if (errno == ENOENT) return current; /* observe future creation */
                } else if (S_ISREG(leaf.st_mode) && leaf.st_nlink == 1) return current;
            }
            break;
        }
        next = end + 1;
    }
    if (current >= 0) close(current);
    return -1;
}

static int owned_root(const AMLiveGuard *g, enum Scope scope) {
    const Rule root = {.scope = scope, .directory = ""};
    struct stat s;
    int fd = directory(g, &root, &s);
    if (fd < 0) return 0;
    close(fd);
    return 1;
}

static void arm(AMLiveGuard *g, size_t i) {
    const Rule *rule = &rules[i];
    struct stat s;
    int dir = directory(g, rule, &s);
    if (dir < 0) return;
    char ref[64];
    int n = snprintf(ref, sizeof ref, "/proc/self/fd/%d", dir);
    /* Several categories can use the same inode (e.g. /etc). They share a
     * watch descriptor and have the same event mask. */
    if (n > 0 && (size_t)n < sizeof ref) {
        int wd = inotify_add_watch(g->queue, ref,
            IN_ONLYDIR | IN_EXCL_UNLINK | IN_MOVE_SELF | IN_DELETE_SELF | CHANGES);
        if (wd >= 0) {
            g->entries[i] = (Registration){wd, s.st_dev, s.st_ino, 0};
            g->active |= rule->bit;
        }
    }
    close(dir);
}

AMLiveGuard *am_live_guard_start(const char *home, const char *support, uint32_t mask) {
    uid_t uid = getuid();
    if (!uid || uid != geteuid() || !mask || (mask & ~(uint32_t)AM_GUARD_ALL) ||
        !valid_root(home) || !valid_root(support)) return NULL;
    AMLiveGuard *g = calloc(1, sizeof *g);
    if (!g) return NULL;
    g->owner = uid;
    strcpy(g->home, home);
    strcpy(g->support, support);
    if (!owned_root(g, HOME) || ((mask & AM_GUARD_POLICY) && !owned_root(g, SUPPORT))) {
        free(g);
        return NULL;
    }
    g->queue = inotify_init1(IN_CLOEXEC | IN_NONBLOCK);
    if (g->queue < 0) { free(g); return NULL; }
    for (size_t i = 0; i < RULES; ++i) {
        g->entries[i].wd = -1;
        if (mask & rules[i].bit) arm(g, i);
    }
    return g;
}

static int suffix(const char *name, const char *ending) {
    size_t n = strlen(name), m = strlen(ending);
    return n > m && !memcmp(name + n - m, ending, m);
}

static int selected(const Rule *rule, const char *name) {
    switch (rule->match) {
        case EXACT: return strcmp(name, rule->leaf) == 0;
        case DESKTOP: return suffix(name, ".desktop");
        case CRT: return suffix(name, ".crt");
        case ANCHOR: return 1;
    }
    return 0;
}

/* A partial notice set is never reused after lost delivery. Keep the gap
 * sticky until the caller establishes a fresh observation window. */
static void invalidate(AMLiveGuard *g, uint32_t bits) {
    g->lost |= g->active & bits;
    g->active &= ~bits;
    if (!g->active && g->queue >= 0) { close(g->queue); g->queue = -1; }
}

/* A directory move can leave a watch attached to a different location.
 * A removed mark may have trailing queued events but is never rearmed in
 * this handle, so its wd cannot be reassigned to another category. */
static int consume(AMLiveGuard *g, const unsigned char *data, size_t count, uint32_t *changed) {
    while (count) {
        struct inotify_event e;
        if (count < sizeof e) return 0;
        memcpy(&e, data, sizeof e);
        data += sizeof e;
        count -= sizeof e;
        if ((e.mask & IN_Q_OVERFLOW) || e.wd < 0 || e.len > count || e.len > NAME_MAX + 1 ||
            e.len % 4 || (e.mask & ~(uint32_t)(CHANGES | INVALIDATED | IN_ISDIR))) return 0;
        const char *name = (const char *)data;
        if (e.len && (!*name || !memchr(data, 0, e.len))) return 0;
        int known = 0;
        for (size_t i = 0; i < RULES; ++i) {
            if (e.wd != g->entries[i].wd) continue;
            known = 1;
            const Rule *rule = &rules[i];
            if (!(rule->bit & g->active)) continue;
            if ((e.mask & INVALIDATED) || !e.len) {
                invalidate(g, rule->bit);
            } else if ((e.mask & CHANGES) && selected(rule, name)) {
                if (!(e.mask & IN_ISDIR)) *changed |= rule->bit;
                else if (rule->match == EXACT) invalidate(g, rule->bit);
            }
        }
        if (!known) return 0;
        data += e.len;
        count -= e.len;
    }
    return 1;
}

/* Reopen only the finite list of approved directories to catch replacement
 * above the mark. Check an exact target using lstat semantics, never follow
 * links. Detach lost marks unless another live rule uses the same inode. */
static void verify_marks(AMLiveGuard *g) {
    for (size_t i = 0; i < RULES; ++i) {
        Registration reg = g->entries[i];
        if (reg.wd < 0 || !(g->active & rules[i].bit)) continue;
        struct stat s;
        int fd = directory(g, &rules[i], &s);
        if (fd >= 0) close(fd);
        if (fd < 0 || s.st_dev != reg.dev || s.st_ino != reg.ino) invalidate(g, rules[i].bit);
    }
    if (!g->active || !g->lost) return;
    for (size_t i = 0; i < RULES; ++i) {
        int wd = g->entries[i].wd;
        if (wd < 0 || g->entries[i].retired || (g->active & rules[i].bit)) continue;
        size_t j;
        for (j = 0; j < RULES; ++j)
            if (g->entries[j].wd == wd && (g->active & rules[j].bit)) break;
        if (j == RULES) {
            (void)inotify_rm_watch(g->queue, wd);
            for (j = i; j < RULES; ++j)
                if (g->entries[j].wd == wd) g->entries[j].retired = 1;
        }
    }
}

int32_t am_live_guard_poll(AMLiveGuard *g, AMLiveNotice *notice) {
    if (!notice) return 0;
    *notice = (AMLiveNotice){0};
    if (!g) return 0;
    uint32_t changed = 0;
    int32_t ok = 1;
    if (g->active && (g->owner != getuid() || g->owner != geteuid())) {
        invalidate(g, g->active);
        ok = 0;
    }
    if (g->active) {
        /* At most 256 normal named events per poll. A second nonempty
         * buffer is a bounded-reader gap even without kernel overflow. */
        unsigned char bytes[8192];
        ssize_t count = read(g->queue, bytes, sizeof bytes);
        if (count < 0 && errno == EAGAIN) count = 0;
        else if (count <= 0) { invalidate(g, g->active); ok = 0; }
        if (count > 0 && !consume(g, bytes, (size_t)count, &changed))
            invalidate(g, g->active);
        /* If another record could have fit, the kernel already drained the
         * queue. A concurrent later event belongs to the next poll. */
        if (count > 0 && (size_t)count > sizeof bytes - sizeof(struct inotify_event) - NAME_MAX - 1 &&
            g->active) {
            ssize_t next = read(g->queue, bytes, sizeof bytes);
            if (next >= 0 || errno != EAGAIN) {
                invalidate(g, g->active);
                if (next <= 0) ok = 0;
            }
        }
        verify_marks(g);
    }
    notice->active = g->active;
    notice->lost = g->lost;
    notice->changed = changed & g->active;
    return ok;
}

void am_live_guard_stop(AMLiveGuard *g) {
    if (!g) return;
    if (g->queue >= 0) close(g->queue);
    free(g);
}
#endif
