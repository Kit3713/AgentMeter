// Stream directory metadata to the shared Swift aggregation policy. No regular
// file contents, recursive path expansion, spawned tools or privilege changes.
#if defined(__linux__) && !defined(_GNU_SOURCE)
#define _GNU_SOURCE
#endif
#if defined(_WIN32) && !defined(_WIN32_WINNT)
#define _WIN32_WINNT 0x0A00
#endif
#include "StorageFolders.h"
#include <limits.h>
#include <stddef.h>
#include <stdlib.h>
#include <string.h>
#ifdef _WIN32
#define WIN32_LEAN_AND_MEAN
#include <windows.h>
#include <wchar.h>
#else
#include <dirent.h>
#include <errno.h>
#include <fcntl.h>
#include <stdio.h>
#include <sys/stat.h>
#include <strings.h>
#include <time.h>
#include <unistd.h>
#ifdef __APPLE__
#include <sys/attr.h>
#include <sys/mount.h>
#include <sys/vnode.h>
#elif defined(__linux__)
#include <sys/syscall.h>
#include <sys/sysmacros.h>
#if __has_include(<linux/openat2.h>)
#include <linux/openat2.h>
#endif
#endif
#endif

#define AM_FOLDER_LEVELS 64
#define AM_EVIDENCE_LEVELS 256
#define AM_FOLDER_MOUNTS 2048
#define AM_FOLDER_PATH 16384

typedef struct {
    AMStorageScan *result;
    AMStorageVisitor visit;
    void *context;
    uint64_t began, budget;
    uint32_t entries, levels;
    int evidence;
#ifdef _WIN32
    WCHAR *path;
    uint64_t volume;
#else
    char *path;
    dev_t device;
    char **mounts;
    size_t count, pathBytes;
    int knownRoot;
#endif
} Walk;

static AMStorageEntry empty_entry(void) {
    AMStorageEntry e = {0};
    e.createdAt = e.modifiedAt = e.privateBytes = e.changeSeconds = e.changeNanos = -1;
    return e;
}

static void set_change(AMStorageEntry *e, int64_t seconds, int64_t nanos) {
    if (seconds >= 0 && nanos >= 0 && nanos < 1000000000) {
        e->changeSeconds = seconds;
        e->changeNanos = (int32_t)nanos;
    }
}

static uint64_t microseconds(void) {
#ifdef _WIN32
    return GetTickCount64() * 1000;
#else
    struct timespec t;
    if (clock_gettime(CLOCK_MONOTONIC, &t)) return UINT64_MAX;
    return (uint64_t)t.tv_sec * 1000000 + (uint64_t)t.tv_nsec / 1000;
#endif
}

static int running(Walk *w) {
    if (w->result->status) return 0;
    uint64_t now = microseconds();
    if (now == UINT64_MAX || now - w->began >= w->budget) {
        w->result->status = AM_FOLDER_WALK_TIMEOUT;
        return 0;
    }
    return 1;
}

static int consume(Walk *w) {
    if (!running(w)) return 0;
    if (w->result->examined >= w->entries) {
        w->result->status = AM_FOLDER_WALK_LIMIT;
        return 0;
    }
    ++w->result->examined;
    return 1;
}

static int emit_entry(Walk *w, const AMStorageEntry *entry) {
    if (w->evidence && !running(w)) return 0;
    int decision = w->visit(w->context, entry);
    if (decision < 0) w->result->status = AM_FOLDER_WALK_STOPPED;
    return decision > 0;
}

#ifndef _WIN32

// Read only the cached OS mount table. Refuse unsupported roots and avoid
// stat calls on known child mounts, including same-device bind mounts.
static int prefix_path(const char *path, const char *prefix) {
    size_t length = strlen(prefix);
    if (length == 1 && prefix[0] == '/') return 1;
#ifdef __APPLE__
    if (strncasecmp(path, prefix, length)) return 0;
#else
    if (strncmp(path, prefix, length)) return 0;
#endif
    return path[length] == '/' || path[length] == 0;
}

static int register_mount(Walk *w, const char *mountpoint, int local) {
    if (prefix_path(w->path, mountpoint)) {
        if (!local) { w->result->status = AM_FOLDER_WALK_VOLUME; return 0; }
        w->knownRoot = 1;
    } else if (prefix_path(mountpoint, w->path)) {
        size_t n = strlen(mountpoint) + 1;
        if (w->count >= AM_FOLDER_MOUNTS || w->pathBytes + n > 1048576) return 0;
        char *copy = (char *)malloc(n);
        if (!copy) return 0;
        memcpy(copy, mountpoint, n);
        w->mounts[w->count++] = copy;
        w->pathBytes += n;
    }
    return 1;
}

static int mount_table(Walk *w) {
    w->mounts = (char **)calloc(AM_FOLDER_MOUNTS, sizeof(char *));
    if (!w->mounts) return 0;
#ifdef __APPLE__
    int count = getfsstat(NULL, 0, MNT_NOWAIT);
    if (count < 1 || count >= AM_FOLDER_MOUNTS) return 0;
    const int capacity = count + 1;
    struct statfs *rows = (struct statfs *)calloc((size_t)capacity, sizeof(*rows));
    if (!rows) return 0;
    count = getfsstat(rows, (int)((size_t)capacity * sizeof(*rows)), MNT_NOWAIT);
    int valid = count > 0 && count < capacity;
    for (int i = 0; valid && i < count; i++) {
        int local = (rows[i].f_flags & MNT_LOCAL) && !(rows[i].f_flags & MNT_AUTOMOUNTED);
        valid = running(w) && register_mount(w, rows[i].f_mntonname, local);
    }
    free(rows);
    return valid && w->knownRoot;
#elif defined(__linux__)
    FILE *mounts = fopen("/proc/self/mountinfo", "re");
    if (!mounts) return 0;
    char *line = (char *)malloc(65536);
    size_t bytes = 0, rows = 0;
    int valid = line != NULL;
    while (valid && fgets(line, 65536, mounts)) {
        bytes += strlen(line);
        if (bytes > 2097152 || ++rows > 4096 || !running(w) || !strchr(line, '\n')) {
            valid = 0;
            break;
        }
        char *sep = strstr(line, " - "), *field = line;
        for (int i = 0; i < 4 && field; ++i) {
            field = strchr(field, ' ');
            if (field) ++field;
        }
        if (!sep || !field || field >= sep) { valid = 0; break; }
        char *end = strchr(field, ' '), *type = sep + 3, *stop = strchr(type, ' ');
        if (!end || !stop) { valid = 0; break; }
        *end = 0;
        *stop = 0;
        char *out = field;
        for (char *p = field; *p; p++) {
            if (*p == '\\' && p[1] >= '0' && p[1] <= '7' && p[2] >= '0' && p[2] <= '7' &&
                p[3] >= '0' && p[3] <= '7') {
                *out++ = (char)((p[1]-'0')*64 + (p[2]-'0')*8 + p[3]-'0');
                p += 3;
            } else *out++ = *p;
        }
        *out = 0;
        static const char *const types[] = {
            "ext2","ext3","ext4","btrfs","xfs","zfs","f2fs","bcachefs","jfs","reiserfs","ufs",
            "tmpfs","ramfs","overlay","ecryptfs","vfat","exfat","ntfs3","squashfs","ubifs"
        };
        int local = 0;
        for (size_t i = 0; i < sizeof(types)/sizeof(types[0]); ++i)
            if (!strcmp(type, types[i])) { local = 1; break; }
        valid = register_mount(w, field, local);
    }
    valid = valid && !ferror(mounts) && w->knownRoot;
    free(line);
    fclose(mounts);
    return valid;
#else
    return 0;
#endif
}

