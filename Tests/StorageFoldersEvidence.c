// Build with SharedCore/StorageFolders.c and -ISharedCore/include using C11.
#if defined(__linux__) && !defined(_GNU_SOURCE)
#define _GNU_SOURCE
#endif
#include "StorageFolders.h"
#include <stdio.h>
#include <stdlib.h>
#include <string.h>
#ifdef _WIN32
#ifndef _WIN32_WINNT
#define _WIN32_WINNT 0x0A00
#endif
#define WIN32_LEAN_AND_MEAN
#include <windows.h>
#include <winioctl.h>
#include <wchar.h>
#else
#include <fcntl.h>
#include <sys/stat.h>
#include <time.h>
#include <unistd.h>
#ifdef __APPLE__
#include <sys/attr.h>
#include <sys/clonefile.h>
#include <sys/mount.h>
#include <sys/xattr.h>
#elif defined(__linux__)
#include <sys/syscall.h>
#endif
#endif

#define CHECK(x) do { if (!(x)) { fprintf(stderr, "StorageFoldersEvidence line %d: %s\n", \
    __LINE__, #x); exit(1); } } while (0)

#define SPARSE_SIZE (8 * 1024 * 1024)
#define PAGE_FILES 112
#ifdef _WIN32
static WCHAR scratch[MAX_PATH], previous[MAX_PATH];
static char path[4 * MAX_PATH];
#elif defined(__APPLE__)
static char path[] = "/private/tmp/agentmeter-evidence-XXXXXX";
#else
static char path[] = "/tmp/agentmeter-evidence-XXXXXX";
#endif

// Only remove named fixtures in the private directory we created.
static void cleanup(void) {
    remove("sample");
    remove("second");
    remove("thin");
    remove("bucket/item");
#ifdef _WIN32
    RemoveDirectoryW(L"bucket");
    if (SetCurrentDirectoryW(previous)) RemoveDirectoryW(scratch);
#else
    unlink("redirect");
    unlink("pipe");
#ifdef __APPLE__
    unlink(".missing.icloud");
    unlink("clone");
    for (int i = 0; i < PAGE_FILES; i++) {
        char file[48];
        snprintf(file, sizeof(file), "pages/entry-%03d", i);
        unlink(file);
    }
    rmdir("pages/nested");
    rmdir("pages");
#endif
    rmdir("bucket");
    if (!chdir("/")) rmdir(path);
#endif
}

static void make_fixture(void) {
#ifdef _WIN32
    WCHAR temp[MAX_PATH];
    DWORD n = GetTempPathW(MAX_PATH, temp);
    CHECK(n && n < MAX_PATH);
    n = GetCurrentDirectoryW(MAX_PATH, previous);
    CHECK(n && n < MAX_PATH);
    CHECK(swprintf(scratch, MAX_PATH, L"%lsagentmeter-evidence-%lu-%llu", temp,
                   GetCurrentProcessId(), GetTickCount64()) > 0);
    CHECK(CreateDirectoryW(scratch, NULL) && SetCurrentDirectoryW(scratch));
    CHECK(!atexit(cleanup));
    CHECK(WideCharToMultiByte(CP_UTF8, WC_ERR_INVALID_CHARS, scratch, -1, path, sizeof(path), NULL, NULL));
    for (char *p = path; *p; p++) if (*p == '\\') *p = '/';
    CHECK(CreateDirectoryW(L"bucket", NULL));
#else
    CHECK(mkdtemp(path) && !chdir(path));
    CHECK(!atexit(cleanup));
    CHECK(!mkdir("bucket", 0700));
#endif
    char data[65536] = {1, 2, 3};
    FILE *file = fopen("sample", "wb");
    CHECK(file && fwrite(data, 1, 17, file) == 17 && !fclose(file));
    file = fopen("bucket/item", "wb");
    CHECK(file && fwrite(data, 1, sizeof(data), file) == sizeof(data) && !fclose(file));
#ifdef _WIN32
    CHECK(CreateHardLinkW(L"second", L"sample", NULL));
    HANDLE thin = CreateFileW(L"thin", GENERIC_WRITE, 0, NULL, CREATE_NEW, 0, NULL);
    CHECK(thin != INVALID_HANDLE_VALUE);
    DWORD bytes;
    CHECK(DeviceIoControl(thin, FSCTL_SET_SPARSE, NULL, 0, NULL, 0, &bytes, NULL));
    LARGE_INTEGER length;
    length.QuadPart = SPARSE_SIZE;
    CHECK(SetFilePointerEx(thin, length, NULL, FILE_BEGIN) && SetEndOfFile(thin) && CloseHandle(thin));
#else
    CHECK(!link("sample", "second"));
    int thin = open("thin", O_WRONLY | O_CREAT | O_EXCL, 0600);
    CHECK(thin >= 0 && !ftruncate(thin, SPARSE_SIZE) && !close(thin));
    CHECK(!symlink("bucket", "redirect") && !mkfifo("pipe", 0600));
#ifdef __APPLE__
    file = fopen(".missing.icloud", "wb");
    CHECK(file && !fclose(file));
#endif
#endif
}

