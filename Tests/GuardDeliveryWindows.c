// Real event subscription, filtering and rendering on a disposable Windows VM.
// Only this test publisher and channel generate or receive events. The
// production Security subscription and real user profile are never opened.
#if !defined(_WIN32) || !defined(AM_TEST_DESCRIPTOR)
#error Build with Tests/guard_delivery_windows.ps1 on a hosted Windows runner
#endif
#include "../SharedCore/GuardAccessWindows.c"
#include <evntprov.h>
#include <stdio.h>
#include <GuardPublisher.h>

#define REQUIRE(condition) do { if (!(condition)) { \
    fprintf(stderr,"Fixture delivery failed at line %d, OS status %lu\n",__LINE__,(unsigned long)GetLastError()); \
    return 1; } } while (0)

static const wchar_t channel[]=L"AgentMeter-Test-PrivateReview/Operational";
static const wchar_t root[]=L"W:\\Users\\Synthetic Check";

static bool test_source(Source *src,size_t index) {
    wchar_t query[queryCapacity],local[queryCapacity];
    // Keep the shipping path, type, version and rights predicates intact.
    const wchar_t original[]=L"Microsoft-Windows-Security-Auditing";
    if (!event_filter(query,LEN(query),root,index)) return false;
    const wchar_t *at=wcsstr(query,original);
    if (!at || wcsstr(at+1,original)) return false;
    int n=swprintf(local,LEN(local),L"%.*lsAgentMeter-Test-PrivateReview%ls",
                    (int)(at-query),query,at+LEN(original)-1);
    if (n<=0 || (size_t)n>=LEN(local)) return false;
    src->signal=CreateEventW(NULL,TRUE,FALSE,NULL);
    if (!src->signal) return false;
    src->subscription=EvtSubscribe(NULL,src->signal,channel,local,NULL,NULL,NULL,
                                   EvtSubscribeToFutureEvents|EvtSubscribeStrict);
    return src->subscription!=NULL;
}

static bool emit_test(REGHANDLE writer,const wchar_t *kind,const wchar_t *suffix,uint32_t mask) {
    // Synthetic strings only. Do not create or open the named object.
    wchar_t name[512];
    int n=swprintf(name,LEN(name),L"%ls%ls",root,suffix);
    if (n<1 || (size_t)n>=LEN(name)) return false;
    EVENT_DATA_DESCRIPTOR data[3];
    EventDataDescCreate(&data[0],kind,(ULONG)((wcslen(kind)+1)*sizeof(*kind)));
    EventDataDescCreate(&data[1],name,(ULONG)((n+1)*sizeof(*name)));
    EventDataDescCreate(&data[2],&mask,sizeof mask);
    return EventWrite(writer,&AM_TEST_DESCRIPTOR,(ULONG)LEN(data),data)==ERROR_SUCCESS;
}

static bool get_test(Source *source,void *context,Evidence *value,ULONGLONG until) {
    while (GetTickCount64()<until) {
        DWORD state=WaitForSingleObject(source->signal,100);
        if (state==WAIT_TIMEOUT) continue;
        if (state!=WAIT_OBJECT_0 || ready(source)!=1) return false;
        int rc=next_record(source,context,value);
        if (rc<0) fprintf(stderr,"Synthetic record could not be rendered.\n");
        if (rc) return rc==1;
    }
    fprintf(stderr,"Synthetic subscription timeout.\n");
    return false;
}

