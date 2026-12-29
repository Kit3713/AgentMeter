#ifdef _WIN32
#ifndef _WIN32_WINNT
#define _WIN32_WINNT 0x0A00
#endif
#define WIN32_LEAN_AND_MEAN
#include <windows.h>
#include <winioctl.h>
#include <wchar.h>
#include <string.h>
#include "StorageDevice.h"
#include "FleetPrivacy.h"

static int failure(void) {
    return GetLastError() == ERROR_ACCESS_DENIED ? AM_STORAGE_DENIED : AM_STORAGE_UNAVAILABLE;
}

static int system_root(WCHAR *root) {
    WCHAR directory[MAX_PATH];
    UINT n = GetSystemDirectoryW(directory, MAX_PATH);
    if (n < 3 || n >= MAX_PATH || directory[1] != L':' || directory[2] != L'\\') return 0;
    memcpy(root, directory, 3 * sizeof(WCHAR));
    root[3] = 0;
    return GetDriveTypeW(root) == DRIVE_FIXED;
}

// Reject UNC paths, device namespaces, alternate streams and mapped network
// drives. Foundation may represent drive-letter paths with a leading slash.
static int local_path(const char *source, WCHAR *path, int size) {
    if (!source || !path) return 0;
    if (*source == '/') ++source;
    int n = MultiByteToWideChar(CP_UTF8, MB_ERR_INVALID_CHARS, source, -1, path, size);
    if (n < 4 || !((path[0] >= L'A' && path[0] <= L'Z') || (path[0] >= L'a' && path[0] <= L'z')) ||
        path[1] != L':' || wcschr(path+2,L':')) return 0;
    for (int i = 2; i < n; ++i) if (path[i] == L'/') path[i] = L'\\';
    if (path[2] != L'\\') return 0;
    WCHAR root[4] = {path[0],L':',L'\\',0};
    return GetDriveTypeW(root) == DRIVE_FIXED;
}

typedef HRESULT (WINAPI *SpaceInfo)(LPCWSTR, DISK_SPACE_INFORMATION *);
int32_t am_storage_volume(const char *directory, AMStorageVolume *out) {
    WCHAR system[4], path[32768], volume[MAX_PATH];
    if (!out || !system_root(system)) return AM_STORAGE_UNAVAILABLE;
    if (directory) {
        if (!local_path(directory,path,32768)) return AM_STORAGE_UNAVAILABLE;
        for (;;) {
            DWORD attrs = GetFileAttributesW(path);
            if (attrs != INVALID_FILE_ATTRIBUTES) {
                if (!(attrs & FILE_ATTRIBUTE_DIRECTORY)) return AM_STORAGE_UNAVAILABLE;
                break;
            }
            DWORD error = GetLastError();
            if (error != ERROR_PATH_NOT_FOUND && error != ERROR_FILE_NOT_FOUND) return failure();
            WCHAR *last = wcsrchr(path,L'\\');
            if (!last || !path[3]) return AM_STORAGE_UNAVAILABLE;
            if (last == path+2) path[3] = 0;
            else *last = 0;
        }
        if (!GetVolumePathNameW(path,volume,MAX_PATH)) return failure();
        if (GetDriveTypeW(volume) != DRIVE_FIXED) return AM_STORAGE_UNAVAILABLE;
    } else memcpy(volume,system,sizeof system);
    memset(out,0,sizeof *out);
    out->sameAsSystem = _wcsicmp(system,volume) == 0;
    // This entry point became available with Windows 10 build 17763.
    HMODULE kernel = GetModuleHandleW(L"kernel32.dll");
    FARPROC address = kernel ? GetProcAddress(kernel,"GetDiskSpaceInformationW") : NULL;
    SpaceInfo space = NULL;
    memcpy(&space,&address,sizeof space);
    DISK_SPACE_INFORMATION info = {0};
    if (space && space(volume,&info) == S_OK) {
        uint64_t unit = (uint64_t)info.BytesPerSector * info.SectorsPerAllocationUnit;
        if (!unit || !info.ActualTotalAllocationUnits || info.ActualTotalAllocationUnits > INT64_MAX/unit ||
            info.ActualAvailableAllocationUnits > info.ActualTotalAllocationUnits ||
            info.CallerAvailableAllocationUnits > info.ActualAvailableAllocationUnits) return AM_STORAGE_UNAVAILABLE;
        out->totalBytes = (int64_t)(info.ActualTotalAllocationUnits * unit);
        out->freeBytes = (int64_t)(info.ActualAvailableAllocationUnits * unit);
        out->availableBytes = (int64_t)(info.CallerAvailableAllocationUnits * unit);
    } else {
        ULARGE_INTEGER available, total, freeBytes;
        if (!GetDiskFreeSpaceExW(volume,&available,&total,&freeBytes)) return failure();
        if (!total.QuadPart || total.QuadPart > INT64_MAX || freeBytes.QuadPart > INT64_MAX ||
            available.QuadPart > freeBytes.QuadPart || available.QuadPart > total.QuadPart) return 0;
        out->totalBytes = (int64_t)total.QuadPart;
        out->freeBytes = (int64_t)freeBytes.QuadPart;
        out->availableBytes = (int64_t)available.QuadPart;
        out->callerBasis = 1;
    }
    return AM_STORAGE_REPORTED;
}

