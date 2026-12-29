#include "StorageDevice.h"
#include "FleetPrivacy.h"
#include <limits.h>
#include <string.h>

// Health log page 02h, NVMe Base Specification. The reserved area and
// vendor bytes are deliberately never copied into a result.
static AMStorageCount counter(const uint8_t *field) {
    AMStorageCount result = {0, 0};
    for (int i = 7; i >= 0; --i) {
        result.low = (result.low << 8) | field[i];
        result.high = (result.high << 8) | field[8+i];
    }
    return result;
}

int32_t am_storage_decode_nvme(const uint8_t *log, size_t length, AMStorageNVMe *out) {
    if (!log || !out || length != 512) return 0;
    // Drivers occasionally return a successful query and an empty page.
    // Neither an empty response nor a buffer of sentinel bytes is a pass.
    int present = 0, blank = 1;
    for (size_t i = 0; i < 176; ++i) {
        // Reserved bytes, unrelated counters and vendor fields alone cannot
        // establish that any of the measurements below were supplied.
        if ((i >= 6 && i < 32) || (i >= 64 && i < 80) || (i >= 96 && i < 112)) continue;
        if (log[i] != 0) present = 1;
        if (log[i] != 0xff) blank = 0;
    }
    if (!present || blank) return 0;
    memset(out, 0, sizeof(*out));
    out->criticalWarning = log[0];
    out->temperatureKelvin = log[1] | ((int32_t)log[2] << 8);
    out->availableSpare = log[3] <= 100 ? log[3] : -1;
    out->spareThreshold = log[4] <= 100 ? log[4] : -1;
    out->percentUsed = log[5]; // 255 means at least 255%, not remaining life.
    out->unitsRead = counter(log + 32);
    out->unitsWritten = counter(log + 48);
    out->hostWriteCommands = counter(log + 80);
    out->powerCycles = counter(log + 112);
    out->powerOnHours = counter(log + 128);
    out->unsafeShutdowns = counter(log + 144);
    out->mediaErrors = counter(log + 160);
    return 1;
}

int32_t am_storage_nvme(AMStorageNVMe *out, int32_t capacity, AMStorageCoverage *coverage) {
    return am_storage_nvme_tagged(out, capacity, coverage, NULL, 0);
}

#ifndef _WIN32
// Fixed-width output keeps the same byte arithmetic on all three hosts.
static int64_t bytes(uint64_t blocks, uint64_t size) {
    if (!size || blocks > (uint64_t)INT64_MAX / size) return -1;
    return (int64_t)(blocks * size);
}

#include <errno.h>
#include <fcntl.h>
#include <sys/stat.h>
#include <sys/statvfs.h>
#include <unistd.h>
#ifdef __APPLE__
#include <sys/mount.h>
#elif defined(__linux__)
#include <sys/vfs.h>
#include <linux/magic.h>
#endif

static int32_t failure(void) {
    return errno == EACCES || errno == EPERM ? AM_STORAGE_DENIED : AM_STORAGE_UNAVAILABLE;
}

int32_t am_storage_volume(const char *directory, AMStorageVolume *out) {
    if (!out) return AM_STORAGE_UNAVAILABLE;
    char path[PATH_MAX];
    const char *initial = directory ? directory : "/";
    if (initial[0] != '/' || strlen(initial) >= sizeof path) return AM_STORAGE_UNAVAILABLE;
    memcpy(path, initial, strlen(initial) + 1);
    struct stat info;
    while (stat(path, &info) != 0) {
        if (errno != ENOENT) return failure();
        char *last = strrchr(path, '/');
        if (!last || !path[1]) return AM_STORAGE_UNAVAILABLE;
        last[last == path ? 1 : 0] = '\0';
    }
    if (!S_ISDIR(info.st_mode)) return AM_STORAGE_UNAVAILABLE;
    struct statvfs volume;
    if (statvfs(path, &volume) != 0) return failure();
    const uint64_t unit = volume.f_frsize ? volume.f_frsize : volume.f_bsize;
    const int64_t total = bytes(volume.f_blocks, unit);
    const int64_t freeBytes = bytes(volume.f_bfree, unit);
    const int64_t available = bytes(volume.f_bavail, unit);
    if (total <= 0 || freeBytes < 0 || freeBytes > total) return AM_STORAGE_UNAVAILABLE;
    out->totalBytes = total;
    out->freeBytes = freeBytes;
    out->availableBytes = available <= freeBytes ? available : -1;
    out->callerBasis = 0;
    struct stat system;
    out->sameAsSystem = !directory ? 1 : stat("/", &system) == 0 ? system.st_dev == info.st_dev : -1;
    return AM_STORAGE_REPORTED;
}

