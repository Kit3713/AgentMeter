// Compile the production request path against the installed curl headers.
// Replace the loader in this translation unit only. No socket or live service.
#if defined(__linux__) && !defined(_POSIX_C_SOURCE)
#define _POSIX_C_SOURCE 200809L
#endif
#include <assert.h>
#include <dlfcn.h>
#include <stdarg.h>
#include <string.h>

static void *mock_open(const char *, int);
static void *mock_lookup(void *, const char *);
static int mock_close(void *);
#define dlopen mock_open
#define dlsym mock_lookup
#define dlclose mock_close
#define AM_FLEET_RUNTIME_MOCK 1
#include "../SharedCore/FleetRuntime.c"

static const char *scenario, *path;
static int opened, initialized, allocated, cleaned, performed, freed, released;
static int library, oversized, reject_option, timeout;
static long status = 200;
static struct curl_slist lines[3];
static struct {
    int lineCount, options, get;
    const char *url, *post;
    long length, deadline;
    curl_write_callback write, header;
    void *data, *headerData;
} request;

static void *mock_open(const char *location, int flags) {
    assert(location[0] == '/' && strstr(location,"/libcurl.so.4"));
    assert(flags == (RTLD_NOW | RTLD_LOCAL));
    ++opened;
    return strcmp(scenario,"missing") == 0 ? NULL : &library;
}

static int mock_close(void *handle) {
    assert(handle == &library);
    ++released;
    return 0;
}

static curl_version_info_data *mock_version_info(CURLversion age) {
    static curl_version_info_data version;
    assert(age == CURLVERSION_FIRST);
    version.features = strcmp(scenario,"unsafe") ? CURL_VERSION_THREADSAFE : 0;
    return &version;
}

static CURLcode mock_global_init(long flags) {
    assert(flags == CURL_GLOBAL_DEFAULT && !initialized);
    ++initialized;
    return strcmp(scenario,"init-error") ? CURLE_OK : CURLE_FAILED_INIT;
}

static CURL *mock_easy_init(void) {
    assert(initialized == 1 && allocated == cleaned && cleaned == freed);
    memset(&request,0,sizeof request);
    ++allocated;
    return (CURL *)&request;
}

static struct curl_slist *mock_slist_append(struct curl_slist *list, const char *line) {
    const char *expected[] = {"Accept: application/json", "Content-Type: application/json", "Expect:"};
    int i = request.lineCount++;
    assert(i < 3 && !strcmp(line,expected[i]));
    assert(list == (i ? lines : NULL));
    lines[i].data = (char *)line;
    lines[i].next = NULL;
    if (i) lines[i-1].next = &lines[i];
    return lines;
}

static void mock_slist_free_all(struct curl_slist *list) {
    assert(list == lines);
    ++freed;
}

static CURLcode mock_easy_setopt(CURL *client, CURLoption option, ...) {
    assert(client == (CURL *)&request);
    va_list args;
    va_start(args,option);
    ++request.options;
    switch (option) {
        case CURLOPT_URL: request.url = va_arg(args,const char *); break;
        case CURLOPT_PROXY: assert(!strcmp(va_arg(args,char *),"")); break;
        case CURLOPT_NOPROXY: assert(!strcmp(va_arg(args,char *),"*")); break;
        case CURLOPT_NOSIGNAL:
        case CURLOPT_FRESH_CONNECT:
        case CURLOPT_FORBID_REUSE: assert(va_arg(args,long) == 1); break;
        case CURLOPT_FOLLOWLOCATION: assert(va_arg(args,long) == 0); break;
        case CURLOPT_HTTPAUTH: assert(va_arg(args,unsigned long) == CURLAUTH_NONE); break;
        case CURLOPT_NETRC: assert(va_arg(args,long) == CURL_NETRC_IGNORED); break;
        case CURLOPT_HTTP_VERSION: assert(va_arg(args,long) == CURL_HTTP_VERSION_1_1); break;
        case CURLOPT_CONNECTTIMEOUT_MS: assert(va_arg(args,long) == 2000); break;
        case CURLOPT_TIMEOUT_MS: request.deadline = va_arg(args,long); break;
        case CURLOPT_MAXFILESIZE: assert(va_arg(args,long) == 8); break;
        case CURLOPT_HEADERFUNCTION: request.header = va_arg(args,curl_write_callback); break;
        case CURLOPT_WRITEFUNCTION: request.write = va_arg(args,curl_write_callback); break;
        case CURLOPT_HEADERDATA: request.headerData = va_arg(args,void *); break;
        case CURLOPT_WRITEDATA: request.data = va_arg(args,void *); break;
        case CURLOPT_HTTPHEADER: assert(va_arg(args,struct curl_slist *) == lines); break;
        case CURLOPT_HTTPGET: assert(va_arg(args,long) == 1); request.get = 1; break;
        case CURLOPT_POSTFIELDSIZE: request.length = va_arg(args,long); break;
        case CURLOPT_POSTFIELDS: request.post = va_arg(args,const char *); break;
        default: assert(0 && "Unexpected transport option");
    }
    va_end(args);
    return reject_option && option == CURLOPT_PROXY ? CURLE_UNKNOWN_OPTION : CURLE_OK;
}

