#if defined(__linux__)
#include "StorageDevice.h"
#include "FleetPrivacy.h"
#include <dirent.h>
#include <errno.h>
#include <fcntl.h>
#include <stdio.h>
#include <string.h>
#include <sys/ioctl.h>
#include <sys/stat.h>
#include <sys/sysmacros.h>
#include <time.h>
#include <unistd.h>
#if __has_include(<linux/nvme_ioctl.h>)
#include <linux/nvme_ioctl.h>
#endif

#ifdef NVME_IOCTL_ADMIN_CMD
static int controller_name(const char *s) {
    if (strncmp(s, "nvme", 4) != 0 || !s[4] || strlen(s) > 12) return 0;
    for (s += 4; *s; ++s) if (*s < '0' || *s > '9') return 0;
    return 1;
}

// Only fixed sysfs attributes of a local PCIe controller. Never read a
// namespace, partition or device sector. No external process is launched.
static int attribute(int directory, const char *name, char *value, size_t size) {
    int fd = openat(directory, name, O_RDONLY | O_CLOEXEC | O_NOFOLLOW | O_NONBLOCK);
    if (fd < 0) return 0;
    ssize_t n = read(fd, value, size);
    close(fd);
    if (n <= 0 || (size_t)n >= size) return 0;
    while (n > 0 && (value[n-1] == '\n' || value[n-1] == ' ')) --n;
    value[n] = 0;
    return n > 0;
}

static void tag(int directory, AMStorageNVMe *out, const uint8_t *key, size_t length) {
    if (!key || length != 32) return;
    struct { char serial[128], model[128]; } id = {{0}, {0}};
    if (!attribute(directory,"serial",id.serial,sizeof id.serial) ||
        !attribute(directory,"model",id.model,sizeof id.model) || strlen(id.serial) < 6 ||
        strspn(id.serial,"0Ff -") == strlen(id.serial) || !strcmp(id.serial,"unknown")) return;
    out->identified = am_fleet_hmac_sha256(key,length,(const uint8_t *)&id,sizeof id,
                                             out->localTag,sizeof out->localTag);
}

static int query(int directory, const char *name, AMStorageNVMe *out,
                 const uint8_t *key, size_t length) {
    char number[40] = {0}, path[24];
    unsigned int expectedMajor = 0, expectedMinor = 0;
    if (!attribute(directory,"dev",number,sizeof number) ||
        sscanf(number,"%u:%u",&expectedMajor,&expectedMinor) != 2) return 0;
    if (snprintf(path,sizeof path,"/dev/%s",name) >= (int)sizeof path) return 0;
    struct stat prior, live;
    if (lstat(path,&prior) || !S_ISCHR(prior.st_mode) ||
        major(prior.st_rdev) != expectedMajor || minor(prior.st_rdev) != expectedMinor) return 0;
    int fd = open(path,O_RDONLY | O_NONBLOCK | O_CLOEXEC | O_NOFOLLOW);
    if (fd < 0) return (errno == EACCES || errno == EPERM) ? AM_STORAGE_DENIED : 0;
    int result = 0;
    if (!fstat(fd,&live) && S_ISCHR(live.st_mode) && live.st_rdev == prior.st_rdev) {
        uint8_t health[512] = {0};
        struct nvme_admin_cmd cmd = {0};
        cmd.opcode = 0x02; // Get Log Page, admin command set
        cmd.nsid = UINT32_MAX;
        cmd.addr = (uintptr_t)health;
        cmd.data_len = sizeof health;
        // 128 dwords (zero-based), retain pending events, SMART log 02h.
        cmd.cdw10 = (127U << 16) | (1U << 15) | 2U;
        cmd.timeout_ms = 1250;
        int rc = ioctl(fd,NVME_IOCTL_ADMIN_CMD,&cmd);
        if (rc < 0 && (errno == EPERM || errno == EACCES)) result = AM_STORAGE_DENIED;
        else if (rc == 0 && am_storage_decode_nvme(health,sizeof health,out)) {
            result = AM_STORAGE_REPORTED;
            tag(directory,out,key,length);
        }
    }
    close(fd);
    return result;
}
#endif

