#ifndef AM_FOLDER_WALK_FOLDERS_H
#define AM_FOLDER_WALK_FOLDERS_H

#include <stdint.h>

#ifdef __cplusplus
extern "C" {
#endif

// Internal metadata-only walker. The only names sent to the visitor are
// directory basenames borrowed for the duration of a synchronous call.
typedef struct {
    uint64_t volume, high, low;
    int64_t logical, allocated;  // -1 means unavailable
    uint32_t links;              // zero if not supplied by the filesystem
    int32_t depth;               // -1 ancestor, 0 selected root, 1 direct child
    uint32_t directory;
    const char *directoryName;
} AMStorageEntry;

#define AM_FOLDER_WALK_OK 0
#define AM_FOLDER_WALK_MISSING 1
#define AM_FOLDER_WALK_DENIED 2
#define AM_FOLDER_WALK_LINK 3
#define AM_FOLDER_WALK_VOLUME 4
#define AM_FOLDER_WALK_PLACEHOLDER 5
#define AM_FOLDER_WALK_NOT_DIRECTORY 6
#define AM_FOLDER_WALK_LIMIT 7
#define AM_FOLDER_WALK_TIMEOUT 8
#define AM_FOLDER_WALK_STOPPED 9
#define AM_FOLDER_WALK_UNSUPPORTED 10

typedef struct {
    int32_t status;
    uint32_t examined, denied, errors, symlinks, mounts, placeholders, special, depthLimit;
    uint64_t microseconds;
} AMStorageScan;

// Return 1 to continue, 0 to exclude this directory, or -1 to stop.
// No file data is opened. Descendants are enumerated only below an explicitly
// selected local directory, with no more than one active handle per level.
typedef int32_t (*AMStorageVisitor)(void *, const AMStorageEntry *);
void am_storage_walk(const char *absolutePath, uint32_t milliseconds, uint32_t entryLimit,
                     uint32_t depthLimit, void *context, AMStorageVisitor visit,
                     AMStorageScan *result);

#ifdef __cplusplus
}
#endif
#endif
