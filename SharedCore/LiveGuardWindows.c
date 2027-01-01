#if defined(_WIN32)
#ifndef _WIN32_WINNT
#define _WIN32_WINNT 0x0A00
#endif
#ifndef WIN32_LEAN_AND_MEAN
#define WIN32_LEAN_AND_MEAN
#endif
#include <windows.h>
#include <shlobj.h>
#include <stdbool.h>
#include <stddef.h>
#include <stdint.h>
#include <stdlib.h>
#include <wchar.h>
#include "LiveGuard.h"
#include "DeveloperTools.h"

#ifndef REG_NOTIFY_THREAD_AGNOSTIC
#define REG_NOTIFY_THREAD_AGNOSTIC 0x10000000L
#endif

// One asynchronous, non-recursive request per selected directory. Its
// OVERLAPPED and aligned buffer must not move before completion or cancellation.
enum { pathUnits = 4096, batchBytes = 4096 };
typedef struct {
    HANDLE handle;
    OVERLAPPED request;
    DWORD batch[batchBytes / sizeof(DWORD)];
    FILE_ID_INFO identity;
    bool pending;
} Directory;

typedef struct {
    HKEY key;
    HANDLE event;
} Registry;

typedef struct {
    uint32_t bit;
    const WCHAR *suffix, *leaf;
} FileRule;

static const FileRule files[] = {
    { AM_GUARD_CODEX, L"\\.codex", L"config.toml" },
    { AM_GUARD_CLAUDE, L"\\.claude", L"settings.json" },
    { AM_GUARD_CLAUDE_MCP, L"", L".claude.json" },
    { AM_GUARD_GEMINI, L"\\.gemini", L"settings.json" },
    { AM_GUARD_GROK, L"\\.grok", L"config.toml" },
    { AM_GUARD_OLLAMA, L"\\.ollama", L"server.json" },
    { AM_GUARD_POLICY, L"", L"fleet-policy.json" },
    { AM_GUARD_HOSTS, L"\\drivers\\etc", L"hosts" },
    { AM_GUARD_STARTUP, L"", NULL }
};

typedef struct {
    uint32_t bit;
    const WCHAR *subkey;
    DWORD filter;
} KeyRule;

// Notifications are key-level evidence only. We never enumerate or read
// values, open certificate files or ascribe a change to a particular process.
static const KeyRule keys[] = {
#ifdef AM_LIVE_GUARD_TEST
    { AM_GUARD_STARTUP, L"Run", REG_NOTIFY_CHANGE_LAST_SET },
    { AM_GUARD_PROXY, L"Internet Settings", REG_NOTIFY_CHANGE_LAST_SET },
    { AM_GUARD_TRUST, L"Certificates", REG_NOTIFY_CHANGE_NAME }
#else
    { AM_GUARD_STARTUP, L"Software\\Microsoft\\Windows\\CurrentVersion\\Run", REG_NOTIFY_CHANGE_LAST_SET },
    { AM_GUARD_PROXY, L"Software\\Microsoft\\Windows\\CurrentVersion\\Internet Settings", REG_NOTIFY_CHANGE_LAST_SET },
    { AM_GUARD_TRUST, L"Software\\Microsoft\\SystemCertificates\\Root\\Certificates", REG_NOTIFY_CHANGE_NAME }
#endif
};

struct AMLiveGuard {
    uint32_t mask;
    WCHAR home[pathUnits], support[pathUnits];
    Directory dirs[ARRAYSIZE(files)];
    Registry registry[ARRAYSIZE(keys)];
};

#ifdef AM_LIVE_GUARD_TEST
static bool fixtureEligible = true;
#endif

// The caller may poll on a different thread. Never follow an impersonated
// profile or run with an elevated token. Fixture builds bind only synthetic
// roots (including on the elevated, disposable Windows CI runner).
static bool eligible(void) {
#ifdef AM_LIVE_GUARD_TEST
    return fixtureEligible;
#else
    HANDLE token = NULL;
    if (OpenThreadToken(GetCurrentThread(),TOKEN_QUERY,TRUE,&token)) {
        CloseHandle(token);
        return false;
    }
    if (GetLastError()!=ERROR_NO_TOKEN || !OpenProcessToken(GetCurrentProcess(),TOKEN_QUERY,&token))
        return false;
    TOKEN_ELEVATION elevation;
    DWORD n = 0;
    bool ok = GetTokenInformation(token,TokenElevation,&elevation,sizeof elevation,&n) &&
              n==sizeof elevation && !elevation.TokenIsElevated;
    CloseHandle(token);
    return ok;
#endif
}

