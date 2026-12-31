#if defined(_WIN32) || defined(AM_SYSTEM_POWER_FIXTURE)
#include "PowerSensor.h"
#include <stddef.h>
#include <string.h>

// Public Power Meter Interface v1, documented in the Windows Driver Kit
// (km/pmi.h). The regular Windows SDK provides FILE_DEVICE_PMI but does
// not ship that header. Only the read operations and numeric fields used
// here are represented. See docs/power-windows-meter.md for the ABI sources.
enum {
    pmiCapabilities=0, pmiConfiguration=1, pmiMeasurement=3,
    pmiReported=0, pmiHardware=1, pmiAverage=0,
    pmiInput=0, pmiOutput=1, pmiMilliwatts=0,
    pmiMeasures=1, pmiDischargeOnly=0x100,
    pmiMaxIntervalMs=95000, pmiMaxMilliwatts=250000000,
    pmiMaxInterfaces=8, pmiMaxList=8192, pmiTimeBudgetMs=100
};
typedef struct {
    uint32_t version, size, kind;
    union {
        struct {
            uint32_t flags, units, direction, accuracy, period, minimum, maximum;
        } reported;
        struct { uint32_t count; uint16_t first; } hardware;
        // The rest of the v1 capability block includes private asset
        // strings. Never interpret, log, cache or export those bytes.
        unsigned char opaque[140];
    } value;
} MeterCapabilities;
typedef struct {
    uint32_t version;
    uint16_t size, padding;
    uint32_t kind, average, unused;
} MeterConfiguration;
typedef struct { uint32_t version, milliwatts; } MeterMeasurement;
_Static_assert(sizeof(MeterCapabilities)==152 && offsetof(MeterCapabilities,value)==12,"PMI capabilities");
_Static_assert(sizeof(MeterConfiguration)==20 && offsetof(MeterConfiguration,average)==12,"PMI configuration");
_Static_assert(sizeof(MeterMeasurement)==8,"PMI measurement");

typedef uint32_t (*MeterRead)(void *,unsigned,const void *,uint32_t,void *,uint32_t);
typedef enum { meterUnknown, meterExcluded, meterSystem } MeterScope;

static uint32_t meter_wait(uint64_t start,uint64_t now) {
    const uint64_t elapsed=now-start;
    return elapsed<pmiTimeBudgetMs ? pmiTimeBudgetMs-(uint32_t)elapsed : 0;
}

static MeterScope meter_domain(void *device,MeterRead read) {
    MeterCapabilities request={0};
    request.version=1;
    request.size=sizeof(request);
    request.kind=pmiHardware;
    // A returned copy of the input buffer must never qualify as a
    // systemwide meter. Require an explicit zero count and an empty list.
    request.value.hardware.count=UINT32_MAX;
    request.value.hardware.first=UINT16_MAX;
    union { MeterCapabilities info; unsigned char room[4096]; } data={0};
    const MeterCapabilities *reply=&data.info;
    uint32_t got=read(device,pmiCapabilities,&request,sizeof(request),&data,sizeof(data));
    if (got>sizeof(data) || got<20 || reply->size<20 || reply->size>got ||
        reply->version!=1 || reply->kind!=pmiHardware) return meterUnknown;
    const uint32_t count=reply->value.hardware.count;
    const uint16_t first=reply->value.hardware.first;
    if (count || first) {
        // Never read the consumption or even the capability details of a
        // meter with named devices. Malformed scope blocks selection.
        return count && count<=(reply->size-16)/2 && first && first!=UINT16_MAX
            ? meterExcluded : meterUnknown;
    }

    return meterSystem;
}

