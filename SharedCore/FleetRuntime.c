#if defined(__linux__) && !defined(_POSIX_C_SOURCE)
#define _POSIX_C_SOURCE 200809L
#endif
#include "FleetRuntime.h"

#if defined(__linux__) || defined(AM_FLEET_RUNTIME_MOCK)
#if __has_include(<curl/curl.h>)
#include <curl/curl.h>
#endif
#endif

#ifdef CURL_VERSION_THREADSAFE
#include <dlfcn.h>
#include <pthread.h>
#include <string.h>

// Resolve only the system ABI. The operating system may supply a different
// libcurl symbol version than the distribution used to build AgentMeter.
typedef struct {
    __typeof__(&curl_version_info) version_info;
    __typeof__(&curl_global_init) global_init;
    __typeof__(&curl_easy_init) easy_init;
    __typeof__(&curl_easy_setopt) easy_setopt;
    __typeof__(&curl_easy_perform) easy_perform;
    __typeof__(&curl_easy_getinfo) easy_getinfo;
    __typeof__(&curl_easy_cleanup) easy_cleanup;
    __typeof__(&curl_slist_append) slist_append;
    __typeof__(&curl_slist_free_all) slist_free_all;
} AMCurl;

static AMCurl api;
static pthread_once_t initialize = PTHREAD_ONCE_INIT;

static void load_transport(void) {
    const char *const locations[] = {
#if defined(__x86_64__)
        "/usr/lib/x86_64-linux-gnu/libcurl.so.4",
#elif defined(__aarch64__)
        "/usr/lib/aarch64-linux-gnu/libcurl.so.4",
#endif
        "/usr/lib64/libcurl.so.4", "/lib64/libcurl.so.4", "/usr/lib/libcurl.so.4"
    };
    void *library = NULL;
    for (size_t i = 0; !library && i < sizeof locations / sizeof *locations; ++i)
        library = dlopen(locations[i], RTLD_NOW | RTLD_LOCAL);
    if (!library) return;

    AMCurl candidate = {0};
#define RESOLVE(name) do { \
    candidate.name = (__typeof__(candidate.name))dlsym(library, "curl_" #name); \
    if (!candidate.name) goto unavailable; \
} while (0)
    RESOLVE(version_info);
    RESOLVE(global_init);
    RESOLVE(easy_init);
    RESOLVE(easy_setopt);
    RESOLVE(easy_perform);
    RESOLVE(easy_getinfo);
    RESOLVE(easy_cleanup);
    RESOLVE(slist_append);
    RESOLVE(slist_free_all);
#undef RESOLVE

    // pthread_once serializes the sole pre-init feature query. Older builds
    // without thread-safe global initialization cannot run in a live GUI.
    const curl_version_info_data *version = candidate.version_info(CURLVERSION_FIRST);
    if (!version || !(version->features & CURL_VERSION_THREADSAFE) ||
        candidate.global_init(CURL_GLOBAL_DEFAULT) != CURLE_OK) goto unavailable;
    // Keep the library and its global state alive for the process lifetime.
    // Each request owns and cleans up a new, unshared easy handle.
    api = candidate;
    return;
unavailable:
    dlclose(library);
}

typedef struct {
    uint8_t *bytes;
    size_t capacity, count;
} AMBuffer;

static size_t receive(char *ptr, size_t size, size_t count, void *user) {
    AMBuffer *sink = user;
    if (!size || count > (sink->capacity - sink->count) / size) return 0;
    const size_t length = size * count;
    if (sink->bytes && length) memcpy(sink->bytes + sink->count, ptr, length);
    sink->count += length;
    return length;
}

