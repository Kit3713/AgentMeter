#include "DeveloperTools.h"

#ifdef _WIN32
#define WIN32_LEAN_AND_MEAN
#include <windows.h>
#include <winver.h>
#include <stdlib.h>
#include <wchar.h>

// Do not follow mounted folders, network drives, app execution aliases or
// user-created junctions when inspecting installation metadata.
bool am_developer_local_path(const uint16_t *file) {
    if (!file) return false;
    const WCHAR *name = (const WCHAR *)file;
    size_t n = wcslen(name);
    if (n < 4 || n >= 4096 || name[1] != L':' || name[2] != L'\\' ||
        !((name[0] >= L'A' && name[0] <= L'Z') || (name[0] >= L'a' && name[0] <= L'z')) ||
        wcschr(name+2,L':') || wcschr(name,L'/')) return false;
    WCHAR path[4096];
    wmemcpy(path,name,n+1);
    path[3] = 0;
    if (GetDriveTypeW(path) != DRIVE_FIXED) return false;
    path[3] = name[3];
    for (size_t i = 3, start = 3; i <= n; i++) {
        if (i != n && path[i] != L'\\') continue;
        path[i] = 0;
        if (i == start || !wcscmp(path+start,L".") || !wcscmp(path+start,L"..")) return false;
        DWORD attrs = GetFileAttributesW(path);
        if (attrs == INVALID_FILE_ATTRIBUTES ||
            (attrs & (FILE_ATTRIBUTE_REPARSE_POINT | FILE_ATTRIBUTE_OFFLINE))) return false;
        if (i == n) return true;
        if (!(attrs & FILE_ATTRIBUTE_DIRECTORY)) return false;
        path[i] = L'\\';
        start = i+1;
    }
    return false;
}

bool am_developer_version(const uint16_t *file, uint16_t *parts) {
    if (!parts || !am_developer_local_path(file)) return false;
    const WCHAR *path = (const WCHAR *)file;
    DWORD unused = 0;
    DWORD size = GetFileVersionInfoSizeW(path,&unused);
    if (size < sizeof(VS_FIXEDFILEINFO) || size > 1048576) return false;
    void *data = malloc(size);
    if (!data) return false;
    void *block = NULL;
    UINT length = 0;
    bool ok = false;
    if (GetFileVersionInfoW(path,0,size,data) &&
        VerQueryValueW(data,L"\\",&block,&length) && block && length >= sizeof(VS_FIXEDFILEINFO)) {
        const VS_FIXEDFILEINFO *info = (const VS_FIXEDFILEINFO *)block;
        if (info->dwSignature == VS_FFI_SIGNATURE && info->dwFileType == VFT_APP &&
            (info->dwProductVersionMS || info->dwProductVersionLS)) {
            parts[0] = HIWORD(info->dwProductVersionMS);
            parts[1] = LOWORD(info->dwProductVersionMS);
            parts[2] = HIWORD(info->dwProductVersionLS);
            parts[3] = LOWORD(info->dwProductVersionLS);
            ok = true;
        }
    }
    free(data);
    return ok;
}
#endif