static bool root(const char *input, WCHAR *output) {
    if (!input) return false;
    size_t length = 0;
    while (length < 4 * pathUnits && input[length]) ++length;
    if (!length || length == 4 * pathUnits) return false;
    int n = MultiByteToWideChar(CP_UTF8, MB_ERR_INVALID_CHARS, input, (int)length, output, pathUnits-1);
    // Foundation may supply a file URL path beginning with /C:/.
    if (n >= 4 && output[0] == L'/' && output[2] == L':') {
        --n;
        memmove(output,output+1,(size_t)n*sizeof *output);
    }
    if (n < 4 || output[1] != L':' ||
        !((output[0] >= L'A' && output[0] <= L'Z') || (output[0] >= L'a' && output[0] <= L'z'))) return false;
    for (int i=2; i<n; ++i) if (output[i] == L'/') output[i] = L'\\';
    if (output[2] != L'\\') return false;
    if (output[n-1] == L'\\') --n;
    output[n] = 0;
    for (int i=3; i<=n; ++i) {
        if (i==n || output[i]==L'\\') {
            if (output[i-1]==L'\\' || output[i-1]==L'.' || output[i-1]==L' ') return false;
        } else if (output[i] < 32 || wcschr(L":*?\"<>|",output[i])) return false;
    }
    return true;
}

static bool target(const AMLiveGuard *guard,const FileRule *rule,WCHAR *path) {
    const WCHAR *base = rule->bit == AM_GUARD_POLICY ? guard->support : guard->home;
    const WCHAR *suffix = rule->suffix;
    if (rule->bit == AM_GUARD_HOSTS) {
#ifdef AM_LIVE_GUARD_TEST
        suffix = L"\\etc";
#else
        UINT length = GetSystemDirectoryW(path,pathUnits);
        if (!length || length >= pathUnits) return false;
        base = path;
#endif
    }
    if (rule->bit == AM_GUARD_STARTUP) {
#ifdef AM_LIVE_GUARD_TEST
        suffix = L"\\Startup";
#else
        // Ignore redirects outside the profile and never watch a parent directory.
        if (SHGetFolderPathW(NULL,CSIDL_STARTUP|CSIDL_FLAG_DONT_VERIFY,NULL,SHGFP_TYPE_CURRENT,path)!=S_OK)
            return false;
        size_t n = wcslen(guard->home);
        return wcslen(path) > n+1 && path[n] == L'\\' &&
               CompareStringOrdinal(path,(int)n,guard->home,(int)n,TRUE) == CSTR_EQUAL;
#endif
    }
    size_t offset = wcslen(base), extra = wcslen(suffix);
    if (offset + extra >= pathUnits) return false;
    if (base != path) memcpy(path,base,offset*sizeof *path);
    memcpy(path+offset,suffix,(extra+1)*sizeof *path);
    return true;
}

// Reject redirected, offline or removable roots. Verify the resolved path
// on the opened handle as well, then pin volume + 128-bit file identity.
static HANDLE bound(const WCHAR *path, bool listen, FILE_ID_INFO *id) {
    if (!am_developer_local_path((const uint16_t *)path)) return NULL;
    HANDLE dir = CreateFileW(path,FILE_READ_ATTRIBUTES | (listen ? FILE_LIST_DIRECTORY : 0),
        FILE_SHARE_READ|FILE_SHARE_WRITE|FILE_SHARE_DELETE,NULL,OPEN_EXISTING,
        FILE_FLAG_BACKUP_SEMANTICS|FILE_FLAG_OPEN_REPARSE_POINT|FILE_FLAG_OVERLAPPED,NULL);
    if (dir == INVALID_HANDLE_VALUE) return NULL;
    FILE_ATTRIBUTE_TAG_INFO attrs;
    WCHAR actual[pathUnits+4];
    DWORD n = GetFinalPathNameByHandleW(dir,actual,ARRAYSIZE(actual),FILE_NAME_NORMALIZED|VOLUME_NAME_DOS);
    if (n>4 && n<ARRAYSIZE(actual) && !wcsncmp(actual,L"\\\\?\\",4) &&
        CompareStringOrdinal(path,-1,actual+4,-1,TRUE) == CSTR_EQUAL &&
        GetFileType(dir)==FILE_TYPE_DISK &&
        GetFileInformationByHandleEx(dir,FileAttributeTagInfo,&attrs,sizeof attrs) &&
        (attrs.FileAttributes & (FILE_ATTRIBUTE_DIRECTORY|FILE_ATTRIBUTE_REPARSE_POINT|FILE_ATTRIBUTE_OFFLINE)) == FILE_ATTRIBUTE_DIRECTORY &&
        GetFileInformationByHandleEx(dir,FileIdInfo,id,sizeof *id)) return dir;
    CloseHandle(dir);
    return NULL;
}

