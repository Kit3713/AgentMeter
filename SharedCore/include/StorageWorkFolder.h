#ifndef AM_STORAGE_WORK_FOLDER_H
#define AM_STORAGE_WORK_FOLDER_H
#include <stddef.h>
#include <stdint.h>

#ifdef __cplusplus
extern "C" {
#endif

// Read only an already identified same-user process. The input consists of
// one to eight NUL-terminated absolute roots. No observed path is returned.
// A nonnegative result is a single matching root's index. Otherwise return -1.
int32_t am_storage_work_root(int32_t pid, int32_t parent, uint64_t born,
                             const char *name, const uint8_t *roots, size_t size,
                             uint64_t *volume);

#ifdef __cplusplus
}
#endif
#endif
