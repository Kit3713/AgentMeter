// No production roots. Only a CI-only build can create volatile test keys.
#ifndef AM_LIVE_GUARD_TEST
#error Build with AM_LIVE_GUARD_TEST
#endif
#ifdef NDEBUG
#error This test requires assertions
#endif
#include "../SharedCore/LiveGuardWindows.c"
#include <assert.h>
#include <stdio.h>
#ifdef AM_LIVE_GUARD_TEST_REGISTRY
#include <psapi.h>
#endif

static WCHAR base[MAX_PATH];
static char utf8[MAX_PATH*4];
static const WCHAR *dirs[]={L".codex",L".claude",L".gemini",L".grok",L".ollama",L"etc",L"Startup"};

static void path_for(WCHAR *out,const WCHAR *name) {
    int n=swprintf(out,MAX_PATH,L"%ls\\%ls",base,name);
    assert(n>0 && n<MAX_PATH);
}
static void folder(const WCHAR *name,bool add) {
    WCHAR path[MAX_PATH];
    path_for(path,name);
    assert(add ? CreateDirectoryW(path,NULL) : RemoveDirectoryW(path));
}
static void write_dummy(const WCHAR *name) {
    WCHAR path[MAX_PATH];
    path_for(path,name);
    HANDLE handle=CreateFileW(path,GENERIC_WRITE,0,NULL,CREATE_NEW,FILE_ATTRIBUTE_TEMPORARY,NULL);
    assert(handle!=INVALID_HANDLE_VALUE);
    DWORD wrote=0;
    assert(WriteFile(handle,"{}",2,&wrote,NULL) && wrote==2);
    CloseHandle(handle);
}
static void move(const WCHAR *old,const WCHAR *name) {
    WCHAR from[MAX_PATH],to[MAX_PATH];
    path_for(from,old);
    path_for(to,name);
    assert(MoveFileExW(from,to,MOVEFILE_REPLACE_EXISTING));
}
static void remove_dummy(const WCHAR *name) {
    WCHAR path[MAX_PATH];
    path_for(path,name);
    assert(DeleteFileW(path));
}
static AMLiveNotice poll_now(AMLiveGuard *guard) {
    AMLiveNotice event={UINT32_MAX,UINT32_MAX,UINT32_MAX};
    assert(am_live_guard_poll(guard,&event)==1);
    assert(((event.active|event.changed|event.lost)&~guard->mask)==0);
    return event;
}
static void expect(AMLiveGuard *guard,uint32_t mask) {
    for (int i=0; i<200; ++i) {
        AMLiveNotice event=poll_now(guard);
        assert(event.active & mask);
        assert(!(event.changed & ~mask));
        if (event.changed==mask) return;
        Sleep(10);
    }
    assert(0 && "Timed out waiting for scoped notification");
}
static void parser(void) {
    DWORD buffer[batchBytes/sizeof(DWORD)]={0};
    const WCHAR *name=L".claude.json";
    DWORD n=(DWORD)wcslen(name)*sizeof(WCHAR);
    buffer[1]=FILE_ACTION_RENAMED_NEW_NAME;
    buffer[2]=n;
    memcpy(buffer+3,name,n);
    assert(decode(buffer,12+n,name)==1);
    assert(decode(buffer,12+n,L".CLAUDE.JSON")==1);
    assert(decode(buffer,12+n,L".claude.json.bak")==0);
    assert(decode(buffer,batchBytes+1,name)<0);
    for (DWORD i=0;i<12+n;++i) assert(decode(buffer,i,name)<0);
    buffer[0]=12+n;
    assert(decode(buffer,12+n+8,name)<0);
    buffer[0]=8;
    assert(decode(buffer,12+n,name)<0);
    buffer[0]=0;
    buffer[2]=UINT32_MAX;
    assert(decode(buffer,12+n,name)<0);
    buffer[2]=n-1;
    assert(decode(buffer,12+n,name)<0);
    buffer[2]=n;
    buffer[1]=6;
    assert(decode(buffer,12+n,name)<0);
}

