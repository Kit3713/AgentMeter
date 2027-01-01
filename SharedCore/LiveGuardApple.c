// Local vnode metadata only. No attribution, directory listing, content read,
// or attempt to obtain Endpoint Security privileges.
#if defined(__APPLE__)
#define _DARWIN_C_SOURCE
#include "LiveGuard.h"
#include <errno.h>
#include <fcntl.h>
#include <limits.h>
#include <stdio.h>
#include <stdlib.h>
#include <string.h>
#include <sys/event.h>
#include <sys/stat.h>
#include <unistd.h>
#include <wchar.h>
#include <xlocale.h>

#ifdef AM_LIVE_GUARD_TEST
// A fixture accidentally linked against a production object must fail at link time.
void am_live_guard_apple_fixture(void) {}
#endif

enum root { HOME_DIR, SUPPORT_DIR, SYSTEM_DIR };
struct target {
    uint32_t bit;
    enum root root;
    int directory;
    const char *suffix;
};

static const struct target targets[] = {
    {AM_GUARD_CODEX,      HOME_DIR,    0, "/.codex/config.toml"},
    {AM_GUARD_CLAUDE,     HOME_DIR,    0, "/.claude/settings.json"},
    {AM_GUARD_CLAUDE_MCP, HOME_DIR,    0, "/.claude.json"},
    {AM_GUARD_GEMINI,     HOME_DIR,    0, "/.gemini/settings.json"},
    {AM_GUARD_GROK,       HOME_DIR,    0, "/.grok/config.toml"},
    {AM_GUARD_OLLAMA,     HOME_DIR,    0, "/.ollama/server.json"},
    {AM_GUARD_POLICY,     SUPPORT_DIR, 0, "/fleet-policy.json"},
    {AM_GUARD_HOSTS,      SYSTEM_DIR,  0, "/private/etc/hosts"},
    {AM_GUARD_STARTUP,    HOME_DIR,    1, "/Library/LaunchAgents"},
    // Both are broader than a particular proxy or trust decision.
    {AM_GUARD_PROXY,      SYSTEM_DIR,  0, "/Library/Preferences/SystemConfiguration/preferences.plist"},
    {AM_GUARD_TRUST,      SYSTEM_DIR,  1, "/Library/Security/Trust Settings"},
};
enum { COUNT = sizeof targets / sizeof targets[0] };

struct AMLiveGuard {
    int queue;
    int fd[COUNT];
    uint32_t requested;
    uint32_t armed;
    uint32_t absent;
    char roots[2][PATH_MAX];
};

// O_NOFOLLOW_ANY applies to every component. In particular we must never
// canonicalize a symlink and then open the result. O_NONBLOCK also protects
// against a FIFO substituted for a configuration file.
static const int flags = O_EVTONLY | O_NOFOLLOW_ANY | O_CLOEXEC | O_NONBLOCK;
static const uint32_t invalidate = NOTE_ATTRIB | NOTE_LINK | NOTE_RENAME | NOTE_DELETE | NOTE_REVOKE;
static const uint32_t interest = NOTE_WRITE | NOTE_EXTEND | NOTE_ATTRIB | NOTE_LINK |
                                 NOTE_RENAME | NOTE_DELETE | NOTE_REVOKE;

static int valid_path(const char *path, locale_t utf8) {
    if (!path || path[0] != '/' || !path[1] || strnlen(path,PATH_MAX) == PATH_MAX) return 0;
    const char *cursor = path;
    mbstate_t state = {0};
    if (mbsrtowcs_l(NULL,&cursor,0,&state,utf8) == (size_t)-1) return 0;
    for (const char *p = path+1;;) {
        size_t length = strcspn(p,"/");
        if (!length || length > NAME_MAX || (length == 1 && *p == '.') ||
            (length == 2 && !memcmp(p,"..",2))) return 0;
        if (!p[length]) return 1;
        p += length+1;
    }
}

enum root_state { INVALID, MISSING, VERIFIED };
static enum root_state check_root(const char *path) {
    int fd = open(path,flags | O_DIRECTORY);
    if (fd < 0) return errno == ENOENT ? MISSING : INVALID;
    struct stat info;
    int ok = !fstat(fd,&info) && S_ISDIR(info.st_mode) && info.st_uid == geteuid();
    close(fd);
    return ok ? VERIFIED : INVALID;
}

static const char *prefix(const AMLiveGuard *g, enum root root) {
    if (root != SYSTEM_DIR) return g->roots[root];
#ifdef AM_LIVE_GUARD_TEST
    return g->roots[HOME_DIR];
#else
    return "";
#endif
}

static int candidate(const AMLiveGuard *g, const struct target *t, struct stat *info) {
    if (t->root == SUPPORT_DIR) {
        // Support may not yet exist on first launch. Verify its ownership
        // before arming a newly created policy, and reject redirected roots.
        enum root_state state = check_root(g->roots[SUPPORT_DIR]);
        if (state != VERIFIED) {
            errno = state == MISSING ? ENOENT : EACCES;
            return -1;
        }
    }
    char path[PATH_MAX];
    int n = snprintf(path,sizeof path,"%s%s",prefix(g,t->root),t->suffix);
    if (n < 0 || (size_t)n >= sizeof path) { errno = ENAMETOOLONG; return -1; }
    int fd = open(path,flags | (t->directory ? O_DIRECTORY : 0));
    if (fd < 0) return -1;
    uid_t owner = geteuid();
#ifndef AM_LIVE_GUARD_TEST
    if (t->root == SYSTEM_DIR) owner = 0;
#endif
    if (!fstat(fd,info) && info->st_uid == owner &&
        (t->directory ? S_ISDIR(info->st_mode) : S_ISREG(info->st_mode) && info->st_nlink == 1))
        return fd;
    close(fd);
    errno = EACCES;
    return -1;
}

