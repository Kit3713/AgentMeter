#if defined(__linux__) && !defined(_GNU_SOURCE)
#define _GNU_SOURCE
#endif
#include "LinuxStorageIO.h"
#include <stddef.h>

static AMLinuxIOResult missing(void) {
    AMLinuxIOResult r = {-1, -1, 0, 1};
    return r;
}

static int ordered(const AMLinuxIOCounter *items, int32_t n) {
    if (!items || n <= 0 || n > AM_LINUX_IO_PER_PROCESS) return 0;
    for (int32_t i = 0; i < n; i++)
        if (!items[i].id || !items[i].generation || items[i].read < 0 || items[i].written < 0 ||
            (i && items[i-1].id >= items[i].id)) return 0;
    return 1;
}

AMLinuxIOResult am_linux_io_delta(const AMLinuxIOCounter *before, int32_t beforeCount,
                                  const AMLinuxIOCounter *after, int32_t afterCount,
                                  int32_t strict) {
    if (!ordered(before,beforeCount) || !ordered(after,afterCount)) return missing();
    AMLinuxIOResult r = {0, 0, 0, 0};
    int32_t prior = 0;
    for (int32_t i = 0; i < afterCount; i++) {
        const AMLinuxIOCounter *b = after + i;
        while (prior < beforeCount && before[prior].id < b->id) prior++;
        if (prior == beforeCount) break;
        const AMLinuxIOCounter *a = before + prior;
        if (a->id != b->id || a->generation != b->generation || a->inode != b->inode ||
            b->written < a->written || b->read < a->read) continue;
        if (b->written - a->written > INT64_MAX-r.written || b->read - a->read > INT64_MAX-r.read)
            return missing();
        r.written += b->written - a->written;
        r.read += b->read - a->read;
        r.count++;
    }
    r.partial = r.count != beforeCount || r.count != afterCount;
    if (!r.count || (strict && r.partial)) return missing();
    return r;
}

#if defined(__linux__) || defined(AM_LINUX_IO_FIXTURE)
#include <dirent.h>
#include <errno.h>
#include <fcntl.h>
#include <stdio.h>
#include <stdlib.h>
#include <string.h>
#include <sys/stat.h>
#include <unistd.h>

#if defined(AM_LINUX_IO_FIXTURE)
#define PROC_ROOT "proc"
#define BLOCK_ROOT "block"
#else
#define PROC_ROOT "/proc"
#define BLOCK_ROOT "/sys/block"
#endif

#define DIRECTORY (O_RDONLY | O_CLOEXEC | O_NOFOLLOW | O_DIRECTORY | O_NONBLOCK)

static int by_id(const void *left, const void *right) {
    const AMLinuxIOCounter *a = left, *b = right;
    return (a->id > b->id) - (a->id < b->id);
}

static AMLinuxIOResult finish(AMLinuxIOCounter *out, int32_t count, int32_t partial) {
    qsort(out,(size_t)count,sizeof(*out),by_id);
    if (!ordered(out,count)) return missing();
    AMLinuxIOResult r = {0, 0, count, partial};
    for (int32_t i = 0; i < count; i++) {
        if (out[i].read > INT64_MAX-r.read || out[i].written > INT64_MAX-r.written) return missing();
        r.read += out[i].read;
        r.written += out[i].written;
    }
    return r;
}

static int field_at(int dir, const char *file, int own, char *dst, size_t size) {
    int fd = openat(dir,file,O_RDONLY | O_CLOEXEC | O_NOFOLLOW | O_NONBLOCK);
    if (fd < 0) return 0;
    struct stat info;
    ssize_t n = -1;
    if (!own || (fstat(fd,&info) == 0 && info.st_uid == geteuid())) n = read(fd,dst,size);
    close(fd);
    // procfs and sysfs present these fields as short, newline-terminated text.
    if (n <= 0 || (size_t)n >= size || dst[n-1] != '\n' || memchr(dst,0,(size_t)n)) return 0;
    dst[n] = '\0';
    return 1;
}

