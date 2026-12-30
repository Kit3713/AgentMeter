#if defined(__linux__) && !defined(_GNU_SOURCE)
#define _GNU_SOURCE
#endif
#include "AgentMeterCore.h"

#if defined(__linux__) || defined(AM_LINUX_RUNTIME_FIXTURE)
#include <dirent.h>
#include <errno.h>
#include <fcntl.h>
#include <stdio.h>
#include <sys/stat.h>
#include <unistd.h>

#ifdef AM_LINUX_RUNTIME_FIXTURE
#define CGROUP_ROOT "cgroup"
#else
#include <linux/magic.h>
#include <sys/vfs.h>
#define CGROUP_ROOT "/sys/fs/cgroup"
#endif

#define READ_ONLY (O_RDONLY | O_NOFOLLOW | O_NONBLOCK | O_CLOEXEC)

// Only open kernel-generated public counters on the same cgroup v2 mount.
// Never open membership lists, user files or per-process data here.
static int directory(int parent, const char *name, dev_t source) {
    int fd = openat(parent,name,READ_ONLY | O_DIRECTORY);
    if (fd < 0) return -1;
    struct stat info;
    if (!fstat(fd,&info) && info.st_dev == source && (info.st_mode & S_IXOTH)) return fd;
    close(fd);
    errno = EACCES;
    return -1;
}

static int counter(int dir, dev_t source, const char *key, char *text, size_t size) {
    int fd = openat(dir,key,READ_ONLY);
    if (fd < 0) return 0;
    struct stat info;
    int ok = !fstat(fd,&info) && info.st_dev == source && S_ISREG(info.st_mode) &&
             (info.st_mode & S_IROTH);
    size_t offset = 0;
    while (ok && offset < size) {
        ssize_t n = read(fd,text+offset,size-offset);
        if (n <= 0) { ok = n == 0; break; }
        offset += (size_t)n;
    }
    close(fd);
    if (!ok || !offset || offset >= size || text[offset-1] != '\n' || memchr(text,0,offset)) return 0;
    text[offset] = '\0';
    return 1;
}

static int64_t number(const char **cursor) {
    const char *p = *cursor;
    if (*p < '0' || *p > '9') return -1;
    int64_t n = 0;
    while (*p >= '0' && *p <= '9') {
        int digit = *p++ - '0';
        if (n > (INT64_MAX - digit) / 10) return -1;
        n = n * 10 + digit;
    }
    *cursor = p;
    return n;
}

static int64_t field(int dir, dev_t source, const char *file, const char *name) {
    char text[2048];
    if (!counter(dir,source,file,text,sizeof text)) return -1;
    int64_t result = -1;
    const size_t n = strlen(name);
    for (const char *p = text; *p;) {
        const char *end = strchr(p,'\n');
        if (!end || end == p) return -1;
        if (!strncmp(p,name,n)) {
            p += n;
            if (result >= 0 || (result = number(&p)) < 0 || p != end) return -1;
        }
        p = end+1;
    }
    return result;
}