int32_t am_storage_read_json(const char *source, uint8_t *buffer, int32_t limit) {
    WCHAR path[32768];
    if (!buffer || limit <= 0 || !local_path(source,path,32768)) return 0;
    DWORD attrs = GetFileAttributesW(path);
    DWORD excluded = FILE_ATTRIBUTE_REPARSE_POINT | FILE_ATTRIBUTE_DIRECTORY |
                     FILE_ATTRIBUTE_DEVICE | FILE_ATTRIBUTE_OFFLINE;
    if (attrs == INVALID_FILE_ATTRIBUTES || (attrs & excluded)) return 0;
    HANDLE file = CreateFileW(path,GENERIC_READ,FILE_SHARE_READ,NULL,OPEN_EXISTING,
                              FILE_FLAG_OPEN_REPARSE_POINT | FILE_FLAG_SEQUENTIAL_SCAN,NULL);
    if (file == INVALID_HANDLE_VALUE) return failure();
    BY_HANDLE_FILE_INFORMATION info;
    DWORD size = 0;
    if (GetFileType(file) == FILE_TYPE_DISK && GetFileInformationByHandle(file,&info) &&
        !(info.dwFileAttributes & excluded) && !info.nFileSizeHigh &&
        info.nFileSizeLow > 0 && info.nFileSizeLow <= (DWORD)limit &&
        ReadFile(file,buffer,info.nFileSizeLow,&size,NULL) && size == info.nFileSizeLow) {
        CloseHandle(file);
        return (int32_t)size;
    }
    CloseHandle(file);
    return 0;
}

// Windows permits metadata-only handles (desired access 0). Neither the volume
// nor the physical drive is opened with permission to read or write sectors.
static HANDLE system_device(void) {
    WCHAR root[4], path[64];
    if (!system_root(root)) return INVALID_HANDLE_VALUE;
    if (swprintf_s(path,64,L"\\\\.\\%c:",root[0]) < 0) return INVALID_HANDLE_VALUE;
    const DWORD share = FILE_SHARE_READ | FILE_SHARE_WRITE;
    HANDLE volume = CreateFileW(path,0,share,NULL,OPEN_EXISTING,0,NULL);
    if (volume == INVALID_HANDLE_VALUE) return volume;
    STORAGE_DEVICE_NUMBER number = {0};
    DWORD length = 0;
    BOOL ok = DeviceIoControl(volume,IOCTL_STORAGE_GET_DEVICE_NUMBER,NULL,0,
                              &number,sizeof number,&length,NULL);
    DWORD error = GetLastError();
    CloseHandle(volume);
    if (!ok || length < sizeof number || number.DeviceType != FILE_DEVICE_DISK ||
        number.DeviceNumber == MAXDWORD) {
        SetLastError(ok ? ERROR_NOT_SUPPORTED : error);
        return INVALID_HANDLE_VALUE;
    }
    if (swprintf_s(path,64,L"\\\\.\\PhysicalDrive%lu",number.DeviceNumber) < 0) return INVALID_HANDLE_VALUE;
    return CreateFileW(path,0,share,NULL,OPEN_EXISTING,0,NULL);
}

