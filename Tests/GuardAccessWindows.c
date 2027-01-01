// Compile only the mocked adapter. No access to the system profile,
// event log, file system, account credentials or Windows audit settings.
#ifndef AM_ACCESS_WATCH_TEST
#error Compile this test with AM_ACCESS_WATCH_TEST
#endif
#ifdef NDEBUG
#error Assertions are required
#endif
#include "../SharedCore/GuardAccessWindows.c"
#include <assert.h>
#include <stdio.h>

static const wchar_t fixture[]=L"W:\\Users\\Fixture";
static const wchar_t *profile;
static uint64_t now;
static bool permitted, renderOK;
static int failAt, attempts, signals, contexts, subscriptions;
static Evidence next;
static int available[LEN(targets)];
static bool lost, malformed;

static bool profile_for_user(const char *home,wchar_t *output) {
    if (!permitted || strcmp(home,"synthetic-owner")) return false;
    size_t n=wcslen(profile)+1;
    assert(n<profileCapacity);
    memcpy(output,profile,n*sizeof *profile);
    return true;
}
static bool authorized(void) { return permitted; }
static uint64_t clock_ticks(void) { return now; }
static void *render_context(void) {
    if (!renderOK) return NULL;
    contexts++;
    return &contexts;
}
static bool subscribe(Source *source,const wchar_t *query) {
    const wchar_t *names[] = {
        L"\\.ssh\\id_ed25519", L"\\.ssh\\id_rsa", L"\\.aws\\credentials", L"\\.env",
        L"\\AppData\\Local\\Google\\Chrome\\User Data\\Default\\Network\\Cookies",
        L"\\AppData\\Local\\Microsoft\\Edge\\User Data\\Default\\Network\\Cookies"
    };
    assert(LEN(targets)==LEN(names) && (size_t)attempts<LEN(names));
    wchar_t expected[queryCapacity];
    assert(swprintf(expected,LEN(expected),
        L"*[System[Provider[@Name='Microsoft-Windows-Security-Auditing'] and EventID=4663 and Version=1]"
        L" and EventData[Data[@Name='ObjectType']='File'] and EventData[Data[@Name='ObjectName']='W:\\Users\\Fixture%ls']"
        L" and EventData[band(Data[@Name='AccessMask'],1)]]",names[attempts])>0);
    assert(!wcscmp(expected,query));
    int index=attempts++;
    source->signal=&signals;
    signals++;
    if (index==failAt) return false;
    source->subscription=&available[index];
    subscriptions++;
    return true;
}
static void close_source(Source *source) {
    if (source->signal) --signals;
    if (source->subscription) --subscriptions;
}
static void close_context(void *context) {
    assert(context==&contexts);
    --contexts;
}
static int ready(Source *source) {
    assert(source->subscription && source->signal);
    return lost ? -1 : *(int *)source->subscription!=0;
}
static int next_record(Source *source,void *context,Evidence *record) {
    assert(context==&contexts && source->subscription);
    if (malformed) return -1;
    int *n=source->subscription;
    if (!*n) return 0;
    --*n;
    *record=next;
    return 1;
}

static void closed(void) {
    assert(!signals && !contexts && !subscriptions);
}
static void reset(void) {
    closed();
    profile=fixture;
    now=UINT64_C(134440000000000000);
    permitted=renderOK=true;
    failAt=-1;
    attempts=0;
    memset(available,0,sizeof available);
    lost=malformed=false;
    next=(Evidence){4663,1,1,now};
}
static AMAccessWatch *begin(void) {
    reset();
    AMAccessWatch *w=am_access_watch_start("synthetic-owner");
    assert(w && attempts==6 && contexts==1 && signals==6 && subscriptions==6);
    return w;
}
static void expect(AMAccessWatch *w,uint32_t changed) {
    AMLiveNotice result={~0U,~0U,~0U};
    assert(am_access_watch_poll(w,&result)==1);
    assert(result.active==AM_ACCESS_ALL && result.changed==changed && result.lost==AM_ACCESS_ALL);
}
static void gap(AMAccessWatch *w) {
    AMLiveNotice result={~0U,~0U,~0U};
    for (int i=0;i<2;++i) {
        assert(!am_access_watch_poll(w,&result));
        assert(!result.active && !result.changed && result.lost==AM_ACCESS_ALL);
        closed();
        permitted=true; // a disarmed watch cannot silently become authorized
    }
    am_access_watch_stop(w);
    closed();
}

int main(void) {
    reset();
    am_access_watch_stop(NULL);
    AMLiveNotice invalid={~0U,~0U,~0U};
    assert(!am_access_watch_poll(NULL,&invalid));
    assert(!invalid.active && !invalid.changed && !invalid.lost);
    assert(!am_access_watch_start(NULL) && !am_access_watch_start("") &&
           !am_access_watch_start("other-owner"));
    permitted=false;
    assert(!am_access_watch_start("synthetic-owner") && !attempts);
    permitted=true;
    const wchar_t *unsupported[]={L"",L"W:\\",L"not-absolute",L"\\\\server\\share",
        L"W:\\Users\\A'B",L"W:\\Users\\A*B",L"W:\\Users\\A\\..\\B",
        L"W:\\Users\\A[B]",L"W:\\Users\\temp. ",L"W:\\Users\\A\nB"};
    for (size_t i=0;i<LEN(unsupported);++i) {
        profile=unsupported[i];
        assert(!am_access_watch_start("synthetic-owner") && !attempts);
    }
    reset();
    renderOK=false;
    assert(!am_access_watch_start("synthetic-owner") && !attempts);
    for (int i=0;i<6;++i) {
        reset();
        failAt=i;
        assert(!am_access_watch_start("synthetic-owner") && attempts==i+1);
        closed();
    }
    AMAccessWatch *w=begin();
    expect(w,0);
    const uint32_t category[]={AM_ACCESS_SSH,AM_ACCESS_SSH,AM_ACCESS_CLOUD,
                               AM_ACCESS_ENVIRONMENT,AM_ACCESS_BROWSER,AM_ACCESS_BROWSER};
    for (size_t i=0;i<LEN(category);++i) {
        available[i]=recordsPerSource;
        expect(w,category[i]);
        expect(w,0);
    }
    for (size_t i=0;i<LEN(category);++i) available[i]=1;
    next.rights=0x120089;
    now+=maxAge;
    expect(w,AM_ACCESS_ALL);
    am_access_watch_stop(w);
    for (int i=0;i<11;++i) {
        w=begin();
        available[5]=1;
        switch (i) {
            case 0: permitted=false; break;
            case 1: next.id=4656; break;
            case 2: next.version=2; break;
            case 3: next.rights=2; break;
            case 4: next.at--; break;
            case 5: next.at++; break;
            case 6: now--; break;
            case 7: now+=maxAge+1; break;
            case 8: lost=true; break;
            case 9: malformed=true; break;
            case 10:
                available[0]=1;
                available[5]=recordsPerSource+1;
                break;
        }
        gap(w);
    }
    puts("PASS Windows future-only access filter model, scope, partial coverage, gaps and closure");
    return 0;
}