// Refuse an entire I/O sample when any entry cannot be tied to a known
// whole, unstacked host disk. The controller may show both device-mapper
// and backing-device charges. Adding those rows would double count bytes.
static int32_t devices(int dir, dev_t source, const AMLinuxIOCounter *disks, int32_t diskCount,
                       AMLinuxIOCounter *output) {
    char text[8192];
    if (!disks || diskCount <= 0 || diskCount > AM_LINUX_IO_DISKS ||
        !counter(dir,source,"io.stat",text,sizeof text)) return 0;
    int32_t count = 0;
    for (const char *p = text; *p;) {
        if (count >= AM_LINUX_SERVICE_DISKS) return 0;
        int64_t majorID = number(&p);
        if (majorID <= 0 || majorID > UINT32_MAX || *p++ != ':') return 0;
        int64_t minorID = number(&p);
        if (minorID < 0 || minorID > UINT32_MAX || *p != ' ') return 0;
        uint64_t id = ((uint64_t)majorID << 32) | (uint64_t)minorID;
        const AMLinuxIOCounter *disk = NULL;
        for (int32_t i = 0; i < diskCount; i++) {
            if (disks[i].id != id) continue;
            if (disk || !disks[i].generation || !disks[i].inode) return 0;
            disk = disks + i;
        }
        if (!disk) return 0;
        AMLinuxIOCounter row = {.id=id, .generation=disk->generation, .inode=disk->inode,
                                .read=-1, .written=-1};
        while (*p != '\n') {
            if (*p++ != ' ') return 0;
            while (*p == ' ') p++;
            if (*p == '\n') break;
            const char *key = p;
            p += strcspn(p,"= \n");
            if (key == p || *p++ != '=') return 0;
            int64_t value = number(&p);
            if (value < 0) return 0;
            if (!strncmp(key,"rbytes=",7)) {
                if (row.read >= 0) return 0;
                row.read = value;
            } else if (!strncmp(key,"wbytes=",7)) {
                if (row.written >= 0) return 0;
                row.written = value;
            }
        }
        if (row.read < 0 || row.written < 0) return 0;
        int32_t at = count;
        while (at > 0 && output[at-1].id > id) {
            output[at] = output[at-1];
            at--;
        }
        if (at > 0 && output[at-1].id == id) return 0;
        output[at] = row;
        count++;
        p++;
    }
    return count;
}

static void reject(AMLinuxServiceSet *set, int32_t index) {
    set->complete = 0;
    set->groups[index].active = -1;
}

static void services(AMLinuxServiceSet *set, int parent, dev_t source,
                     const AMLinuxIOCounter *disks, int32_t diskCount) {
    for (int32_t i = 0; i < AM_LINUX_SERVICE_COUNT; i++) {
        AMLinuxServiceSample *group = set->groups + i;
        if (group->active < 0) continue;
        const char *name = am_linux_service_name(i);
        int fd = directory(parent,name,source);
        if (fd < 0) {
            if (errno != ENOENT) reject(set,i);
            continue;
        }
        int64_t active = field(fd,source,"cgroup.events","populated ");
        // An empty, lingering group is not evidence of a running service.
        if (active == 0) { close(fd); continue; }
        struct stat initial, final;
        if (active != 1 || group->active || fstat(fd,&initial) || !initial.st_ino) {
            reject(set,i);
            close(fd);
            continue;
        }
        group->filesystem = (uint64_t)initial.st_dev;
        group->inode = (uint64_t)initial.st_ino;
        group->usec = field(fd,source,"cpu.stat","usage_usec ");
        group->memory = field(fd,source,"memory.current","");
        group->diskCount = devices(fd,source,disks,diskCount,group->disks);
        if (field(fd,source,"cgroup.events","populated ") != 1 ||
            fstatat(parent,name,&final,AT_SYMLINK_NOFOLLOW) ||
            final.st_dev != initial.st_dev || final.st_ino != initial.st_ino ||
            (group->usec < 0 && group->memory < 0 && !group->diskCount)) {
            reject(set,i);
        } else {
            group->active = 1;
        }
        close(fd);
    }
}

// User managers keep non-template service units in app.slice. Only visit
// the canonical hierarchy, never look up a login or enumerate its units.
// No path component or slice number is retained in a sample.
static int managers(AMLinuxServiceSet *set, int users, dev_t source,
                    const AMLinuxIOCounter *disks, int32_t diskCount) {
    DIR *list = fdopendir(users);
    if (!list) { close(users); return 0; }
    int entries = 0, slices = 0, complete = 1;
    while (complete) {
        errno = 0;
        struct dirent *entry = readdir(list);
        if (!entry) { complete = errno == 0; break; }
        if (++entries > 512) { complete = 0; break; }
        const char *name = entry->d_name;
        if (strncmp(name,"user-",5)) continue;
        const char *p = name+5;
        size_t digits = strspn(p,"0123456789");
        if (!digits || digits > 10 || (digits > 1 && p[0] == '0') || strcmp(p+digits,".slice")) continue;
        if (++slices > 64) { complete = 0; break; }
        char manager[32];
        snprintf(manager,sizeof manager,"user@%.*s.service",(int)digits,p);
        int slice = directory(users,name,source);
        if (slice < 0) { complete = errno == ENOENT; continue; }
        int session = directory(slice,manager,source);
        if (session < 0) complete = errno == ENOENT;
        close(slice);
        if (session < 0) continue;
        int app = directory(session,"app.slice",source);
        if (app < 0) complete = errno == ENOENT;
        close(session);
        if (app < 0) continue;
        services(set,app,source,disks,diskCount);
        close(app);
    }
    closedir(list);
    return complete;
}

