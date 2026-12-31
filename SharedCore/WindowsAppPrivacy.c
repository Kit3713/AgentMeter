#include "WindowsAppPrivacy.h"

#ifdef _WIN32
#ifndef _WIN32_WINNT
#define _WIN32_WINNT 0x0A00
#endif
#define WIN32_LEAN_AND_MEAN
#include <windows.h>
#include <appmodel.h>
#include <winver.h>
#include <initguid.h>
#include <knownfolders.h>
#include <shlobj.h>
#include <stdlib.h>
#include <wchar.h>
#include "DeveloperTools.h"

// Query only these publisher-bound families for the calling user. A similarly
// named CLI, package from another publisher or developer checkout cannot match.
// https://learn.microsoft.com/windows/win32/api/appmodel/nf-appmodel-getpackagesbypackagefamily
// https://learn.microsoft.com/windows/win32/api/appmodel/nf-appmodel-packageidfromfullname
static PCWSTR package_family(int32_t app) {
    switch (app) {
    case AM_APP_CODEX_DESKTOP: return L"OpenAI.Codex_2p2nqsd0c76g0";
    case AM_APP_CHATGPT: return L"OpenAI.ChatGPT-Desktop_2p2nqsd0c76g0";
    case AM_APP_CLAUDE_DESKTOP: return L"Claude_pzs8sxrjxfjjc";
    default: return NULL;
    }
}

static bool same_name(PCWSTR a,PCWSTR b) {
    return CompareStringOrdinal(a,-1,b,-1,TRUE)==CSTR_EQUAL;
}

static void read_manifest(PCWSTR package,uint8_t *manifest,uint32_t capacity,uint32_t *used) {
    WCHAR path[4096],suffix[512];
    UINT32 length=ARRAYSIZE(path);
    if (GetPackagePathByFullName(package,&length,path)!=ERROR_SUCCESS ||
        length<4 || length>ARRAYSIZE(path) || path[length-1]!=0) return;
    // Only the ordinary WindowsApps directory for this exact full name.
    // Sparse, loose and redirected packages retain registration evidence.
    const int n=swprintf(suffix,ARRAYSIZE(suffix),L"\\WindowsApps\\%ls",package);
    if (n<=0 || (UINT32)n>=length || !same_name(path+length-1-n,suffix)) return;
    static const WCHAR file[]=L"\\AppxManifest.xml";
    if (length-1+ARRAYSIZE(file)>ARRAYSIZE(path)) return;
    wmemcpy(path+length-1,file,ARRAYSIZE(file));
    if (!am_developer_local_path((const uint16_t *)path)) return;
    HANDLE handle=CreateFileW(path,GENERIC_READ,FILE_SHARE_READ|FILE_SHARE_DELETE,NULL,OPEN_EXISTING,
                              FILE_FLAG_OPEN_REPARSE_POINT|FILE_FLAG_SEQUENTIAL_SCAN,NULL);
    if (handle==INVALID_HANDLE_VALUE) return;
    BY_HANDLE_FILE_INFORMATION info;
    DWORD received=0;
    if (GetFileType(handle)==FILE_TYPE_DISK && GetFileInformationByHandle(handle,&info) &&
        !(info.dwFileAttributes&(FILE_ATTRIBUTE_DIRECTORY|FILE_ATTRIBUTE_REPARSE_POINT|FILE_ATTRIBUTE_OFFLINE)) &&
        !info.nFileSizeHigh && info.nFileSizeLow>0 && info.nFileSizeLow<=capacity &&
        ReadFile(handle,manifest,info.nFileSizeLow,&received,NULL) && received==info.nFileSizeLow)
        *used=received;
    CloseHandle(handle);
}

bool am_windows_app_package(int32_t app,uint8_t *manifest,uint32_t *bytes) {
    if (!bytes) return false;
    const uint32_t capacity=*bytes;
    *bytes=0;
    PCWSTR family=package_family(app);
    if (!family || !manifest || !capacity || capacity>256*1024) return false;
    WCHAR buffer[4096];
    PWSTR names[16];
    UINT32 count=ARRAYSIZE(names),length=ARRAYSIZE(buffer);
    if (GetPackagesByPackageFamily(family,&count,names,&length,buffer)!=ERROR_SUCCESS ||
        !count || count>ARRAYSIZE(names) || length>ARRAYSIZE(buffer)) return false;
    PCWSTR mainPackage=NULL;
    for (UINT32 i=0;i<count;i++) {
        WCHAR actual[256];
        UINT32 chars=ARRAYSIZE(actual);
        union { PACKAGE_ID id; BYTE bytes[4096]; } identity;
        UINT32 size=sizeof(identity);
        if (PackageFamilyNameFromFullName(names[i],&chars,actual)!=ERROR_SUCCESS ||
            !same_name(actual,family) ||
            PackageIdFromFullName(names[i],PACKAGE_INFORMATION_FULL,&size,identity.bytes)!=ERROR_SUCCESS)
            return false;
        if (identity.id.resourceId && identity.id.resourceId[0]) continue;
        if (mainPackage) return true; // Ambiguous copies. Never pool their declarations.
        mainPackage=names[i];
    }
    if (!mainPackage) return false;
    read_manifest(mainPackage,manifest,capacity,bytes);
    return true;
}

