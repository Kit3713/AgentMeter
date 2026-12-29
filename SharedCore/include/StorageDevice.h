#ifndef AGENTMETER_STORAGE_DEVICE_H
#define AGENTMETER_STORAGE_DEVICE_H

#include <stddef.h>
#include <stdint.h>

#ifdef __cplusplus
extern "C" {
#endif

// No device identifiers or filesystem paths are returned. A null directory
// selects the system volume. The data path can name an as-yet absent directory.
typedef struct {
    int64_t totalBytes, freeBytes, availableBytes;
    int32_t sameAsSystem; // 1 yes, 0 no, -1 unknown. Volumes may share a pool.
    int32_t callerBasis; // Windows compatibility fallback can include a user quota.
} AMStorageVolume;

enum { AM_STORAGE_DENIED = -1, AM_STORAGE_UNAVAILABLE = 0, AM_STORAGE_REPORTED = 1 };
int32_t am_storage_volume(const char *directory, AMStorageVolume *out);

// An NVMe log uses little-endian 128-bit counters. Leave the 512000-byte
// conversion to the engine so large values are never truncated or rounded.
typedef struct {
    uint64_t low, high;
} AMStorageCount;

typedef struct {
    AMStorageCount unitsRead, unitsWritten, powerOnHours, mediaErrors, unsafeShutdowns;
    AMStorageCount hostWriteCommands, powerCycles;
    int32_t temperatureKelvin, availableSpare, spareThreshold, percentUsed, criticalWarning;
    uint8_t localTag[32]; // keyed local correlation only, never exposed on a wire
    int32_t identified;
} AMStorageNVMe;

#define AM_STORAGE_DEVICE_LIMIT 16
typedef struct {
    int32_t denied, unavailable, truncated;
} AMStorageCoverage;

// Decode a complete 512-byte health log, never a sector or identify response.
int32_t am_storage_decode_nvme(const uint8_t *log, size_t length, AMStorageNVMe *out);
int32_t am_storage_nvme(AMStorageNVMe *out, int32_t capacity, AMStorageCoverage *coverage);
int32_t am_storage_nvme_tagged(AMStorageNVMe *out, int32_t capacity, AMStorageCoverage *coverage,
                              const uint8_t *key, size_t keyLength);
#ifdef _WIN32
// The extended Windows query also reports a native driver timeout. Existing
// common callers retain the same result layout and bounded behavior.
int32_t am_storage_windows_nvme(AMStorageNVMe *out, int32_t capacity, AMStorageCoverage *coverage,
                               const uint8_t *key, size_t keyLength, int32_t *timedOut);
int32_t am_storage_reliability(uint8_t *bytes, int32_t capacity);
#elif defined(__linux__)
int32_t am_storage_smartd(uint8_t *bytes, int32_t capacity, AMStorageCoverage *coverage);
#endif

// Only for an explicitly chosen bounded regular file. Does not follow a
// final symlink or expose a file handle to the caller.
int32_t am_storage_read_json(const char *path, uint8_t *bytes, int32_t capacity);

#ifdef __cplusplus
}
#endif
#endif