int32_t am_storage_read_json(const char *path, uint8_t *buffer, int32_t limit) {
    if (!path || path[0] != '/' || path[1] == '/' || !buffer || limit <= 0) return 0;
    struct stat before, actual;
    if (lstat(path,&before) != 0) return failure();
    if (!S_ISREG(before.st_mode) || before.st_size <= 0 || before.st_size > limit) return 0;
    int fd = open(path, O_RDONLY | O_CLOEXEC | O_NOFOLLOW | O_NONBLOCK);
    if (fd < 0) return failure();
    int32_t count = 0;
    if (fstat(fd,&actual) || !S_ISREG(actual.st_mode) || actual.st_ino != before.st_ino ||
        actual.st_dev != before.st_dev || actual.st_size != before.st_size) goto finish;
#if defined(__APPLE__) || defined(__linux__)
    struct statfs fs;
    if (fstatfs(fd, &fs) != 0) goto finish;
#ifdef __APPLE__
    if (!(fs.f_flags & MNT_LOCAL)) goto finish;
#else
    if (fs.f_type == NFS_SUPER_MAGIC || fs.f_type == PROC_SUPER_MAGIC || fs.f_type == SYSFS_MAGIC) goto finish;
#ifdef CIFS_SUPER_MAGIC
    if (fs.f_type == CIFS_SUPER_MAGIC) goto finish;
#endif
#ifdef SMB2_SUPER_MAGIC
    if (fs.f_type == SMB2_SUPER_MAGIC) goto finish;
#endif
#endif
#endif
    while (count < actual.st_size) {
        ssize_t got = read(fd, buffer + count, (size_t)(actual.st_size - count));
        if (got < 0 && errno == EINTR) continue;
        if (got <= 0) { count = 0; goto finish; }
        count += (int32_t)got;
    }
    uint8_t extra;
    if (read(fd,&extra,1) != 0) count = 0;
finish:
    close(fd);
    return count;
}
#endif

#if defined(__APPLE__) && __has_include(<IOKit/storage/nvme/NVMeSMARTLibExternal.h>)
#include <CoreFoundation/CoreFoundation.h>
#include <IOKit/IOKitLib.h>
#include <IOKit/storage/nvme/NVMeSMARTLibExternal.h>

// Controller metadata is used only inside this adapter to establish a
// private correlation tag. The serial and model never leave this call.
static void identify(IONVMeSMARTInterface **api, AMStorageNVMe *out, const uint8_t *key, size_t keyLength) {
    if (!key || keyLength != 32 || !(*api)->GetIdentifyData) return;
    _Static_assert(sizeof(NVMeIdentifyControllerStruct) >= 4096,"NVMe identify controller buffer");
    NVMeIdentifyControllerStruct descriptor = {0};
    if ((*api)->GetIdentifyData(api, &descriptor, 0) != kIOReturnSuccess) return;
    const uint8_t *serial = descriptor.SERIAL_NUMBER;
    const size_t count = sizeof descriptor.SERIAL_NUMBER;
    int meaningful = 0;
    for (size_t i = 0; i < count; ++i) {
        if (serial[i] && (serial[i] < 32 || serial[i] > 126)) return;
        if (serial[i] > 32 && serial[i] != '0' && serial[i] != 'F') ++meaningful;
    }
    if (meaningful < 3) return;
    // Bytes preceding FW_REVISION contain PCI vendor IDs, the stable serial
    // and model. Firmware upgrades must not split an otherwise valid series.
    out->identified = am_fleet_hmac_sha256(key,keyLength,(const uint8_t *)&descriptor,
        offsetof(NVMeIdentifyControllerStruct, FW_REVISION),out->localTag,sizeof out->localTag);
}

