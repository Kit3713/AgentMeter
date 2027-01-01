#define _GNU_SOURCE
#include "ConfigNotice.h"
#include <errno.h>
#include <stdint.h>
#include <stdio.h>
#include <stdlib.h>
#include <string.h>
#include <sys/inotify.h>
#include <sys/stat.h>
#include <unistd.h>

#define CHANGES (IN_CREATE | IN_MOVED_FROM | IN_MOVED_TO | IN_CLOSE_WRITE | IN_DELETE | IN_ATTRIB)
#define LIMIT 4096

struct AMConfigWatch {
    int queue, mark;
};

AMConfigWatch *am_config_begin(int directory, int authorized) {
    struct stat s;
    if (authorized != 1 || fstat(directory, &s) || !S_ISDIR(s.st_mode) ||
        s.st_uid != geteuid() || !s.st_nlink || (s.st_mode & 0077)) return NULL;
    char reference[64];
    int length = snprintf(reference, sizeof reference, "/proc/self/fd/%d", directory);
    if (length <= 0 || (size_t)length >= sizeof reference) return NULL;
    AMConfigWatch *w = malloc(sizeof *w);
    if (!w) return NULL;
    w->queue = inotify_init1(IN_CLOEXEC | IN_NONBLOCK);
    if (w->queue < 0) { free(w); return NULL; }
    w->mark = inotify_add_watch(w->queue, reference, IN_ONLYDIR | IN_MOVE_SELF |
                                IN_DELETE_SELF | CHANGES);
    if (w->mark < 0) { close(w->queue); free(w); return NULL; }
    return w;
}

AMConfigStatus am_config_batch(int mark, const unsigned char *data, size_t count) {
    static const char key[] = ".mcp.json";
    if (mark < 0 || !data) return AM_CONFIG_UNAVAILABLE;
    if (!count || count > LIMIT) return AM_CONFIG_PARTIAL;
    AMConfigStatus status = AM_CONFIG_NO_NOTICE;
    while (count) {
        struct inotify_event e;
        if (count < sizeof e) return AM_CONFIG_PARTIAL;
        memcpy(&e, data, sizeof e);
        data += sizeof e;
        count -= sizeof e;
        /* Overflow, lost mark, directory move or a broken record invalidates
         * the batch, even after a match. Unrelated names are discarded. */
        if (e.wd != mark || !(e.mask & CHANGES) || (e.mask & ~(uint32_t)(CHANGES | IN_ISDIR)) ||
            !e.len || e.len > count || e.len % 4 || !memchr(data, 0, e.len))
            return AM_CONFIG_PARTIAL;
        if (!(e.mask & IN_ISDIR) && e.len >= sizeof key && !memcmp(data, key, sizeof key))
            status = AM_CONFIG_NOTICE;
        data += e.len;
        count -= e.len;
    }
    return status;
}

AMConfigStatus am_config_end(AMConfigWatch *w, int authorized) {
    if (!w) return AM_CONFIG_UNAVAILABLE;
    AMConfigStatus result = AM_CONFIG_UNAVAILABLE;
    if (authorized == 1) {
        unsigned char bytes[LIMIT];
        ssize_t n = read(w->queue, bytes, sizeof bytes);
        if (n < 0 && errno == EAGAIN) result = AM_CONFIG_NO_NOTICE;
        if (n > 0) {
            result = am_config_batch(w->mark, bytes, (size_t)n);
            if (read(w->queue, bytes, sizeof bytes) >= 0 || errno != EAGAIN)
                result = AM_CONFIG_PARTIAL;
        }
    }
    close(w->queue);
    free(w);
    return result;
}