static int placeholder(const struct stat *st, const char *name) {
#ifdef __APPLE__
    size_t n = strlen(name);
    if (n > 7 && name[0] == '.' && !strcmp(name + n - 7, ".icloud")) return 1;
    return (st->st_flags & SF_DATALESS) != 0;
#else
    (void)st;
    (void)name;
    return 0;
#endif
}

static int read_stat(const Walk *w, int parent, const char *name, struct stat *st, int64_t *birth) {
    int flags = AT_SYMLINK_NOFOLLOW;
#ifdef AT_NO_AUTOMOUNT
    flags |= AT_NO_AUTOMOUNT;
#endif
    *birth = -1;
#if defined(__linux__) && defined(STATX_BTIME) && defined(AT_NO_AUTOMOUNT) && defined(SYS_statx)
    // One lookup supplies identity, sizes and dates from the same observation.
    // Fall back to the ordinary stat on older kernels or incomplete filesystems.
    if (w->evidence && sizeof(st->st_ino) >= 8 && sizeof(st->st_size) >= 8 &&
        sizeof(st->st_blocks) >= 8 && sizeof(st->st_mtim.tv_sec) >= 8) {
        const unsigned need = STATX_TYPE | STATX_INO | STATX_SIZE | STATX_BLOCKS |
                              STATX_NLINK | STATX_MTIME | STATX_CTIME;
        struct statx x = {0};
        if (!syscall(SYS_statx, parent, name, flags, need | STATX_BTIME, &x) &&
            (x.stx_mask & need) == need && x.stx_size <= INT64_MAX && x.stx_blocks <= INT64_MAX) {
            memset(st, 0, sizeof(*st));
            st->st_dev = makedev(x.stx_dev_major, x.stx_dev_minor);
            st->st_ino = x.stx_ino;
            st->st_mode = x.stx_mode;
            st->st_size = (off_t)x.stx_size;
            st->st_blocks = (blkcnt_t)x.stx_blocks;
            st->st_nlink = x.stx_nlink;
            st->st_mtim.tv_sec = x.stx_mtime.tv_sec;
            st->st_mtim.tv_nsec = x.stx_mtime.tv_nsec;
            st->st_ctim.tv_sec = x.stx_ctime.tv_sec;
            st->st_ctim.tv_nsec = x.stx_ctime.tv_nsec;
            if ((x.stx_mask & STATX_BTIME) && x.stx_btime.tv_sec >= 0 &&
                x.stx_btime.tv_nsec < 1000000000) *birth = x.stx_btime.tv_sec;
            return 0;
        }
    }
#endif
    if (fstatat(parent, name, st, flags)) return -1;
#ifdef __APPLE__
    // Darwin uses an all-zero birth time when the volume lacks this field.
    if (w->evidence && st->st_birthtimespec.tv_sec > 0) *birth = st->st_birthtimespec.tv_sec;
#else
    (void)w;
#endif
    return 0;
}

static void failure(Walk *w, int root) {
    int denied = errno == EACCES || errno == EPERM;
    if (root) {
        if (denied) w->result->status = AM_FOLDER_WALK_DENIED;
        else if (errno == ENOENT) w->result->status = AM_FOLDER_WALK_MISSING;
        else if (errno == ELOOP) w->result->status = AM_FOLDER_WALK_LINK;
        else if (errno == ENOTDIR) w->result->status = AM_FOLDER_WALK_NOT_DIRECTORY;
        else w->result->status = AM_FOLDER_WALK_UNSUPPORTED;
    } else if (denied) ++w->result->denied;
    else ++w->result->errors;
}

static AMStorageEntry observation(const Walk *w, const struct stat *st, int64_t birth,
                                  int depth, const char *name) {
    AMStorageEntry entry = empty_entry();
    entry.volume = (uint64_t)st->st_dev;
    entry.low = (uint64_t)st->st_ino;
    entry.depth = depth;
    entry.directory = S_ISDIR(st->st_mode) ? 1 : 0;
    entry.directoryName = entry.directory ? name : NULL;
    entry.logical = st->st_size;
    entry.allocated = st->st_blocks < 0 || (uint64_t)st->st_blocks > INT64_MAX / 512
        ? -1 : (int64_t)st->st_blocks * 512;
    entry.links = (uint64_t)st->st_nlink > UINT32_MAX ? UINT32_MAX : (uint32_t)st->st_nlink;
    if (w->evidence) {
        entry.createdAt = birth;
        if (st->st_mtime >= 0) entry.modifiedAt = st->st_mtime;
#ifdef __APPLE__
        set_change(&entry, st->st_ctimespec.tv_sec, st->st_ctimespec.tv_nsec);
#elif defined(__linux__)
        set_change(&entry, st->st_ctim.tv_sec, st->st_ctim.tv_nsec);
#else
        set_change(&entry, st->st_ctime, 0);
#endif
    }
    return entry;
}