static void close_dir(Directory *d) {
    if (d->pending) {
        // Cancellation can race completion. Drain before freeing the request.
        DWORD ignored = 0;
        CancelIoEx(d->handle,&d->request);
        GetOverlappedResult(d->handle,&d->request,&ignored,TRUE);
    }
    if (d->request.hEvent) CloseHandle(d->request.hEvent);
    if (d->handle) CloseHandle(d->handle);
    SecureZeroMemory(d,sizeof *d);
}

static bool arm(Directory *d) {
    HANDLE event = d->request.hEvent;
    if (!event || !ResetEvent(event)) return false;
    ZeroMemory(&d->request,sizeof d->request);
    d->request.hEvent = event;
    d->pending = ReadDirectoryChangesW(d->handle,d->batch,sizeof d->batch,FALSE,
        FILE_NOTIFY_CHANGE_FILE_NAME|FILE_NOTIFY_CHANGE_SIZE|FILE_NOTIFY_CHANGE_LAST_WRITE,
        NULL,&d->request,NULL) != 0;
    return d->pending;
}

static bool open_dir(Directory *d, const WCHAR *path) {
    d->handle = bound(path,true,&d->identity);
    if (!d->handle) return false;
    d->request.hEvent = CreateEventW(NULL,TRUE,FALSE,NULL);
    if (arm(d)) return true;
    close_dir(d);
    return false;
}

// Return -1 on overflow, malformed record or ambiguous tail. Never deliver
// an earlier match from a damaged buffer. The name is never NUL terminated.
static int decode(const DWORD *batch,DWORD size,const WCHAR *leaf) {
    if (!size || size > batchBytes) return -1;
    DWORD offset = 0;
    bool found = false;
    const DWORD header = (DWORD)offsetof(FILE_NOTIFY_INFORMATION,FileName);
    while (size-offset >= header) {
        const FILE_NOTIFY_INFORMATION *entry = (const FILE_NOTIFY_INFORMATION *)((const BYTE *)batch+offset);
        DWORD bytes = entry->FileNameLength, next = entry->NextEntryOffset;
        if (!bytes || bytes % sizeof(WCHAR) || bytes > size-offset-header ||
            entry->Action < FILE_ACTION_ADDED || entry->Action > FILE_ACTION_RENAMED_NEW_NAME) return -1;
        int length = (int)(bytes/sizeof(WCHAR));
        if (wmemchr(entry->FileName,0,(size_t)length) ||
            wmemchr(entry->FileName,L'\\',(size_t)length) || wmemchr(entry->FileName,L'/',(size_t)length)) return -1;
        if (!leaf || CompareStringOrdinal(leaf,-1,entry->FileName,length,TRUE) == CSTR_EQUAL) found = true;
        if (!next) return size-offset-header-bytes < sizeof(DWORD) ? (int)found : -1;
        if (next%sizeof(DWORD) || next<header+bytes || next>=size-offset) return -1;
        offset += next;
    }
    return -1;
}

static void poll_dir(AMLiveGuard *guard, size_t i, AMLiveNotice *out) {
    const FileRule *rule = &files[i];
    Directory *d = &guard->dirs[i];
    WCHAR path[pathUnits];
    bool valid = target(guard,rule,path);
    if (d->handle) {
        FILE_ID_INFO id;
        HANDLE check = valid ? bound(path,false,&id) : NULL;
        bool same = check && memcmp(&id,&d->identity,sizeof id)==0;
        if (check) CloseHandle(check);
        if (!same) {
            close_dir(d);
            out->lost |= rule->bit;
        }
    }
    if (!d->handle) {
        if (valid && open_dir(d,path)) {
            out->active |= rule->bit;
            out->lost |= rule->bit; // opened mid-interval
        }
        return;
    }
    DWORD status = WaitForSingleObject(d->request.hEvent,0);
    if (status != WAIT_TIMEOUT) {
        DWORD n = 0;
        if (status != WAIT_OBJECT_0 || !GetOverlappedResult(d->handle,&d->request,&n,FALSE)) {
            close_dir(d);
            out->lost |= rule->bit;
            return;
        }
        d->pending = false;
        int hit = decode(d->batch,n,rule->leaf);
        SecureZeroMemory(d->batch,sizeof d->batch);
        if (hit < 0) out->lost |= rule->bit;
        if (hit > 0) out->changed |= rule->bit;
        if (!arm(d)) {
            close_dir(d);
            out->lost |= rule->bit;
            return;
        }
    }
    out->active |= rule->bit;
}