static void directories(void) {
    static const WCHAR *targets[]={L".codex\\config.toml",L".claude\\settings.json",L".claude.json",
        L".gemini\\settings.json",L".grok\\config.toml",L".ollama\\server.json",
        L"fleet-policy.json",L"etc\\hosts",L"Startup\\example.txt"};
    uint32_t mask=AM_GUARD_AI|AM_GUARD_POLICY|AM_GUARD_HOSTS|AM_GUARD_STARTUP;
    for (size_t i=0;i<ARRAYSIZE(dirs);++i) folder(dirs[i],true);
    AMLiveGuard *g=am_live_guard_start(utf8,utf8,mask);
    assert(g);
    AMLiveNotice start=poll_now(g);
    if (start.active!=mask || start.changed || start.lost!=AM_GUARD_STARTUP)
        fprintf(stderr,"Synthetic directory masks (active/changed/gap) %u/%u/%u\n",
                (unsigned)start.active,(unsigned)start.changed,(unsigned)start.lost);
    assert(start.active==mask && start.changed==0 && start.lost==AM_GUARD_STARTUP);
    write_dummy(L".claude.json.bak");
    folder(L".codex\\nested",true);
    write_dummy(L".codex\\nested\\config.toml");
    for (int i=0;i<10;++i) {
        Sleep(5);
        assert(poll_now(g).changed==0);
    }
    remove_dummy(L".claude.json.bak");
    remove_dummy(L".codex\\nested\\config.toml");
    folder(L".codex\\nested",false);
    for (size_t i=0;i<ARRAYSIZE(targets);++i) {
        write_dummy(targets[i]);
        expect(g,files[i].bit);
        // Several notices for a create/write/close are valid.
        for (int j=0;j<5;++j) { Sleep(5); assert(!(poll_now(g).changed & ~files[i].bit)); }
    }
    write_dummy(L".codex\\rewrite.tmp");
    move(L".codex\\rewrite.tmp",targets[0]);
    expect(g,AM_GUARD_CODEX);
    move(L".codex",L"old");
    folder(L".codex",true);
    AMLiveNotice replaced=poll_now(g);
    assert((replaced.lost & AM_GUARD_CODEX) && !(replaced.changed & AM_GUARD_CODEX));
    write_dummy(L".codex\\config.toml");
    expect(g,AM_GUARD_CODEX);
    am_live_guard_stop(g);
    for (size_t i=0;i<ARRAYSIZE(targets);++i) remove_dummy(targets[i]);
    remove_dummy(L"old\\config.toml");
    folder(L"old",false);
    for (size_t i=0;i<ARRAYSIZE(dirs);++i) folder(dirs[i],false);
    g=am_live_guard_start(utf8,utf8,AM_GUARD_CODEX);
    assert(g && poll_now(g).active==0);
    folder(L".codex",true);
    AMLiveNotice added=poll_now(g);
    assert(added.active==AM_GUARD_CODEX && added.lost==AM_GUARD_CODEX && !added.changed);
    write_dummy(targets[0]);
    expect(g,AM_GUARD_CODEX);
    remove_dummy(targets[0]);
    expect(g,AM_GUARD_CODEX);
    // The in-flight notice must not outlive the caller's authority.
    write_dummy(targets[0]);
    fixtureEligible=false;
    AMLiveNotice denied={0};
    assert(am_live_guard_poll(g,&denied)==0 && denied.lost==AM_GUARD_CODEX &&
           !denied.active && !denied.changed && !g->dirs[0].handle);
    assert(!am_live_guard_start(utf8,utf8,AM_GUARD_CODEX));
    fixtureEligible=true;
    assert(am_live_guard_poll(g,&denied)==0 && !(denied.active|denied.changed|denied.lost));
    am_live_guard_stop(g);
    remove_dummy(targets[0]);
    folder(L".codex",false);
    puts("PASS Windows fixed directory categories, exclusions, replacements and recovery");
}