#if defined(__APPLE__) && defined(ATTR_CMNEXT_PRIVATESIZE) && defined(ATTR_CMNEXT_CLONEID)
// getattrlistat uses four-byte alignment and packs the returned mask first.
// Invalid slots are zero-filled, so a private size of zero needs its own bit.
static void apfs_evidence(int parent, const char *name, AMStorageEntry *entry) {
    struct attrlist attrs = {0};
    attrs.bitmapcount = ATTR_BIT_MAP_COUNT;
    const attrgroup_t verify = ATTR_CMN_DEVID | ATTR_CMN_OBJTYPE | ATTR_CMN_OBJTAG |
                               ATTR_CMN_CHGTIME | ATTR_CMN_FLAGS | ATTR_CMN_FILEID;
    attrs.commonattr = ATTR_CMN_RETURNED_ATTRS | verify;
    attrs.forkattr = ATTR_CMNEXT_PRIVATESIZE | ATTR_CMNEXT_CLONEID;
#ifdef ATTR_CMNEXT_CLONE_REFCNT
    attrs.forkattr |= ATTR_CMNEXT_CLONE_REFCNT;
#endif
    struct __attribute__((packed, aligned(4))) {
        uint32_t length;
        attribute_set_t returned;
        dev_t device;
        fsobj_type_t type;
        fsobj_tag_t tag;
        struct timespec changed;
        uint32_t flags;
        uint64_t inode;
        off_t privateBytes;
        uint64_t cloneID;
#ifdef ATTR_CMNEXT_CLONE_REFCNT
        uint32_t references;
#endif
    } row = {0};
    const unsigned long options = FSOPT_NOFOLLOW | FSOPT_ATTR_CMN_EXTENDED |
                                  FSOPT_PACK_INVAL_ATTRS | FSOPT_REPORT_FULLSIZE;
    if (getattrlistat(parent, name, &attrs, &row, sizeof(row), options) ||
        row.length != sizeof(row) || (row.returned.commonattr & verify) != verify ||
        row.type != VREG || row.tag != VT_APFS || (row.flags & SF_DATALESS) ||
        (uint64_t)row.device != entry->volume || row.inode != entry->low || !row.inode ||
        row.changed.tv_sec != entry->changeSeconds || row.changed.tv_nsec != entry->changeNanos) return;
    if ((row.returned.forkattr & ATTR_CMNEXT_PRIVATESIZE) && row.privateBytes >= 0)
        entry->privateBytes = row.privateBytes;
    if (row.returned.forkattr & ATTR_CMNEXT_CLONEID) entry->cloneID = row.cloneID;
#ifdef ATTR_CMNEXT_CLONE_REFCNT
    if (row.returned.forkattr & ATTR_CMNEXT_CLONE_REFCNT) entry->cloneReferences = row.references;
#endif
}
#endif

static int open_directory(int parent, const char *name, const struct stat *prior, int nested) {
    const int flags = O_RDONLY | O_DIRECTORY | O_NOFOLLOW | O_CLOEXEC | O_NONBLOCK;
    int fd;
#if defined(__linux__) && defined(SYS_openat2) && defined(RESOLVE_NO_XDEV)
    // In addition to the mount snapshot, let the kernel enforce the root
    // boundary if another filesystem appears between enumeration and open.
    struct open_how how = {0};
    how.flags = (uint64_t)flags;
    how.resolve = RESOLVE_BENEATH | RESOLVE_NO_SYMLINKS | (nested ? RESOLVE_NO_XDEV : 0);
    fd = (int)syscall(SYS_openat2, parent, name, &how, sizeof(how));
    if (fd < 0 && errno == ENOSYS) fd = openat(parent, name, flags);
#else
    (void)nested;
    fd = openat(parent, name, flags);
#endif
    if (fd < 0) return -1;
    struct stat live;
    if (fstat(fd, &live) || !S_ISDIR(live.st_mode) || live.st_ino != prior->st_ino ||
        live.st_dev != prior->st_dev || placeholder(&live, name)) {
        close(fd);
        errno = EAGAIN;
        return -1;
    }
#ifdef __APPLE__
    struct statfs volume;
    if (fstatfs(fd, &volume) || !(volume.f_flags & MNT_LOCAL) || (volume.f_flags & MNT_AUTOMOUNTED)) {
        close(fd);
        errno = EXDEV;
        return -1;
    }
#endif
    return fd;
}

static int child_mount(const Walk *w) {
    for (size_t i = 0; i < w->count; ++i) {
#ifdef __APPLE__
        if (!strcasecmp(w->path, w->mounts[i])) return 1;
#else
        if (!strcmp(w->path, w->mounts[i])) return 1;
#endif
    }
    return 0;
}

#if defined(__APPLE__) && defined(ATTR_CMNEXT_PRIVATESIZE) && defined(ATTR_CMNEXT_CLONEID) && \
    defined(ATTR_CMNEXT_CLONE_REFCNT)
#define AM_APFS_BULK 1
#define AM_BULK_COMMON (ATTR_CMN_RETURNED_ATTRS | ATTR_CMN_ERROR | ATTR_CMN_NAME | ATTR_CMN_DEVID | \
                        ATTR_CMN_OBJTYPE | ATTR_CMN_OBJTAG | ATTR_CMN_CRTIME | ATTR_CMN_MODTIME | \
                        ATTR_CMN_CHGTIME | ATTR_CMN_FLAGS | ATTR_CMN_FILEID)
#define AM_BULK_FILE (ATTR_FILE_LINKCOUNT | ATTR_FILE_ALLOCSIZE | ATTR_FILE_DATALENGTH)
#define AM_BULK_EXT (ATTR_CMNEXT_PRIVATESIZE | ATTR_CMNEXT_CLONEID | ATTR_CMNEXT_CLONE_REFCNT)

// The kernel packs attributes on four-byte boundaries. Directory and error
// rows can be shorter than file rows. Read only the prefix to locate a name.
typedef struct __attribute__((packed, aligned(4))) {
    uint32_t length;
    attribute_set_t returned;
    uint32_t error;
    attrreference_t name;
    dev_t device;
    fsobj_type_t type;
    fsobj_tag_t tag;
    struct timespec birth, modified, changed;
    uint32_t flags;
    uint64_t inode;
    uint32_t links;
    off_t allocated, logical, privateBytes;
    uint64_t cloneID;
    uint32_t references;
} APFSRow;

typedef struct {
    int fd, remaining;
    size_t offset;
    unsigned char bytes[8192]; // At most one page per active directory, up to 257.
} APFSPage;

