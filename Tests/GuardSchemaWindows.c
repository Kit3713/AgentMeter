// GitHub-hosted Windows runner only. Inspect the installed publisher's
// event schema and validate the exact XPath syntax. Never open Security,
// load a user profile, fetch an event, write an event or alter auditing.
#ifndef _WIN32
#error Requires the Windows Event Log APIs
#endif
#include "../SharedCore/GuardAccessWindows.c"
#include <stdio.h>

#define REQUIRE(condition) do { if (!(condition)) { \
    fprintf(stderr,"Windows fixture failed at %d, OS status %lu\n",__LINE__, (unsigned long)GetLastError()); \
    return 1; } } while (0)

static bool event_number(EVT_HANDLE metadata,EVT_EVENT_METADATA_PROPERTY_ID field,DWORD value) {
    EVT_VARIANT item;
    DWORD used=0;
    return EvtGetEventMetadataProperty(metadata,field,0,sizeof item,&item,&used) &&
           item.Type==EvtVarTypeUInt32 && item.UInt32Val==value;
}
static bool matches_template(EVT_HANDLE metadata) {
    DWORD bytes=0;
    if (EvtGetEventMetadataProperty(metadata,EventMetadataEventTemplate,0,0,NULL,&bytes) ||
        GetLastError()!=ERROR_INSUFFICIENT_BUFFER || bytes<sizeof(EVT_VARIANT) || bytes>65536) return false;
    EVT_VARIANT *result=calloc(1,bytes);
    if (!result) return false;
    DWORD used=0;
    bool match=EvtGetEventMetadataProperty(metadata,EventMetadataEventTemplate,0,bytes,result,&used) &&
        used<=bytes && result->Type==EvtVarTypeString && result->StringVal &&
        wcsstr(result->StringVal,L"ObjectType") && wcsstr(result->StringVal,L"ObjectName") &&
        wcsstr(result->StringVal,L"AccessMask") && wcsstr(result->StringVal,L"HexInt32");
    free(result);
    return match;
}

int main(void) {
    WCHAR hosted[32];
    REQUIRE(GetEnvironmentVariableW(L"RUNNER_ENVIRONMENT",hosted,LEN(hosted))==13 &&
            !wcscmp(hosted,L"github-hosted"));
    EVT_HANDLE provider=EvtOpenPublisherMetadata(NULL,L"Microsoft-Windows-Security-Auditing",NULL,0,0);
    REQUIRE(provider);
    EVT_HANDLE definitions=EvtOpenEventMetadataEnum(provider,0);
    REQUIRE(definitions);
    bool found=false;
    for (int i=0;i<4096 && !found;++i) {
        EVT_HANDLE schema=EvtNextEventMetadata(definitions,0);
        if (!schema) break;
        if (event_number(schema,EventMetadataEventID,4663) &&
            event_number(schema,EventMetadataEventVersion,1)) found=matches_template(schema);
        REQUIRE(EvtClose(schema));
    }
    REQUIRE(EvtClose(definitions));
    REQUIRE(EvtClose(provider));
    REQUIRE(found);
    void *ctx=render_context();
    REQUIRE(ctx);
    close_context(ctx);
    puts("PASS installed Windows 4663 v1 provider template and render paths");

    // Compile all six filters against the Application channel, where this
    // Security publisher and fixture path cannot produce matching readings.
    // There is no callback and we never call EvtNext on a subscription.
    wchar_t query[queryCapacity];
    for (size_t i=0;i<LEN(targets);++i) {
        REQUIRE(event_filter(query,LEN(query),L"W:\\Users\\Synthetic Check",i));
        HANDLE signal=CreateEventW(NULL,TRUE,FALSE,NULL);
        REQUIRE(signal);
        EVT_HANDLE handle=EvtSubscribe(NULL,signal,L"Application",query,NULL,NULL,NULL,
                                       EvtSubscribeToFutureEvents|EvtSubscribeStrict);
        REQUIRE(handle);
        REQUIRE(EvtClose(handle));
        REQUIRE(CloseHandle(signal));
    }
    puts("PASS Windows accepted six fixed filters. Security event delivery was not tested.");
    return 0;
}