int32_t am_lmstudio_request(AMRuntimeOperation op, const uint8_t *body, size_t length,
                            uint8_t *response, size_t capacity) {
    const char *url;
    switch (op) {
        case AM_LMSTUDIO_LIST: url = "http://127.0.0.1:1234/api/v1/models"; break;
        case AM_LMSTUDIO_LOAD: url = "http://127.0.0.1:1234/api/v1/models/load"; break;
        case AM_LMSTUDIO_UNLOAD: url = "http://127.0.0.1:1234/api/v1/models/unload"; break;
        default: return 0;
    }
    if (!response || !capacity || capacity > 1048576 || length > 4096 ||
        (op == AM_LMSTUDIO_LIST ? length != 0 : (!length || !body))) return 0;
    if (pthread_once(&initialize, load_transport) || !api.easy_init) return 0;

    CURL *client = api.easy_init();
    if (!client) return 0;
    int32_t result = 0;
    long status = 0;
    AMBuffer data = {response, capacity, 0};
    AMBuffer headers = {NULL, 32768, 0};
    struct curl_slist *fields = NULL;
    // Disable Expect negotiation to avoid resubmission on a 417 response.
    const char *const names[] = {"Accept: application/json", "Content-Type: application/json", "Expect:"};
    for (size_t i = 0; i < (length ? 3u : 1u); ++i) {
        struct curl_slist *next = api.slist_append(fields, names[i]);
        if (!next) goto done;
        fields = next;
    }
#define SET(option, value) do { \
    if (api.easy_setopt(client, CURLOPT_##option, value) != CURLE_OK) goto done; \
} while (0)
    SET(URL, url);
    SET(NOSIGNAL, 1L);
    SET(PROXY, "");
    SET(NOPROXY, "*");
    SET(FOLLOWLOCATION, 0L);
    SET(HTTPAUTH, CURLAUTH_NONE);
    SET(NETRC, (long)CURL_NETRC_IGNORED);
    SET(HTTP_VERSION, (long)CURL_HTTP_VERSION_1_1);
    SET(FRESH_CONNECT, 1L);
    SET(FORBID_REUSE, 1L);
    SET(CONNECTTIMEOUT_MS, 2000L);
    SET(TIMEOUT_MS, length ? 20000L : 4000L);
    SET(MAXFILESIZE, (long)capacity);
    SET(HEADERFUNCTION, receive);
    SET(HEADERDATA, (void *)&headers);
    SET(WRITEFUNCTION, receive);
    SET(WRITEDATA, (void *)&data);
    SET(HTTPHEADER, fields);
    if (length) {
        SET(POSTFIELDSIZE, (long)length);
        SET(POSTFIELDS, (const char *)body);
    } else {
        SET(HTTPGET, 1L);
    }
#undef SET
    if (api.easy_perform(client) == CURLE_OK &&
        api.easy_getinfo(client, CURLINFO_RESPONSE_CODE, &status) == CURLE_OK &&
        status >= 200 && status < 300) result = (int32_t)data.count;
done:
    api.easy_cleanup(client);
    api.slist_free_all(fields);
    return result;
}
#if defined(__linux__)
#include <unistd.h>
#include <errno.h>
#include <stdbool.h>
#include <stdlib.h>

typedef struct {
    AMBuffer output;
    int fd;
} AMReleaseBuffer;

static size_t release_write(char *ptr, size_t size, size_t count, void *opaque) {
    AMReleaseBuffer *dest = opaque;
    AMBuffer *sink = &dest->output;
    if (dest->fd < 0) return receive(ptr, size, count, sink);
    if (!size || count > (sink->capacity - sink->count) / size) return 0;
    const size_t length = size * count;
    size_t offset = 0;
    while (offset < length) {
        ssize_t n = write(dest->fd, ptr + offset, length - offset);
        if (n < 0 && errno == EINTR) continue;
        if (n <= 0) return 0;
        offset += (size_t)n;
    }
    sink->count += length;
    return length;
}

static bool release_url(const char *url, int fd) {
    if (fd >= 0) {
        const char *prefix = "https://github.com/Kit3713/AgentMeter/releases/download/v";
        return !strncmp(url, prefix, strlen(prefix));
    }
    static const char *const feeds[] = {
        "https://api.github.com/repos/Kit3713/AgentMeter/releases/latest",
        "https://api.github.com/repos/ollama/ollama/releases/latest",
        "https://api.github.com/repos/ggml-org/llama.cpp/releases/latest",
        "https://registry.npmjs.org/@openai%2fcodex/latest",
        "https://registry.npmjs.org/@anthropic-ai%2fclaude-code/latest",
        "https://registry.npmjs.org/@google%2fgemini-cli/latest",
        "https://lmstudio.ai/download",
        "https://pypi.org/pypi/vllm/json",
        "https://pypi.org/pypi/mlx-lm/json",
        "https://formulae.brew.sh/api/cask/antigravity.json",
        "https://formulae.brew.sh/api/cask/antigravity-ide.json",
        "https://antigravity-cli-auto-updater-974169037036.us-central1.run.app/manifests/darwin_arm64.json",
        "https://antigravity-cli-auto-updater-974169037036.us-central1.run.app/manifests/darwin_amd64.json",
        "https://antigravity-cli-auto-updater-974169037036.us-central1.run.app/manifests/linux_arm64.json",
        "https://antigravity-cli-auto-updater-974169037036.us-central1.run.app/manifests/linux_amd64.json",
        "https://antigravity-cli-auto-updater-974169037036.us-central1.run.app/manifests/windows_amd64.json",
        "https://x.ai/cli/stable",
        "https://x.ai/cli/unified/latest",
        "https://x.ai/cli/unified/latest-windows",
        "https://formulae.brew.sh/api/cask/claude.json",
        "https://formulae.brew.sh/api/cask/chatgpt.json",
        "https://formulae.brew.sh/api/cask/google-gemini.json",
        "https://update.code.visualstudio.com/api/releases/stable",
        "https://registry.npmjs.org/@opencode%2fcli/latest",
        "https://api.github.com/repos/zed-industries/zed/releases/latest",
        "https://api.github.com/repos/github/copilot-cli/releases/latest",
        "https://api.github.com/repos/nomic-ai/gpt4all/releases/latest",
        "https://cursor.com/api/download?platform=darwin-arm64&releaseTrack=stable"
    };
    for (size_t i = 0; i < sizeof feeds / sizeof *feeds; ++i)
        if (strcmp(feeds[i], url) == 0) return true;
    return false;
}

int32_t am_release_read(const char *url, uint8_t *response, size_t capacity, int32_t fd) {
    if (!url || !capacity || (fd >= 0 ? response || capacity > 201326592 : !response || capacity > 2097152) ||
        !release_url(url, fd) || pthread_once(&initialize, load_transport) || !api.easy_init) return 0;
    CURL *client = api.easy_init();
    if (!client) return 0;
    AMReleaseBuffer sink = {{response, capacity, 0}, fd};
    AMBuffer headers = {NULL, 65536, 0};
    int32_t result = 0;
    char *redirect = NULL;
#define OPT(option, value) do { \
    if (api.easy_setopt(client, CURLOPT_##option, value) != CURLE_OK) goto finished; \
} while (0)
    OPT(URL, url);
    OPT(NOSIGNAL, 1L);
    OPT(PROXY, "");
    OPT(FOLLOWLOCATION, 0L);
    OPT(HTTPAUTH, (long)CURLAUTH_NONE);
    OPT(NETRC, (long)CURL_NETRC_IGNORED);
    OPT(USERAGENT, "AgentMeter release check");
    OPT(HTTPGET, 1L);
    OPT(CONNECTTIMEOUT_MS, 3500L);
    OPT(TIMEOUT_MS, fd >= 0 ? 120000L : 6500L);
    OPT(MAXFILESIZE, (long)capacity);
    OPT(HEADERFUNCTION, receive);
    OPT(HEADERDATA, (void *)&headers);
    OPT(WRITEFUNCTION, release_write);
    OPT(WRITEDATA, (void *)&sink);
    for (int hop = 0; hop < 2; ++hop) {
        long status = 0;
        if (api.easy_perform(client) != CURLE_OK ||
            api.easy_getinfo(client, CURLINFO_RESPONSE_CODE, &status) != CURLE_OK) break;
        if (status == 200) {
            result = (int32_t)sink.output.count;
            break;
        }
        if (fd < 0 || hop || !(status == 302 || status == 307)) break;
        // Never forward the request or any application data to an arbitrary host.
        const char *prefix = "https://release-assets.githubusercontent.com/";
        char *target = NULL;
        if (api.easy_getinfo(client, CURLINFO_REDIRECT_URL, &target) != CURLE_OK ||
            !target || strncmp(target,prefix,strlen(prefix)) || strlen(target) > 8192) break;
        const size_t n = strlen(target) + 1;
        redirect = malloc(n);
        if (!redirect || ftruncate(fd, 0) != 0 || lseek(fd, 0, SEEK_SET) != 0) break;
        memcpy(redirect, target, n);
        sink.output.count = 0;
        OPT(URL, redirect);
    }
#undef OPT
finished:
    api.easy_cleanup(client);
    free(redirect);
    return result;
}
#endif
#else
#if defined(__linux__)
int32_t am_release_read(const char *url, uint8_t *response, size_t capacity, int32_t fd) {
    (void)url; (void)response; (void)capacity; (void)fd;
    return 0;
}
#endif
int32_t am_lmstudio_request(AMRuntimeOperation op, const uint8_t *body, size_t length,
                            uint8_t *response, size_t capacity) {
    (void)op; (void)body; (void)length; (void)response; (void)capacity;
    return 0;
}
#endif