static int fill_page(APFSPage *page) {
    struct attrlist attrs = { .bitmapcount = ATTR_BIT_MAP_COUNT, .commonattr = AM_BULK_COMMON,
                              .fileattr = AM_BULK_FILE, .forkattr = AM_BULK_EXT };
    page->offset = 0;
    page->remaining = getattrlistbulk(page->fd, &attrs, page->bytes, sizeof(page->bytes),
                                      FSOPT_ATTR_CMN_EXTENDED | FSOPT_PACK_INVAL_ATTRS);
    return page->remaining;
}

// getattrlistbulk reports the link itself. All fields of a fast-path file,
// including the device, inode and allocation, come from one kernel record.
// Any omitted field takes the original no-follow, per-entry lookup path.
static const char *page_next(APFSPage *page, APFSRow *row, int *fast) {
    if (!page->remaining) {
        // A later page error ends this directory as partial, without replaying its prefix.
        if (!page->offset || fill_page(page) <= 0) return NULL;
    }
    const size_t prefix = offsetof(APFSRow, device);
    size_t available = sizeof(page->bytes) - page->offset;
    if (available < prefix) goto bad;
    const unsigned char *start = page->bytes + page->offset;
    memcpy(row, start, prefix);
    if (row->length < prefix || row->length > available || row->length % 4 ||
        !(row->returned.commonattr & ATTR_CMN_NAME) ||
        row->name.attr_dataoffset < (int32_t)sizeof(attrreference_t)) goto bad;
    size_t begin = offsetof(APFSRow, name) + (size_t)row->name.attr_dataoffset;
    size_t n = row->name.attr_length;
    if (begin > row->length || n < 2 || n > row->length - begin) goto bad;
    const char *name = (const char *)start + begin;
    if (name[n-1] || memchr(name, 0, n-1) || memchr(name, '/', n-1)) goto bad;
    page->offset += row->length;
    --page->remaining;
    if (begin == sizeof(*row) && !row->error &&
        (row->returned.commonattr & AM_BULK_COMMON) == AM_BULK_COMMON &&
        (row->returned.fileattr & AM_BULK_FILE) == AM_BULK_FILE &&
        (row->returned.forkattr & AM_BULK_EXT) == AM_BULK_EXT) {
        memcpy((unsigned char *)row + prefix, start + prefix, sizeof(*row) - prefix);
        *fast = row->type == VREG && row->tag == VT_APFS && row->inode && row->logical >= 0 &&
                row->allocated >= 0 && row->allocated % 512 == 0 && row->privateBytes >= 0 &&
                row->changed.tv_sec >= 0 && row->changed.tv_nsec >= 0 && row->changed.tv_nsec < 1000000000;
    }
    return name;
bad:
    errno = EIO;
    return NULL;
}
#endif

typedef struct {
    DIR *dir;
    size_t length;
#ifdef AM_APFS_BULK
    APFSPage *page;
#endif
} Level;

static int start_level(Level *level, int fd, size_t length, int bulk) {
    *level = (Level){ .length = length };
#ifdef AM_APFS_BULK
    // Bulk attributes require search permission. A list-only directory still
    // needs the ordinary walk so each inaccessible child counts as denied.
    if (bulk && !faccessat(fd, ".", X_OK, AT_EACCESS | AT_SYMLINK_NOFOLLOW) &&
        (level->page = malloc(sizeof(*level->page)))) {
        level->page->fd = fd;
        if (fill_page(level->page) >= 0) return 1;
        free(level->page);
        level->page = NULL;
        // Never mix readdir with getattrlistbulk on one open descriptor.
        // Reopen the same directory only before the first page is delivered.
        struct stat st;
        int copy = fstat(fd, &st) ? -1 : open_directory(fd, ".", &st, 1);
        if (copy < 0) return 0;
        level->dir = fdopendir(copy);
        if (!level->dir) {
            int error = errno;
            close(copy);
            errno = error;
            return 0;
        }
        close(fd);
        return 1;
    }
#else
    (void)bulk;
#endif
    level->dir = fdopendir(fd);
    return level->dir != NULL;
}

static void end_level(Level *level) {
#ifdef AM_APFS_BULK
    if (level->page) { close(level->page->fd); free(level->page); return; }
#endif
    closedir(level->dir);
}