#ifdef AM_LIVE_GUARD_TEST
// No fixture can subscribe to a real preference key.
static HKEY fixtureBase;
#endif

static HKEY open_key(const KeyRule *rule) {
    HKEY key = NULL;
#ifdef AM_LIVE_GUARD_TEST
    HKEY base = fixtureBase;
    if (!base) return NULL;
#else
    HKEY base = HKEY_CURRENT_USER;
#endif
    if (RegOpenKeyExW(base,rule->subkey,REG_OPTION_OPEN_LINK,KEY_NOTIFY,&key) != ERROR_SUCCESS) return NULL;
    return key;
}

static void close_key(Registry *r) {
    if (r->key) RegCloseKey(r->key);
    if (r->event) CloseHandle(r->event);
    *r = (Registry){0};
}

static bool subscribe(Registry *r,const KeyRule *rule) {
    r->key = open_key(rule);
    if (!r->key) return false;
    r->event = CreateEventW(NULL,TRUE,FALSE,NULL);
    if (r->event && RegNotifyChangeKeyValue(r->key,FALSE,rule->filter|REG_NOTIFY_THREAD_AGNOSTIC,
                                            r->event,TRUE)==ERROR_SUCCESS) return true;
    close_key(r);
    return false;
}

static void poll_key(Registry *r,const KeyRule *rule,AMLiveNotice *out) {
    // Rebind the exact path even if the old key was renamed silently. Arm
    // the replacement before closing the previous registration. A notice
    // can describe multiple changes and is never a per-value count.
    Registry next = {0};
    if (!subscribe(&next,rule)) {
        if (r->key) out->lost |= rule->bit;
        close_key(r);
        return;
    }
    DWORD status = r->key ? WaitForSingleObject(r->event,0) : WAIT_FAILED;
    if (status == WAIT_OBJECT_0) out->changed |= rule->bit;
    else if (status != WAIT_TIMEOUT) out->lost |= rule->bit;
    close_key(r);
    *r = next;
    out->active |= rule->bit;
}

static void disarm(AMLiveGuard *guard) {
    for (size_t i=0; i<ARRAYSIZE(files); ++i) close_dir(&guard->dirs[i]);
    for (size_t i=0; i<ARRAYSIZE(keys); ++i) close_key(&guard->registry[i]);
    SecureZeroMemory(guard,sizeof *guard);
}

AMLiveGuard *am_live_guard_start(const char *home,const char *support,uint32_t mask) {
    if (!mask || (mask & ~(uint32_t)AM_GUARD_ALL) || !eligible()) return NULL;
    AMLiveGuard *guard = calloc(1,sizeof *guard);
    if (!guard) return NULL;
    if (!root(home,guard->home) || !root(support,guard->support) ||
        !am_developer_local_path((const uint16_t *)guard->home)) {
        am_live_guard_stop(guard);
        return NULL;
    }
    guard->mask = mask;
    WCHAR path[pathUnits];
    for (size_t i=0; i<ARRAYSIZE(files); ++i)
        if ((mask & files[i].bit) && target(guard,&files[i],path)) open_dir(&guard->dirs[i],path);
    for (size_t i=0; i<ARRAYSIZE(keys); ++i)
        if (mask & keys[i].bit) subscribe(&guard->registry[i],&keys[i]);
    return guard;
}

int32_t am_live_guard_poll(AMLiveGuard *guard, AMLiveNotice *out) {
    if (!out) return 0;
    *out = (AMLiveNotice){0};
    if (!guard || !guard->mask) return 0;
    if (!eligible()) {
        out->lost = guard->mask;
        disarm(guard);
        return 0;
    }
    for (size_t i=0; i<ARRAYSIZE(files); ++i)
        if (guard->mask & files[i].bit) poll_dir(guard,i,out);
    for (size_t i=0; i<ARRAYSIZE(keys); ++i)
        if (guard->mask & keys[i].bit) poll_key(&guard->registry[i],&keys[i],out);
    if (guard->mask & AM_GUARD_STARTUP) {
        bool dir = guard->dirs[ARRAYSIZE(files)-1].pending;
        bool key = guard->registry[0].key != NULL;
        if (dir != key) out->lost |= AM_GUARD_STARTUP;
    }
    return 1;
}

void am_live_guard_stop(AMLiveGuard *guard) {
    if (!guard) return;
    disarm(guard);
    free(guard);
}
#endif