// No disk descriptor, controller configuration, self test or escalation.
static int32_t controller(io_service_t service, AMStorageNVMe *out, const uint8_t *key, size_t keyLength) {
    IOCFPlugInInterface **plugin = NULL;
    SInt32 score = 0;
    IOReturn result = IOCreatePlugInInterfaceForService(service, kIONVMeSMARTUserClientTypeID,
                                                       kIOCFPlugInInterfaceID, &plugin, &score);
    if (result == kIOReturnNotPermitted || result == kIOReturnNotPrivileged) return AM_STORAGE_DENIED;
    if (result != kIOReturnSuccess || !plugin) return AM_STORAGE_UNAVAILABLE;
    IONVMeSMARTInterface **api = NULL;
    HRESULT status = (*plugin)->QueryInterface(plugin, CFUUIDGetUUIDBytes(kIONVMeSMARTInterfaceID),
                                               (LPVOID *)&api);
    int32_t state = AM_STORAGE_UNAVAILABLE;
    if (status == S_OK && api) {
        NVMeSMARTData health = {0};
        result = (*api)->SMARTReadData(api, &health);
        if (result == kIOReturnSuccess)
            state = am_storage_decode_nvme((const uint8_t *)&health, sizeof health, out);
        else if (result == kIOReturnNotPermitted || result == kIOReturnNotPrivileged)
            state = AM_STORAGE_DENIED;
        if (state == AM_STORAGE_REPORTED) identify(api, out, key, keyLength);
        (*api)->Release(api);
    }
    IODestroyPlugInInterface(plugin);
    return state;
}

int32_t am_storage_nvme_tagged(AMStorageNVMe *out, int32_t capacity, AMStorageCoverage *coverage,
                              const uint8_t *key, size_t keyLength) {
    if (!out || !coverage || capacity < 1 || capacity > AM_STORAGE_DEVICE_LIMIT) return 0;
    memset(coverage, 0, sizeof(*coverage));
    CFMutableDictionaryRef match = IOServiceMatching("IOService");
    if (!match) return 0;
    const void *keys[] = {CFSTR(kIOPropertyNVMeSMARTCapableKey)};
    const void *values[] = {kCFBooleanTrue};
    CFDictionaryRef props = CFDictionaryCreate(NULL, keys, values, 1,
            &kCFTypeDictionaryKeyCallBacks, &kCFTypeDictionaryValueCallBacks);
    if (!props) { CFRelease(match); return 0; }
    CFDictionarySetValue(match, CFSTR(kIOPropertyMatchKey), props);
    CFRelease(props);
    io_iterator_t iterator = IO_OBJECT_NULL;
    const IOReturn result = IOServiceGetMatchingServices(kIOMainPortDefault, match, &iterator);
    if (result != kIOReturnSuccess) {
        if (result == kIOReturnNotPermitted || result == kIOReturnNotPrivileged) coverage->denied = 1;
        return 0;
    }
    int32_t count = 0, visited = 0;
    io_service_t service;
    while ((service = IOIteratorNext(iterator))) {
        if (++visited > capacity) {
            coverage->truncated = 1;
            IOObjectRelease(service);
            break;
        }
        const int32_t state = controller(service, &out[count], key, keyLength);
        IOObjectRelease(service);
        if (state == AM_STORAGE_REPORTED) ++count;
        else if (state == AM_STORAGE_DENIED) ++coverage->denied;
        else ++coverage->unavailable;
    }
    IOObjectRelease(iterator);
    return count;
}
#elif !defined(_WIN32) && !defined(__linux__)
int32_t am_storage_nvme_tagged(AMStorageNVMe *out, int32_t capacity, AMStorageCoverage *coverage,
                              const uint8_t *key, size_t keyLength) {
    (void)out;
    (void)capacity;
    (void)key;
    (void)keyLength;
    if (coverage) memset(coverage, 0, sizeof(*coverage));
    return 0;
}
#endif