typedef struct {
    int evidence, skip, stop, delay, roots, linked, items, sparse;
    AMStorageEntry root, directory, sample, item[2], thin;
} Seen;

static int32_t visit(void *context, const AMStorageEntry *entry) {
    Seen *s = context;
    CHECK(entry && (entry->high || entry->low));
    if (!s->evidence) {
        CHECK(entry->createdAt == -1 && entry->modifiedAt == -1);
        CHECK(entry->changeSeconds == -1 && entry->changeNanos == -1);
    } else if (entry->depth >= 0) {
        CHECK(entry->modifiedAt > 0 && entry->changeSeconds > 0);
        CHECK(entry->changeNanos >= 0 && entry->changeNanos < 1000000000);
#ifdef _WIN32
        CHECK(entry->createdAt > 0 && !(entry->changeNanos % 100));
#elif defined(__APPLE__)
        CHECK(entry->createdAt > 0);
#endif
    }
    int mayHaveClones = 0;
#ifdef __APPLE__
    mayHaveClones = s->evidence && !entry->directory;
#endif
    if (!mayHaveClones) CHECK(entry->privateBytes == -1 && !entry->cloneID && !entry->cloneReferences);
    if (entry->depth < 0) {
        CHECK(entry->directory && !entry->directoryName);
    } else if (!entry->depth) {
        CHECK(entry->directory && !entry->directoryName);
        ++s->roots;
        s->root = *entry;
        if (s->stop) return -1;
        if (s->delay) {
#ifdef _WIN32
            Sleep(40);
#else
            const struct timespec delay = {0, 40000000};
            nanosleep(&delay, NULL);
#endif
        }
    } else if (entry->directory) {
        CHECK(entry->depth == 1 && entry->directoryName && !strcmp(entry->directoryName, "bucket"));
        s->directory = *entry;
        s->directory.directoryName = NULL; // The borrowed name expires after this callback.
        if (s->skip) return 0;
    } else {
        CHECK(!entry->directoryName);
        if (entry->logical == 17) {
            if (s->linked++) CHECK(s->sample.volume == entry->volume &&
                                   s->sample.high == entry->high && s->sample.low == entry->low);
            s->sample = *entry;
        } else if (entry->logical == 65536) {
            CHECK(s->items < 2);
            s->item[s->items++] = *entry;
        } else {
            CHECK(entry->logical == SPARSE_SIZE);
            ++s->sparse;
            s->thin = *entry;
        }
    }
    return 1;
}

static AMStorageScan scan(Seen *s, uint32_t ms, uint32_t entries, uint32_t levels) {
    AMStorageScan result;
    (s->evidence ? am_storage_walk_evidence : am_storage_walk)(path, ms, entries, levels, s, visit, &result);
    return result;
}

