#ifndef AGENT_METER_PROCESS_ATTRIBUTION_H
#define AGENT_METER_PROCESS_ATTRIBUTION_H

// Included by AgentMeterCore.h after the executable-to-provider catalog.
// A node owns no storage. Provider pointers refer only to the static catalog.
// Parent fields and results are zero-based indices in one immutable snapshot,
// with -1 for a missing link. A PID is never used as an array subscript.
#include <float.h>
#define AM_PROCESS_MAX_ANCESTORS 48

typedef struct {
    int64_t pid;
    uint64_t born;
    int32_t parent;
    const char *provider;
    bool custom, monitor, runner, wrapper;
} AMProcessNode;

typedef struct {
    int32_t owner;     // Resource owner. A direct process owns itself.
    int32_t ancestor;  // Nearest AI ancestor, even for a nested direct process.
    bool nested;       // Separate runner evidence for the agent estimate.
} AMProcessRoute;

static inline bool am_process_monitor(const char *name) {
    // Same ASCII basename convention as am_client. Match every copy, including
    // another installed dashboard and a quota helper launched by its CLI.
    char base[32];
    size_t n = strlen(name);
    if (n == 0 || n >= sizeof base) return false;
    for (size_t i = 0; i <= n; ++i) {
        const char c = name[i];
        base[i] = (c >= 'A' && c <= 'Z') ? (char)(c + 32) : c;
    }
#if defined(__linux__)
    // Both Linux collectors read comm from /proc/<pid>/stat. A second
    // dashboard's PID is not this collector's PID, and its name can be
    // truncated to TASK_COMM_LEN - 1 bytes. Exclude its probe tree too.
    if (!strcmp(base, "agentmeterdeskt")) return true;
#endif
    if (n > 4 && !strcmp(base + n - 4, ".exe")) base[n - 4] = 0;
    return !strcmp(base, "agentmeter") || !strcmp(base, "agentmeterdesktop");
}

static inline AMProcessNode am_process_node(int64_t pid, int32_t parent, uint64_t born,
                                             const char *name, bool custom) {
    const AMClient client = am_client(name);
    const AMProcessNode node = {pid, born, parent, client.provider, custom,
        am_process_monitor(name), client.provider && am_runner(name), am_launch_wrapper(name)};
    return node;
}

static inline bool am_nested_runner(const char *origin, const char *tool, int intermediates) {
    if (!origin || !tool || intermediates < 0) return false;
    // Desktop clients create resident helpers. A normal shell or a different
    // provider supplies extra evidence. The Claude 'disclaimer' wrapper does not.
    return intermediates > 0 || (strcmp(origin, tool) &&
           !(strcmp(origin, "ChatGPT") == 0 && strcmp(tool, "Codex") == 0));
}

// Raw birth stamps are comparable only within one adapter's snapshot. A newer
// parent is a reused PID. An unknown birth breaks the link, but does not remove
// a direct process from the current memory sample.
static inline AMProcessRoute am_process_route(const AMProcessNode *nodes, size_t count,
                                               int32_t index, int64_t monitor, bool children) {
    const AMProcessRoute absent = {-1, -1, false};
    if (!nodes || index < 0 || (size_t)index >= count) return absent;
    const AMProcessNode *item = nodes + index;
    const bool direct = item->provider || item->custom;
    if (!direct && !children) return absent;
    AMProcessRoute result = {direct ? index : -1, -1, false};
    int steps = 0;
    int32_t current = index;
    for (int depth = 0; ; ++depth) {
        const AMProcessNode *node = nodes + current;
        if (node->pid <= 0 || node->pid == monitor || node->monitor) return absent;
        if (depth > 0 && result.ancestor < 0) {
            if (node->provider || node->custom) {
                result.ancestor = current;
                if (!direct) result.owner = current;
                else if (item->runner)
                    result.nested = am_nested_runner(node->provider, item->provider, steps);
            } else if (!node->wrapper) {
                ++steps;
            }
        }
        const int32_t parent = node->parent;
        if (parent < 0 || (size_t)parent >= count) break;
        const AMProcessNode *p = nodes + parent;
        // Missing counter metadata must not admit the monitor's own CLI
        // helpers. A known, newer parent is still a reused PID.
        if ((!p->born || !node->born) && (p->monitor || p->pid == monitor)) return absent;
        if (!p->born || p->born > node->born) break;
        // Continue beyond the nearest provider to exclude every monitor-owned
        // descendant. Fail closed on cycles and unreasonably deep chains.
        if (parent == current || parent == index || depth >= AM_PROCESS_MAX_ANCESTORS)
            return absent;
        current = parent;
    }
    return result;
}

// Samples cover one monotonic interval. Discard suspend/resume or clock
// discontinuities larger than the two-second wall-clock tolerance. Testing
// both bounds explicitly also rejects infinities and NaN.
static inline bool am_process_seconds(double seconds) {
    return seconds >= 0.1 && seconds <= 95;
}
static inline double am_process_interval(double seconds, double wallDelta) {
    const double drift = wallDelta - seconds;
    return am_process_seconds(seconds) && wallDelta >= 0 && drift >= -2 && drift <= 2 ? seconds : 0;
}
static inline bool am_process_skew(double cpu, double system) {
    return cpu > 100 || (system >= 0 && cpu > system + 3);
}

// A core hot-plug leaves no unique divisor for the interval it crosses.
// Memory, byte counters and queue time keep their independent evidence.
static inline int am_cpu_divisor(int previous,int current) {
    return current>0 && current<=65536 && previous==current ? current : 0;
}

