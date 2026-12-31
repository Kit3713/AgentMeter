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
#include <stdio.h>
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

// Version queries use only the registration metadata. They never request
// a manifest or any of the separate privacy evidence.
static int registered_package(PCWSTR family,WCHAR *fullName,size_t room,uint16_t *version) {
    if (!family) return false;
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
        if (mainPackage) return 2; // Registered, ambiguous copies.
        mainPackage=names[i];
        if (version) {
            version[0]=identity.id.version.Major;
            version[1]=identity.id.version.Minor;
            version[2]=identity.id.version.Build;
            version[3]=identity.id.version.Revision;
        }
    }
    if (!mainPackage || wcslen(mainPackage)>=room) return 0;
    wmemcpy(fullName,mainPackage,wcslen(mainPackage)+1);
    return 1;
}

bool am_windows_app_package(int32_t app,uint8_t *manifest,uint32_t *bytes) {
    if (!bytes) return false;
    const uint32_t capacity=*bytes;
    *bytes=0;
    if (!manifest || !capacity || capacity>256*1024) return false;
    WCHAR name[256];
    const int registered=registered_package(package_family(app),name,ARRAYSIZE(name),NULL);
    if (registered==1) read_manifest(name,manifest,capacity,bytes);
    return registered!=0;
}

// A traditional desktop installation has no universal per-app grant list.
// Match the file's product resource as well as an exact known location. This
// is installation evidence only, never proof of signature or current access.
// https://learn.microsoft.com/windows/win32/api/winver/nf-winver-verqueryvaluew
static bool product_matches(PCWSTR path,PCWSTR product,uint16_t *parts) {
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
            if (parts) {
                parts[0]=HIWORD(version->dwProductVersionMS);
                parts[1]=LOWORD(version->dwProductVersionMS);
                parts[2]=HIWORD(version->dwProductVersionLS);
                parts[3]=LOWORD(version->dwProductVersionLS);
            }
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
            if (n>0 && n<(int)ARRAYSIZE(path) && product_matches(path,locations[i].product,NULL)) return true;
        }
    }
    return false;
}

// Update Center uses version metadata only. Never enumerate uninstall keys
// or interpret InstallLocation, DisplayIcon, commands, or registry paths.
// These fixed IDs come from https://github.com/microsoft/winget-pkgs.
#define AM_WINGET_SUFFIX L"_Microsoft.Winget.Source_8wekyb3d8bbwe"
#define AM_PORTABLE(id) L"Microsoft\\WinGet\\Packages\\" id AM_WINGET_SUFFIX L"\\"
#define AM_UNINSTALL L"SOFTWARE\\Microsoft\\Windows\\CurrentVersion\\Uninstall\\"
static bool registry_text(HKEY hive,PCWSTR key,PCWSTR field,WCHAR *out,DWORD size) {
    DWORD bytes=size*sizeof(WCHAR);
    if (RegGetValueW(hive,key,field,RRF_RT_REG_SZ|RRF_ZEROONFAILURE,NULL,out,&bytes)!=ERROR_SUCCESS ||
        bytes<2*sizeof(WCHAR) || bytes%sizeof(WCHAR) || bytes>size*sizeof(WCHAR)) return false;
    return wcsnlen(out,size)+1==bytes/sizeof(WCHAR);
}

static bool registered_release(HKEY hive,PCWSTR key,char *out,uint32_t capacity) {
    WCHAR version[41];
    if (!registry_text(hive,key,L"DisplayVersion",version,ARRAYSIZE(version))) return false;
    const size_t length=wcslen(version);
    if (length>=capacity || wcsspn(version,L"0123456789.+vb")!=length) return false;
    for (size_t j=0;j<=length;j++) out[j]=(char)version[j];
    return true;
}