// Keep traversal state off the GUI worker's call stack, including when a
// generated project contains hundreds of nested fixture directories.
static void enumerate(Walk *w, int root, size_t base) {
#ifdef AM_APFS_BULK
    if (w->evidence && !running(w)) { close(root); return; }
#endif
    Level *levels = (Level *)calloc(w->levels + 1, sizeof(Level));
    if (!levels) { w->result->status = AM_FOLDER_WALK_UNSUPPORTED; close(root); return; }
    int depth = 0, bulk = 0;
#ifdef AM_APFS_BULK
    // Keep the original pre-stat mount checks for trees containing mounts.
    struct statfs fs;
    bulk = w->evidence && !w->count && !fstatfs(root, &fs) && !strcmp(fs.f_fstypename, "apfs");
#endif
    if (!start_level(&levels[0], root, base, bulk)) { failure(w, 1); close(root); free(levels); return; }
    while (depth >= 0 && running(w)) {
        Level *level = &levels[depth];
        size_t length = level->length;
        int fd, fast = 0;
        const char *name;
#ifdef AM_APFS_BULK
        APFSRow row;
        if (level->page) {
            fd = level->page->fd;
            errno = 0;
            name = page_next(level->page, &row, &fast);
        } else
#endif
        {
            fd = dirfd(level->dir);
            errno = fd < 0 ? EBADF : 0;
            struct dirent *entry = fd < 0 ? NULL : readdir(level->dir);
            name = entry ? entry->d_name : NULL;
        }
        if (!name) {
            if (errno) failure(w, 0);
            end_level(level);
            --depth;
            continue;
        }
        if (!strcmp(name, ".") || !strcmp(name, "..")) continue;
        if (!consume(w)) break;
        size_t size = strlen(name);
        if (length + size + 2 > AM_FOLDER_PATH) { ++w->result->errors; continue; }
        w->path[length] = '/';
        memcpy(w->path + length + 1, name, size + 1);
        if (child_mount(w)) { ++w->result->mounts; continue; }
        struct stat st;
        int64_t birth;
#ifdef AM_APFS_BULK
        if (fast) {
            // Match Darwin stat's 16-bit link count and 512-byte block units.
            st = (struct stat){ .st_dev = row.device, .st_ino = row.inode, .st_mode = S_IFREG,
                .st_nlink = row.links > UINT16_MAX ? UINT16_MAX : (nlink_t)row.links,
                .st_flags = row.flags, .st_size = row.logical, .st_blocks = row.allocated / 512,
                .st_mtimespec = row.modified, .st_ctimespec = row.changed };
            birth = row.birth.tv_sec > 0 ? row.birth.tv_sec : -1;
        }
#endif
        if (!fast && read_stat(w, fd, name, &st, &birth)) { failure(w, 0); continue; }
        if (S_ISLNK(st.st_mode)) { ++w->result->symlinks; continue; }
        if (st.st_dev != w->device) { ++w->result->mounts; continue; }
        if (placeholder(&st, name)) { ++w->result->placeholders; continue; }
        if (!S_ISDIR(st.st_mode) && !S_ISREG(st.st_mode)) { ++w->result->special; continue; }
        AMStorageEntry entry = observation(w, &st, birth, depth + 1, name);
        if (!entry.directory) {
            if (size == 11 && !strcmp(name, "state.vscdb")) entry.fileClass = AM_STORAGE_FILE_VSCDB;
            else if (size == 15 && !strcmp(name, "state.vscdb-wal")) entry.fileClass = AM_STORAGE_FILE_VSCDB_WAL;
            else if (size == 15 && !strcmp(name, "state.vscdb-shm")) entry.fileClass = AM_STORAGE_FILE_VSCDB_SHM;
            else if (size > 5 && !strcasecmp(name+size-5, ".gguf")) entry.fileClass = AM_STORAGE_FILE_GGUF;
            else if (size > 12 && !strcasecmp(name+size-12, ".safetensors")) entry.fileClass = AM_STORAGE_FILE_SAFETENSORS;
#ifdef AM_APFS_BULK
            if (fast) {
                entry.privateBytes = row.privateBytes;
                entry.cloneID = row.cloneID;
                entry.cloneReferences = row.references;
            }
#endif
#if defined(__APPLE__) && defined(ATTR_CMNEXT_PRIVATESIZE) && defined(ATTR_CMNEXT_CLONEID)
            if (w->evidence && !fast && running(w)) apfs_evidence(fd, name, &entry);
#endif
            emit_entry(w, &entry);
            continue;
        }
        if ((uint32_t)depth >= w->levels) { ++w->result->depthLimit; continue; }
        if (!emit_entry(w, &entry)) continue;
        if (bulk && !running(w)) break;
        int next = open_directory(fd, name, &st, 1);
        if (next < 0) {
            if (errno == EXDEV) ++w->result->mounts;
            else failure(w, 0);
            continue;
        }
        if (!start_level(&levels[depth+1], next, length + 1 + size, bulk)) {
            failure(w, 0); close(next); continue;
        }
        ++depth;
    }
    while (depth >= 0) end_level(&levels[depth--]);
    free(levels);
}

static void walk_platform(Walk *w, const char *path) {
    size_t length = strlen(path);
    if (length < 2 || length >= AM_FOLDER_PATH || path[0] != '/' || path[1] == '/') {
        w->result->status = AM_FOLDER_WALK_NOT_DIRECTORY; return;
    }
    w->path = (char *)malloc(AM_FOLDER_PATH);
    if (!w->path) { w->result->status = AM_FOLDER_WALK_UNSUPPORTED; return; }
    memcpy(w->path, path, length + 1);
    if (!mount_table(w)) {
        if (!w->result->status) w->result->status = AM_FOLDER_WALK_UNSUPPORTED;
    } else {
        int parent = open("/", O_RDONLY | O_DIRECTORY | O_NOFOLLOW | O_CLOEXEC);
        if (parent < 0) failure(w, 1);
        char *part = w->path + 1;
        for (int n = 0; parent >= 0 && running(w); ++n) {
            char *end = strchr(part, '/');
            if (end) *end = 0;
            if (n >= 128 || !*part || !strcmp(part, ".") || !strcmp(part, "..")) {
                w->result->status = AM_FOLDER_WALK_NOT_DIRECTORY; break;
            }
            struct stat st;
            int64_t birth;
            if (read_stat(w, parent, part, &st, &birth)) { failure(w, 1); break; }
            if (S_ISLNK(st.st_mode)) { w->result->status = AM_FOLDER_WALK_LINK; break; }
            if (!S_ISDIR(st.st_mode)) { w->result->status = AM_FOLDER_WALK_NOT_DIRECTORY; break; }
            if (placeholder(&st, part)) { w->result->status = AM_FOLDER_WALK_PLACEHOLDER; break; }
            int fd = open_directory(parent, part, &st, 0);
            if (fd < 0) { failure(w, 1); break; }
            close(parent);
            parent = fd;
            AMStorageEntry entry = observation(w, &st, birth, end ? -1 : 0, NULL);
            if (!emit_entry(w, &entry)) break;
            if (!end) {
                w->device = st.st_dev;
                enumerate(w, parent, length);
                parent = -1;
                break;
            }
            *end = '/';
            part = end + 1;
        }
        if (parent >= 0) close(parent);
    }
    for (size_t i = 0; i < w->count; i++) free(w->mounts[i]);
    free(w->mounts);
    free(w->path);
}
#else
// Fixed local drive only. Inspect each path component before opening it, and
// hold its directory handle without delete sharing while resolving children.
// Ordinary scans use only FILE_ID_EXTD_DIR_INFO for regular files.
#ifndef FILE_ATTRIBUTE_RECALL_ON_OPEN
#define FILE_ATTRIBUTE_RECALL_ON_OPEN 0x00040000
#endif
#ifndef FILE_ATTRIBUTE_RECALL_ON_DATA_ACCESS
#define FILE_ATTRIBUTE_RECALL_ON_DATA_ACCESS 0x00400000
#endif

#define AM_FOLDER_WIDE 32768
#define AM_FOLDER_PAGE 32768
#define AM_DIRECTORY_FLAGS (FILE_FLAG_BACKUP_SEMANTICS | FILE_FLAG_OPEN_REPARSE_POINT | FILE_FLAG_OPEN_NO_RECALL)
#define AM_DIRECTORY_SHARE (FILE_SHARE_READ | FILE_SHARE_WRITE)

static int forbidden(DWORD attributes, DWORD tag) {
    if (attributes & (FILE_ATTRIBUTE_OFFLINE | FILE_ATTRIBUTE_RECALL_ON_OPEN |
                      FILE_ATTRIBUTE_RECALL_ON_DATA_ACCESS)) return AM_FOLDER_WALK_PLACEHOLDER;
#ifdef IO_REPARSE_TAG_CLOUD
    if ((tag & 0xffff0fffU) == IO_REPARSE_TAG_CLOUD) return AM_FOLDER_WALK_PLACEHOLDER;
#else
    (void)tag;
#endif
    if (attributes & FILE_ATTRIBUTE_REPARSE_POINT) return AM_FOLDER_WALK_LINK;
    return AM_FOLDER_WALK_OK;
}

