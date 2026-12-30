#include "DeveloperSystem.h"
#include <stddef.h>
#include <string.h>

#if defined(_WIN32)
#ifndef _WIN32_WINNT
#define _WIN32_WINNT 0x0A00
#endif
#define WIN32_LEAN_AND_MEAN
#include <windows.h>
#include <cfgmgr32.h>
#include <initguid.h>
#include <devpkey.h>
#include <wchar.h>

static int parse_version(const WCHAR *value, AMDisplayDriver *driver) {
    int32_t numbers[4] = {0};
    for (int n = 0; n < 4; ++n) {
        int digits = 0;
        while (*value >= L'0' && *value <= L'9') {
            if (++digits > 5) return 0;
            numbers[n] = numbers[n]*10 + (int)(*value++ - L'0');
        }
        if (!digits || numbers[n] > 65535 || *value++ != (n < 3 ? L'.' : 0)) return 0;
    }
    driver->major = numbers[0];
    driver->minor = numbers[1];
    driver->patch = numbers[2];
    driver->revision = numbers[3];
    return 1;
}

// Presence only, matching the Windows servicing restart checks. No update
// service is launched and no value or product identifiers are collected.
static int registry_marker(const WCHAR *key) {
    HKEY handle = NULL;
    if (RegOpenKeyExW(HKEY_LOCAL_MACHINE,key,0,KEY_QUERY_VALUE|KEY_WOW64_64KEY,&handle)
        != ERROR_SUCCESS) return 0;
    RegCloseKey(handle);
    return 1;
}

static void windows_release(AMWindowsSystem *out) {
    out->rebootRequired = registry_marker(
        L"SOFTWARE\\Microsoft\\Windows\\CurrentVersion\\WindowsUpdate\\Auto Update\\RebootRequired")
        || registry_marker(L"SOFTWARE\\Microsoft\\Windows\\CurrentVersion\\Component Based Servicing\\RebootPending");
    HMODULE nt = GetModuleHandleW(L"ntdll.dll");
    typedef LONG (WINAPI *Version)(OSVERSIONINFOW *);
    Version version = nt ? (Version)GetProcAddress(nt,"RtlGetVersion") : NULL;
    OSVERSIONINFOW os = {0};
    os.dwOSVersionInfoSize = sizeof os;
    if (version && version(&os) == 0 && os.dwMajorVersion > 0 && os.dwMajorVersion < 100 &&
        os.dwMinorVersion < 100 && os.dwBuildNumber > 0 && os.dwBuildNumber < 100000000) {
        out->major = (int32_t)os.dwMajorVersion;
        out->minor = (int32_t)os.dwMinorVersion;
        out->build = (int32_t)os.dwBuildNumber;
    }
    HMODULE kernel = GetModuleHandleW(L"kernel32.dll");
    typedef BOOL (WINAPI *IsWow)(HANDLE,USHORT *,USHORT *);
    IsWow machine = kernel ? (IsWow)GetProcAddress(kernel,"IsWow64Process2") : NULL;
    USHORT process = 0, native = 0;
    if (machine && machine(GetCurrentProcess(),&process,&native)) {
        if (native == IMAGE_FILE_MACHINE_AMD64) out->architecture = 1;
        else if (native == IMAGE_FILE_MACHINE_ARM64) out->architecture = 2;
        else if (native == IMAGE_FILE_MACHINE_I386) out->architecture = 3;
        else if (native == IMAGE_FILE_MACHINE_ARMNT) out->architecture = 4;
    }
}
#endif