static MeterScope inspect_meter(void *device,MeterRead read,uint32_t *average) {
    *average=0;
    const MeterScope domain=meter_domain(device,read);
    if (domain!=meterSystem) return domain;
    MeterCapabilities request={0};
    request.version=1;
    request.size=sizeof(request);
    request.kind=pmiReported;
    memset(request.value.opaque,0xff,sizeof(request.value.opaque));
    union { MeterCapabilities info; unsigned char room[4096]; } data={0};
    const MeterCapabilities *reply=&data.info;
    uint32_t got=read(device,pmiCapabilities,&request,sizeof(request),&data,sizeof(data));
    if (got>sizeof(data) || got<sizeof(request) || reply->size<sizeof(request) || reply->size>got ||
        reply->version!=1 || reply->kind!=pmiReported) return meterUnknown;
    const uint32_t flags=reply->value.reported.flags;
    const uint32_t direction=reply->value.reported.direction;
    if (flags==UINT32_MAX || direction>pmiOutput) return meterUnknown;
    if (!(flags&pmiMeasures) || (flags&pmiDischargeOnly) || direction!=pmiInput) return meterExcluded;
    const uint32_t period=reply->value.reported.period;
    const uint32_t lower=reply->value.reported.minimum,upper=reply->value.reported.maximum;
    if (reply->value.reported.units!=pmiMilliwatts || !period || period>pmiMaxIntervalMs ||
        lower>upper || !upper || lower>pmiMaxIntervalMs) return meterUnknown;

    // Fixed-window hardware need not implement adjustable averaging.
    uint32_t interval=lower;
    if (lower!=upper) {
        const MeterConfiguration query={1,sizeof(MeterConfiguration),0,pmiAverage,UINT32_MAX,0};
        MeterConfiguration config={0};
        got=read(device,pmiConfiguration,&query,sizeof(query),&config,sizeof(config));
        if (got!=sizeof(config) || config.version!=1 || config.size!=sizeof(config) ||
            config.kind!=pmiAverage) return meterUnknown;
        interval=config.average;
    }
    if (!interval || interval<lower || interval>upper || interval>pmiMaxIntervalMs) return meterUnknown;
    *average=interval;
    return meterSystem;
}

// Select once, before asking any meter for power. Two system inputs can
// overlap. No names, summed components or ordinal preferences decide scope.
static double system_input(void **devices,size_t count,MeterRead read,uint32_t *averaging_ms) {
    *averaging_ms=0;
    if (!count || count>pmiMaxInterfaces) return -1;
    void *selected=NULL;
    uint32_t duration=0;
    for (size_t i=0;i<count;i++) {
        uint32_t ms;
        if (!devices[i]) return -1;
        const MeterScope scope=inspect_meter(devices[i],read,&ms);
        if (scope==meterUnknown) return -1;
        if (scope==meterExcluded) continue;
        if (selected) return -1;
        selected=devices[i];
        duration=ms;
    }
    if (!selected) return -1;
    MeterMeasurement measurement={0};
    const uint32_t got=read(selected,pmiMeasurement,NULL,0,&measurement,sizeof(measurement));
    if (got!=sizeof(measurement) || measurement.version!=1 ||
        !measurement.milliwatts || measurement.milliwatts>pmiMaxMilliwatts ||
        meter_domain(selected,read)!=meterSystem) return -1;
    *averaging_ms=duration;
    return (double)measurement.milliwatts/1000.0;
}
#endif

#if defined(_WIN32) && !defined(AM_SYSTEM_POWER_FIXTURE)
#ifndef _WIN32_WINNT
#define _WIN32_WINNT 0x0A00
#endif
#define WIN32_LEAN_AND_MEAN
#include <windows.h>
#include <cfgmgr32.h>
#include <winioctl.h>
#include <wchar.h>

typedef struct {
    LONG references,stop;
    ULONGLONG start;
    HMODULE library;
    double watts;
    uint32_t average;
} MeterTask;
typedef struct { MeterTask *task; HANDLE file; } MeterDevice;
static LONG meterActive;
// Access only while holding the non-queuing meterActive slot. Retain no
// measurements, device identities or permission failures between calls.
static ULONGLONG absentUntil;

static DWORD remaining(MeterTask *task) {
    if (InterlockedCompareExchange(&task->stop,0,0)) return 0;
    return meter_wait(task->start,GetTickCount64());
}

static uint32_t native_read(void *context,unsigned function,const void *input,uint32_t inputSize,
                            void *output,uint32_t capacity) {
    MeterDevice *device=(MeterDevice *)context;
    if (!remaining(device->task) ||
        (function!=pmiCapabilities && function!=pmiConfiguration && function!=pmiMeasurement)) return 0;
    const DWORD code=CTL_CODE(FILE_DEVICE_PMI,function,METHOD_BUFFERED,FILE_READ_ACCESS);
    DWORD bytes=0;
    const BOOL ok=DeviceIoControl(device->file,code,(void *)input,inputSize,output,capacity,&bytes,NULL);
    if (function==pmiCapabilities) {
        // A v1 reply may include device names and serial numbers after the
        // numeric fields. Discard them even when the driver signals failure.
        const bool domain=((const MeterCapabilities *)input)->kind==pmiHardware;
        const size_t keep=domain ? 18 : 40;
        if (capacity>keep) SecureZeroMemory((BYTE *)output+keep,capacity-keep);
        if (domain && capacity>=keep) {
            uint16_t *first=&((MeterCapabilities *)output)->value.hardware.first;
            if (*first && *first!=UINT16_MAX) *first=1;
        }
    }
    return ok && remaining(device->task) ? bytes : 0;
}