// A watch follows an inode, not a pathname. Compare the pinned object
// with an event-only reopen on every poll, including the no-events case.
// This also catches replacement of an ancestor and newly created targets
// without subscribing to unrelated activity anywhere in the user's home.
static void reconcile(AMLiveGuard *g, AMLiveNotice *result, int initial) {
    for (size_t i = 0; i < COUNT; ++i) {
        const struct target *t = &targets[i];
        uint32_t bit = t->bit;
        if (!(bit & g->requested)) continue;
        struct stat current, prior;
        int fd = candidate(g,t,&current);
        int missing = fd < 0 && errno == ENOENT;
        if (g->fd[i] >= 0) {
            int known = fd >= 0 && !fstat(g->fd[i],&prior);
            int same = known && prior.st_dev == current.st_dev && prior.st_ino == current.st_ino;
            if (same && !(result->lost & bit)) {
                close(fd);
                continue;
            }
            // Detaching or losing a binding always breaks continuity,
            // even when its replacement can be armed in the same poll.
            result->lost |= bit;
            if (missing || (known && !same)) result->changed |= bit;
            close(g->fd[i]);
            g->fd[i] = -1;
            g->armed &= ~bit;
        } else if (!initial && fd >= 0) {
            result->lost |= bit;
            if (g->absent & bit) result->changed |= bit;
        }
        g->absent &= ~bit;
        if (fd < 0) {
            if (missing) g->absent |= bit;
            else result->lost |= bit;
            continue;
        }
        struct kevent registration;
        EV_SET(&registration,fd,EVFILT_VNODE,EV_ADD | EV_CLEAR,interest,0,(void *)t);
        if (kevent(g->queue,&registration,1,NULL,0,NULL) < 0) {
            result->lost |= bit;
            close(fd);
            continue;
        }
        g->fd[i] = fd;
        g->armed |= bit;
    }
    result->active = g->armed;
}

AMLiveGuard *am_live_guard_start(const char *home, const char *support, uint32_t mask) {
    if (!mask || (mask & ~(uint32_t)AM_GUARD_ALL) || !getuid() || getuid() != geteuid()) return NULL;
    locale_t utf8 = newlocale(LC_CTYPE_MASK,"UTF-8",NULL);
    if (!utf8) return NULL;
    int valid = valid_path(home,utf8) && valid_path(support,utf8);
    freelocale(utf8);
    if (!valid || check_root(home) != VERIFIED ||
        ((mask & AM_GUARD_POLICY) && check_root(support) == INVALID)) return NULL;
    AMLiveGuard *g = calloc(1,sizeof *g);
    if (!g) return NULL;
    g->queue = kqueue();
    if (g->queue < 0 || fcntl(g->queue,F_SETFD,FD_CLOEXEC) < 0) {
        if (g->queue >= 0) close(g->queue);
        free(g);
        return NULL;
    }
    g->requested = mask;
    for (size_t i = 0; i < COUNT; ++i) g->fd[i] = -1;
    strlcpy(g->roots[HOME_DIR],home,PATH_MAX);
    strlcpy(g->roots[SUPPORT_DIR],support,PATH_MAX);
    AMLiveNotice initial = {0};
    reconcile(g,&initial,1);
    return g;
}

int32_t am_live_guard_poll(AMLiveGuard *g, AMLiveNotice *notice) {
    if (!notice) return 0;
    *notice = (AMLiveNotice){0};
    if (!g) return 0;
    struct kevent events[COUNT];
    const struct timespec immediate = {0};
    int n = kevent(g->queue,NULL,0,events,COUNT,&immediate);
    if (n < 0) {
        notice->lost = g->armed;
        return 0;
    }
    for (int j = 0; j < n; ++j) {
        const struct kevent *e = &events[j];
        size_t i = 0;
        while (i < COUNT && e->udata != &targets[i]) ++i;
        if (i == COUNT || e->filter != EVFILT_VNODE || g->fd[i] < 0 ||
            e->ident != (uintptr_t)g->fd[i]) {
            notice->lost |= g->armed;
            continue;
        }
        uint32_t bit = targets[i].bit;
        if (e->flags & EV_ERROR) {
            notice->lost |= bit;
            continue;
        }
        if ((e->flags & EV_EOF) || (e->fflags & invalidate)) notice->lost |= bit;
        if (e->fflags & (interest & ~(uint32_t)NOTE_REVOKE)) notice->changed |= bit;
    }
    reconcile(g,notice,0);
    return 1;
}

void am_live_guard_stop(AMLiveGuard *g) {
    if (!g) return;
    close(g->queue);
    for (size_t i = 0; i < COUNT; ++i) if (g->fd[i] >= 0) close(g->fd[i]);
    free(g);
}
#endif