#ifdef AM_LIVE_GUARD_TEST_REGISTRY
// Only the disposable process. Windows transfer counters can include
// non-disk operations. Working-set samples are endpoints, not peak memory.
typedef struct {
    ULONGLONG timeMs,cpu100ns,workingSet,written;
} IdleSample;
static ULONGLONG ticks(FILETIME v) {
    return ((ULONGLONG)v.dwHighDateTime<<32) | v.dwLowDateTime;
}
static IdleSample sample_self(void) {
    HANDLE self=GetCurrentProcess();
    FILETIME created,exited,kernel,user;
    IO_COUNTERS io;
    PROCESS_MEMORY_COUNTERS memory;
    assert(GetProcessMemoryInfo(self,&memory,sizeof memory));
    assert(GetProcessIoCounters(self,&io));
    assert(GetProcessTimes(self,&created,&exited,&kernel,&user));
    return (IdleSample){GetTickCount64(),ticks(kernel)+ticks(user),memory.WorkingSetSize,io.WriteTransferCount};
}
static void idle_trial(AMLiveGuard *guard) {
    IdleSample start=sample_self();
    for (int i=0;i<65;++i) {
        Sleep(1000);
        if (guard) {
            AMLiveNotice event=poll_now(guard);
            assert(event.active==AM_GUARD_ALL && !event.changed && !event.lost);
        }
    }
    IdleSample end=sample_self();
    assert(end.written>=start.written && end.cpu100ns>=start.cpu100ns);
    printf("Windows %s | %llu ms | CPU %.3f ms | working set %llu -> %llu B | process write transfer delta %llu B\n",
        guard ? "eleven-area fixture" : "control",end.timeMs-start.timeMs,
        (double)(end.cpu100ns-start.cpu100ns)/10000.,start.workingSet,end.workingSet,end.written-start.written);
}

static HKEY temporary_key(HKEY parent,const WCHAR *name) {
    HKEY key=NULL;
    DWORD disposition=0;
    assert(RegCreateKeyExW(parent,name,0,NULL,REG_OPTION_VOLATILE,
        KEY_READ|KEY_WRITE,NULL,&key,&disposition)==ERROR_SUCCESS && disposition==REG_CREATED_NEW_KEY);
    return key;
}
static void registry(void) {
    WCHAR hosted[32]={0};
    assert(GetEnvironmentVariableW(L"RUNNER_ENVIRONMENT",hosted,ARRAYSIZE(hosted))==13 &&
           wcscmp(hosted,L"github-hosted")==0);
    WCHAR prefix[MAX_PATH];
    assert(swprintf(prefix,MAX_PATH,L"Software\\AgentMeterObserverFixture-%lu-%llu",
        (unsigned long)GetCurrentProcessId(),(unsigned long long)GetTickCount64())>0);
    fixtureBase=temporary_key(HKEY_CURRENT_USER,prefix);
    HKEY children[ARRAYSIZE(keys)];
    for (size_t i=0;i<ARRAYSIZE(keys);++i) children[i]=temporary_key(fixtureBase,keys[i].subkey);
    const uint32_t mask=AM_GUARD_ALL;
    for (size_t i=0;i<ARRAYSIZE(dirs);++i) folder(dirs[i],true);
    const bool measure=GetEnvironmentVariableW(L"AGENTMETER_TEST_GUARD_COST",hosted,ARRAYSIZE(hosted))==1 && hosted[0]==L'1';
    if (measure) idle_trial(NULL);
    AMLiveGuard *guard=am_live_guard_start(utf8,utf8,mask);
    assert(guard);
    AMLiveNotice first=poll_now(guard);
    assert(first.active==mask && !first.changed && !first.lost);
    if (measure) idle_trial(guard);
    for (size_t i=0;i<2;++i) {
        for (DWORD value=1;value<=2;++value) {
            assert(RegSetValueExW(children[i],L"Fixture",0,REG_DWORD,(BYTE *)&value,sizeof value)==ERROR_SUCCESS);
            expect(guard,keys[i].bit);
        }
    }
    HKEY nested=temporary_key(children[2],L"Example");
    expect(guard,AM_GUARD_TRUST);
    RegCloseKey(nested);
    assert(RegDeleteKeyW(children[2],L"Example")==ERROR_SUCCESS);
    expect(guard,AM_GUARD_TRUST);
    RegCloseKey(children[1]);
    assert(RegDeleteKeyW(fixtureBase,keys[1].subkey)==ERROR_SUCCESS);
    AMLiveNotice lost=poll_now(guard);
    assert((lost.lost & AM_GUARD_PROXY) && !(lost.active & AM_GUARD_PROXY) &&
           !(lost.changed & AM_GUARD_PROXY));
    children[1]=temporary_key(fixtureBase,keys[1].subkey);
    AMLiveNotice back=poll_now(guard);
    assert((back.lost & AM_GUARD_PROXY) && (back.active & AM_GUARD_PROXY) &&
           !(back.changed & AM_GUARD_PROXY));
    am_live_guard_stop(guard);
    for (size_t i=0;i<ARRAYSIZE(keys);++i) {
        RegCloseKey(children[i]);
        assert(RegDeleteKeyW(fixtureBase,keys[i].subkey)==ERROR_SUCCESS);
    }
    RegCloseKey(fixtureBase);
    fixtureBase=NULL;
    assert(RegDeleteKeyW(HKEY_CURRENT_USER,prefix)==ERROR_SUCCESS);
    for (size_t i=0;i<ARRAYSIZE(dirs);++i) folder(dirs[i],false);
    puts("PASS Windows temporary key notifications, rearm and category isolation");
}
#endif