static int read_nvme(HANDLE device, AMStorageNVMe *out, const uint8_t *key, size_t length) {
    STORAGE_PROPERTY_QUERY property = {0};
    property.PropertyId = StorageDeviceProperty;
    property.QueryType = PropertyStandardQuery;
    union { STORAGE_DEVICE_DESCRIPTOR descriptor; BYTE bytes[4096]; } identity = {0};
    DWORD returned = 0;
    if (!DeviceIoControl(device,IOCTL_STORAGE_QUERY_PROPERTY,&property,sizeof property,
                         identity.bytes,sizeof identity.bytes,&returned,NULL)) return failure();
    if (returned < sizeof(STORAGE_DEVICE_DESCRIPTOR) || returned > sizeof identity.bytes ||
        identity.descriptor.BusType != BusTypeNvme) return 0;
    DWORD offset = identity.descriptor.SerialNumberOffset;
    DWORD bound = returned;
    union {
        STORAGE_PROPERTY_QUERY query;
        STORAGE_PROTOCOL_DATA_DESCRIPTOR result;
        BYTE bytes[sizeof(STORAGE_PROTOCOL_DATA_DESCRIPTOR) + 512];
    } buffer = {0};
    buffer.query.PropertyId = StorageDeviceProtocolSpecificProperty;
    buffer.query.QueryType = PropertyStandardQuery;
    STORAGE_PROTOCOL_SPECIFIC_DATA *request = &buffer.result.ProtocolSpecificData;
    request->ProtocolType = ProtocolTypeNvme;
    request->DataType = NVMeDataTypeLogPage;
    request->ProtocolDataRequestValue = 2; // SMART / health information
    request->ProtocolDataRequestSubValue4 = 1; // Retain asynchronous events
    request->ProtocolDataOffset = sizeof *request;
    request->ProtocolDataLength = 512;
    if (!DeviceIoControl(device,IOCTL_STORAGE_QUERY_PROPERTY,buffer.bytes,sizeof buffer.bytes,
                         buffer.bytes,sizeof buffer.bytes,&returned,NULL)) return failure();
    if (returned < sizeof buffer.result || returned > sizeof buffer.bytes ||
        buffer.result.Version != sizeof buffer.result || buffer.result.Size != sizeof buffer.result ||
        request->ProtocolType != ProtocolTypeNvme || request->DataType != NVMeDataTypeLogPage ||
        request->ProtocolDataOffset < sizeof *request || request->ProtocolDataLength != 512) return 0;
    size_t available = returned - offsetof(STORAGE_PROTOCOL_DATA_DESCRIPTOR,ProtocolSpecificData);
    if (request->ProtocolDataOffset > available || available - request->ProtocolDataOffset < 512) return 0;
    const BYTE *page = (const BYTE *)request + request->ProtocolDataOffset;
    if (!am_storage_decode_nvme(page,512,out)) return 0;
    if (key && length == 32 && offset >= offsetof(STORAGE_DEVICE_DESCRIPTOR,RawDeviceProperties) && offset < bound) {
        const BYTE *serial = identity.bytes + offset;
        const BYTE *end = memchr(serial,0,bound-offset);
        if (end && end - serial >= 6 && end - serial <= 128 &&
            strspn((const char *)serial," 0Ff-.") < (size_t)(end - serial) &&
            _stricmp((const char *)serial,"unknown") != 0) {
            out->identified = am_fleet_hmac_sha256(key,length,serial,(size_t)(end-serial),
                                                    out->localTag,sizeof out->localTag);
        }
    }
    return AM_STORAGE_REPORTED;
}

int32_t am_storage_nvme_tagged(AMStorageNVMe *out, int32_t capacity, AMStorageCoverage *coverage,
                              const uint8_t *key, size_t keyLength) {
    if (!out || !coverage || capacity < 1 || capacity > AM_STORAGE_DEVICE_LIMIT) return 0;
    memset(coverage,0,sizeof *coverage);
    HANDLE device = system_device();
    int status = device == INVALID_HANDLE_VALUE ? failure() : read_nvme(device,out,key,keyLength);
    if (device != INVALID_HANDLE_VALUE) CloseHandle(device);
    if (status == AM_STORAGE_DENIED) coverage->denied = 1;
    if (status == AM_STORAGE_UNAVAILABLE) coverage->unavailable = 1;
    return status == AM_STORAGE_REPORTED ? 1 : 0;
}