static int failure_status(DWORD error) {
    if (error == ERROR_FILE_NOT_FOUND || error == ERROR_PATH_NOT_FOUND) return AM_FOLDER_WALK_MISSING;
    if (error == ERROR_ACCESS_DENIED || error == ERROR_SHARING_VIOLATION) return AM_FOLDER_WALK_DENIED;
    return AM_FOLDER_WALK_UNSUPPORTED;
}

static void unavailable(Walk *w, int status) {
    if (status == AM_FOLDER_WALK_DENIED) ++w->result->denied;
    else if (status == AM_FOLDER_WALK_LINK) ++w->result->symlinks;
    else if (status == AM_FOLDER_WALK_PLACEHOLDER) ++w->result->placeholders;
    else if (status == AM_FOLDER_WALK_VOLUME) ++w->result->mounts;
    else ++w->result->errors;
}

static void set_id(AMStorageEntry *e, uint64_t volume, const FILE_ID_128 *id) {
    e->volume = volume;
    memcpy(&e->low, id->Identifier, 8);
    memcpy(&e->high, id->Identifier + 8, 8);
}

// Windows timestamps are 100 ns ticks since 1601. Do the conversion with
// integers to preserve the full change time even for recent observations.
static int64_t unix_seconds(LARGE_INTEGER time) {
    const int64_t epoch = INT64_C(116444736000000000);
    return time.QuadPart >= epoch ? (time.QuadPart - epoch) / 10000000 : -1;
}

static int64_t filetime_seconds(FILETIME time) {
    LARGE_INTEGER ticks;
    ticks.LowPart = time.dwLowDateTime;
    ticks.HighPart = (LONG)time.dwHighDateTime;
    return unix_seconds(ticks);
}

static void timestamps(AMStorageEntry *entry, LARGE_INTEGER created, LARGE_INTEGER modified,
                       LARGE_INTEGER changed) {
    entry->createdAt = unix_seconds(created);
    entry->modifiedAt = unix_seconds(modified);
    entry->changeSeconds = entry->changeNanos = -1;
    set_change(entry, unix_seconds(changed), (changed.QuadPart % 10000000) * 100);
}

static void directory_dates(HANDLE directory, AMStorageEntry *entry) {
    FILE_BASIC_INFO info;
    if (GetFileInformationByHandleEx(directory, FileBasicInfo, &info, sizeof(info)))
        timestamps(entry, info.CreationTime, info.LastWriteTime, info.ChangeTime);
}

static int child_path(Walk *w, size_t length, const WCHAR *name, size_t n) {
    if (length + n + 2 > AM_FOLDER_WIDE || wmemchr(name, L'\\', n) || wmemchr(name, L'/', n) ||
        wmemchr(name, L':', n) || wmemchr(name, 0, n)) return 0;
    w->path[length] = L'\\';
    memcpy(w->path + length + 1, name, n * sizeof(WCHAR));
    w->path[length + n + 1] = 0;
    return 1;
}

// The directory row remains useful if extra metadata is unavailable. Never
// merge lookups from a replaced entry, link, placeholder or another volume.
static int file_evidence(Walk *w, AMStorageEntry *entry) {
    HANDLE file = CreateFileW(w->path, FILE_READ_ATTRIBUTES,
                              FILE_SHARE_READ | FILE_SHARE_WRITE | FILE_SHARE_DELETE, NULL,
                              OPEN_EXISTING, FILE_FLAG_OPEN_REPARSE_POINT | FILE_FLAG_OPEN_NO_RECALL, NULL);
    if (file == INVALID_HANDLE_VALUE) {
        int status = failure_status(GetLastError());
        return status == AM_FOLDER_WALK_MISSING ? status : AM_FOLDER_WALK_OK;
    }
    FILE_BASIC_INFO basic;
    FILE_ID_INFO id;
    FILE_STANDARD_INFO standard;
    AMStorageEntry actual = {0};
    int status = AM_FOLDER_WALK_OK;
    if (!running(w) || !GetFileInformationByHandleEx(file, FileBasicInfo, &basic, sizeof(basic))) goto done;
    status = forbidden(basic.FileAttributes, 0);
    if (status) goto done;
    if (basic.FileAttributes & (FILE_ATTRIBUTE_DIRECTORY | FILE_ATTRIBUTE_DEVICE)) {
        status = AM_FOLDER_WALK_UNSUPPORTED;
        goto done;
    }
    if (!GetFileInformationByHandleEx(file, FileIdInfo, &id, sizeof(id))) goto done;
    set_id(&actual, id.VolumeSerialNumber, &id.FileId);
    if (actual.volume != entry->volume) { status = AM_FOLDER_WALK_VOLUME; goto done; }
    if ((!actual.low && !actual.high) || actual.low != entry->low || actual.high != entry->high) {
        status = AM_FOLDER_WALK_UNSUPPORTED;
        goto done;
    }
    if (!running(w) || !GetFileInformationByHandleEx(file, FileStandardInfo, &standard, sizeof(standard)))
        goto done;
    if (standard.Directory || standard.DeletePending || standard.EndOfFile.QuadPart < 0) {
        status = AM_FOLDER_WALK_UNSUPPORTED;
        goto done;
    }
    timestamps(entry, basic.CreationTime, basic.LastWriteTime, basic.ChangeTime);
    entry->logical = standard.EndOfFile.QuadPart;
    entry->links = standard.NumberOfLinks;
    if (basic.FileAttributes & (FILE_ATTRIBUTE_SPARSE_FILE | FILE_ATTRIBUTE_COMPRESSED)) {
        // A path-based GetCompressedFileSizeW can traverse a replacement
        // reparse point. Query the same verified handle instead.
        FILE_COMPRESSION_INFO info;
        entry->allocated = -1;
        if (running(w) && GetFileInformationByHandleEx(file, FileCompressionInfo, &info, sizeof(info)) &&
            info.CompressedFileSize.QuadPart >= 0) entry->allocated = info.CompressedFileSize.QuadPart;
    } else entry->allocated = standard.AllocationSize.QuadPart >= 0 ? standard.AllocationSize.QuadPart : -1;
done:
    CloseHandle(file);
    return status;
}