// Isolate predicate or field-type differences between Windows versions.
// This code can only query the dedicated fixture channel. Output counts and
// numeric schema metadata, never event text or object values.
static void diagnose(void *context) {
    static const struct { const char *label; const wchar_t *predicate; } queries[]={
        {"provider",L"*[System[Provider[@Name='AgentMeter-Test-PrivateReview']]]"},
        {"schema",L"*[System[Provider[@Name='AgentMeter-Test-PrivateReview'] and EventID=4663 and Version=1]]"},
        {"type",L"*[EventData[Data[@Name='ObjectType']='File']]"},
        {"first-name",L"*[EventData[Data[@Name='ObjectName']='W:\\Users\\Synthetic Check\\.ssh\\id_ed25519']]"},
        {"rights",L"*[EventData[band(Data[@Name='AccessMask'],1)]]"},
        {"rights-position",L"*[EventData[band(Data[3],1)]]"},
        {"rights-hex",L"*[EventData[band(Data[@Name='AccessMask'],0x1)]]"},
        {"rights-condition",L"*[EventData[Data[@Name='AccessMask' and band(.,1)]]]"},
        {"rights-equality",L"*[EventData[Data[@Name='AccessMask']=17]]"},
        {"first-file",L"*[EventData[Data[@Name='ObjectType']='File' and Data[@Name='ObjectName']='W:\\Users\\Synthetic Check\\.ssh\\id_ed25519']]"},
        {"split",L"*[System[Provider[@Name='AgentMeter-Test-PrivateReview'] and EventID=4663 and Version=1] and EventData[Data[@Name='ObjectType']='File'] and EventData[Data[@Name='ObjectName']='W:\\Users\\Synthetic Check\\.ssh\\id_ed25519'] and EventData[band(Data[@Name='AccessMask'],1)]]"}
    };
    for (size_t i=0;i<LEN(queries);++i) {
        EVT_HANDLE stream=EvtQuery(NULL,channel,queries[i].predicate,EvtQueryChannelPath|EvtQueryForwardDirection);
        if (!stream) {
            fprintf(stderr,"Synthetic %s query rejected: %lu\n",queries[i].label,(unsigned long)GetLastError());
            continue;
        }
        int count=0;
        EVT_HANDLE probe=NULL;
        DWORD received=0;
        while (count<25 && EvtNext(stream,1,&probe,50,0,&received)) {
            if (i==0 && count==0) {
                EVT_VARIANT items[32]={0};
                DWORD size=0,fields=0;
                BOOL ok=EvtRender(context,probe,EvtRenderEventValues,sizeof items,items,&size,&fields);
                fprintf(stderr,"Synthetic numeric render ok=%d size=%lu fields=%lu types=%lu,%lu,%lu,%lu\n",
                        ok,size,fields,items[0].Type,items[1].Type,items[2].Type,items[3].Type);
            }
            ++count;
            EvtClose(probe);
        }
        fprintf(stderr,"Synthetic query %s: %d records\n",queries[i].label,count);
        EvtClose(stream);
    }
}

int main(void) {
    WCHAR hosted[32];
    REQUIRE(GetEnvironmentVariableW(L"RUNNER_ENVIRONMENT",hosted,LEN(hosted))==13 &&
            wcscmp(hosted,L"github-hosted")==0);
    REQUIRE(AM_TEST_DESCRIPTOR.Id==4663 && AM_TEST_DESCRIPTOR.Version==1 && AM_TEST_DESCRIPTOR.Channel==16);
    REGHANDLE writer=0;
    REQUIRE(EventRegister(&AMTESTPROVIDER,NULL,NULL,&writer)==ERROR_SUCCESS);
    for (int i=0;i<100 && !EventEnabled(writer,&AM_TEST_DESCRIPTOR);++i) Sleep(50);
    REQUIRE(EventEnabled(writer,&AM_TEST_DESCRIPTOR));
    Source receivers[LEN(targets)]={0};
    void *context=render_context();
    REQUIRE(context);
    for (size_t i=0;i<LEN(targets);++i) REQUIRE(test_source(&receivers[i],i));
    puts("Test publisher enabled. Six future-only filters subscribed on the synthetic channel.");
    uint64_t start=clock_ticks();
    for (size_t i=0;i<LEN(targets);++i) {
        REQUIRE(emit_test(writer,L"NotFile",targets[i].suffix,1));
        REQUIRE(emit_test(writer,L"File",targets[i].suffix,2));
        REQUIRE(emit_test(writer,L"File",L"\\unrelated",1));
        REQUIRE(emit_test(writer,L"File",targets[i].suffix,1u | (1u<<(i+4))));
    }
    ULONGLONG until=GetTickCount64()+12000;
    for (size_t i=0;i<LEN(targets);++i) {
        Evidence record={0};
        if (!get_test(&receivers[i],context,&record,until)) {
            fprintf(stderr,"Heard %zu of %zu expected records.\n",i,LEN(targets));
            diagnose(context);
            return 1;
        }
        REQUIRE(record.id==4663 && record.version==1 && record.rights==(1u | (1u<<(i+4))));
        REQUIRE(record.at>=start && record.at<=clock_ticks());
    }
    Sleep(250);
    for (size_t i=0;i<LEN(targets);++i) {
        Evidence extra={0};
        REQUIRE(next_record(&receivers[i],context,&extra)==0);
        close_source(&receivers[i]);
    }
    close_context(context);
    REQUIRE(EventUnregister(writer)==ERROR_SUCCESS);
    puts("PASS Windows test channel observed 6/6 expected records and excluded 18/18 controls.");
    puts("No Security log access, audit policy, real file, user profile or reader attribution was tested.");
    return 0;
}