// Only called by a user-requested refresh when the native NVMe query fails.
// Fixed System32 binary and system modules. The child receives no user input,
// reads no profile and emits only the five listed numeric counters.
int32_t am_storage_reliability(uint8_t *bytes, int32_t capacity) {
    if (!bytes || capacity < 1 || capacity > 16384) return 0;
    WCHAR system[MAX_PATH], application[MAX_PATH];
    UINT n = GetSystemDirectoryW(system, MAX_PATH);
    if (!n || n >= MAX_PATH ||
        swprintf_s(application,MAX_PATH,L"%ls\\WindowsPowerShell\\v1.0\\powershell.exe",system) < 0) return 0;
    WCHAR command[] =
        L"powershell.exe -NoLogo -NoProfile -NonInteractive -Command \""
        L"$ErrorActionPreference='Stop';$ProgressPreference='SilentlyContinue';"
        L"$WarningPreference='SilentlyContinue';$env:PSModulePath=$PSHOME+'\\Modules';"
        L"Import-Module ($PSHOME+'\\Modules\\Storage\\Storage.psd1');"
        L"$rows=@(Storage\\Get-PhysicalDisk | Where-Object { $_.MediaType -eq 'SSD' -or $_.BusType -eq 'NVMe' } | "
        L"Select-Object -First 16 | Storage\\Get-StorageReliabilityCounter -ErrorAction SilentlyContinue | "
        L"Select-Object Wear,Temperature,PowerOnHours,ReadErrorsUncorrected,WriteErrorsUncorrected);"
        L"ConvertTo-Json -InputObject $rows -Compress\"";
    SECURITY_ATTRIBUTES security = {sizeof security,NULL,TRUE};
    HANDLE reader = NULL, writer = NULL, discard = INVALID_HANDLE_VALUE, job = NULL;
    STARTUPINFOEXW info = {0};
    PROCESS_INFORMATION process = {0};
    JOBOBJECT_EXTENDED_LIMIT_INFORMATION limits = {0};
    SIZE_T attributesSize = 0;
    int initialized = 0;
    int32_t result = 0;
    if (!CreatePipe(&reader,&writer,&security,16384) ||
        !SetHandleInformation(reader,HANDLE_FLAG_INHERIT,0)) goto cleanup;
    discard = CreateFileW(L"NUL",GENERIC_READ|GENERIC_WRITE,FILE_SHARE_READ|FILE_SHARE_WRITE,
                          &security,OPEN_EXISTING,0,NULL);
    if (discard == INVALID_HANDLE_VALUE) goto cleanup;
    HANDLE allowed[2] = {writer,discard};
    InitializeProcThreadAttributeList(NULL,1,0,&attributesSize);
    if (!attributesSize) goto cleanup;
    info.lpAttributeList = HeapAlloc(GetProcessHeap(),0,attributesSize);
    if (!info.lpAttributeList || !InitializeProcThreadAttributeList(info.lpAttributeList,1,0,&attributesSize))
        goto cleanup;
    initialized = 1;
    if (!UpdateProcThreadAttribute(info.lpAttributeList,0,PROC_THREAD_ATTRIBUTE_HANDLE_LIST,
                                   allowed,sizeof allowed,NULL,NULL)) goto cleanup;
    info.StartupInfo.cb = sizeof info;
    info.StartupInfo.dwFlags = STARTF_USESTDHANDLES;
    info.StartupInfo.hStdInput = discard;
    info.StartupInfo.hStdError = discard;
    info.StartupInfo.hStdOutput = writer;
    job = CreateJobObjectW(NULL,NULL);
    limits.BasicLimitInformation.LimitFlags = JOB_OBJECT_LIMIT_KILL_ON_JOB_CLOSE;
    if (!job || !SetInformationJobObject(job,JobObjectExtendedLimitInformation,&limits,sizeof limits)) goto cleanup;
    if (!CreateProcessW(application,command,NULL,NULL,TRUE,
                        EXTENDED_STARTUPINFO_PRESENT|CREATE_NO_WINDOW|CREATE_SUSPENDED,
                        NULL,system,&info.StartupInfo,&process)) {
        result = failure();
        goto cleanup;
    }
    if (!AssignProcessToJobObject(job,process.hProcess) || ResumeThread(process.hThread) == (DWORD)-1) {
        TerminateProcess(process.hProcess,1);
        goto cleanup;
    }
    DWORD wait = WaitForSingleObject(process.hProcess,5000);
    if (wait != WAIT_OBJECT_0) {
        result = wait == WAIT_TIMEOUT ? -2 : 0;
        goto cleanup;
    }
    DWORD exitCode = 0, available = 0, count = 0;
    if (GetExitCodeProcess(process.hProcess,&exitCode) && exitCode == 0 &&
        PeekNamedPipe(reader,NULL,0,NULL,&available,NULL) && available && available <= (DWORD)capacity &&
        ReadFile(reader,bytes,available,&count,NULL) && count == available) result = (int32_t)count;
cleanup:
    if (job) CloseHandle(job);
    if (process.hThread) CloseHandle(process.hThread);
    if (process.hProcess) CloseHandle(process.hProcess);
    if (initialized) DeleteProcThreadAttributeList(info.lpAttributeList);
    if (info.lpAttributeList) HeapFree(GetProcessHeap(),0,info.lpAttributeList);
    if (discard != INVALID_HANDLE_VALUE) CloseHandle(discard);
    if (reader) CloseHandle(reader);
    if (writer) CloseHandle(writer);
    return result;
}
#endif