// The WinGet portable product code, default install directory and registration
// metadata must all identify one fixed product. Registry strings are compared
// to the known location only. No path is obtained from an installer record.
// https://github.com/microsoft/winget-cli/blob/master/src/AppInstallerCLICore/Workflows/PortableFlow.cpp
static bool portable_registration(int32_t tool,char *out,uint32_t capacity) {
    static const struct { int32_t tool; PCWSTR id,title,publisher,file; } entries[]={
        {AM_TOOL_GROK,L"xAI.GrokBuild",L"Grok Build CLI",L"xAI Corp.",L"grok.exe"},
        {AM_TOOL_AGY,L"Google.AntigravityCLI",L"Antigravity CLI",L"Google",L"agy.exe"},
        {AM_TOOL_CLAUDE,L"Anthropic.ClaudeCode",L"Claude Code",L"Anthropic PBC",L"claude.exe"},
        {AM_TOOL_CODEX,L"OpenAI.Codex",L"Codex CLI",L"OpenAI, Inc.",L"codex-x86_64-pc-windows-msvc.exe"},
        {AM_TOOL_CODEX,L"OpenAI.Codex",L"Codex CLI",L"OpenAI, Inc.",L"codex-aarch64-pc-windows-msvc.exe"},
        {AM_TOOL_COPILOT,L"GitHub.Copilot",L"GitHub Copilot CLI",L"GitHub, Inc.",L"copilot.exe"}
    };
    for (size_t i=0;i<ARRAYSIZE(entries);i++) {
        if (tool!=entries[i].tool) continue;
        WCHAR key[256],field[128],location[4096],expected[4096];
        const PCWSTR id=entries[i].id;
        const int n=swprintf(key,ARRAYSIZE(key),AM_UNINSTALL L"%ls" AM_WINGET_SUFFIX,id);
        if (n<=0 || n>=(int)ARRAYSIZE(key)) return false;
        HKEY hive=HKEY_CURRENT_USER;
        if (!registry_text(hive,key,L"WinGetPackageIdentifier",field,ARRAYSIZE(field)) || wcscmp(field,id) ||
            !registry_text(hive,key,L"WinGetSourceIdentifier",field,ARRAYSIZE(field)) ||
            wcscmp(field,L"Microsoft.Winget.Source_8wekyb3d8bbwe") ||
            !registry_text(hive,key,L"WinGetInstallerType",field,ARRAYSIZE(field)) || !same_name(field,L"portable") ||
            !registry_text(hive,key,L"DisplayName",field,ARRAYSIZE(field)) || !same_name(field,entries[i].title) ||
            !registry_text(hive,key,L"Publisher",field,ARRAYSIZE(field)) || !same_name(field,entries[i].publisher) ||
            !registry_text(hive,key,L"InstallLocation",location,ARRAYSIZE(location))) return false;
        size_t length=wcslen(location);
        if (length && location[length-1]==L'\\') location[length-1]=0;
        PWSTR root=NULL;
        int m=0;
        if (SUCCEEDED(SHGetKnownFolderPath(&FOLDERID_LocalAppData,KF_FLAG_DONT_VERIFY,NULL,&root)) && root)
            m=swprintf(expected,ARRAYSIZE(expected),L"%ls\\Microsoft\\WinGet\\Packages\\%ls" AM_WINGET_SUFFIX,root,id);
        CoTaskMemFree(root);
        if (m<=0 || m>=(int)ARRAYSIZE(expected) || !same_name(location,expected)) return false;
        if (swprintf(expected+m,ARRAYSIZE(expected)-m,L"\\%ls",entries[i].file)<=0 ||
            !am_developer_local_path((const uint16_t *)expected)) continue;
        WIN32_FILE_ATTRIBUTE_DATA attributes;
        if (!GetFileAttributesExW(expected,GetFileExInfoStandard,&attributes) ||
            (attributes.dwFileAttributes&(FILE_ATTRIBUTE_DIRECTORY|FILE_ATTRIBUTE_REPARSE_POINT|FILE_ATTRIBUTE_OFFLINE)) ||
            !(attributes.nFileSizeLow || attributes.nFileSizeHigh)) continue;
        return registered_release(hive,key,out,capacity);
    }
    return false;
}

