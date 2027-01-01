// A private, opt-in, future-only Security event subscription. Never query
// history, render event XML, inspect actual files or alter audit policy.
#if defined(_WIN32) || defined(AM_ACCESS_WATCH_TEST)
#include "LiveGuard.h"
#include <stdbool.h>
#include <stdlib.h>
#include <wchar.h>
#include <string.h>
#ifndef AM_ACCESS_WATCH_TEST
#ifndef _WIN32_WINNT
#define _WIN32_WINNT 0x0A00
#endif
#define WIN32_LEAN_AND_MEAN
#include <windows.h>
#include <userenv.h>
#include <winevt.h>
#endif

#define LEN(a) (sizeof(a)/sizeof((a)[0]))
enum { profileCapacity = 512, queryCapacity = 1024, recordsPerSource = 8 };
static const uint64_t maxAge = UINT64_C(600000000); // 60 seconds in FILETIME ticks
static const struct { uint32_t category; const wchar_t *suffix; } targets[] = {
    { AM_ACCESS_SSH, L"\\.ssh\\id_ed25519" },
    { AM_ACCESS_SSH, L"\\.ssh\\id_rsa" },
    { AM_ACCESS_CLOUD, L"\\.aws\\credentials" },
    { AM_ACCESS_ENVIRONMENT, L"\\.env" },
    { AM_ACCESS_BROWSER, L"\\AppData\\Local\\Google\\Chrome\\User Data\\Default\\Network\\Cookies" },
    { AM_ACCESS_BROWSER, L"\\AppData\\Local\\Microsoft\\Edge\\User Data\\Default\\Network\\Cookies" }
};

// Exactly one narrow subscription per fixed name. The subscription service
// matches the literal. No path or user string is needed in the watch.
typedef struct { void *subscription, *signal; } Source;
typedef struct { uint32_t id, version, rights; uint64_t at; } Evidence;
struct AMAccessWatch {
    Source sources[LEN(targets)];
    void *context;
    uint64_t started, previous;
};

static void clear_private(void *p, size_t count) {
    volatile unsigned char *address = p;
    while (count--) *address++ = 0;
}

#ifdef AM_ACCESS_WATCH_TEST
// Test builds contain no Event Log APIs, profile lookup or disk I/O.
static bool profile_for_user(const char *home,wchar_t *profile);
static bool authorized(void);
static uint64_t clock_ticks(void);
static void *render_context(void);
static bool subscribe(Source *source,const wchar_t *query);
static void close_source(Source *source);
static void close_context(void *context);
static int ready(Source *source);
static int next_record(Source *source,void *context,Evidence *record);
#else
static HANDLE user_token(void) {
    HANDLE token = NULL;
    if (OpenThreadToken(GetCurrentThread(),TOKEN_QUERY,TRUE,&token)) {
        CloseHandle(token);
        return NULL;
    }
    if (GetLastError()!=ERROR_NO_TOKEN || !OpenProcessToken(GetCurrentProcess(),TOKEN_QUERY,&token)) return NULL;
    TOKEN_ELEVATION elevation;
    DWORD n=0;
    if (GetTokenInformation(token,TokenElevation,&elevation,sizeof elevation,&n) &&
        n==sizeof elevation && !elevation.TokenIsElevated) return token;
    CloseHandle(token);
    return NULL;
}

static bool authorized(void) {
    HANDLE token=user_token();
    if (!token) return false;
    CloseHandle(token);
    return true;
}

