#if defined(__linux__) && !defined(_GNU_SOURCE)
#define _GNU_SOURCE
#endif
#include "StorageWorkFolder.h"

#if defined(__APPLE__) || defined(__linux__)
#include <string.h>
#include <sys/stat.h>
#include <unistd.h>
#ifdef __APPLE__
#include <libproc.h>
#include <sys/proc_info.h>
#include <sys/proc.h>
#else
#include "LinuxStorageIO.h"
#include <stdio.h>
#include <fcntl.h>
#endif

// Both paths come from the kernel or the same explicitly selected local
// profile. Match raw path components conservatively. Never infer membership
// from a sibling with a shared prefix, changed case or ambiguous spelling.
static int32_t match_root(const char *cwd, size_t length, const uint8_t *roots, size_t size) {
    if (length <= 1 || cwd[0] != '/' || cwd[1] == '/' || !roots || !size || size > 8 * 4097) return -1;
    int32_t match = -1;
    for (int32_t i = 0; size; ++i) {
        const uint8_t *end = memchr(roots, 0, size);
        if (i >= 8 || !end || roots[0] != '/') return -1;
        size_t n = (size_t)(end - roots);
        if (n < 2 || n > 4096 || roots[n-1] == '/') return -1;
        if (n <= length && (n == length || cwd[n] == '/') && !memcmp(cwd, roots, n)) {
            if (match >= 0) return -1;
            match = i;
        }
        roots += n + 1;
        size -= n + 1;
    }
    return match;
}

#ifdef __APPLE__
static int lifetime(int32_t pid, int32_t parent, uint64_t born, const char *name) {
    struct proc_bsdinfo info = {0};
    if (proc_pidinfo(pid, PROC_PIDTBSDINFO, 0, &info, sizeof info) != sizeof info ||
        info.pbi_pid != (uint32_t)pid || info.pbi_ppid != (uint32_t)parent ||
        info.pbi_status == SZOMB || info.pbi_uid != geteuid() || info.pbi_ruid != getuid() ||
        info.pbi_start_tvsec * 1000000 + info.pbi_start_tvusec != born) return 0;
    const char *observed = info.pbi_name[0] ? info.pbi_name : info.pbi_comm;
    size_t n = strnlen(observed, info.pbi_name[0] ? sizeof info.pbi_name : sizeof info.pbi_comm);
    return n == strlen(name) && !memcmp(observed,name,n);
}
#endif
#endif

int32_t am_storage_work_root(int32_t pid, int32_t parent, uint64_t born,
                             const char *name, const uint8_t *roots, size_t size,
                             uint64_t *volume) {
#if defined(__APPLE__) || defined(__linux__)
    if (pid <= 0 || parent < 0 || !born || !name || !*name || !volume ||
        getuid() != geteuid() || !roots || !size) return -1;
#ifdef __APPLE__
    if (!lifetime(pid,parent,born,name)) return -1;
    struct proc_vnodepathinfo paths = {0};
    if (proc_pidinfo(pid,PROC_PIDVNODEPATHINFO,0,&paths,sizeof paths) != sizeof paths ||
        !lifetime(pid,parent,born,name)) return -1;
    const struct vnode_info_path *cwd = &paths.pvi_cdir;
    const size_t n = strnlen(cwd->vip_path,sizeof cwd->vip_path);
    // vip_path has a fixed buffer. A full or truncated tail is ambiguous.
    if (n >= sizeof cwd->vip_path - 1 || !S_ISDIR(cwd->vip_vi.vi_stat.vst_mode)) return -1;
    int32_t index = match_root(cwd->vip_path,n,roots,size);
    if (index >= 0) *volume = cwd->vip_vi.vi_stat.vst_dev;
    return index;
#else
    // Pin the process directory so PID reuse cannot redirect a subsequent
    // readlink to a different lifetime. Do not open a path returned by it.
    char dir[32];
    snprintf(dir,sizeof dir,"/proc/%d",pid);
    int fd = open(dir,O_RDONLY | O_CLOEXEC | O_NOFOLLOW | O_DIRECTORY | O_NONBLOCK);
    if (fd < 0) return -1;
    int32_t index = -1;
    struct stat info, mine, theirs;
    char cwd[4096];
    static const char suffix[] = " (deleted)";
    if (!fstat(fd,&info) && info.st_uid == geteuid() &&
        am_linux_io_birth_at(fd,pid,parent,name) == born &&
        !fstatat(fd,"ns/mnt",&theirs,0) && !stat("/proc/self/ns/mnt",&mine) &&
        mine.st_ino == theirs.st_ino && mine.st_dev == theirs.st_dev) {
        ssize_t n = readlinkat(fd,"cwd",cwd,sizeof cwd);
        if (n > 0 && (size_t)n < sizeof cwd &&
            ((size_t)n < sizeof suffix-1 || memcmp(cwd+n-(sizeof suffix-1),suffix,sizeof suffix-1))) {
            index = match_root(cwd,(size_t)n,roots,size);
            if (index >= 0) {
                // Only inspect the volume after the path matched an opt-in.
                int cwdFD = openat(fd,"cwd",O_PATH | O_DIRECTORY | O_CLOEXEC);
                if (cwdFD < 0 || fstat(cwdFD,&info) ||
                    am_linux_io_birth_at(fd,pid,parent,name) != born) index = -1;
                else *volume = (uint64_t)info.st_dev;
                if (cwdFD >= 0) close(cwdFD);
            }
        }
    }
    close(fd);
    return index;
#endif
#else
    (void)pid; (void)parent; (void)born; (void)name;
    (void)roots; (void)size; (void)volume;
    return -1;
#endif
}