int32_t am_developer_windows(AMWindowsSystem *out, AMDisplayDriver *drivers, int32_t capacity) {
    if (!out || !drivers || capacity < 1 || capacity > 8) return 0;
    memset(out,0,sizeof *out);
#if defined(_WIN32)
    windows_release(out);
    const WCHAR display[] = L"{4d36e968-e325-11ce-bfc1-08002be10318}";
    WCHAR list[4096] = {0};
    ULONG flags = CM_GETIDLIST_FILTER_CLASS | CM_GETIDLIST_FILTER_PRESENT;
    if (CM_Get_Device_ID_ListW(display,list,ARRAYSIZE(list),flags) != CR_SUCCESS ||
        list[ARRAYSIZE(list)-1] != 0) {
        out->partial = 1;
        return 0;
    }
    int32_t count = 0;
    for (WCHAR *id = list; id < list + ARRAYSIZE(list)-1 && *id; id += wcslen(id)+1) {
        if (count == capacity) { out->partial = 1; break; }
        DEVINST node;
        if (CM_Locate_DevNodeW(&node,id,CM_LOCATE_DEVNODE_NORMAL) != CR_SUCCESS) {
            out->partial = 1;
            continue;
        }
        AMDisplayDriver row = {0};
        if (_wcsnicmp(id,L"PCI\\VEN_10DE&",13) == 0) row.vendor = 1;
        else if (_wcsnicmp(id,L"PCI\\VEN_1002&",13) == 0) row.vendor = 2;
        else if (_wcsnicmp(id,L"PCI\\VEN_8086&",13) == 0) row.vendor = 3;
        ULONG status = 0, problem = 0;
        if (CM_Get_DevNode_Status(&status,&problem,node,0) != CR_SUCCESS) out->partial = 1;
        else {
            if (status & DN_NEED_RESTART) out->displayRestart = 1;
            if (status & DN_HAS_PROBLEM) {
                if (problem > 0 && problem <= 255) row.problem = (int32_t)problem;
                else out->partial = 1;
            }
        }
        DEVPROPTYPE type = 0;
        WCHAR value[40] = {0};
        ULONG length = sizeof value;
        if (CM_Get_DevNode_PropertyW(node,&DEVPKEY_Device_DriverVersion,&type,
                                    (PBYTE)value,&length,0) == CR_SUCCESS &&
            type == DEVPROP_TYPE_STRING && length >= 2*sizeof(WCHAR) && length <= sizeof value &&
            length % sizeof(WCHAR) == 0 && !value[length/sizeof(WCHAR)-1] &&
            wcslen(value)+1 == length/sizeof(WCHAR)) {
            row.hasVersion = parse_version(value,&row);
        }
        drivers[count++] = row;
    }
    return count;
#else
    return 0;
#endif
}

#if defined(__linux__)
#include <dlfcn.h>
#endif

// This is the version query only. Never call cuInit, open a device, or
// create a context. Only fixed system driver locations are considered.
int32_t am_developer_cuda(void) {
    int version = 0;
#if defined(_WIN32)
    HMODULE library = LoadLibraryExW(L"nvcuda.dll",NULL,LOAD_LIBRARY_SEARCH_SYSTEM32);
    if (!library) return 0;
    typedef int (WINAPI *Version)(int *);
    Version query = (Version)GetProcAddress(library,"cuDriverGetVersion");
    if (!query || query(&version) != 0) version = 0;
    FreeLibrary(library);
#elif defined(__linux__)
    static const char *const paths[] = {
        "/usr/lib/x86_64-linux-gnu/libcuda.so.1",
        "/usr/lib/aarch64-linux-gnu/libcuda.so.1",
        "/usr/lib64/libcuda.so.1",
        "/usr/lib/libcuda.so.1",
        "/usr/lib/wsl/lib/libcuda.so.1"
    };
    for (size_t i = 0; i < sizeof paths / sizeof paths[0]; ++i) {
        void *library = dlopen(paths[i],RTLD_NOW | RTLD_LOCAL);
        if (!library) continue;
        typedef int (*Version)(int *);
        Version query = (Version)dlsym(library,"cuDriverGetVersion");
        if (!query || query(&version) != 0) version = 0;
        dlclose(library);
        break;
    }
#endif
    return version;
}

#if defined(__APPLE__)
#include <CoreFoundation/CoreFoundation.h>
#include <IOKit/IOKitLib.h>
#endif

int32_t am_developer_metal_plugin(void) {
#if defined(__APPLE__)
    // Read a registration, never instantiate a Metal device. This avoids
    // selecting a discrete GPU on machines with switchable graphics.
    io_iterator_t services = IO_OBJECT_NULL;
    if (IOServiceGetMatchingServices(kIOMainPortDefault,IOServiceMatching("IOAccelerator"),&services)
        != KERN_SUCCESS) return 0;
    int found = 0;
    for (int i = 0; i < 8 && !found; ++i) {
        io_object_t accelerator = IOIteratorNext(services);
        if (!accelerator) break;
        CFTypeRef item = IORegistryEntryCreateCFProperty(accelerator,CFSTR("MetalPluginName"),
                                                        kCFAllocatorDefault,0);
        if (item && CFGetTypeID(item) == CFStringGetTypeID() &&
            CFStringGetLength((CFStringRef)item) > 0) found = 1;
        if (item) CFRelease(item);
        IOObjectRelease(accelerator);
    }
    IOObjectRelease(services);
    return found;
#else
    return 0;
#endif
}

#if !defined(_WIN32)
#include <sys/resource.h>
#endif

int64_t am_developer_file_limit(void) {
#if !defined(_WIN32)
    struct rlimit limit;
    if (!getrlimit(RLIMIT_NOFILE,&limit) && limit.rlim_cur != RLIM_INFINITY &&
        limit.rlim_cur <= 1000000000) return (int64_t)limit.rlim_cur;
#endif
    return -1;
}
