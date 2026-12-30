#ifndef AM_DEVELOPER_SYSTEM_H
#define AM_DEVELOPER_SYSTEM_H

#include <stdint.h>

#ifdef __cplusplus
extern "C" {
#endif

// Only numeric metadata leaves the native Windows API. Vendor 0 is an
// unspecified display, 1 NVIDIA, 2 AMD, 3 Intel. No device IDs or names.
typedef struct {
    int32_t vendor, problem;
    int32_t major, minor, patch, revision;
    int32_t hasVersion;
} AMDisplayDriver;

typedef struct {
    int32_t major, minor, build;
    int32_t architecture; // 0 unknown, 1 amd64, 2 arm64, 3 x86, 4 arm.
    int32_t partial, rebootRequired, displayRestart;
} AMWindowsSystem;

int32_t am_developer_windows(AMWindowsSystem *system, AMDisplayDriver *drivers, int32_t capacity);
int32_t am_developer_cuda(void);
int32_t am_developer_metal_plugin(void);
int64_t am_developer_file_limit(void);

#ifdef __cplusplus
}
#endif
#endif