// Request list access only for the selected root and its subdirectories.
// ReOpenFile can reject a directory handle with ERROR_INVALID_PARAMETER.
// Enumerate on the same handle whose attributes and identity we verified.
static int directory_handle(const WCHAR *path, HANDLE *out, AMStorageEntry *entry, int list) {
    DWORD access = FILE_READ_ATTRIBUTES | (list ? FILE_LIST_DIRECTORY : 0);
    HANDLE dir = CreateFileW(path, access, AM_DIRECTORY_SHARE, NULL,
                             OPEN_EXISTING, AM_DIRECTORY_FLAGS, NULL);
    if (dir == INVALID_HANDLE_VALUE) return failure_status(GetLastError());
    FILE_ATTRIBUTE_TAG_INFO attributes;
    FILE_ID_INFO identity;
    int status = AM_FOLDER_WALK_OK;
    if (!GetFileInformationByHandleEx(dir, FileAttributeTagInfo, &attributes, sizeof(attributes)))
        status = failure_status(GetLastError());
    else {
        status = forbidden(attributes.FileAttributes, attributes.ReparseTag);
        if (!status && !(attributes.FileAttributes & FILE_ATTRIBUTE_DIRECTORY)) status = AM_FOLDER_WALK_NOT_DIRECTORY;
    }
    if (!status && !GetFileInformationByHandleEx(dir, FileIdInfo, &identity, sizeof(identity)))
        status = failure_status(GetLastError());
    if (status) { CloseHandle(dir); return status; }
    set_id(entry, identity.VolumeSerialNumber, &identity.FileId);
    entry->directory = 1;
    *out = dir;
    return AM_FOLDER_WALK_OK;
}

static void enumerate(Walk *w, HANDLE root, size_t base) {
    typedef struct { HANDLE dir; size_t length, offset; unsigned char *buffer; } Level;
    Level *levels = (Level *)calloc(w->levels + 1, sizeof(Level));
    if (!levels) { w->result->status = AM_FOLDER_WALK_UNSUPPORTED; return; }
    int depth = 0;
    levels[0].dir = root;
    levels[0].length = base;
    while (depth >= 0 && running(w)) {
        Level *level = &levels[depth];
        if (!level->buffer) level->buffer = (unsigned char *)malloc(AM_FOLDER_PAGE);
        unsigned char *buffer = level->buffer;
        if (!buffer) { w->result->status = AM_FOLDER_WALK_UNSUPPORTED; break; }
        size_t length = level->length, offset = level->offset;
        if (!offset && !GetFileInformationByHandleEx(level->dir, FileIdExtdDirectoryInfo, buffer, AM_FOLDER_PAGE)) {
            DWORD error = GetLastError();
            if (error != ERROR_NO_MORE_FILES && error != ERROR_FILE_NOT_FOUND) {
                if (!depth && !w->result->examined) w->result->status = failure_status(error);
                else unavailable(w, failure_status(error));
            }
            free(buffer);
            level->buffer = NULL;
            if (depth > 0) CloseHandle(level->dir);
            --depth;
            continue;
        }
        for (;;) {
            const size_t header = offsetof(FILE_ID_EXTD_DIR_INFO, FileName);
            if (offset > AM_FOLDER_PAGE - header) { w->result->status = AM_FOLDER_WALK_UNSUPPORTED; break; }
            const FILE_ID_EXTD_DIR_INFO *row = (const FILE_ID_EXTD_DIR_INFO *)(buffer + offset);
            size_t bytes = row->FileNameLength, following = row->NextEntryOffset;
            if (bytes > AM_FOLDER_PAGE - offset - header || !bytes || bytes % sizeof(WCHAR) ||
                (following && (following < header + bytes || following > AM_FOLDER_PAGE - offset || following % 8))) {
                w->result->status = AM_FOLDER_WALK_UNSUPPORTED;
                break;
            }
            size_t n = bytes / sizeof(WCHAR);
            // The parent keeps its verified, non-delete-shared handle. An
            // offset of zero means this page has been consumed completely.
            level->offset = following ? offset + following : 0;
            const WCHAR *name = row->FileName;
            if (!((n == 1 && name[0] == L'.') || (n == 2 && name[0] == L'.' && name[1] == L'.'))) {
                if (!consume(w)) break;
                DWORD attributes = row->FileAttributes;
                int status = forbidden(attributes, row->ReparsePointTag);
                if (status) unavailable(w, status);
                else if (attributes & FILE_ATTRIBUTE_DEVICE) ++w->result->special;
                else {
                    AMStorageEntry entry = empty_entry();
                    set_id(&entry, w->volume, &row->FileId);
                    entry.depth = depth + 1;
                    if (w->evidence) timestamps(&entry, row->CreationTime, row->LastWriteTime, row->ChangeTime);
                    if (!(attributes & FILE_ATTRIBUTE_DIRECTORY)) {
                        // FILE_ID_EXTD_DIR_INFO contains a counted, unterminated name.
                        if (n == 11 && !_wcsnicmp(name, L"state.vscdb", n)) entry.fileClass = AM_STORAGE_FILE_VSCDB;
                        else if (n == 15 && !_wcsnicmp(name, L"state.vscdb-wal", n)) entry.fileClass = AM_STORAGE_FILE_VSCDB_WAL;
                        else if (n == 15 && !_wcsnicmp(name, L"state.vscdb-shm", n)) entry.fileClass = AM_STORAGE_FILE_VSCDB_SHM;
                        else if (n > 5 && !_wcsnicmp(name+n-5, L".gguf", 5)) entry.fileClass = AM_STORAGE_FILE_GGUF;
                        else if (n > 12 && !_wcsnicmp(name+n-12, L".safetensors", 12)) entry.fileClass = AM_STORAGE_FILE_SAFETENSORS;
                        entry.logical = row->EndOfFile.QuadPart;
                        entry.allocated = attributes & (FILE_ATTRIBUTE_SPARSE_FILE | FILE_ATTRIBUTE_COMPRESSED)
                            ? -1 : row->AllocationSize.QuadPart;
                        if (w->evidence && child_path(w, length, name, n)) status = file_evidence(w, &entry);
                        if (status) unavailable(w, status);
                        else emit_entry(w, &entry);
                    } else if ((uint32_t)depth >= w->levels) ++w->result->depthLimit;
                    else if (!child_path(w, length, name, n)) ++w->result->errors;
                    else {
                        HANDLE next;
                        AMStorageEntry actual = {0};
                        status = directory_handle(w->path, &next, &actual, 1);
                        if (status) unavailable(w, status);
                        else {
                            if (actual.volume != w->volume) ++w->result->mounts;
                            else if (entry.high != actual.high || entry.low != actual.low) ++w->result->errors;
                            else {
                                char label[1024];
                                int size = WideCharToMultiByte(CP_UTF8, WC_ERR_INVALID_CHARS, name,
                                    (int)n, label, (int)sizeof(label)-1, NULL, NULL);
                                label[size] = 0;
                                entry.directory = 1;
                                entry.directoryName = label;
                                if (w->evidence) directory_dates(next, &entry);
                                if (emit_entry(w, &entry)) {
                                    ++depth;
                                    levels[depth].dir = next;
                                    levels[depth].offset = 0;
                                    levels[depth].length = length+n+1;
                                    break;
                                }
                            }
                            CloseHandle(next);
                        }
                    }
                }
            }
            if (!following || w->result->status) break;
            offset += following;
        }
    }
    while (depth >= 0) {
        free(levels[depth].buffer);
        if (depth > 0) CloseHandle(levels[depth].dir);
        --depth;
    }
    free(levels);
}