static bool profile_for_user(const char *home,wchar_t *profile) {
    // The caller's home must agree with the process token. Never substitute
    // the caller's path into a Security query, even on a case-insensitive FS.
    size_t length=0;
    while (length<4*profileCapacity && home[length]) ++length;
    if (!length || length==4*profileCapacity) return false;
    HANDLE token=user_token();
    if (!token) return false;
    DWORD capacity=profileCapacity;
    bool valid=GetUserProfileDirectoryW(token,profile,&capacity) && capacity>1 && capacity<=profileCapacity;
    CloseHandle(token);
    if (!valid) return false;
    wchar_t requested[profileCapacity];
    int n=MultiByteToWideChar(CP_UTF8,MB_ERR_INVALID_CHARS,home,(int)length,requested,profileCapacity-1);
    int offset=(n>=4 && requested[0]==L'/' && requested[2]==L':') ? 1 : 0;
    for (int i=offset;i<n;++i) if (requested[i]==L'/') requested[i]=L'\\';
    if (n>offset && requested[n-1]==L'\\') --n;
    bool same=n>offset && CompareStringOrdinal(requested+offset,n-offset,profile,-1,TRUE)==CSTR_EQUAL;
    clear_private(requested,sizeof requested);
    return same;
}

static uint64_t clock_ticks(void) {
    FILETIME value;
    GetSystemTimePreciseAsFileTime(&value);
    return ((uint64_t)value.dwHighDateTime<<32) | value.dwLowDateTime;
}

static void *render_context(void) {
    LPCWSTR paths[] = {
        L"Event/System/EventID", L"Event/System/Version",
        L"Event/EventData/Data[@Name='AccessMask']", L"Event/System/TimeCreated/@SystemTime"
    };
    return EvtCreateRenderContext((DWORD)LEN(paths),paths,EvtRenderContextValues);
}

static bool subscribe(Source *source,const wchar_t *query) {
    // Start with a drain as in the Windows pull-subscription contract.
    // The subscription itself is still future-only.
    source->signal=CreateEventW(NULL,TRUE,TRUE,NULL);
    if (!source->signal) return false;
    source->subscription=EvtSubscribe(NULL,source->signal,L"Security",query,NULL,NULL,NULL,
                                     EvtSubscribeToFutureEvents|EvtSubscribeStrict);
    return source->subscription!=NULL;
}

static void close_source(Source *source) {
    if (source->subscription) EvtClose(source->subscription);
    if (source->signal) CloseHandle(source->signal);
}

static void close_context(void *context) { EvtClose(context); }

static int ready(Source *source) {
    DWORD state=WaitForSingleObject(source->signal,0);
    if (state==WAIT_TIMEOUT) return 0;
    // Reset before draining so arrivals during the last iteration signal again.
    return state==WAIT_OBJECT_0 && ResetEvent(source->signal) ? 1 : -1;
}

// Never render process data, object names, identities or localized XML.
// Unknown field types, loss and service failures invalidate the whole batch.
static int next_record(Source *source,void *context,Evidence *record) {
    DWORD received=0;
    EVT_HANDLE event=NULL;
    if (!EvtNext(source->subscription,1,&event,5,0,&received)) {
        DWORD error=GetLastError();
        // A timeout is not a drained queue. Check again on the next
        // bounded poll even if no additional matching object arrives.
        if (error==ERROR_TIMEOUT) return SetEvent(source->signal) ? 0 : -1;
        return error==ERROR_NO_MORE_ITEMS ? 0 : -1;
    }
    if (!event) return -1;
    EVT_VARIANT fields[4];
    DWORD size=0,count=0;
    bool valid=received==1 && EvtRender(context,event,EvtRenderEventValues,sizeof fields,fields,&size,&count)
        && count==LEN(fields) && size==sizeof fields
        && fields[0].Type==EvtVarTypeUInt16 && fields[1].Type==EvtVarTypeByte
        && (fields[2].Type==EvtVarTypeHexInt32 || fields[2].Type==EvtVarTypeUInt32)
        && fields[3].Type==EvtVarTypeFileTime;
    if (valid) *record=(Evidence){fields[0].UInt16Val,fields[1].ByteVal,fields[2].UInt32Val,fields[3].FileTimeVal};
    clear_private(fields,sizeof fields);
    return EvtClose(event) && valid ? 1 : -1;
}
#endif

