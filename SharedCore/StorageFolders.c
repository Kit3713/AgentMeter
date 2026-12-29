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
#include <time.h>
#include <unistd.h>
#ifdef __APPLE__
#include <sys/mount.h>
#include <strings.h>
#elif defined(__linux__) && __has_include(<linux/openat2.h>)
#include <sys/syscall.h>
#include <linux/openat2.h>
#endif
#endif

#define AM_FOLDER_LEVELS 64
#define AM_FOLDER_MOUNTS 2048
#define AM_FOLDER_PATH 16384

typedef struct {
    AMStorageScan *result;
    AMStorageVisitor visit;
    void *context;
    uint64_t began, budget;
    uint32_t entries, levels;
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
    count = getfsstat(rows, (int)(capacity * sizeof(*rows)), MNT_NOWAIT);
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

static int read_stat(int parent, const char *name, struct stat *st) {
    int flags = AT_SYMLINK_NOFOLLOW;
#ifdef AT_NO_AUTOMOUNT
    flags |= AT_NO_AUTOMOUNT;
#endif
    return fstatat(parent, name, st, flags);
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

static AMStorageEntry observation(const struct stat *st, int depth, const char *name) {
    AMStorageEntry entry = {0};
    entry.volume = (uint64_t)st->st_dev;
    entry.low = (uint64_t)st->st_ino;
    entry.depth = depth;
    entry.directory = S_ISDIR(st->st_mode) ? 1 : 0;
    entry.directoryName = entry.directory ? name : NULL;
    entry.logical = st->st_size;
    entry.allocated = st->st_blocks < 0 || (uint64_t)st->st_blocks > INT64_MAX / 512
        ? -1 : (int64_t)st->st_blocks * 512;
    entry.links = (uint64_t)st->st_nlink > UINT32_MAX ? UINT32_MAX : (uint32_t)st->st_nlink;
    return entry;
}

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

static void enumerate(Walk *w, int fd, int depth, size_t length) {
    DIR *dir = fdopendir(fd);
    if (!dir) { failure(w, depth == 0); close(fd); return; }
    while (running(w)) {
        errno = 0;
        struct dirent *row = readdir(dir);
        if (!row) {
            if (errno) failure(w, 0);
            break;
        }
        const char *name = row->d_name;
        if (!strcmp(name, ".") || !strcmp(name, "..")) continue;
        if (!consume(w)) break;
        size_t size = strlen(name);
        if (length + size + 2 > AM_FOLDER_PATH) { ++w->result->errors; continue; }
        w->path[length] = '/';
        memcpy(w->path + length + 1, name, size + 1);
        if (child_mount(w)) { ++w->result->mounts; continue; }
        struct stat st;
        if (read_stat(fd, name, &st)) { failure(w, 0); continue; }
        if (S_ISLNK(st.st_mode)) { ++w->result->symlinks; continue; }
        if (st.st_dev != w->device) { ++w->result->mounts; continue; }
        if (placeholder(&st, name)) { ++w->result->placeholders; continue; }
        if (!S_ISDIR(st.st_mode) && !S_ISREG(st.st_mode)) { ++w->result->special; continue; }
        AMStorageEntry entry = observation(&st, depth + 1, name);
        if (!entry.directory) { emit_entry(w, &entry); continue; }
        if ((uint32_t)depth >= w->levels) { ++w->result->depthLimit; continue; }
        if (!emit_entry(w, &entry)) continue;
        int next = open_directory(fd, name, &st, 1);
        if (next < 0) {
            if (errno == EXDEV) ++w->result->mounts;
            else failure(w, 0);
            continue;
        }
        enumerate(w, next, depth + 1, length + 1 + size);
    }
    closedir(dir);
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
            if (read_stat(parent, part, &st)) { failure(w, 1); break; }
            if (S_ISLNK(st.st_mode)) { w->result->status = AM_FOLDER_WALK_LINK; break; }
            if (!S_ISDIR(st.st_mode)) { w->result->status = AM_FOLDER_WALK_NOT_DIRECTORY; break; }
            if (placeholder(&st, part)) { w->result->status = AM_FOLDER_WALK_PLACEHOLDER; break; }
            int fd = open_directory(parent, part, &st, 0);
            if (fd < 0) { failure(w, 1); break; }
            close(parent);
            parent = fd;
            AMStorageEntry entry = observation(&st, end ? -1 : 0, NULL);
            if (!emit_entry(w, &entry)) break;
            if (!end) {
                w->device = st.st_dev;
                enumerate(w, parent, 0, length);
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
// FILE_ID_EXTD_DIR_INFO supplies sizes and identities without opening files.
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

static int directory_handle(const WCHAR *path, HANDLE *out, AMStorageEntry *entry) {
    HANDLE dir = CreateFileW(path, FILE_READ_ATTRIBUTES, AM_DIRECTORY_SHARE, NULL,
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

static void enumerate(Walk *w, HANDLE dir, int depth, size_t length) {
    HANDLE contents = ReOpenFile(dir, FILE_LIST_DIRECTORY | FILE_READ_ATTRIBUTES,
                                 AM_DIRECTORY_SHARE, AM_DIRECTORY_FLAGS);
    if (contents == INVALID_HANDLE_VALUE) {
        int status = failure_status(GetLastError());
        if (!depth) w->result->status = status;
        else unavailable(w, status);
        return;
    }
    unsigned char *buffer = (unsigned char *)malloc(AM_FOLDER_PAGE);
    if (!buffer) w->result->status = AM_FOLDER_WALK_UNSUPPORTED;
    while (running(w)) {
        if (!GetFileInformationByHandleEx(contents, FileIdExtdDirectoryInfo, buffer, AM_FOLDER_PAGE)) {
            DWORD error = GetLastError();
            if (error != ERROR_NO_MORE_FILES && error != ERROR_FILE_NOT_FOUND) {
                if (!depth && !w->result->examined) w->result->status = failure_status(error);
                else unavailable(w, failure_status(error));
            }
            break;
        }
        size_t offset = 0;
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
            const WCHAR *name = row->FileName;
            if (!((n == 1 && name[0] == L'.') || (n == 2 && name[0] == L'.' && name[1] == L'.'))) {
                if (!consume(w)) break;
                DWORD attributes = row->FileAttributes;
                int status = forbidden(attributes, row->ReparsePointTag);
                if (status) unavailable(w, status);
                else if (attributes & FILE_ATTRIBUTE_DEVICE) ++w->result->special;
                else {
                    AMStorageEntry entry = {0};
                    set_id(&entry, w->volume, &row->FileId);
                    entry.depth = depth + 1;
                    if (!(attributes & FILE_ATTRIBUTE_DIRECTORY)) {
                        entry.logical = row->EndOfFile.QuadPart;
                        entry.allocated = attributes & (FILE_ATTRIBUTE_SPARSE_FILE | FILE_ATTRIBUTE_COMPRESSED)
                            ? -1 : row->AllocationSize.QuadPart;
                        emit_entry(w, &entry);
                    } else if ((uint32_t)depth >= w->levels) ++w->result->depthLimit;
                    else if (length + n + 2 > AM_FOLDER_WIDE || wmemchr(name, L'\\', n) ||
                             wmemchr(name, L'/', n) || wmemchr(name, L':', n) || wmemchr(name, 0, n)) {
                        ++w->result->errors;
                    } else {
                        w->path[length] = L'\\';
                        memcpy(w->path + length + 1, name, bytes);
                        w->path[length + n + 1] = 0;
                        HANDLE next;
                        AMStorageEntry actual = {0};
                        status = directory_handle(w->path, &next, &actual);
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
                                if (emit_entry(w, &entry)) enumerate(w, next, depth+1, length+n+1);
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
    free(buffer);
    CloseHandle(contents);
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
        AMStorageEntry entry = {0};
        entry.depth = end ? -1 : 0;
        status = directory_handle(w->path, &parents[count], &entry);
        if (status) { w->result->status = status; break; }
        ++count;
        if (!emit_entry(w, &entry)) break;
        if (!end) {
            w->volume = entry.volume;
            enumerate(w, parents[count-1], 0, length);
            break;
        }
        *end = L'\\';
        part = end + 1;
    }
    while (count) CloseHandle(parents[--count]);
    free(w->path);
}
#endif

void am_storage_walk(const char *path, uint32_t milliseconds, uint32_t entryLimit,
                     uint32_t depthLimit, void *context, AMStorageVisitor visit,
                     AMStorageScan *result) {
    if (!result) return;
    memset(result, 0, sizeof(*result));
    if (!path || !visit || !milliseconds || milliseconds > 30000 || !entryLimit ||
        entryLimit > 250000 || !depthLimit || depthLimit > AM_FOLDER_LEVELS) {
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
    walk_platform(&w, path);
    uint64_t end = microseconds();
    result->microseconds = end >= w.began && end != UINT64_MAX ? end - w.began : 0;
}