static void check_times(const AMStorageEntry *entry, const char *name) {
#ifdef _WIN32
    HANDLE handle = CreateFileA(name, FILE_READ_ATTRIBUTES, FILE_SHARE_READ | FILE_SHARE_WRITE, NULL,
                                OPEN_EXISTING, FILE_FLAG_BACKUP_SEMANTICS | FILE_FLAG_OPEN_REPARSE_POINT, NULL);
    FILE_BASIC_INFO basic;
    CHECK(handle != INVALID_HANDLE_VALUE && GetFileInformationByHandleEx(handle, FileBasicInfo, &basic,
                                                                       sizeof(basic)) && CloseHandle(handle));
    CHECK(entry->createdAt == basic.CreationTime.QuadPart / 10000000 - INT64_C(11644473600));
    CHECK(entry->modifiedAt == basic.LastWriteTime.QuadPart / 10000000 - INT64_C(11644473600));
    CHECK(entry->changeSeconds == basic.ChangeTime.QuadPart / 10000000 - INT64_C(11644473600));
    CHECK(entry->changeNanos == (basic.ChangeTime.QuadPart % 10000000) * 100);
#else
    struct stat st;
    CHECK(!lstat(name, &st) && entry->modifiedAt == st.st_mtime && entry->changeSeconds == st.st_ctime);
#ifdef __APPLE__
    CHECK(entry->createdAt == st.st_birthtimespec.tv_sec && entry->changeNanos == st.st_ctimespec.tv_nsec);
#elif defined(__linux__)
    CHECK(entry->changeNanos == st.st_ctim.tv_nsec);
    int64_t birth = -1;
#if defined(STATX_BTIME) && defined(SYS_statx) && defined(AT_NO_AUTOMOUNT)
    struct statx x = {0};
    if (!syscall(SYS_statx, AT_FDCWD, name, AT_SYMLINK_NOFOLLOW | AT_NO_AUTOMOUNT, STATX_BTIME, &x) &&
        (x.stx_mask & STATX_BTIME)) birth = x.stx_btime.tv_sec;
#endif
    CHECK(entry->createdAt == birth);
#endif
#endif
}

#ifdef __APPLE__
// Enough records to cross multiple bulk buffers. The cursor used to resume
// an interrupted scan depends on the exact prefix seen by the visitor.
typedef struct {
    uint64_t order[PAGE_FILES + 1];
    unsigned count;
    int replay;
} PageVisit;

static int32_t visit_page(void *ctx, const AMStorageEntry *entry) {
    if (entry->depth <= 0) return 1;
    PageVisit *seen = ctx;
    CHECK(entry->depth == 1 && seen->count < PAGE_FILES + 1);
    if (seen->replay) CHECK(entry->low == seen->order[seen->count]);
    else {
        for (unsigned i = 0; i < seen->count; ++i) CHECK(entry->low != seen->order[i]);
        seen->order[seen->count] = entry->low;
    }
    ++seen->count;
    if (entry->directory) {
        CHECK(entry->directoryName && !strcmp(entry->directoryName, "nested"));
        return 1;
    }
    CHECK(!entry->directoryName && entry->logical >= 4000 && entry->logical < 4000 + PAGE_FILES);
    char file[48];
    snprintf(file, sizeof(file), "pages/entry-%03d", (int)entry->logical - 4000);
    struct stat st;
    CHECK(!lstat(file, &st) && entry->low == st.st_ino && entry->volume == (uint64_t)st.st_dev);
    CHECK(!entry->high && entry->links == st.st_nlink && entry->logical == st.st_size);
    CHECK(entry->allocated == st.st_blocks * 512);
    check_times(entry, file);
#ifdef ATTR_CMNEXT_CLONE_REFCNT
    // Cross-check the extended fields against a separate single-object query.
    struct attrlist attrs = { .bitmapcount = ATTR_BIT_MAP_COUNT, .commonattr = ATTR_CMN_RETURNED_ATTRS,
        .forkattr = ATTR_CMNEXT_PRIVATESIZE | ATTR_CMNEXT_CLONEID | ATTR_CMNEXT_CLONE_REFCNT };
    struct __attribute__((packed, aligned(4))) {
        uint32_t length;
        attribute_set_t returned;
        off_t privateBytes;
        uint64_t cloneID;
        uint32_t references;
    } single = {0};
    CHECK(!getattrlistat(AT_FDCWD, file, &attrs, &single, sizeof(single),
                         FSOPT_NOFOLLOW | FSOPT_ATTR_CMN_EXTENDED | FSOPT_PACK_INVAL_ATTRS));
    CHECK(single.length == sizeof(single));
    attrgroup_t supplied = single.returned.forkattr;
    CHECK(entry->privateBytes == ((supplied & ATTR_CMNEXT_PRIVATESIZE) ? single.privateBytes : -1));
    CHECK(entry->cloneID == ((supplied & ATTR_CMNEXT_CLONEID) ? single.cloneID : 0));
    CHECK(entry->cloneReferences == ((supplied & ATTR_CMNEXT_CLONE_REFCNT) ? single.references : 0));
#endif
    return 1;
}

