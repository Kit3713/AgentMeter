#include "LabGPU.h"

#if defined(_WIN32) || defined(__linux__)
// Load only the system driver's public NVML interface. No SDK, executable
// subprocess, bundled driver or network service is needed by AgentMeter.
#ifdef _WIN32
#define WIN32_LEAN_AND_MEAN
#include <windows.h>
typedef HMODULE Driver;
static Driver open_driver(void) {
    return LoadLibraryExW(L"nvml.dll", NULL, LOAD_LIBRARY_SEARCH_SYSTEM32);
}
#define SYMBOL(type,name) ((type)GetProcAddress(library, name))
#define RELEASE() FreeLibrary(library)
#else
#include <dlfcn.h>
#include <stddef.h>
typedef void *Driver;
static Driver open_driver(void) {
    static const char *const paths[] = {
        "/usr/lib/x86_64-linux-gnu/libnvidia-ml.so.1",
        "/usr/lib/aarch64-linux-gnu/libnvidia-ml.so.1",
        "/usr/lib64/libnvidia-ml.so.1",
        "/usr/lib/libnvidia-ml.so.1",
        "/usr/lib/wsl/lib/libnvidia-ml.so.1"
    };
    for (size_t i = 0; i < sizeof paths / sizeof paths[0]; ++i) {
        Driver handle = dlopen(paths[i], RTLD_NOW | RTLD_LOCAL);
        if (handle) return handle;
    }
    return NULL;
}
#define SYMBOL(type,name) ((type)dlsym(library, name))
#define RELEASE() dlclose(library)
#endif

// Layouts of the unversioned nvmlDeviceGetMemoryInfo and
// nvmlDeviceGetUtilizationRates output records. Do not pass them to _v2.
typedef struct { unsigned long long total, available, used; } DriverMemory;
typedef struct { unsigned int busy, memory; } DriverUtilization;
typedef void *Device;
typedef int (*NoArgs)(void);
typedef int (*Count)(unsigned int *);
typedef int (*ByIndex)(unsigned int, Device *);
typedef int (*Utilization)(Device, DriverUtilization *);
typedef int (*Memory)(Device, DriverMemory *);
typedef int (*Temperature)(Device, int, unsigned int *);
typedef int (*Power)(Device, unsigned int *);
enum { permissionDenied = 4, gpuSensor = 0 };

int32_t am_lab_nvidia(AMLabDevice *rows, int32_t capacity, int32_t *reported) {
    if (!rows || !reported || capacity <= 0) return -3;
    *reported = 0;
    Driver library = open_driver();
    if (!library) return -1;
    NoArgs initialize = SYMBOL(NoArgs, "nvmlInit_v2");
    NoArgs shutdown = SYMBOL(NoArgs, "nvmlShutdown");
    Count count = SYMBOL(Count, "nvmlDeviceGetCount_v2");
    ByIndex byIndex = SYMBOL(ByIndex, "nvmlDeviceGetHandleByIndex_v2");
    Utilization utilization = SYMBOL(Utilization, "nvmlDeviceGetUtilizationRates");
    Memory memory = SYMBOL(Memory, "nvmlDeviceGetMemoryInfo");
    Temperature temperature = SYMBOL(Temperature, "nvmlDeviceGetTemperature");
    Power power = SYMBOL(Power, "nvmlDeviceGetPowerUsage");
    if (!initialize || !shutdown || !count || !byIndex) {
        RELEASE();
        return -3;
    }
    int status = initialize();
    if (status) {
        RELEASE();
        return status == permissionDenied ? -2 : -3;
    }
    unsigned int devices = 0;
    status = count(&devices);
    if (status || devices > INT32_MAX) {
        shutdown();
        RELEASE();
        return status == permissionDenied ? -2 : -3;
    }
    *reported = (int32_t)devices;
    int32_t stored = 0;
    for (; stored < *reported && stored < capacity; ++stored) {
        AMLabDevice *row = &rows[stored];
        row->index = stored;
        row->totalBytes = row->usedBytes = -1;
        row->busyPercent = row->temperatureC = row->powerMilliwatts = -1;
        row->denied = 0;
        Device device = NULL;
        status = byIndex((unsigned int)stored, &device);
        if (status || !device) {
            if (status == permissionDenied) row->denied = 15;
            continue;
        }
        DriverUtilization u;
        if (utilization) {
            status = utilization(device, &u);
            if (!status && u.busy <= 100) row->busyPercent = (int32_t)u.busy;
            if (status == permissionDenied) row->denied |= 1;
        }
        DriverMemory m;
        if (memory) {
            status = memory(device, &m);
            if (!status && m.total > 0 && m.total <= INT64_MAX && m.used <= m.total) {
                row->totalBytes = (int64_t)m.total;
                row->usedBytes = (int64_t)m.used;
            }
            if (status == permissionDenied) row->denied |= 2;
        }
        unsigned int v;
        if (temperature) {
            status = temperature(device, gpuSensor, &v);
            if (!status && v <= 250) row->temperatureC = (int32_t)v;
            if (status == permissionDenied) row->denied |= 4;
        }
        if (power) {
            status = power(device, &v);
            if (!status && v <= INT32_MAX) row->powerMilliwatts = (int32_t)v;
            if (status == permissionDenied) row->denied |= 8;
        }
    }
    shutdown();
    RELEASE();
    return stored;
}
#else
int32_t am_lab_nvidia(AMLabDevice *rows, int32_t capacity, int32_t *reported) {
    (void)rows;
    (void)capacity;
    if (reported) *reported = 0;
    return -1;
}
#endif