int main(void) {
    parser();
    AMLiveNotice invalid={1,1,1};
    assert(!am_live_guard_poll(NULL,&invalid) && !(invalid.active|invalid.changed|invalid.lost));
    am_live_guard_stop(NULL);
    // A hosted runner may supply an 8.3 alias in TEMP. Keep the production
    // requirement that the supplied root match the final directory name.
    WCHAR temp[MAX_PATH],raw[MAX_PATH];
    DWORD n=GetTempPathW(MAX_PATH,raw);
    assert(n && n<MAX_PATH);
    n=GetLongPathNameW(raw,temp,MAX_PATH);
    assert(n && n<MAX_PATH-60 && temp[n-1]==L'\\');
    if (_wcsicmp(raw,temp)) puts("Expanded short temporary root for exact-path testing");
    assert(swprintf(base,MAX_PATH,L"%lsAgentMeterTest-%lu-%llu",temp,(unsigned long)GetCurrentProcessId(),
                    (unsigned long long)GetTickCount64())>0);
    assert(CreateDirectoryW(base,NULL));
    assert(WideCharToMultiByte(CP_UTF8,WC_ERR_INVALID_CHARS,base,-1,utf8,sizeof utf8,NULL,NULL)>0);
    assert(!am_live_guard_start(utf8,utf8,0));
    assert(!am_live_guard_start(utf8,utf8,1u<<15));
    assert(!am_live_guard_start("relative",utf8,AM_GUARD_AI));
    assert(!am_live_guard_start("C:\\test\\..\\else",utf8,AM_GUARD_AI));
    assert(!am_live_guard_start(utf8,"\\\\server\\path",AM_GUARD_HOSTS));
    WCHAR url[pathUnits];
    assert(root("/C:/test/directory/",url) && !wcscmp(url,L"C:\\test\\directory"));
    directories();
#ifdef AM_LIVE_GUARD_TEST_REGISTRY
    registry();
#endif
    DWORD begin=0,end=0;
    assert(GetProcessHandleCount(GetCurrentProcess(),&begin));
    for (int i=0;i<32;++i) {
        AMLiveGuard *g=am_live_guard_start(utf8,utf8,AM_GUARD_CLAUDE_MCP);
        assert(g && poll_now(g).active==AM_GUARD_CLAUDE_MCP);
        am_live_guard_stop(g);
    }
    assert(GetProcessHandleCount(GetCurrentProcess(),&end) && end==begin);
    assert(RemoveDirectoryW(base));
    puts("PASS Windows notification cancellation and bounded handle ownership");
    return 0;
}