static void check_pages(void) {
    CHECK(!mkdir("pages", 0700) && !mkdir("pages/nested", 0700));
    for (int i = 0; i < PAGE_FILES; ++i) {
        char file[48];
        snprintf(file, sizeof(file), "pages/entry-%03d", i);
        int fd = open(file, O_CREAT | O_WRONLY | O_EXCL, 0600);
        CHECK(fd >= 0 && !ftruncate(fd, 4000 + i));
        if (i == 1) {
            // Logical length excludes this fork. Total allocation includes it.
            const char forkData[4352] = {1, 2, 3};
            CHECK(!fsetxattr(fd, "com.apple.ResourceFork", forkData, sizeof(forkData), 0, 0));
        }
        CHECK(!close(fd));
    }
    char root[sizeof(path) + 8];
    snprintf(root, sizeof(root), "%s/pages", path);
    AMStorageScan result;
    PageVisit seen = {0};
    am_storage_walk_evidence(root, 5000, 2000000, 256, &seen, visit_page, &result);
    CHECK(!result.status && !result.errors && seen.count == PAGE_FILES + 1 && result.examined == seen.count);
    seen.replay = 1;
    seen.count = 0;
    am_storage_walk_evidence(root, 5000, 73, 256, &seen, visit_page, &result);
    CHECK(result.status == AM_FOLDER_WALK_LIMIT && seen.count == 73 && result.examined == seen.count);

    // A profile may list the directory yet lack search permission for each child.
    CHECK(!chmod("pages", 0400));
    int blocked = faccessat(AT_FDCWD, "pages", X_OK, AT_EACCESS | AT_SYMLINK_NOFOLLOW);
    seen.count = 0;
    if (blocked) am_storage_walk_evidence(root, 5000, 2000000, 256, &seen, visit_page, &result);
    CHECK(!chmod("pages", 0700));
    if (blocked) CHECK(!result.status && !seen.count && result.examined == PAGE_FILES + 1 &&
                       result.denied == result.examined);
}
#endif

