// Compile the Windows drive reader against synthetic PnP and storage APIs.
// No real disk handles, discovery, hardware requests or PowerShell calls.
#ifndef _WIN32_WINNT
#define _WIN32_WINNT 0x0A00
#endif
#define WIN32_LEAN_AND_MEAN
#include <windows.h>
#include <winioctl.h>
#include <cfgmgr32.h>
#include <stdio.h>
#include <stdlib.h>
#include <wchar.h>
#include "StorageDevice.h"
#include "FleetPrivacy.h"

#define CHECK(condition) do { if (!(condition)) { \
    fprintf(stderr,"Windows storage fixture failed at %d: %s\n",__LINE__,#condition); \
    exit(1); } } while (0)

typedef enum { healthy, sata, remoteBus, inaccessible, removed, replaced,
               invalidPage, shortPage, invalidSerial, stalled } Kind;
typedef struct {
    WCHAR interfaceName[96];
    DWORD disk;
    Kind kind;
    int numbers, health;
} Device;
static Device disks[80];
static Device *current;
static int devices, opened, pageQueries, enumerated, resizeOnce, noList, delays, cancelled;
static int activeVolume;
static HANDLE blocked, resume;
static const uint8_t key[32] = {4,1,8,2};

static void reset(void) {
    memset(disks,0,sizeof disks);
    devices = opened = pageQueries = enumerated = resizeOnce = noList = delays = cancelled = 0;
    current = NULL;
}
static void add(DWORD number, Kind kind) {
    CHECK(devices < 80);
    Device *device = &disks[devices++];
    device->disk = number;
    device->kind = kind;
    CHECK(swprintf_s(device->interfaceName,96,L"\\\\?\\scsi#fixture#%d",devices) > 0);
}
static CONFIGRET list_size(PULONG size,LPGUID type,DEVINSTID_W id,ULONG flags) {
    CHECK(type && type->Data1 == 0x53f56307 && !id && flags == CM_GET_DEVICE_INTERFACE_LIST_PRESENT);
    if (noList) return CR_FAILURE;
    *size = 1;
    for (int i = 0; i < devices; ++i) *size += (ULONG)wcslen(disks[i].interfaceName)+1;
    return CR_SUCCESS;
}
static CONFIGRET list_devices(LPGUID type,DEVINSTID_W id,PWCHAR paths,ULONG length,ULONG flags) {
    ULONG size = 0;
    CHECK(list_size(&size,type,id,flags) == CR_SUCCESS && length == size);
    if (++enumerated == 1 && resizeOnce) return CR_BUFFER_SMALL;
    for (int i = 0; i < devices; ++i) {
        size_t count = wcslen(disks[i].interfaceName)+1;
        memcpy(paths,disks[i].interfaceName,count*sizeof(WCHAR));
        paths += count;
    }
    *paths = 0;
    return CR_SUCCESS;
}
static UINT system_dir(WCHAR *path,UINT capacity) {
    CHECK(capacity >= 32);
    return (UINT)swprintf_s(path,capacity,L"C:\\Windows\\System32");
}
static UINT drive_type(LPCWSTR name) {
    CHECK(!wcscmp(name,L"C:\\"));
    return DRIVE_FIXED;
}
static HANDLE open_device(LPCWSTR name,DWORD access,DWORD share,LPSECURITY_ATTRIBUTES attrs,
                          DWORD mode,DWORD flags,HANDLE model) {
    CHECK(access == 0 && share == (FILE_SHARE_READ | FILE_SHARE_WRITE));
    CHECK(!attrs && mode == OPEN_EXISTING && !flags && !model);
    current = NULL;
    activeVolume = 0;
    if (noList) {
        activeVolume = !wcscmp(name,L"\\\\.\\C:");
        CHECK(activeVolume || !wcscmp(name,L"\\\\.\\PhysicalDrive7"));
        current = &disks[0];
    } else {
        for (int i = 0; i < devices; ++i)
            if (!wcscmp(name,disks[i].interfaceName)) current = &disks[i];
    }
    CHECK(current);
    ++opened;
    if (current->kind == inaccessible) {
        SetLastError(ERROR_ACCESS_DENIED);
        return INVALID_HANDLE_VALUE;
    }
    return CreateEventW(NULL,TRUE,FALSE,NULL); // an owned test token, never a device
}
static BOOL ioctl_device(HANDLE handle,DWORD code,LPVOID input,DWORD inputSize,LPVOID output,
                         DWORD outputSize,LPDWORD length,LPOVERLAPPED async) {
    CHECK(handle && current && output && length && !async);
    if (code == IOCTL_STORAGE_GET_DEVICE_NUMBER) {
        CHECK(!input && !inputSize && outputSize == sizeof(STORAGE_DEVICE_NUMBER));
        STORAGE_DEVICE_NUMBER *number = output;
        number->DeviceType = FILE_DEVICE_DISK;
        number->DeviceNumber = current->disk;
        number->PartitionNumber = activeVolume ? 2 : 0;
        if (++current->numbers == 2 && current->kind == removed) {
            SetLastError(ERROR_DEVICE_NOT_CONNECTED);
            return FALSE;
        }
        if (current->numbers == 2 && current->kind == replaced) ++number->DeviceNumber;
        *length = sizeof *number;
        return TRUE;
    }
    CHECK(!activeVolume && code == IOCTL_STORAGE_QUERY_PROPERTY);
    CHECK(input && inputSize >= sizeof(STORAGE_PROPERTY_QUERY));
    const STORAGE_PROPERTY_QUERY *q = input;
    CHECK(q->QueryType == PropertyStandardQuery);
    if (q->PropertyId == StorageDeviceProperty) {
        CHECK(outputSize >= 256);
        STORAGE_DEVICE_DESCRIPTOR *d = output;
        d->Version = sizeof *d;
        d->Size = 256;
        d->BusType = current->kind == sata ? BusTypeSata :
            current->kind == remoteBus ? BusTypeiScsi : BusTypeNvme;
        d->SerialNumberOffset = current->kind == invalidSerial ? 300 : 128;
        CHECK(sprintf_s((char *)output+128,128,"synthetic-%lu",current->disk) > 0);
        *length = d->Size;
        return TRUE;
    }
    CHECK(q->PropertyId == StorageDeviceProtocolSpecificProperty);
    CHECK(output == input && outputSize == inputSize);
    CHECK(current->kind != sata && current->kind != remoteBus);
    STORAGE_PROTOCOL_DATA_DESCRIPTOR *data = output;
    STORAGE_PROTOCOL_SPECIFIC_DATA *request = &data->ProtocolSpecificData;
    CHECK(request->ProtocolType == ProtocolTypeNvme && request->DataType == NVMeDataTypeLogPage);
    CHECK(request->ProtocolDataRequestValue == 2 && request->ProtocolDataRequestSubValue4 == 1);
    CHECK(request->ProtocolDataOffset == sizeof *request && request->ProtocolDataLength == 512);
    CHECK(outputSize == sizeof *data + 512);
    ++pageQueries;
    ++current->health;
    if (current->kind == stalled) {
        CHECK(SetEvent(blocked));
        CHECK(WaitForSingleObject(resume,4000) == WAIT_OBJECT_0);
    }
    data->Version = sizeof *data;
    data->Size = sizeof *data;
    BYTE *page = (BYTE *)request + request->ProtocolDataOffset;
    memset(page,0,512);
    if (current->kind != invalidPage) {
        page[1] = 45;
        page[2] = 1;
        page[3] = 100;
        page[5] = (BYTE)current->disk;
        page[48] = (BYTE)(current->disk + 5);
    }
    *length = current->kind == shortPage ? outputSize - 1 : outputSize;
    return TRUE;
}
static DWORD wait_for_worker(HANDLE worker,DWORD budget) {
    CHECK(budget == 2500);
    if (delays) {
        CHECK(WaitForSingleObject(blocked,3000) == WAIT_OBJECT_0);
        return WAIT_TIMEOUT;
    }
    return WaitForSingleObject(worker,budget);
}
static BOOL cancel_request(HANDLE worker) {
    CHECK(worker && delays);
    ++cancelled;
    return TRUE;
}