static int number(const char *s, const char **end, uint64_t *value) {
    if (*s < '0' || *s > '9') return 0;
    errno = 0;
    char *p = NULL;
    unsigned long long raw = strtoull(s,&p,10);
    if (errno || !p) return 0;
    *value = raw;
    *end = p;
    return 1;
}

// stat field 2 (comm) may contain spaces or right parentheses. Parse only
// the PID, state, parent and field 22 (start time). Ignore wall-clock time.
uint64_t am_linux_io_birth_at(int dir, int32_t id, int32_t parent, const char *name) {
    char text[4096];
    if (!field_at(dir,"stat",1,text,sizeof text)) return 0;
    const char *p = text, *end = strrchr(text,')');
    uint64_t n;
    if (!number(p,&p,&n) || n != (uint64_t)id || strncmp(p," (",2) || !end || end <= p+2) return 0;
    if (name && ((size_t)(end-p-2) != strlen(name) || memcmp(p+2,name,strlen(name)))) return 0;
    p = end + 1;
    if (*p++ != ' ' || !*p || *p == 'Z' || *p == 'X' || p[1] != ' ') return 0;
    p += 2;
    if (!number(p,&p,&n) || (name && n != (uint64_t)parent)) return 0;
    for (int field = 5; field <= 22; field++) {
        if (*p++ != ' ' || !*p) return 0;
        if (field == 22) return number(p,&p,&n) && *p == ' ' ? n : 0;
        p += strcspn(p," \n");
    }
    return 0;
}

static int io_bytes(const char *text, const char *field, int64_t *out) {
    const char *p = strstr(text,field);
    uint64_t bytes;
    if (!p || !number(p+strlen(field),&p,&bytes) || *p != '\n' || bytes > INT64_MAX) return 0;
    *out = (int64_t)bytes;
    return 1;
}

static int task_at(int dir, const char *entry, int32_t tid, AMLinuxIOCounter *out) {
    // Resolve stat and io via the same pinned /proc/PID/task/TID directory.
    // Even the leader must use this path: /proc/PID/io includes reaped children.
    int fd = openat(dir,entry,DIRECTORY);
    if (fd < 0) return 0;
    char io[2048];
    AMLinuxIOCounter value = {0};
    value.id = (uint64_t)tid;
    value.generation = am_linux_io_birth_at(fd,tid,0,NULL);
    int ok = value.generation && field_at(fd,"io",1,io,sizeof io) &&
             io_bytes(io,"\nread_bytes: ",&value.read) &&
             io_bytes(io,"\nwrite_bytes: ",&value.written);
    close(fd);
    if (ok) *out = value;
    return ok;
}

AMLinuxIOResult am_linux_io_tasks(int32_t pid, int32_t parent, uint64_t born, const char *name,
                                  int32_t *budget, AMLinuxIOCounter *out, int32_t capacity) {
    if (pid < 1 || parent < 0 || !born || !name || !*name || !budget || *budget < 1 ||
        !out || capacity < 1 || capacity > AM_LINUX_IO_PER_PROCESS || getuid() != geteuid()) return missing();
    char path[40];
    snprintf(path,sizeof path,PROC_ROOT "/%d",pid);
    int proc = open(path,DIRECTORY);
    if (proc < 0) return missing();
    int task = openat(proc,"task",DIRECTORY);
    DIR *list = task < 0 ? NULL : fdopendir(task);
    if (!list) {
        if (task >= 0) close(task);
        close(proc);
        return missing();
    }
    int32_t count = 0, attempted = 0, partial = 0;
    while (1) {
        errno = 0;
        struct dirent *entry = readdir(list);
        if (!entry) { if (errno) partial = 1; break; }
        if (entry->d_name[0] == '.') continue;
        if (attempted >= capacity || *budget == 0) { partial = 1; break; }
        attempted++;
        (*budget)--;
        uint64_t tid;
        const char *end;
        if (!number(entry->d_name,&end,&tid) || *end || !tid || tid > INT32_MAX ||
            !task_at(dirfd(list),entry->d_name,(int32_t)tid,out+count)) { partial = 1; continue; }
        count++;
    }
    closedir(list);
    // The caller read stat before routing to an AI owner. Verify the same
    // process after all reads and discard everything on an identity change.
    int valid = am_linux_io_birth_at(proc,pid,parent,name) == born;
    close(proc);
    return valid ? finish(out,count,partial) : missing();
}