// Reject unsupported literals before creating any subscription. No escaping,
// wildcard matching, redirected roots, tolerant query mode or broader retry.
static bool literal(const wchar_t *profile) {
    size_t n=wcslen(profile);
    if (n<4 || n>=profileCapacity || profile[1]!=L':' || profile[2]!=L'\\' ||
        !((profile[0]>=L'A' && profile[0]<=L'Z') || (profile[0]>=L'a' && profile[0]<=L'z'))) return false;
    for (size_t i=3;i<=n;++i) {
        wchar_t c=profile[i];
        if (!c || c==L'\\') {
            if (profile[i-1]==L'\\' || profile[i-1]==L' ' || profile[i-1]==L'.') return false;
        } else if (c<32 || wcschr(L"'\"*?<>|:/&[]",c)) return false;
    }
    return true;
}

static void disarm(AMAccessWatch *watch) {
    for (size_t i=0;i<LEN(targets);++i) close_source(&watch->sources[i]);
    if (watch->context) close_context(watch->context);
    clear_private(watch,sizeof *watch);
}

void am_access_watch_stop(AMAccessWatch *watch) {
    if (!watch) return;
    disarm(watch);
    free(watch);
}

// The hosted syntax check uses this same filter with a fabricated root.
static bool event_filter(wchar_t *query,size_t capacity,const wchar_t *profile,size_t index) {
    if (!query || !capacity || !profile || !literal(profile) || index>=LEN(targets)) return false;
    int n=swprintf(query,capacity,
        L"*[System[Provider[@Name='Microsoft-Windows-Security-Auditing'] and EventID=4663 and Version=1]"
        L" and EventData[Data[@Name='ObjectType']='File'] and EventData[Data[@Name='ObjectName']='%ls%ls']"
        L" and EventData[band(Data[@Name='AccessMask'],1)]]",profile,targets[index].suffix);
    return n>0 && (size_t)n<capacity;
}

AMAccessWatch *am_access_watch_start(const char *home) {
    if (!home || !*home) return NULL;
    wchar_t profile[profileCapacity]={0}, query[queryCapacity];
    AMAccessWatch *watch=NULL;
    if (!profile_for_user(home,profile) || !literal(profile)) goto done;
    watch=calloc(1,sizeof *watch);
    if (!watch) goto done;
    watch->context=render_context();
    watch->previous=watch->started=clock_ticks();
    if (!watch->context || !watch->started) goto unavailable;
    for (size_t i=0;i<LEN(targets);++i) {
        if (!event_filter(query,LEN(query),profile,i) || !subscribe(&watch->sources[i],query)) goto unavailable;
        clear_private(query,sizeof query);
    }
    goto done;
unavailable:
    am_access_watch_stop(watch);
    watch=NULL;
done:
    clear_private(profile,sizeof profile);
    clear_private(query,sizeof query);
    return watch;
}

int32_t am_access_watch_poll(AMAccessWatch *watch,AMLiveNotice *notice) {
    if (!notice) return 0;
    *notice=(AMLiveNotice){0};
    if (!watch) return 0;
    // Subscription success cannot establish the target SACL, audit policy,
    // existence of a target, complete delivery or a successful data read.
    notice->lost=AM_ACCESS_ALL;
    if (!watch->context || !authorized()) goto gap;
    uint64_t now=clock_ticks();
    if (now<watch->previous || now-watch->previous>maxAge) goto gap;
    uint32_t changed=0;
    for (size_t i=0;i<LEN(targets);++i) {
        Source *source=&watch->sources[i];
        int state=ready(source);
        if (state<0) goto gap;
        if (!state) continue;
        for (size_t count=0;;++count) {
            Evidence value={0};
            int event=next_record(source,watch->context,&value);
            if (!event) break;
            uint64_t observed=clock_ticks();
            if (event<0 || count>=recordsPerSource || value.id!=4663 || value.version!=1 ||
                !(value.rights & 1u) || value.at<watch->started || observed<now ||
                value.at>observed || observed-value.at>maxAge) goto gap;
            changed |= targets[i].category;
        }
    }
    watch->previous=now;
    notice->active=AM_ACCESS_ALL;
    notice->changed=changed;
    return 1;
gap:
    disarm(watch);
    return 0;
}
#endif