static bool registration_version(int32_t tool,HKEY hive,char *out,uint32_t capacity) {
    static const struct { int32_t tool; PCWSTR key,title,publisher; } entries[]={
        {AM_APP_ANTIGRAVITY,AM_UNINSTALL L"121a0be4-63bd-531e-acf8-fc3924c7e984",L"Antigravity",L"Google"},
        {AM_TOOL_ANTIGRAVITY_IDE,AM_UNINSTALL L"{AA73B3E3-C6C8-45C8-B1DC-4AE56C751432}_is1",L"Antigravity IDE",L"Google"},
        {AM_TOOL_ANTIGRAVITY_IDE,AM_UNINSTALL L"{057BEF68-E891-4AD8-871C-3C9893C9F8A7}_is1",L"Antigravity IDE",L"Google"},
        {AM_TOOL_GEMINI_DESKTOP,AM_UNINSTALL L"Gemini",L"Gemini",L"Google"},
        {AM_APP_CURSOR,AM_UNINSTALL L"{DADADADA-ADAD-ADAD-ADAD-ADADADADADAD}}_is1",L"Cursor",L"Anysphere"},
        {AM_APP_CURSOR,AM_UNINSTALL L"{D7D7D7D7-7D7D-7D7D-7D7D-7D7D7D7D7D7D}}_is1",L"Cursor",L"Anysphere"},
        {AM_APP_CURSOR,AM_UNINSTALL L"{DBDBDBDB-BDBD-BDBD-BDBD-BDBDBDBDBDBD}}_is1",L"Cursor",L"Anysphere"},
        {AM_APP_CURSOR,AM_UNINSTALL L"{D8D8D8D8-8D8D-8D8D-8D8D-8D8D8D8D8D8D}}_is1",L"Cursor",L"Anysphere"},
        {AM_APP_WINDSURF,AM_UNINSTALL L"{5A8B7D94-9B5F-4D1F-93FC-5609F7159349}_is1",L"Windsurf",L"Codeium"},
        {AM_APP_WINDSURF,AM_UNINSTALL L"{A71B58E9-CEFB-4424-8A1D-A0E49CF18EBB}_is1",L"Windsurf",L"Codeium"},
        {AM_TOOL_ZED,AM_UNINSTALL L"{2DB0DA96-CA55-49BB-AF4F-64AF36A86712}_is1",L"Zed",L"Zed Industries"},
        {AM_APP_OLLAMA,AM_UNINSTALL L"{44E83376-CE68-45EB-8FC1-393500EB558C}_is1",L"Ollama",L"Ollama"},
        {AM_TOOL_LLAMA,AM_UNINSTALL L"ggml.llamacpp" AM_WINGET_SUFFIX,L"llama.cpp",L"ggml"}
    };
    for (size_t i=0;i<ARRAYSIZE(entries);i++) {
        if (entries[i].tool!=tool) continue;
        WCHAR title[96],publisher[96];
        const PCWSTR key=entries[i].key;
        if (!registry_text(hive,key,L"DisplayName",title,ARRAYSIZE(title)) ||
            !registry_text(hive,key,L"Publisher",publisher,ARRAYSIZE(publisher))) continue;
        size_t length=wcslen(title);
        if (length>7 && same_name(title+length-7,L" (User)")) title[length-7]=0;
        if (!same_name(title,entries[i].title)) continue;
        if (!same_name(publisher,entries[i].publisher) &&
            !(same_name(entries[i].publisher,L"Google") &&
              (same_name(publisher,L"Google LLC") || same_name(publisher,L"Google DeepMind")))) continue;
        if (registered_release(hive,key,out,capacity)) return true;
    }
    return false;
}

static bool numeric_release(const uint16_t *parts,char *out,uint32_t size) {
    if (!(parts[0] || parts[1] || parts[2] || parts[3])) return false;
    const int written=snprintf(out,size,parts[3] ? "%u.%u.%u.%u" : "%u.%u.%u",
                              (unsigned)parts[0],(unsigned)parts[1],(unsigned)parts[2],(unsigned)parts[3]);
    return written>0 && (uint32_t)written<size;
}