void am_linux_service_capture(AMLinuxServiceSet *set, const AMLinuxIOCounter *disks, int32_t diskCount) {
    if (!set) return;
    memset(set,0,sizeof *set);
    int root = open(CGROUP_ROOT,READ_ONLY | O_DIRECTORY);
    if (root < 0) return;
    struct stat info;
    if (fstat(root,&info)) { close(root); return; }
#ifndef AM_LINUX_RUNTIME_FIXTURE
    struct statfs fs;
    if (fstatfs(root,&fs) || fs.f_type != CGROUP2_SUPER_MAGIC) { close(root); return; }
#endif
    set->complete = 1;
    const dev_t source = info.st_dev;
    int system = directory(root,"system.slice",source);
    int supported = system >= 0 || errno == ENOENT;
    if (system >= 0) {
        services(set,system,source,disks,diskCount);
        close(system);
    }
    int users = directory(root,"user.slice",source);
    if (users < 0 && errno != ENOENT) supported = 0;
    close(root);
    if (users >= 0) {
        if (!managers(set,users,source,disks,diskCount)) supported = 0;
    }
    // An interrupted or truncated enumeration could hide a second group
    // with the same unit name. Do not choose whichever one happened to win.
    if (!supported) memset(set,0,sizeof *set);
}

static int unique_group(const AMLinuxServiceSet *set, int32_t i) {
    if (!set || set->groups[i].active != 1 || !set->groups[i].inode) return 0;
    for (int32_t j = 0; j < AM_LINUX_SERVICE_COUNT; j++) {
        if (i != j && set->groups[j].filesystem == set->groups[i].filesystem &&
            set->groups[j].inode == set->groups[i].inode) return 0;
    }
    return 1;
}

int32_t am_linux_service_metrics(const AMLinuxServiceSet *before, const AMLinuxServiceSet *after,
                                 double seconds, AMLinuxServiceMetric *out, int32_t capacity) {
    if (!after || !out || capacity < AM_LINUX_SERVICE_COUNT) return -1;
    int32_t count = 0;
    int unseen = !after->complete;
    for (int32_t i = 0; i < AM_LINUX_SERVICE_COUNT; i++) {
        const AMLinuxServiceSample *current = after->groups + i;
        if (!current->active) continue;
        if (!unique_group(after,i)) { unseen = 1; continue; }
        AMLinuxServiceMetric row = {.cpu=-1, .memory=current->memory, .read=-1, .written=-1, .index=i};
        if (am_process_seconds(seconds) && unique_group(before,i)) {
            const AMLinuxServiceSample *old = before->groups + i;
            if (old->filesystem == current->filesystem && old->inode == current->inode) {
                int64_t usec = am_process_bytes(old->usec,current->usec);
                if (usec >= 0) row.cpu = am_process_cpu(0,(double)usec/1000000.0,seconds);
                if (old->diskCount > 0 && old->diskCount <= AM_LINUX_SERVICE_DISKS &&
                    old->diskCount == current->diskCount) {
                    AMLinuxIOResult io = am_linux_io_delta(old->disks,old->diskCount,
                                                            current->disks,current->diskCount,1);
                    if (io.count && !io.partial) { row.read = io.read; row.written = io.written; }
                }
            }
        }
        if (row.cpu >= 0 || row.memory >= 0 || row.read >= 0) out[count++] = row;
        else unseen = 1;
    }
    return !count && unseen ? -1 : count;
}
#endif
