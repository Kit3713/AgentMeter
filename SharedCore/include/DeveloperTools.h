#ifndef AM_DEVELOPER_TOOLS_H
#define AM_DEVELOPER_TOOLS_H

#include <stdint.h>
#include <stdbool.h>
#ifdef __cplusplus
extern "C" {
#endif

#ifdef _WIN32
// Read only the fixed numeric product version from an installed executable.
bool am_developer_version(const uint16_t *file, uint16_t *parts);
bool am_developer_local_path(const uint16_t *file);
#endif

#ifdef __cplusplus
}
#endif
#endif