// A traditional desktop installation has no universal per-app grant list.
// Match the file's product resource as well as an exact known location. This
// is installation evidence only, never proof of signature or current access.
// https://learn.microsoft.com/windows/win32/api/winver/nf-winver-verqueryvaluew
static bool product_matches(PCWSTR path,PCWSTR product) {
    if (!am_developer_local_path((const uint16_t *)path)) return false;
    DWORD unused=0;
    const DWORD size=GetFileVersionInfoSizeW(path,&unused);
    if (size<sizeof(VS_FIXEDFILEINFO) || size>1024*1024) return false;
    void *data=malloc(size);
    if (!data) return false;
    bool matched=false;
    void *block=NULL;
    UINT length=0;
    if (!GetFileVersionInfoW(path,0,size,data) || !VerQueryValueW(data,L"\\",&block,&length) ||
        !block || length<sizeof(VS_FIXEDFILEINFO)) goto done;
    const VS_FIXEDFILEINFO *version=(const VS_FIXEDFILEINFO *)block;
    if (version->dwSignature!=VS_FFI_SIGNATURE || version->dwFileType!=VFT_APP ||
        !(version->dwProductVersionMS || version->dwProductVersionLS)) goto done;
    typedef struct { WORD language,codepage; } Translation;
    if (!VerQueryValueW(data,L"\\VarFileInfo\\Translation",&block,&length) ||
        !block || length%sizeof(Translation) || length>16*sizeof(Translation)) goto done;
    const Translation *items=(const Translation *)block;
    for (UINT i=0;i<length/sizeof(Translation);i++) {
        WCHAR key[96];
        if (swprintf(key,ARRAYSIZE(key),L"\\StringFileInfo\\%04x%04x\\ProductName",
                     (unsigned)items[i].language,(unsigned)items[i].codepage)<=0) continue;
        UINT chars=0;
        void *value=NULL;
        if (VerQueryValueW(data,key,&value,&chars) && value && chars==wcslen(product)+1 &&
            ((PCWSTR)value)[chars-1]==0 && same_name((PCWSTR)value,product)) {
            matched=true;
            break;
        }
    }
done:
    free(data);
    return matched;
}

bool am_windows_app_desktop(int32_t app) {
    static const struct { int32_t app; PCWSTR file,product; bool localOnly; } locations[]={
        {AM_APP_CLAUDE_DESKTOP,L"AnthropicClaude\\Claude.exe",L"Claude",true},
        {AM_APP_CURSOR,L"Cursor\\Cursor.exe",L"Cursor",false},
        {AM_APP_ANTIGRAVITY,L"Antigravity\\Antigravity.exe",L"Antigravity",false},
        {AM_APP_ANTIGRAVITY,L"Antigravity IDE\\Antigravity IDE.exe",L"Antigravity IDE",false},
        {AM_APP_OLLAMA,L"Ollama\\ollama app.exe",L"Ollama",false},
        {AM_APP_OLLAMA,L"Ollama\\ollama.exe",L"Ollama",false},
        {AM_APP_LMSTUDIO,L"LM Studio\\LM Studio.exe",L"LM Studio",false},
        {AM_APP_LMSTUDIO,L"lm-studio\\LM Studio.exe",L"LM Studio",false},
        {AM_APP_WINDSURF,L"Windsurf\\Windsurf.exe",L"Windsurf",false},
        {AM_APP_GPT4ALL,L"GPT4All\\bin\\chat.exe",L"GPT4All",false},
        {AM_APP_GPT4ALL,L"GPT4All\\bin\\gpt4all.exe",L"GPT4All",false}
    };
    // Do not use the caller's current directory, PATH, environment overrides
    // or recursive discovery. DONT_VERIFY avoids touching redirected roots.
    // https://learn.microsoft.com/windows/win32/api/shlobj_core/nf-shlobj_core-shgetknownfolderpath
    const KNOWNFOLDERID *folders[]={&FOLDERID_LocalAppData,&FOLDERID_ProgramFiles,&FOLDERID_ProgramFilesX86};
    for (size_t i=0;i<ARRAYSIZE(locations);i++) {
        if (locations[i].app!=app) continue;
        const bool direct=locations[i].localOnly;
        for (size_t j=0;j<(direct ? 1 : ARRAYSIZE(folders));j++) {
            PWSTR root=NULL;
            WCHAR path[4096];
            int n=0;
            if (SUCCEEDED(SHGetKnownFolderPath(folders[j],KF_FLAG_DONT_VERIFY,NULL,&root)) && root)
                n=swprintf(path,ARRAYSIZE(path),L"%ls\\%ls%ls",root,j==0 && !direct ? L"Programs\\" : L"",locations[i].file);
            CoTaskMemFree(root);
            if (n>0 && n<(int)ARRAYSIZE(path) && product_matches(path,locations[i].product)) return true;
        }
    }
    return false;
}
#endif
