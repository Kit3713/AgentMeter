#ifndef AM_LINUX_STORAGE_IO_H
#define AM_LINUX_STORAGE_IO_H

#include <stdint.h>

#ifdef __cplusplus
extern "C" {
#endif

#define AM_LINUX_IO_PER_PROCESS 512
#define AM_LINUX_IO_TASK_BUDGET 4096
#define AM_LINUX_IO_DISKS 256

// Captures stay in one live observer and never cross a reboot or an archive
// boundary. Threads use start ticks and the owning proc directory's inode.
// Disks use diskseq when supported and the sysfs inode as a second key.
typedef struct {
    uint64_t id, generation, inode;
    int64_t read, written;
    // End of this process capture in the observer's procfs clock domain.
    // Zero disables the birth-time baseline. Always zero for disks.
    uint64_t capturedTicks;
    uint32_t timeNamespace, ticksPerSecond;
} AMLinuxIOCounter;

typedef struct {
    int64_t read, written;
    int32_t count, partial;
} AMLinuxIOResult;

// Strict device comparisons require the exact same device set without a
// counter reset. Callers must validate the process, owner and interval before
// comparing tasks. A new thread needs a proven birth inside that interval
// and at least one stable task pair in the same process.
AMLinuxIOResult am_linux_io_delta(const AMLinuxIOCounter *before, int32_t beforeCount,
                                  const AMLinuxIOCounter *after, int32_t afterCount,
                                  int32_t strict);

#if defined(__linux__) || defined(AM_LINUX_IO_FIXTURE)
// Verify an already opened procfs descriptor, including user and parent ID.
uint64_t am_linux_io_birth_at(int dir, int32_t id, int32_t parent, const char *name);
// Only the caller's UID and the verified process lifetime are eligible.
// 'budget' is shared across a poll and decremented even for unreadable tasks.
AMLinuxIOResult am_linux_io_tasks(int32_t pid, int32_t parent, uint64_t born, const char *name,
                                  int32_t *budget, AMLinuxIOCounter *out, int32_t capacity);
AMLinuxIOResult am_linux_io_disks(AMLinuxIOCounter *out, int32_t capacity);
#endif

#ifdef __cplusplus
}
#endif
#endif
