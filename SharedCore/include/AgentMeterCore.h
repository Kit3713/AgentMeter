#ifndef AGENT_METER_CORE_H
#define AGENT_METER_CORE_H
#define AM_VERSION "0.9.7"
#include <stdint.h>
#include <stddef.h>
#include <stdbool.h>
#include "PhoneServer.h"
#include "FleetSetup.h"
#include "FleetHealth.h"
#include "FleetRuntime.h"
#include "FleetPrivacy.h"
#include "Discovery.h"
#include "DeveloperSystem.h"
#include "AIConnections.h"
#include "LiveGuard.h"
#include "QuotaMark.h"
#include "GlanceActivity.h"
#include "AgentAccessProtection.h"
#include "GuardSeal.h"
#include "WindowsAppPrivacy.h"
#include "LabGPU.h"
#include "PowerSensor.h"
#include "DeveloperTools.h"
#include "StorageDevice.h"
#include "LinuxStorageIO.h"
#include "LinuxRuntime.h"
#include "StorageDiskAudit.h"
#include "Pricing.h"
#include "ModelProfile.h"
#include "EngineTypes.h"
#include "Comparison.h"
#include <string.h>
#ifdef __cplusplus
extern "C" {
#endif

// Fleet history is a sparse rolling hour, one sample per UTC minute.
// Each point is [unix seconds, AI CPU tenths of %, bytes, write B/s, runtime CPU tenths of %].
// -1 denotes unavailable and never contributes to a chart or average.
static inline bool am_valid_point(int64_t now,int64_t previous,int64_t t,int64_t cpu,
                                  int64_t ram,int64_t writes,int64_t runtime) {
    return t>0 && t<=now && t/60>now/60-60 && (!previous || t/60>previous/60) &&
           cpu>=-1 && cpu<=1010 && runtime>=-1 && runtime<=1010 &&
           ram>=-1 && ram<=1000000000000000LL && writes>=-1 && writes<=1000000000000000LL;
}

// Review signals describe observations only. A long task may be perfectly healthy.
static inline bool am_long_run(bool busy, int64_t start, int64_t now) {
    return busy && start>0 && now>=start && now-start>=900;
}
static inline bool am_needs_review(int64_t failed, int64_t blocked, int64_t limited, bool longRun) {
    return failed>0 || blocked>0 || limited>0 || longRun;
}

// Require substantial input on both sides and a rise in fresh work.
// This observes a change in logged traffic, without inferring a cause.
static inline bool am_cache_drop(int64_t f0,int64_t c0,int64_t f1,int64_t c1) {
    double a=(double)f0+c0, b=(double)f1+c1;
    return f0>=0 && c0>=0 && f1>=0 && c1>=0 && a>=10000 && b>=10000 &&
           f1-f0>=10000 && 100.0*c0/a-100.0*c1/b>=40.0;
}

// The same exact basename and role rules feed Swift, Qt and both CLIs.
// A worker can be idle. Even a positive driver delta cannot prove inference.
typedef struct {
    const char *name;
    const char *provider;
    const char *role;
} AMClient;

static const AMClient am_clients[] = {
    {"codex","Codex","client"}, {"codex-app-server","Codex","client"},
    {"codex-code-mode-host","Codex","client"}, {"codex (aperitif)","Codex","client"},
    {"codex (aperitif renderer)","Codex","client"},
    {"claude","Claude","client"}, {"claude code","Claude","client"},
    {"claude-code","Claude","client"}, {"claude helper","Claude","client"},
    {"claude helper (renderer)","Claude","client"},
    {"agy","Antigravity","client"}, {"antigravity","Antigravity","client"},
    {"antigravity helper","Antigravity","client"},
    {"antigravity helper (renderer)","Antigravity","client"},
    {"antigravity-cli","Antigravity","client"},
    {"grok","Grok","client"}, {"grok-cli","Grok","client"},
    {"cursor","Cursor","client"}, {"cursor helper","Cursor","client"},
    {"cursor helper (renderer)","Cursor","client"},
    {"opencode","OpenCode","client"}, {"windsurf","Windsurf","client"},
    {"gemini","Gemini","client"}, {"gemini-cli","Gemini","client"},
    {"chatgpt","ChatGPT","client"},
    {"ollama","Ollama","runtime"}, {"ollama app","Ollama","runtime"},
    {"ollama_llama_server","Ollama","worker"}, {"ollama-runner","Ollama","worker"},
    {"lm studio","LM Studio","runtime"}, {"lmstudio","LM Studio","runtime"},
    {"lm-studio","LM Studio","runtime"}, {"llmster","LM Studio","runtime"},
    {"lm studio helper","LM Studio","runtime"},
    {"lm studio helper (renderer)","LM Studio","runtime"},
    {"lm studio helper (gpu)","LM Studio","runtime"},
    {"lm studio helper (plugin)","LM Studio","runtime"},
    {"llama-server","llama.cpp","worker"}, {"llama-cli","llama.cpp","worker"},
    {"llama-completion","llama.cpp","worker"}, {"llama-bench","llama.cpp","worker"},
    {"llama-embedding","llama.cpp","worker"},
    {"mlx_lm.server","MLX","worker"}, {"mlx_lm.generate","MLX","worker"},
    {"mlx-lm-server","MLX","worker"}, {"mlx_lm.chat","MLX","worker"},
    {"mlx_vlm.server","MLX","worker"},
    {"vllm","vLLM","runtime"}, {"vllm:enginecore","vLLM","worker"},
    {"vllm:enginecore_dp0","vLLM","worker"},
    {"local-ai","LocalAI","runtime"}, {"localai","LocalAI","runtime"},
    {"koboldcpp","KoboldCpp","worker"}, {"gpt4all","GPT4All","runtime"},
    {"gpt4all-chat","GPT4All","runtime"}, {"gpt4allchat","GPT4All","runtime"}
};
static inline AMClient am_client(const char *basename) {
    char name[64];
    size_t n = strlen(basename);
    if (n && n < sizeof(name)) {
        for (size_t i=0; i<=n; ++i) {
            char c = basename[i];
            name[i] = (c>='A' && c<='Z') ? (char)(c+32) : c;
        }
        if (n>4 && !strcmp(name+n-4,".exe")) name[n-4]=0;
        for (size_t i=0; i<sizeof(am_clients)/sizeof(*am_clients); ++i)
            if (name[0]==am_clients[i].name[0] && !strcmp(name,am_clients[i].name))
                return am_clients[i];
    }
    const AMClient unknown = {NULL,NULL,"other"};
    return unknown;
}
// A named CLI nested under an AI tool is evidence even when its logs are silent.
// Exclude renderers, app servers, helper processes and generic interpreters.
static inline bool am_runner(const char *name) {
    AMClient c=am_client(name);
    if (!c.name) return false;
    const char *commands[]={"codex","claude","claude-code","agy","antigravity-cli",
        "grok","grok-cli","opencode","gemini","gemini-cli"};
    for(size_t i=0;i<sizeof commands/sizeof *commands;i++)
        if (!strcmp(c.name,commands[i])) return true;
    return false;
}
// Claude's Mac app starts each session through this wrapper. It is not a shell, so an
// open session is still a direct child of the app and does not count as a nested agent.
static inline bool am_launch_wrapper(const char *name) { return !strcmp(name,"disclaimer"); }
#include "ProcessAttribution.h"
static inline int am_active_estimate(int sessions,int subs,int nested) {
    return sessions+subs>nested ? sessions+subs : nested;
}
static inline bool am_local_provider(const char *provider) {
    for (size_t i=0; i<sizeof(am_clients)/sizeof(*am_clients); ++i)
        if (!strcmp(provider,am_clients[i].provider))
            return strcmp(am_clients[i].role,"client") != 0;
    return false;
}

#ifdef __APPLE__
typedef struct {
    char key[32];
    int pid, tools;
    int64_t start;
    uint64_t born;
} AMJob;
int am_claude_jobs(int root,const char *sid,AMJob *out,int cap,int *partial);
int am_claude_jobs_snapshot(int root,const char *sid,AMJob *out,int cap,int *partial,uint64_t *ownerBorn);
#endif

#define AM_LONG_INPUT 100000
static inline double am_cache_percent(int64_t fresh, int64_t cached) {
    double total = (double)fresh + (double)cached;
    return total>0 ? 100.0 * (double)cached / total : -1;
}
#if defined(__linux__) || defined(__APPLE__)
int am_quota_terminal(int *master, int *slave);
#elif defined(_WIN32)
typedef int (*AMQuotaReady)(const uint8_t *, int);
int am_quota_claude_windows(const uint16_t *path, const uint16_t *directory,
                            uint16_t *environment, uint8_t *out, int capacity,
                            int milliseconds, AMQuotaReady ready);
#endif
static inline int am_quota_lifetime(int kind) {
    return (kind==2 || kind==3) ? 600 : 1800;
}
static inline bool am_quota_fresh(int kind, int minutes, double used,
                                  int64_t reset, int64_t at, int64_t now) {
    return (minutes==300 || minutes==10080) && used>=0 && used<=100 &&
        reset>now && at>0 && at<=now+5 && now-at<am_quota_lifetime(kind);
}
// Only call with explicit weekly-only evidence and no current five-hour reading.
static inline bool am_weekly_plan(int provider, const char *plan) {
    return (provider==1 && !strcmp(plan,"Ultra")) ||
        (provider==0 && (!strcmp(plan,"Pro Max") || !strcmp(plan,"Pro") || !strcmp(plan,"Pro Lite")));
}

// Mach free_count already includes speculative pages. Inactive pages are
// potentially reclaimable. Reject incomplete or inconsistent measurements.
static inline int64_t am_mac_available_memory(uint64_t free_pages, uint64_t inactive_pages,
                                              uint64_t page_size, int64_t physical) {
    if (physical<=0 || !page_size || page_size>(uint64_t)physical) return -1;
    const uint64_t capacity=(uint64_t)physical/page_size;
    if (free_pages>capacity || inactive_pages>capacity-free_pages) return -1;
    return (int64_t)((free_pages+inactive_pages)*page_size);
}

// A compressed page count here is the physical compressor footprint. Keep
// wired and compressor counts independent. Subtracting counters whose scopes
// may overlap can underflow or manufacture a used-memory percentage.
static inline int64_t am_mac_vm_available(uint64_t free_pages,uint64_t inactive_pages,
        uint64_t wired_pages,uint64_t compressor_pages,uint64_t page_size,int64_t physical) {
    if (physical<=0 || !page_size) return -1;
    const uint64_t pages=(uint64_t)physical/page_size;
    if (wired_pages>pages || compressor_pages>pages) return -1;
    return am_mac_available_memory(free_pages,inactive_pages,page_size,physical);
}

static inline double am_gpu_rate(uint64_t current, uint64_t previous, double seconds) {
    return am_process_seconds(seconds) && current>=previous ?
        (double)(current-previous) / 1e6 / seconds : -1;
}

typedef struct {
    double linked, workers;
    int measured, measuredWorkers, workerCount;
} AMGPUStats;
static inline void am_gpu_add(AMGPUStats *stats, const char *role, double rate) {
    bool worker = !strcmp(role,"worker");
    if (worker) ++stats->workerCount;
    if (!(rate>=0)) return;
    stats->linked += rate;
    ++stats->measured;
    if (worker) {
        stats->workers += rate;
        ++stats->measuredWorkers;
    }
}

#ifdef __APPLE__
typedef struct AMGPUState AMGPUState;
typedef struct {
    int32_t pid;
    uint64_t born;
    double rate;
} AMGPUProcess;
AMGPUState *am_gpu_create(void);
void am_gpu_free(AMGPUState *state);
// Negative means unavailable. Device busy percentage never feeds process time.
double am_gpu_sample(AMGPUState *state, AMGPUProcess *processes, size_t count, double seconds);
#endif
#ifdef __cplusplus
}
#endif
#include "StorageFolders.h"
#include "StorageWorkFolder.h"
#endif