bool am_windows_tool_version(int32_t tool,char *version,uint32_t capacity) {
    if (!version || capacity<41) return false;
    version[0]=0;
    uint16_t parts[4]={0};
    WCHAR name[256];
    const int registered=registered_package(package_family(tool),name,ARRAYSIZE(name),parts);
    if (registered) return registered==1 && numeric_release(parts,version,capacity);
    if (portable_registration(tool,version,capacity)) return true;

    // Relative names are fixed. Never use a registry path as a file name.
    enum { Programs,Local,Profile,Portable };
    static const struct { int32_t tool; int root; PCWSTR file,product; } paths[]={
        {AM_TOOL_GROK,Profile,L".grok\\bin\\grok.exe",L"Grok Build CLI"},
        {AM_TOOL_GROK,Profile,L".grok\\bin\\grok.exe",L"Grok"},
        {AM_TOOL_GROK,Portable,AM_PORTABLE(L"xAI.GrokBuild") L"grok.exe",L"Grok Build CLI"},
        {AM_TOOL_AGY,Local,L"agy\\bin\\agy.exe",L"Antigravity CLI"},
        {AM_TOOL_AGY,Local,L"agy\\bin\\agy.exe",L"agy"},
        {AM_TOOL_AGY,Portable,AM_PORTABLE(L"Google.AntigravityCLI") L"agy.exe",L"Antigravity CLI"},
        {AM_APP_ANTIGRAVITY,Programs,L"Antigravity\\Antigravity.exe",L"Antigravity"},
        {AM_APP_ANTIGRAVITY,Programs,L"antigravity-hub\\Antigravity.exe",L"Antigravity"},
        {AM_TOOL_ANTIGRAVITY_IDE,Programs,L"Antigravity IDE\\Antigravity IDE.exe",L"Antigravity IDE"},
        {AM_APP_CLAUDE_DESKTOP,Local,L"AnthropicClaude\\Claude.exe",L"Claude"},
        {AM_APP_CLAUDE_DESKTOP,Local,L"Claude\\Claude.exe",L"Claude"},
        {AM_TOOL_GEMINI_DESKTOP,Programs,L"Gemini\\Gemini.exe",L"Gemini"},
        {AM_TOOL_GEMINI_DESKTOP,Local,L"Gemini\\Gemini.exe",L"Gemini"},
        {AM_APP_CURSOR,Programs,L"Cursor\\Cursor.exe",L"Cursor"},
        {AM_APP_WINDSURF,Programs,L"Windsurf\\Windsurf.exe",L"Windsurf"},
        {AM_TOOL_ZED,Programs,L"Zed\\Zed.exe",L"Zed"},
        {AM_TOOL_VSCODE,Programs,L"Microsoft VS Code\\Code.exe",L"Visual Studio Code"},
        {AM_TOOL_VSCODE,Programs,L"Microsoft VS Code\\Code.exe",L"Microsoft Visual Studio Code"},
        {AM_TOOL_OPENCODE,Profile,L".opencode\\bin\\opencode.exe",L"OpenCode"},
        {AM_TOOL_OPENCODE,Programs,L"OpenCode\\opencode.exe",L"OpenCode"},
        {AM_TOOL_COPILOT,Local,L"GitHubCopilotCLI\\copilot.exe",L"GitHub Copilot CLI"},
        {AM_TOOL_COPILOT,Profile,L".local\\bin\\copilot.exe",L"GitHub Copilot CLI"},
        {AM_TOOL_CLAUDE,Profile,L".local\\bin\\claude.exe",L"Claude Code"},
        {AM_TOOL_CODEX,Profile,L".local\\bin\\codex.exe",L"Codex CLI"},
        {AM_TOOL_GEMINI,Profile,L".local\\bin\\gemini.exe",L"Gemini CLI"},
        {AM_APP_OLLAMA,Programs,L"Ollama\\ollama app.exe",L"Ollama"},
        {AM_APP_OLLAMA,Programs,L"Ollama\\ollama.exe",L"Ollama"},
        {AM_APP_LMSTUDIO,Programs,L"LM Studio\\LM Studio.exe",L"LM Studio"},
        {AM_APP_LMSTUDIO,Programs,L"lm-studio\\LM Studio.exe",L"LM Studio"},
        {AM_TOOL_LLAMA,Portable,AM_PORTABLE(L"ggml.llamacpp") L"llama-cli.exe",L"llama.cpp"}
    };
    const KNOWNFOLDERID *folders[]={&FOLDERID_LocalAppData,&FOLDERID_ProgramFiles,
                                   &FOLDERID_ProgramFilesX86,&FOLDERID_Profile};
    for (size_t i=0;i<ARRAYSIZE(folders);++i) {
        PWSTR root=NULL;
        bool found=false;
        for (size_t j=0;j<ARRAYSIZE(paths);++j) {
            if (paths[j].tool!=tool) continue;
            const int base=paths[j].root;
            if (base==Programs ? i>2 : i!=(base==Profile ? 3u : 0u)) continue;
            if (!root && (FAILED(SHGetKnownFolderPath(folders[i],KF_FLAG_DONT_VERIFY,NULL,&root)) || !root)) break;
            WCHAR path[4096];
            const int n=swprintf(path,ARRAYSIZE(path),L"%ls\\%ls%ls",root,
                                 base==Programs && i==0 ? L"Programs\\" : L"",paths[j].file);
            if (n<=0 || n>=(int)ARRAYSIZE(path) || !am_developer_local_path((const uint16_t *)path) ||
                (GetFileAttributesW(path)&FILE_ATTRIBUTE_DIRECTORY)) continue;
            // Registry versions need both the matching product registration
            // and its fixed executable. A portable launcher can lack PE metadata.
            if ((base==Programs || base==Portable || tool==AM_TOOL_GEMINI_DESKTOP) &&
                registration_version(tool,i==0 ? HKEY_CURRENT_USER:HKEY_LOCAL_MACHINE,version,capacity)) {
                found=true;
                break;
            }
            if (tool!=AM_TOOL_LLAMA && product_matches(path,paths[j].product,parts) &&
                numeric_release(parts,version,capacity)) {
                found=true;
                break;
            }
        }
        CoTaskMemFree(root);
        if (found) return true;
    }
    return false;
}