// Read procfs decimal counters without accepting signed input or wrapping.
static inline bool am_proc_unsigned(const char **text,uint64_t *out) {
    const char *p=*text;
    if (*p<'0' || *p>'9') return false;
    uint64_t value=0;
    do {
        unsigned digit=(unsigned)(*p-'0');
        if (value>(UINT64_MAX-digit)/10) return false;
        value=value*10+digit;
        ++p;
    } while (*p>='0' && *p<='9');
    *text=p;
    *out=value;
    return true;
}

// The number after a /proc/meminfo field name is in 1024-byte kB.
static inline int64_t am_linux_meminfo_bytes(const char *text) {
    if (!text) return -1;
    while (*text==' ' || *text=='\t') ++text;
    uint64_t value=0;
    if (!am_proc_unsigned(&text,&value) || value>INT64_MAX/1024 ||
        (*text!=' ' && *text!='\t')) return -1;
    while (*text==' ' || *text=='\t') ++text;
    if (*text!='k' || text[1]!='B') return -1;
    text+=2;
    while (*text==' ' || *text=='\t') ++text;
    return *text ? -1 : (int64_t)value*1024;
}

typedef struct {
    uint64_t values[8];
    double busy,total;
    bool valid;
} AMLinuxHostTicks;

// Linux reports guest times inside user and nice. Ignore the extra guest
// columns. Retain all eight counters separately because iowait can decrease
// even while the combined idle counter is rising.
// https://docs.kernel.org/filesystems/proc.html
static inline AMLinuxHostTicks am_linux_host_ticks(const char *text) {
    AMLinuxHostTicks result;
    memset(&result,0,sizeof(result));
    if (!text || strncmp(text,"cpu",3)) return result;
    text+=3;
    for (int i=0;i<8;++i) {
        if (*text!=' ' && *text!='\t') return result;
        while (*text==' ' || *text=='\t') ++text;
        if (!am_proc_unsigned(&text,&result.values[i])) return result;
        result.total+=(double)result.values[i];
        if (i!=3 && i!=4) result.busy+=(double)result.values[i];
    }
    result.valid=!*text || *text==' ' || *text=='\t' || *text=='\n';
    return result;
}

static inline double am_linux_host_percent(AMLinuxHostTicks before,AMLinuxHostTicks after) {
    if (!before.valid || !after.valid) return -1;
    double busy=0,total=0;
    for (int i=0;i<8;++i) {
        if (after.values[i]<before.values[i]) return -1;
        const double delta=(double)(after.values[i]-before.values[i]);
        total+=delta;
        if (i!=3 && i!=4) busy+=delta;
    }
    return total>0 ? (busy/total)*100.0 : -1;
}

// A rising queue must not conceal another queue's reset. A replacement
// client or a changed number of queues cannot establish a paired interval.
static inline bool am_gpu_queue_delta(const uint64_t *before,size_t oldCount,
                                      const uint64_t *after,size_t count,uint64_t *delta) {
    if (!delta || !before || !after || !count || count!=oldCount || count>256) return false;
    uint64_t sum=0;
    for (size_t i=0;i<count;++i) {
        if (after[i]<before[i] || UINT64_MAX-sum<after[i]-before[i]) return false;
        sum+=after[i]-before[i];
    }
    *delta=sum;
    return true;
}

// Busy and total are cumulative ticks over the same CPUs. An idle counter
// can move backwards (including Linux iowait). That leaves an unusable
// denominator for this pair, not evidence of a fully occupied host.
static inline double am_host_cpu_percent(double old_busy, double old_total,
                                         double busy, double total) {
    if (!(old_busy >= 0 && old_total >= old_busy && busy >= old_busy &&
          total > old_total && total >= busy && total <= DBL_MAX)) return -1;
    const double active = busy - old_busy, elapsed = total - old_total;
    return active <= elapsed ? (active / elapsed) * 100.0 : -1;
}

// A positive PID and stable birth are necessary to pair counter samples.
// Tool counters must also have the same owning process lifetime at both ends.
// Owner zero denotes a direct process or an independent monitor measurement.
static inline bool am_process_pair(double seconds, uint64_t previousBirth, uint64_t birth,
                                    bool sameExecutable, int64_t previousOwner, int64_t owner,
                                    uint64_t previousOwnerBirth, uint64_t ownerBirth,
                                    bool sameProvider) {
    return am_process_seconds(seconds) && birth && previousBirth == birth &&
           sameExecutable && sameProvider && previousOwner == owner &&
           (!owner || (owner > 0 && ownerBirth && previousOwnerBirth == ownerBirth));
}

// Process CPU is percent of one logical core. Normalize using the host's core
// count only at presentation and report boundaries. Negative means unavailable.
static inline double am_process_cpu(double previous, double current, double seconds) {
    if (!(am_process_seconds(seconds) && previous >= 0 && current >= previous)) return -1;
    const double percent = (current - previous) * 100.0 / seconds;
    return percent >= 0 && percent <= DBL_MAX ? percent : -1;
}

static inline int64_t am_process_bytes(int64_t previous, int64_t current) {
    return previous >= 0 && current >= previous ? current - previous : -1;
}

// Unix seconds are for correlating wall-clock evidence. Raw start stamps
// remain available for identity because rounding to seconds loses precision.
static inline int64_t am_windows_started(uint64_t filetime) {
    const uint64_t seconds = filetime / 10000000;
    return seconds > 11644473600ULL ? (int64_t)(seconds - 11644473600ULL) : 0;
}
static inline int64_t am_linux_started(int64_t boot, uint64_t birthTicks, int64_t hz) {
    if (boot <= 0 || !birthTicks || hz <= 0) return 0;
    const uint64_t seconds = birthTicks / (uint64_t)hz;
    return seconds <= (uint64_t)(INT64_MAX - boot) ? boot + (int64_t)seconds : 0;
}

#endif
