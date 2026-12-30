#include "LabGPU.h"

#if defined(_WIN32) || defined(__linux__)
#include <stdlib.h>
// Load only the system driver's public NVML interface. No SDK, executable
// subprocess, bundled driver or network service is needed by AgentMeter.
#ifdef _WIN32
#ifndef _WIN32_WINNT
#define _WIN32_WINNT 0x0A00
#endif
#define WIN32_LEAN_AND_MEAN
#include <windows.h>
#include <cfgmgr32.h>
#include <wchar.h>
#include "ProcessOwner.h"
typedef HMODULE Driver;
// Query PnP's own state before loading NVML. No display adapter handles,
// device power requests or commands. Skip unknown and multi-GPU results.
int32_t am_lab_nvidia_active(void) {
    const WCHAR display[] = L"{4d36e968-e325-11ce-bfc1-08002be10318}";
    const WCHAR vendor[] = L"PCI\\VEN_10DE&";
    const ULONG flags = CM_GETIDLIST_FILTER_CLASS | CM_GETIDLIST_FILTER_PRESENT;
    WCHAR ids[4096] = {0};
    if (CM_Get_Device_ID_ListW(display, ids, ARRAYSIZE(ids), flags) != CR_SUCCESS ||
        ids[ARRAYSIZE(ids)-1] != 0) return 0;
    WCHAR *gpu = NULL;
    for (WCHAR *item = ids; item < ids + ARRAYSIZE(ids)-1 && *item; item += wcslen(item)+1) {
        if (_wcsnicmp(item, vendor, ARRAYSIZE(vendor)-1) != 0) continue;
        if (gpu) return 0;
        gpu = item;
    }
    DEVINST instance;
    ULONG status = 0, problem = 0, type = 0;
    CM_POWER_DATA state = {0};
    ULONG size = sizeof state;
    if (!gpu || CM_Locate_DevNodeW(&instance, gpu, CM_LOCATE_DEVNODE_NORMAL) != CR_SUCCESS ||
        CM_Get_DevNode_Status(&status, &problem, instance, 0) != CR_SUCCESS ||
        !(status & DN_STARTED) || (status & DN_HAS_PROBLEM) ||
        CM_Get_DevNode_Registry_PropertyW(instance, CM_DRP_DEVICE_POWER_DATA, &type,
                                          &state, &size, 0) != CR_SUCCESS) return 0;
    return type == REG_BINARY && size == sizeof state && state.PD_Size == sizeof state &&
           state.PD_MostRecentPowerState == PowerDeviceD0;
}
uint64_t am_lab_process_start(uint32_t pid) {
    AMProcessOwner owner;
    if (!pid || !am_process_owner(GetCurrentProcess(), &owner)) return 0;
    HANDLE process = OpenProcess(PROCESS_QUERY_LIMITED_INFORMATION, FALSE, pid);
    if (!process) return 0;
    FILETIME start, ended, kernel, user;
    DWORD exitCode = 0;
    const BOOL valid = am_process_owned_by(process, &owner)
                    && GetProcessTimes(process, &start, &ended, &kernel, &user)
                    && GetExitCodeProcess(process, &exitCode) && exitCode == STILL_ACTIVE;
    CloseHandle(process);
    if (!valid) return 0;
    return ((uint64_t)start.dwHighDateTime << 32) | start.dwLowDateTime;
}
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
typedef struct {
    unsigned int pid;
    unsigned long long bytes;
    unsigned int gpuInstance, computeInstance;
} DriverProcess;
typedef void *Device;
typedef int (*NoArgs)(void);
typedef int (*Count)(unsigned int *);
typedef int (*ByIndex)(unsigned int, Device *);
typedef int (*Utilization)(Device, DriverUtilization *);
typedef int (*Memory)(Device, DriverMemory *);
typedef int (*Temperature)(Device, int, unsigned int *);
typedef int (*Power)(Device, unsigned int *);
typedef int (*ComputeProcesses)(Device, unsigned int *, DriverProcess *);
enum { permissionDenied = 4, gpuSensor = 0 };

// NVML's v3 query uses nvmlProcessInfo_t. A driver may return an unavailable
// value on WDDM or repeat a PID for multiple instances. Neither is a known sum.
static void process_memory(ComputeProcesses query, Device device, AMLabDevice *row,
                           AMLabWorker *workers, int32_t workerCount) {
    enum { limit = 4096 };
    DriverProcess *buffer = calloc(limit, sizeof *buffer);
    if (!buffer) return;
    unsigned int count = limit;
    const int status = query(device, &count, buffer);
    if (status == permissionDenied) row->denied |= 16;
    if (status == 0 && count <= limit) {
        for (int32_t i = 0; i < workerCount; ++i) {
            int64_t memory = -1;
            int seen = 0;
            for (unsigned int j = 0; j < count; ++j) {
                if (!workers[i].pid || workers[i].pid != buffer[j].pid) continue;
                if (seen || buffer[j].bytes > INT64_MAX) {
                    memory = -1;
                    break;
                }
                seen = 1;
                memory = (int64_t)buffer[j].bytes;
            }
            workers[i].bytes[row->index] = memory;
        }
    }
    free(buffer);
}

int32_t am_lab_nvidia(AMLabDevice *rows, int32_t capacity, int32_t *reported,
                      AMLabWorker *workers, int32_t workerCount) {
    if (!rows || !reported || capacity <= 0 || capacity > AM_LAB_GPU_LIMIT ||
        workerCount < 0 || workerCount > AM_LAB_WORKER_LIMIT || (!workers && workerCount)) return -3;
    for (int32_t i = 0; i < workerCount; ++i)
        for (int32_t j = 0; j < capacity; ++j) workers[i].bytes[j] = -1;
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
    ComputeProcesses compute = SYMBOL(ComputeProcesses, "nvmlDeviceGetComputeRunningProcesses_v3");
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
            if (status == permissionDenied) row->denied = 31;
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
        if (compute && workerCount) process_memory(compute, device, row, workers, workerCount);
    }
    shutdown();
    RELEASE();
    return stored;
}
#else
int32_t am_lab_nvidia(AMLabDevice *rows, int32_t capacity, int32_t *reported,
                      AMLabWorker *workers, int32_t workerCount) {
    (void)rows;
    (void)capacity;
    (void)workers;
    (void)workerCount;
    if (reported) *reported = 0;
    return -1;
}
#endif