// Resolve the Store/inbox package itself. No PATH search, app execution
// alias, temporary installer or developer-mode package is eligible.
// https://learn.microsoft.com/windows/win32/api/appmodel/nf-appmodel-getstagedpackageorigin
static bool verified_manager(uint16_t *out,uint32_t characters) {
    WCHAR name[256],directory[4096],expected[4096];
    PackageOrigin origin=PackageOrigin_Unknown;
    // This documented KernelBase export is missing from some SDK import
    // libraries. Resolve only the already loaded Windows module, fail closed.
    HMODULE kernel=GetModuleHandleW(L"KernelBase.dll");
    FARPROC address=kernel ? GetProcAddress(kernel,"GetStagedPackageOrigin") : NULL;
    LONG (WINAPI *read_origin)(PCWSTR,PackageOrigin *)=NULL;
    memcpy(&read_origin,&address,sizeof(read_origin));
    if (!read_origin ||
        registered_package(L"Microsoft.DesktopAppInstaller_8wekyb3d8bbwe",name,ARRAYSIZE(name),NULL)!=1 ||
        read_origin(name,&origin)!=ERROR_SUCCESS ||
        (origin!=PackageOrigin_Store && origin!=PackageOrigin_Inbox)) return false;
    UINT32 size=ARRAYSIZE(directory);
    if (GetPackagePathByFullName(name,&size,directory)!=ERROR_SUCCESS ||
        !size || size>ARRAYSIZE(directory) || directory[size-1]) return false;
    PWSTR root=NULL;
    int n=0;
    if (SUCCEEDED(SHGetKnownFolderPath(&FOLDERID_ProgramFiles,KF_FLAG_DONT_VERIFY,NULL,&root)) && root)
        n=swprintf(expected,ARRAYSIZE(expected),L"%ls\\WindowsApps\\%ls",root,name);
    CoTaskMemFree(root);
    static const WCHAR executable[]=L"\\winget.exe";
    if (n<=0 || n+ARRAYSIZE(executable)>ARRAYSIZE(expected) || n+ARRAYSIZE(executable)>characters ||
        !same_name(expected,directory)) return false;
    wmemcpy(expected+n,executable,ARRAYSIZE(executable));
    if (!am_developer_local_path((const uint16_t *)expected) ||
        (GetFileAttributesW(expected)&FILE_ATTRIBUTE_DIRECTORY)) return false;
    wmemcpy((WCHAR *)out,expected,n+ARRAYSIZE(executable));
    return true;
}

bool am_windows_winget_candidate(int32_t tool,char *version,uint32_t capacity,
                                 uint16_t *executable,uint32_t characters) {
    if (!version || capacity<41 || !executable || characters<2) return false;
    version[0]=0;
    executable[0]=0;
    HANDLE token=NULL;
    if (OpenThreadToken(GetCurrentThread(),TOKEN_QUERY,TRUE,&token)) {
        CloseHandle(token);
        return false;
    }
    if (GetLastError()!=ERROR_NO_TOKEN || !OpenProcessToken(GetCurrentProcess(),TOKEN_QUERY,&token)) return false;
    TOKEN_ELEVATION state;
    DWORD size=0;
    const bool ordinary=GetTokenInformation(token,TokenElevation,&state,sizeof(state),&size) &&
                        size==sizeof(state) && !state.TokenIsElevated;
    CloseHandle(token);
    // Also require the effective token to lack enabled administrator rights.
    // A deny-only SID on a normal filtered token does not grant those rights.
    union { SID align; BYTE bytes[SECURITY_MAX_SID_SIZE]; } administrators;
    size=sizeof(administrators);
    BOOL enabled=TRUE;
    if (!ordinary || !CreateWellKnownSid(WinBuiltinAdministratorsSid,NULL,administrators.bytes,&size) ||
        !CheckTokenMembership(NULL,administrators.bytes,&enabled) || enabled) return false;
    return portable_registration(tool,version,capacity) && verified_manager(executable,characters);
}
#endif