#define CM_Get_Device_Interface_List_SizeW list_size
#define CM_Get_Device_Interface_ListW list_devices
#define GetSystemDirectoryW system_dir
#define GetDriveTypeW drive_type
#define CreateFileW open_device
#define DeviceIoControl ioctl_device
#define WaitForSingleObject wait_for_worker
#define CancelSynchronousIo cancel_request
#include "../SharedCore/StorageDeviceWindows.c"

int main(void) {
    AMStorageNVMe values[16] = {0};
    AMStorageCoverage coverage;
    int32_t timeout = 9;
    reset();
    add(7,healthy);
    add(7,healthy); // second interface for the same disk
    add(3,sata);
    add(4,remoteBus);
    add(9,healthy);
    resizeOnce = 1;
    CHECK(am_storage_windows_nvme(values,16,&coverage,key,32,&timeout) == 2);
    CHECK(!timeout && !coverage.denied && !coverage.unavailable && !coverage.truncated);
    CHECK(opened == 5 && enumerated == 2 && pageQueries == 2);
    CHECK(!disks[1].health && !disks[2].health && !disks[3].health);
    CHECK(values[0].percentUsed == 7 && values[0].unitsWritten.low == 12);
    CHECK(values[1].percentUsed == 9 && values[1].unitsWritten.low == 14);
    CHECK(values[0].identified && values[1].identified);
    CHECK(memcmp(values[0].localTag,values[1].localTag,32));
    BYTE tag[32];
    CHECK(am_fleet_hmac_sha256(key,32,(const uint8_t *)"synthetic-7",11,tag,32));
    CHECK(!memcmp(values[0].localTag,tag,32));

    reset();
    noList = 1;
    add(7,healthy);
    CHECK(am_storage_nvme_tagged(values,16,&coverage,key,32) == 1);
    CHECK(coverage.truncated && opened == 2 && pageQueries == 1);
    CHECK(values[0].identified && !memcmp(values[0].localTag,tag,32));

    reset();
    add(1,healthy);
    add(2,inaccessible);
    add(3,removed);
    add(4,replaced);
    add(5,invalidPage);
    add(6,shortPage);
    add(7,invalidSerial);
    CHECK(am_storage_nvme_tagged(values,16,&coverage,key,32) == 2);
    CHECK(coverage.denied == 1 && coverage.unavailable == 4 && !coverage.truncated);
    CHECK(values[0].identified && !values[1].identified && values[1].percentUsed == 7);

    reset();
    add(1,healthy); add(2,healthy);
    CHECK(am_storage_nvme(values,1,&coverage) == 1);
    CHECK(coverage.truncated && !values[0].identified && pageQueries == 1);
    reset();
    for (int i = 0; i < 66; ++i) add(i,sata);
    CHECK(am_storage_nvme(values,16,&coverage) == 0);
    CHECK(coverage.truncated && !coverage.unavailable && !coverage.denied && opened == 64);
    reset();
    const WCHAR *bad[] = {L"\\\\server\\disk",L"\\\\?\\UNC\\server\\disk",L"C:\\disk",
                          L"\\\\?\\GLOBALROOT\\Device\\Disk",L"\\\\?\\name:other"};
    for (size_t i = 0; i < sizeof bad / sizeof *bad; ++i) {
        add(1,healthy);
        CHECK(wcscpy_s(disks[i].interfaceName,96,bad[i]) == 0);
    }
    CHECK(am_storage_nvme(values,16,&coverage) == 0);
    CHECK(coverage.unavailable == 5 && !opened && !pageQueries);

    reset();
    add(2,healthy);
    add(3,stalled);
    blocked = CreateEventW(NULL,TRUE,FALSE,NULL);
    resume = CreateEventW(NULL,TRUE,FALSE,NULL);
    CHECK(blocked && resume);
    delays = 1;
    CHECK(am_storage_windows_nvme(values,16,&coverage,key,32,&timeout) == 1);
    CHECK(timeout && coverage.truncated && cancelled == 1 && values[0].percentUsed == 2);
    CHECK(am_storage_nvme(values,16,&coverage) == 0 && coverage.truncated && opened == 2);
    values[1].percentUsed = 55;
    CHECK(SetEvent(resume));
    for (int i = 0; i < 100 && InterlockedCompareExchange(&probeActive,0,0); ++i) Sleep(10);
    CHECK(!InterlockedCompareExchange(&probeActive,0,0) && values[1].percentUsed == 55);
    CloseHandle(blocked);
    CloseHandle(resume);
    puts("PASS - Windows synthetic NVMe inventory, deduplication, identity, removal and timeout");
    return 0;
}