// Ignore a stack's upper layer even when it exposes a device attribute.
// Unknown topology must not silently become a smaller host total.
static int leaf_disk(int dir) {
    struct stat info;
    if (fstatat(dir,"device",&info,AT_SYMLINK_NOFOLLOW) != 0) return errno == ENOENT ? 0 : -1;
    if (fstatat(dir,"partition",&info,AT_SYMLINK_NOFOLLOW) == 0) return 0;
    if (errno != ENOENT) return -1;
    int fd = openat(dir,"slaves",DIRECTORY);
    if (fd < 0) return -1;
    DIR *list = fdopendir(fd);
    if (!list) { close(fd); return -1; }
    int leaf = 1;
    while (1) {
        errno = 0;
        struct dirent *entry = readdir(list);
        if (!entry) { if (errno) leaf = -1; break; }
        if (entry->d_name[0] != '.') { leaf = 0; break; }
    }
    closedir(list);
    return leaf;
}

static int disk_at(int dir, AMLinuxIOCounter *out) {
    struct stat info;
    char text[2048];
    if (fstat(dir,&info) || !info.st_ino || !field_at(dir,"dev",0,text,sizeof text)) return 0;
    const char *p = text;
    uint64_t major, minor;
    if (!number(p,&p,&major) || !major || major > UINT32_MAX || *p++ != ':' ||
        !number(p,&p,&minor) || minor > UINT32_MAX || *p != '\n') return 0;
    out->id = major << 32 | minor;
    out->inode = info.st_ino;
    if (field_at(dir,"diskseq",0,text,sizeof text)) {
        if (!number(text,&p,&out->generation) || *p != '\n' || !out->generation) return 0;
    } else if (errno == ENOENT) {
        // Older kernels lack diskseq. The pinned sysfs node still distinguishes
        // devices reusing a name or device number while the monitor is running.
        out->generation = out->inode;
    } else return 0;
    if (!field_at(dir,"stat",0,text,sizeof text)) return 0;
    p = text;
    for (int field = 0; field <= 6; field++) {
        p += strspn(p," \t");
        uint64_t n;
        if (!number(p,&p,&n) || !*p || !strchr(" \t\n",*p)) return 0;
        if (field != 2 && field != 6) continue;
        if (n > INT64_MAX/512) return 0;
        if (field == 2) out->read = (int64_t)n*512;
        else out->written = (int64_t)n*512;
    }
    return 1;
}

AMLinuxIOResult am_linux_io_disks(AMLinuxIOCounter *out, int32_t capacity) {
    if (!out || capacity < 1 || capacity > AM_LINUX_IO_DISKS) return missing();
    DIR *block = opendir(BLOCK_ROOT);
    if (!block) return missing();
    int32_t count = 0, error = 0;
    while (!error) {
        errno = 0;
        struct dirent *entry = readdir(block);
        if (!entry) { if (errno) error = 1; break; }
        if (entry->d_name[0] == '.' || !strncmp(entry->d_name,"sr",2)) continue;
        // /sys/block entries are kernel symlinks to the whole block devices.
        int fd = openat(dirfd(block),entry->d_name,O_DIRECTORY | O_RDONLY | O_CLOEXEC);
        if (fd < 0) { error = 1; break; }
        const int eligible = leaf_disk(fd);
        if (eligible > 0) {
            if (count >= capacity || !disk_at(fd,out+count)) error = 1;
            else count++;
        } else if (eligible < 0) error = 1;
        close(fd);
    }
    closedir(block);
    return error ? missing() : finish(out,count,0);
}
#endif
