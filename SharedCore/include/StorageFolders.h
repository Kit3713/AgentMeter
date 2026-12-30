#ifndef AM_FOLDER_WALK_FOLDERS_H
#define AM_FOLDER_WALK_FOLDERS_H

#include <stdint.h>

#ifdef __cplusplus
extern "C" {
#endif

// Internal metadata-only walker. The only names sent to the visitor are
// directory basenames borrowed for the duration of a synchronous call.
#define AM_STORAGE_FILE_OTHER 0
#define AM_STORAGE_FILE_VSCDB 1
#define AM_STORAGE_FILE_VSCDB_WAL 2
#define AM_STORAGE_FILE_VSCDB_SHM 3
#define AM_STORAGE_FILE_GGUF 4
#define AM_STORAGE_FILE_SAFETENSORS 5

typedef struct {
    uint64_t volume, high, low;
    int64_t logical, allocated;  // -1 means unavailable
    uint32_t links;              // zero if not supplied by the filesystem
    int32_t depth;               // -1 ancestor, 0 selected root, 1 direct child
    uint32_t directory;
    const char *directoryName;
    // Optional diagnostic metadata. The ordinary walker leaves these unknown.
    int64_t createdAt, modifiedAt; // Unix seconds, -1 when unavailable
    int64_t privateBytes;          // APFS private allocation, -1 when unavailable
    uint64_t cloneID;              // volume-local data stream, 0 when unavailable
    uint32_t cloneReferences;      // full clones, separate from links, 0 if unknown
    // Metadata change time, independent of creation and data modification.
    // A directory's timestamp does not track every write to its descendants.
    int64_t changeSeconds;         // Unix seconds, -1 when unavailable
    int32_t changeNanos;           // fractional nanoseconds, -1 when unavailable
    uint32_t fileClass;            // fixed editor/model classification, no regular file names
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

// Explicit diagnostics only. Same traversal, callback and status contract.
// Limits per call: 30,000 ms, 2,000,000 entries and 256 levels.
// Ordinary inventories retain the smaller 250,000 entry and 64 level caps.
// On Windows a temporary read-attributes-only file handle may be used.
void am_storage_walk_evidence(const char *absolutePath, uint32_t milliseconds, uint32_t entryLimit,
                              uint32_t depthLimit, void *context, AMStorageVisitor visit,
                              AMStorageScan *result);

#ifdef __cplusplus
}
#endif
#endif