static CURLcode mock_easy_perform(CURL *client) {
    assert(client == (CURL *)&request);
    ++performed;
    assert(!strcmp(request.url,path));
    if (request.get) {
        assert(!request.post && request.lineCount == 1 && request.deadline == 4000 && request.options == 19);
    } else {
        assert(request.length == 2 && !memcmp(request.post,"{}",2));
        assert(request.lineCount == 3 && request.deadline == 20000 && request.options == 20);
    }
    if (timeout) return CURLE_OPERATION_TIMEDOUT;
    if (oversized == 1) {
        assert(request.header("x",1,32769,request.headerData) == 0);
        return CURLE_WRITE_ERROR;
    }
    assert(request.write("1234",1,4,request.data) == 4);
    if (oversized == 2) {
        assert(request.write("56789",1,5,request.data) == 0);
        assert(request.write("x",SIZE_MAX,SIZE_MAX,request.data) == 0);
        return CURLE_WRITE_ERROR;
    }
    assert(request.write("5678",1,4,request.data) == 4);
    return CURLE_OK;
}

static CURLcode mock_easy_getinfo(CURL *client, CURLINFO key, ...) {
    assert(client == (CURL *)&request && key == CURLINFO_RESPONSE_CODE);
    va_list args;
    va_start(args,key);
    *va_arg(args,long *) = status;
    va_end(args);
    return CURLE_OK;
}

static void mock_easy_cleanup(CURL *client) {
    assert(client == (CURL *)&request);
    ++cleaned;
}

static void *mock_lookup(void *handle, const char *symbol) {
    assert(handle == &library);
    if (!strcmp(scenario,"symbol") && !strcmp(symbol,"curl_easy_perform")) return NULL;
#define MOCK(name) if (!strcmp(symbol,"curl_" #name)) { \
    __typeof__(&curl_##name) function = mock_##name; return (void *)function; \
}
    MOCK(version_info)
    MOCK(global_init)
    MOCK(easy_init)
    MOCK(easy_setopt)
    MOCK(easy_perform)
    MOCK(easy_getinfo)
    MOCK(easy_cleanup)
    MOCK(slist_append)
    MOCK(slist_free_all)
#undef MOCK
    assert(0 && "Unexpected libcurl symbol");
    return NULL;
}

int main(int argc, char **argv) {
    assert(argc == 2);
    scenario = argv[1];
    const uint8_t json[2] = {'{','}'};
    uint8_t result[9] = {0};
    assert(!am_lmstudio_request(0,NULL,0,result,8));
    assert(!am_lmstudio_request(AM_LMSTUDIO_LOAD,NULL,0,result,8));
    assert(!am_lmstudio_request(AM_LMSTUDIO_LIST,json,2,result,8));
    assert(!am_lmstudio_request(AM_LMSTUDIO_UNLOAD,json,4097,result,8));
    assert(!am_lmstudio_request(AM_LMSTUDIO_LIST,NULL,0,result,1048577));
    assert(!opened);
    path = "http://127.0.0.1:1234/api/v1/models";
    if (strcmp(scenario,"ok")) {
        assert(!am_lmstudio_request(AM_LMSTUDIO_LIST,NULL,0,result,8));
        assert(opened && !allocated && !performed);
        assert(released == (strcmp(scenario,"missing") != 0));
        return 0;
    }
    assert(am_lmstudio_request(AM_LMSTUDIO_LIST,NULL,0,result,8) == 8);
    assert(!strcmp((char *)result,"12345678"));
    path = "http://127.0.0.1:1234/api/v1/models/load";
    assert(am_lmstudio_request(AM_LMSTUDIO_LOAD,json,2,result,8) == 8);
    path = "http://127.0.0.1:1234/api/v1/models/unload";
    assert(am_lmstudio_request(AM_LMSTUDIO_UNLOAD,json,2,result,8) == 8);
    for (oversized = 1; oversized <= 2; ++oversized)
        assert(!am_lmstudio_request(AM_LMSTUDIO_UNLOAD,json,2,result,8));
    oversized = 0;
    status = 307;
    assert(!am_lmstudio_request(AM_LMSTUDIO_UNLOAD,json,2,result,8));
    status = 401;
    assert(!am_lmstudio_request(AM_LMSTUDIO_UNLOAD,json,2,result,8));
    status = 200;
    timeout = 1;
    assert(!am_lmstudio_request(AM_LMSTUDIO_UNLOAD,json,2,result,8));
    reject_option = 1;
    assert(!am_lmstudio_request(AM_LMSTUDIO_UNLOAD,json,2,result,8));
    assert(performed == 8 && opened == 1 && !released);
    assert(allocated == 9 && cleaned == 9 && freed == 9);
    return 0;
}
