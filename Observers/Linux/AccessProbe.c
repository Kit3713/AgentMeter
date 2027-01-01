#define _GNU_SOURCE
#include "AccessRecord.h"
#include "LinuxStorageIO.h"
#include <errno.h>
#include <stdlib.h>
#include <string.h>
#include <sys/stat.h>
#include <unistd.h>

struct AMAccessProbe {
    int queue;
    AMReadRoot actor;
    fsid_t fsid;
    struct file_handle *handle;
};

AMReadRoot am_linux_self(void) {
    int proc = open("/proc/self", O_RDONLY | O_DIRECTORY | O_CLOEXEC);
    if (proc < 0) return (AMReadRoot){0};
    int32_t pid = getpid();
    uint64_t birth = am_linux_io_birth_at(proc, pid, 0, NULL);
    close(proc);
    return (AMReadRoot){pid, birth};
}

static int matches(AMReadRoot a, AMReadRoot b) {
    return a.pid > 0 && a.birth && a.pid == b.pid && a.birth == b.birth;
}

static void release(AMAccessProbe *p) {
    if (!p) return;
    if (p->queue >= 0) close(p->queue);
    free(p->handle);
    free(p);
}

AMAccessProbe *am_linux_probe_begin(int temporary) {
    struct stat s;
    struct statfs fs;
    if (fstat(temporary, &s) || fstatfs(temporary, &fs)) return NULL;
    if (!S_ISREG(s.st_mode) || s.st_uid != geteuid() || s.st_nlink != 0 ||
        s.st_size != 1 || (s.st_mode & 0077) != 0) {
        errno = EACCES;
        return NULL;
    }
    AMAccessProbe *p = calloc(1, sizeof *p);
    if (!p) return NULL;
    p->queue = -1;
    p->actor = am_linux_self();
    if (!p->actor.birth) { errno = ESRCH; goto unavailable; }
    p->fsid = fs.f_fsid;
    p->handle = calloc(1, sizeof *p->handle + MAX_HANDLE_SZ);
    if (!p->handle) goto unavailable;
    p->handle->handle_bytes = MAX_HANDLE_SZ;
    int mount_id;
    if (name_to_handle_at(temporary, "", p->handle, &mount_id, AT_EMPTY_PATH) < 0) goto unavailable;
    if (!p->handle->handle_bytes || p->handle->handle_bytes > MAX_HANDLE_SZ) {
        errno = EOVERFLOW;
        goto unavailable;
    }
    p->queue = fanotify_init(FAN_CLASS_NOTIF | FAN_REPORT_FID | FAN_CLOEXEC | FAN_NONBLOCK,
                             O_RDONLY | O_CLOEXEC);
    if (p->queue < 0 || fanotify_mark(p->queue, FAN_MARK_ADD, FAN_ACCESS, temporary, NULL) < 0)
        goto unavailable;
    return p;

unavailable: {
        int saved = errno;
        release(p);
        errno = saved;
        return NULL;
    }
}

/* A fresh one-inode group requests only FAN_ACCESS with one FID record.
 * Anything else, including overflow, hidden PID, coalesced ambiguity across
 * actors, malformed data, or more than one queue record, is inconclusive.
 * Never count events as bytes, successful syscalls or transmitted data. */
AMProbeState am_linux_access_record(int32_t pid, const fsid_t *fsid,
                                    const struct file_handle *handle,
                                    const unsigned char *data, size_t length) {
    struct fanotify_event_metadata m;
    struct fanotify_event_info_fid fid;
    struct file_handle key;
    if (pid <= 0 || !fsid || !handle || !handle->handle_bytes ||
        handle->handle_bytes > MAX_HANDLE_SZ || !data) return AM_PROBE_UNAVAILABLE;
    if (length < sizeof m) return AM_PROBE_PARTIAL;
    memcpy(&m, data, sizeof m);
    if (m.vers != FANOTIFY_METADATA_VERSION || m.event_len != length ||
        m.metadata_len != sizeof m || m.fd != FAN_NOFD || m.mask != FAN_ACCESS ||
        m.pid != pid) return AM_PROBE_PARTIAL;
    data += sizeof m;
    length -= sizeof m;
    if (length < sizeof fid + sizeof key) return AM_PROBE_PARTIAL;
    memcpy(&fid, data, sizeof fid);
    if (fid.hdr.info_type != FAN_EVENT_INFO_TYPE_FID || fid.hdr.len != length ||
        memcmp(&fid.fsid, fsid, sizeof fid.fsid) != 0) return AM_PROBE_PARTIAL;
    data += sizeof fid;
    length -= sizeof fid;
    memcpy(&key, data, sizeof key);
    if (key.handle_type != handle->handle_type ||
        key.handle_bytes != handle->handle_bytes || key.handle_bytes > length - sizeof key ||
        length - sizeof key - key.handle_bytes > 3 ||
        memcmp(data + sizeof key, handle->f_handle, key.handle_bytes) != 0)
        return AM_PROBE_PARTIAL;
    return AM_PROBE_SELF_ACCESS;
}

AMProbeState am_linux_probe_end(AMAccessProbe *p, AMReadRoot expected) {
    if (!p) return AM_PROBE_UNAVAILABLE;
    AMProbeState result = AM_PROBE_UNAVAILABLE;
    if (matches(expected, p->actor) && matches(expected, am_linux_self())) {
        unsigned char buf[4096];
        ssize_t size = read(p->queue, buf, sizeof buf);
        if (size < 0 && errno == EAGAIN) result = AM_PROBE_NO_ACCESS;
        if (size > 0) {
            result = am_linux_access_record(p->actor.pid, &p->fsid, p->handle, buf, (size_t)size);
            if (read(p->queue, buf, sizeof buf) >= 0 || errno != EAGAIN)
                result = AM_PROBE_PARTIAL;
        }
    }
    release(p);
    return result;
}