static double read_present_meters(MeterTask *task) {
    // GUID_DEVICE_POWER_METER, Microsoft WDK pmi.h. No PnP scan outside
    // this local device class, no registry or inputs from Fleet.
    GUID meter={0xe849804e,0xc719,0x43d8,{0xac,0x88,0x96,0xb8,0x94,0xc1,0x91,0xe2}};
    const ULONG present=CM_GET_DEVICE_INTERFACE_LIST_PRESENT;
    ULONG length=0;
    if (!remaining(task) || CM_Get_Device_Interface_List_SizeW(&length,&meter,NULL,present)!=CR_SUCCESS ||
        !length || length>pmiMaxList || !remaining(task)) return -1;
    if (length==1) {
        absentUntil=GetTickCount64()+60000;
        return -1;
    }
    WCHAR paths[pmiMaxList]={0};
    MeterDevice meters[pmiMaxInterfaces];
    void *devices[pmiMaxInterfaces];
    size_t count=0;
    double watts=-1;
    if (CM_Get_Device_Interface_ListW(&meter,NULL,paths,length,present)!=CR_SUCCESS) goto done;
    size_t offset=0;
    while (offset<length && paths[offset]) {
        const WCHAR *path=paths+offset;
        const size_t n=wcsnlen(path,length-offset);
        if (n<=4 || n>1024 || n>=length-offset || wcsncmp(path,L"\\\\?\\",4) ||
            wcspbrk(path+4,L"\\/:*?\"<>|") || count==pmiMaxInterfaces || !remaining(task)) goto done;
        HANDLE handle=CreateFileW(path,GENERIC_READ,FILE_SHARE_READ|FILE_SHARE_WRITE,
                                  NULL,OPEN_EXISTING,0,NULL);
        if (handle==INVALID_HANDLE_VALUE) goto done;
        meters[count].file=handle;
        meters[count].task=task;
        devices[count]=&meters[count];
        ++count;
        offset+=n+1;
    }
    if (offset<length && remaining(task))
        watts=system_input(devices,count,native_read,&task->average);
done:
    for (size_t i=0;i<count;++i) CloseHandle(meters[i].file);
    SecureZeroMemory(paths,sizeof(paths));
    return watts;
}

static void release_task(MeterTask *task) {
    if (!InterlockedDecrement(&task->references)) HeapFree(GetProcessHeap(),0,task);
}

static DWORD WINAPI meter_worker(void *context) {
    MeterTask *task=(MeterTask *)context;
    HMODULE library=task->library;
    task->watts=read_present_meters(task);
    release_task(task);
    InterlockedExchange(&meterActive,0);
    if (library) FreeLibraryAndExitThread(library,0);
    return 0;
}

double am_windows_system_watts(uint32_t *averaging_ms) {
    if (averaging_ms) *averaging_ms=0;
    const ULONGLONG start=GetTickCount64();
    if (InterlockedCompareExchange(&meterActive,1,0)) return -1;
    if (start<absentUntil) {
        InterlockedExchange(&meterActive,0);
        return -1;
    }
    MeterTask *task=(MeterTask *)HeapAlloc(GetProcessHeap(),HEAP_ZERO_MEMORY,sizeof(*task));
    HANDLE thread=NULL;
    if (task) {
        task->references=2;
        task->start=start;
        task->watts=-1;
        // Keep a dynamically loaded engine mapped until a late read exits.
        const LPCWSTR address=(LPCWSTR)(const void *)&meterActive;
        const DWORD fromAddress=GET_MODULE_HANDLE_EX_FLAG_FROM_ADDRESS;
        HMODULE owner=NULL;
        if (GetModuleHandleExW(fromAddress|GET_MODULE_HANDLE_EX_FLAG_UNCHANGED_REFCOUNT,address,&owner) &&
            (owner==GetModuleHandleW(NULL) || GetModuleHandleExW(fromAddress,address,&task->library)) &&
            remaining(task))
            thread=CreateThread(NULL,0,meter_worker,task,0,NULL);
    }
    if (!thread) {
        if (task) {
            if (task->library) FreeLibrary(task->library);
            HeapFree(GetProcessHeap(),0,task);
        }
        InterlockedExchange(&meterActive,0);
        return -1;
    }
    double watts=-1;
    const DWORD wait=WaitForSingleObject(thread,remaining(task));
    if (wait!=WAIT_OBJECT_0) {
        // Some drivers finish after cancellation. The worker retains its
        // own buffers and handles, and blocks new attempts until it exits.
        InterlockedExchange(&task->stop,1);
        CancelSynchronousIo(thread);
    } else if (remaining(task) && task->watts>0) {
        watts=task->watts;
        if (averaging_ms) *averaging_ms=task->average;
    }
    CloseHandle(thread);
    release_task(task);
    return watts;
}
#endif