int main(void) {
    make_fixture();
    Seen ordinary = {0};
    CHECK(scan(&ordinary, 30000, 250001, 64).status == AM_FOLDER_WALK_LIMIT);
    CHECK(scan(&ordinary, 30000, 250000, 64).status == AM_FOLDER_WALK_OK);
    CHECK(ordinary.roots == 1 && ordinary.linked == 2 && ordinary.items == 1 && ordinary.sparse == 1);
#ifdef _WIN32
    CHECK(!ordinary.sample.links && ordinary.thin.allocated == -1);
#endif
    Seen rich = {.evidence = 1};
    CHECK(scan(&rich, 0, 100, 1).status == AM_FOLDER_WALK_LIMIT);
    CHECK(scan(&rich, 5000, 0, 1).status == AM_FOLDER_WALK_LIMIT);
    CHECK(scan(&rich, 5000, 100, 0).status == AM_FOLDER_WALK_LIMIT);
    CHECK(scan(&rich, 30001, 1, 1).status == AM_FOLDER_WALK_LIMIT);
    CHECK(scan(&rich, 30000, 2000001, 1).status == AM_FOLDER_WALK_LIMIT);
    CHECK(scan(&ordinary, 30000, 250000, 65).status == AM_FOLDER_WALK_LIMIT);
    CHECK(scan(&rich, 30000, 2000000, 257).status == AM_FOLDER_WALK_LIMIT);
    AMStorageScan result = scan(&rich, 30000, 2000000, 64);
    CHECK(result.status == AM_FOLDER_WALK_OK && !result.errors && !result.denied);
    CHECK(rich.roots == 1 && rich.linked == 2 && rich.items == 1 && rich.sparse == 1);
    CHECK(rich.sample.links == 2 && rich.item[0].links == 1);
    CHECK(rich.thin.allocated >= 0 && rich.thin.allocated < SPARSE_SIZE);
    check_times(&rich.root, ".");
    check_times(&rich.directory, "bucket");
    check_times(&rich.sample, "sample");
#ifndef _WIN32
    CHECK(result.symlinks == 1 && result.special == 1);
#ifdef __APPLE__
    CHECK(result.placeholders == 1);
#endif
    char linkPath[sizeof(path) + 16];
    snprintf(linkPath, sizeof(linkPath), "%s/redirect", path);
    am_storage_walk_evidence(linkPath, 5000, 100, 64, &rich, visit, &result);
    CHECK(result.status == AM_FOLDER_WALK_LINK && result.examined == 0);
#endif
    Seen limited = {.evidence = 1};
    result = scan(&limited, 5000, 1, 64);
    CHECK(result.status == AM_FOLDER_WALK_LIMIT && result.examined == 1);
    Seen skipped = {.evidence = 1, .skip = 1};
    CHECK(scan(&skipped, 5000, 100, 64).status == AM_FOLDER_WALK_OK && !skipped.items);
    Seen stopped = {.evidence = 1, .stop = 1};
    CHECK(scan(&stopped, 5000, 100, 64).status == AM_FOLDER_WALK_STOPPED && !stopped.linked);
    Seen slow = {.evidence = 1, .delay = 1};
    CHECK(scan(&slow, 1, 100, 64).status == AM_FOLDER_WALK_TIMEOUT);
#ifdef __APPLE__
    struct statfs volume;
    CHECK(!statfs(".", &volume));
    if (!strcmp(volume.f_fstypename, "apfs")) {
        CHECK(!clonefile("bucket/item", "clone", 0));
        Seen pair = {.evidence = 1};
        CHECK(scan(&pair, 5000, 100, 64).status == AM_FOLDER_WALK_OK && pair.items == 2);
        CHECK(pair.item[0].low != pair.item[1].low);
        CHECK(rich.item[0].privateBytes > 0);
        CHECK(pair.item[0].privateBytes == 0 && pair.item[1].privateBytes == 0);
        CHECK(pair.item[0].cloneID && pair.item[0].cloneID == pair.item[1].cloneID);
#ifdef ATTR_CMNEXT_CLONE_REFCNT
        CHECK(pair.item[0].cloneReferences == 2 && pair.item[1].cloneReferences == 2);
#endif
        int changed = open("clone", O_WRONLY);
        CHECK(changed >= 0 && pwrite(changed, "Z", 1, 0) == 1 && !close(changed));
        Seen split = {.evidence = 1};
        CHECK(scan(&split, 5000, 100, 64).status == AM_FOLDER_WALK_OK && split.items == 2);
        CHECK(split.item[0].cloneID != split.item[1].cloneID);
        CHECK(split.item[0].privateBytes > 0 && split.item[1].privateBytes > 0);
        check_times(&split.root, ".");
        check_pages();
    }
#endif
    puts("Storage folder evidence checks passed");
    return 0;
}