int32_t am_storage_nvme_tagged(AMStorageNVMe *out, int32_t capacity, AMStorageCoverage *coverage,
                              const uint8_t *key, size_t keyLength) {
    if (!out || !coverage || capacity < 1 || capacity > AM_STORAGE_DEVICE_LIMIT) return 0;
    memset(coverage,0,sizeof *coverage);
#ifdef NVME_IOCTL_ADMIN_CMD
    DIR *controllers = opendir("/sys/class/nvme");
    if (!controllers) {
        if (errno == EACCES || errno == EPERM) coverage->denied = 1;
        return 0;
    }
    int32_t count = 0;
    struct dirent *entry;
    int checked = 0;
    struct timespec start, now;
    if (clock_gettime(CLOCK_MONOTONIC,&start)) { closedir(controllers); return 0; }
    while ((entry = readdir(controllers))) {
        if (!controller_name(entry->d_name)) continue;
        if (++checked > capacity || clock_gettime(CLOCK_MONOTONIC,&now) ||
            (now.tv_sec-start.tv_sec)*1000 + (now.tv_nsec-start.tv_nsec)/1000000 >= 2500) {
            coverage->truncated = 1;
            break;
        }
        int dir = openat(dirfd(controllers),entry->d_name,O_DIRECTORY | O_CLOEXEC | O_RDONLY);
        if (dir < 0) continue;
        char transport[32] = {0};
        if (attribute(dir,"transport",transport,sizeof transport) && !strcmp(transport,"pcie")) {
            int result = query(dir,entry->d_name,&out[count],key,keyLength);
            if (result == AM_STORAGE_REPORTED) ++count;
            else if (result == AM_STORAGE_DENIED) ++coverage->denied;
            else ++coverage->unavailable;
        }
        close(dir);
    }
    closedir(controllers);
    return count;
#else
    (void)key;
    (void)keyLength;
    return 0;
#endif
}
// smartd can already publish NVMe attribute logs under its local state
// directory. Limit the check to root-owned, non-writable regular files there.
// Only the final complete record is returned. Filenames can contain serials.
static int tail_record(int directory, const char *name, uint8_t *buffer, int32_t room) {
    struct stat prior, file;
    if (fstatat(directory,name,&prior,AT_SYMLINK_NOFOLLOW) || !S_ISREG(prior.st_mode) ||
        prior.st_uid || (prior.st_mode & 0022) || prior.st_size <= 0) return 0;
    int fd = openat(directory,name,O_RDONLY | O_NOFOLLOW | O_CLOEXEC | O_NONBLOCK);
    if (fd < 0) return errno == EPERM || errno == EACCES ? AM_STORAGE_DENIED : 0;
    uint8_t tail[4096];
    ssize_t n = 0;
    off_t offset = 0;
    if (!fstat(fd,&file) && file.st_dev == prior.st_dev && file.st_ino == prior.st_ino &&
        S_ISREG(file.st_mode) && file.st_uid == 0 && !(file.st_mode & 0022) && file.st_size > 0) {
        if (file.st_size > (off_t)sizeof tail) offset = file.st_size - (off_t)sizeof tail;
        n = pread(fd,tail,sizeof tail,offset);
    }
    close(fd);
    while (n > 0 && tail[n-1] != '\n') --n;
    if (n <= 1) return 0;
    ssize_t start = n - 1;
    while (start > 0 && tail[start-1] != '\n') --start;
    if ((!start && offset) || n-start > room) return 0;
    memcpy(buffer,tail+start,(size_t)(n-start));
    return (int)(n-start);
}

int32_t am_storage_smartd(uint8_t *bytes, int32_t capacity, AMStorageCoverage *coverage) {
    if (!bytes || capacity <= 0 || !coverage) return 0;
    memset(coverage,0,sizeof *coverage);
    const char *const roots[] = {"/var/lib/smartmontools", "/var/lib/smartd", "/usr/local/var/lib/smartmontools"};
    int32_t filled = 0;
    int checked = 0;
    for (size_t index = 0; index < sizeof roots / sizeof *roots; ++index) {
        int fd = open(roots[index],O_RDONLY | O_DIRECTORY | O_NOFOLLOW | O_CLOEXEC);
        if (fd < 0) {
            if (errno == EACCES || errno == EPERM) ++coverage->denied;
            continue;
        }
        struct stat directory;
        if (fstat(fd,&directory) || directory.st_uid || (directory.st_mode & 0022)) {
            close(fd);
            continue;
        }
        DIR *log = fdopendir(fd);
        if (!log) { close(fd); continue; }
        struct dirent *item;
        int visited = 0;
        while ((item = readdir(log))) {
            if (++visited > 256) { coverage->truncated = 1; break; }
            const char *name = item->d_name;
            size_t n = strlen(name);
            if (n <= 17 || strncmp(name,"attrlog.",8) || strcmp(name+n-9,".nvme.csv")) continue;
            if (++checked > AM_STORAGE_DEVICE_LIMIT || filled >= capacity) {
                coverage->truncated = 1;
                break;
            }
            int length = tail_record(fd,name,bytes+filled,capacity-filled);
            if (length > 0) filled += length;
            else if (length == AM_STORAGE_DENIED) ++coverage->denied;
            else ++coverage->unavailable;
        }
        closedir(log);
        if (checked > AM_STORAGE_DEVICE_LIMIT) break;
    }
    return filled;
}
#endif