static void walk_platform(Walk *w, const char *path) {
    if (!((path[0] >= 'A' && path[0] <= 'Z') || (path[0] >= 'a' && path[0] <= 'z')) ||
        path[1] != ':' || path[2] != '/' || !path[3] || strpbrk(path+3, "\\:?*\"<>|")) {
        w->result->status = AM_FOLDER_WALK_NOT_DIRECTORY;
        return;
    }
    WCHAR drive[4] = {(WCHAR)path[0], L':', L'\\', 0};
    WCHAR fs[64];
    if (GetDriveTypeW(drive) != DRIVE_FIXED ||
        !GetVolumeInformationW(drive, NULL, 0, NULL, NULL, NULL, fs, 64) ||
        (_wcsicmp(fs, L"NTFS") && _wcsicmp(fs, L"ReFS"))) {
        w->result->status = AM_FOLDER_WALK_VOLUME;
        return;
    }
    w->path = (WCHAR *)calloc(AM_FOLDER_WIDE, sizeof(WCHAR));
    if (!w->path) { w->result->status = AM_FOLDER_WALK_UNSUPPORTED; return; }
    memcpy(w->path, L"\\\\?\\", 4*sizeof(WCHAR));
    int n = MultiByteToWideChar(CP_UTF8, MB_ERR_INVALID_CHARS, path, -1, w->path+4, AM_FOLDER_WIDE-4);
    if (n <= 0) { free(w->path); w->result->status = AM_FOLDER_WALK_UNSUPPORTED; return; }
    size_t length = (size_t)n+3;
    w->path[6] = L'\\';
    HANDLE parents[128];
    size_t count = 0;
    WCHAR *part = w->path + 7;
    while (running(w)) {
        WCHAR *end = wcschr(part, L'/');
        if (end) *end = 0;
        if (count == 128 || !*part || !wcscmp(part, L".") || !wcscmp(part, L"..")) {
            w->result->status = AM_FOLDER_WALK_NOT_DIRECTORY;
            break;
        }
        WIN32_FIND_DATAW info;
        HANDLE probe = FindFirstFileExW(w->path, FindExInfoBasic, &info, FindExSearchNameMatch, NULL, 0);
        if (probe == INVALID_HANDLE_VALUE) { w->result->status = failure_status(GetLastError()); break; }
        FindClose(probe);
        int status = forbidden(info.dwFileAttributes, info.dwReserved0);
        if (status) { w->result->status = status; break; }
        if (!(info.dwFileAttributes & FILE_ATTRIBUTE_DIRECTORY)) {
            w->result->status = AM_FOLDER_WALK_NOT_DIRECTORY;
            break;
        }
        AMStorageEntry entry = empty_entry();
        entry.depth = end ? -1 : 0;
        status = directory_handle(w->path, &parents[count], &entry, !end);
        if (status) { w->result->status = status; break; }
        if (w->evidence) {
            entry.createdAt = filetime_seconds(info.ftCreationTime);
            entry.modifiedAt = filetime_seconds(info.ftLastWriteTime);
            directory_dates(parents[count], &entry);
        }
        ++count;
        if (!emit_entry(w, &entry)) break;
        if (!end) {
            w->volume = entry.volume;
            enumerate(w, parents[count-1], length);
            break;
        }
        *end = L'\\';
        part = end + 1;
    }
    while (count) CloseHandle(parents[--count]);
    free(w->path);
}
#endif

static void walk(const char *path, uint32_t milliseconds, uint32_t entryLimit,
                 uint32_t depthLimit, void *context, AMStorageVisitor visit,
                 AMStorageScan *result, int evidence) {
    if (!result) return;
    memset(result, 0, sizeof(*result));
    if (!path || !visit || !milliseconds || milliseconds > 30000 || !entryLimit ||
        entryLimit > (evidence ? 2000000U : 250000U) || !depthLimit ||
        depthLimit > (evidence ? AM_EVIDENCE_LEVELS : AM_FOLDER_LEVELS)) {
        result->status = AM_FOLDER_WALK_LIMIT;
        return;
    }
    Walk w = {0};
    w.result = result;
    w.context = context;
    w.visit = visit;
    w.began = microseconds();
    w.budget = (uint64_t)milliseconds * 1000;
    w.entries = entryLimit;
    w.levels = depthLimit;
    w.evidence = evidence;
    walk_platform(&w, path);
    uint64_t end = microseconds();
    result->microseconds = end >= w.began && end != UINT64_MAX ? end - w.began : 0;
    if (evidence && !result->status && (end == UINT64_MAX || end - w.began >= w.budget))
        result->status = AM_FOLDER_WALK_TIMEOUT;
}

void am_storage_walk(const char *path, uint32_t milliseconds, uint32_t entryLimit,
                     uint32_t depthLimit, void *context, AMStorageVisitor visit,
                     AMStorageScan *result) {
    walk(path, milliseconds, entryLimit, depthLimit, context, visit, result, 0);
}

void am_storage_walk_evidence(const char *path, uint32_t milliseconds, uint32_t entryLimit,
                              uint32_t depthLimit, void *context, AMStorageVisitor visit,
                              AMStorageScan *result) {
    walk(path, milliseconds, entryLimit, depthLimit, context, visit, result, 1);
}
