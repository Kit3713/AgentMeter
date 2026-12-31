#include "AgentMeterCore.h"
#ifdef __APPLE__
#include <CoreFoundation/CoreFoundation.h>
#include <IOKit/IOKitLib.h>
#include <stdlib.h>
#include <stdio.h>

typedef struct {
    uint64_t client, born;
    uint64_t *counters;
    int32_t pid;
    size_t queues;
    bool paired;
} Observation;

struct AMGPUState {
    Observation *items;
    size_t count, capacity;
    bool incomplete;
};

static void discard(AMGPUState *state) {
    for (size_t i=0;i<state->count;++i) free(state->items[i].counters);
    free(state->items);
}

AMGPUState *am_gpu_create(void) { return calloc(1,sizeof(AMGPUState)); }
void am_gpu_free(AMGPUState *state) {
    if (state) discard(state);
    free(state);
}

static bool numeric(CFTypeRef obj, CFNumberType type, void *out) {
    return obj && CFGetTypeID(obj)==CFNumberGetTypeID() && CFNumberGetValue(obj,type,out);
}
static bool counters(CFTypeRef usage, Observation *obs) {
    if (!usage || CFGetTypeID(usage)!=CFArrayGetTypeID()) return false;
    const CFIndex queues = CFArrayGetCount(usage);
    if (queues<=0 || queues>256) return false;
    obs->counters=calloc((size_t)queues,sizeof(uint64_t));
    if (!obs->counters) return false;
    for (CFIndex i=0;i<queues;i++) {
        CFDictionaryRef queue = CFArrayGetValueAtIndex(usage,i);
        int64_t value;
        if (!queue || CFGetTypeID(queue)!=CFDictionaryGetTypeID() ||
            !numeric(CFDictionaryGetValue(queue,CFSTR("accumulatedGPUTime")),kCFNumberSInt64Type,&value) ||
            value<0) return false;
        obs->counters[i]=(uint64_t)value;
    }
    obs->queues=(size_t)queues;
    return true;
}

// -2 marks an incomplete client set while collecting this observation.
// A later successful client must never turn that into a measured total.
static void observe(io_object_t client, AMGPUProcess *processes, size_t count,
                    AMGPUState *prior, AMGPUState *next, double seconds) {
    CFTypeRef owner = IORegistryEntryCreateCFProperty(client,CFSTR("IOUserClientCreator"),NULL,0);
    if (!owner) return;
    char buf[512];
    int pid = 0;
    if (CFGetTypeID(owner)==CFStringGetTypeID() &&
        CFStringGetCString(owner,buf,sizeof(buf),kCFStringEncodingUTF8))
        sscanf(buf,"pid %d",&pid);
    CFRelease(owner);
    if (pid<=0) return;
    size_t i=0;
    while (i<count && processes[i].pid!=pid) i++;
    if (i==count || !processes[i].born) return;
    AMGPUProcess *p = &processes[i];
    CFTypeRef usage = IORegistryEntryCreateCFProperty(client,CFSTR("AppUsage"),NULL,0);
    if (!usage) return;
    if (next->count==next->capacity) {
        size_t cap = next->capacity ? next->capacity*2 : 16;
        Observation *items = cap<=1024 ? realloc(next->items,cap*sizeof(Observation)) : NULL;
        if (!items) { CFRelease(usage); next->incomplete=true; return; }
        next->items=items;
        next->capacity=cap;
    }
    Observation *obs=&next->items[next->count++];
    *obs=(Observation){.pid=pid,.born=p->born};
    bool ok=IORegistryEntryGetRegistryEntryID(client,&obs->client)==KERN_SUCCESS &&
            obs->client && counters(usage,obs);
    CFRelease(usage);
    if (!ok) { p->rate=-2; return; }
    for (size_t j=0;j<prior->count;j++) {
        Observation *old = &prior->items[j];
        if (old->client!=obs->client || old->pid!=pid || old->born!=obs->born) continue;
        uint64_t delta=0;
        if (old->paired || !am_gpu_queue_delta(old->counters,old->queues,
                                                obs->counters,obs->queues,&delta)) break;
        old->paired=true;
        const double rate=am_gpu_rate(delta,0,seconds);
        if (rate>=0 && p->rate!=-2) p->rate=(p->rate<0 ? 0 : p->rate)+rate;
        return;
    }
    p->rate=-2;
}

double am_gpu_sample(AMGPUState *state, AMGPUProcess *processes, size_t count, double seconds) {
    for (size_t i=0;i<count;i++) processes[i].rate=-1;
    if (!state) return -1;
    AMGPUState next = {0};
    double busy=-1;
    io_service_t device = IOServiceGetMatchingService(kIOMainPortDefault,IOServiceMatching("IOAccelerator"));
    if (device) {
        CFTypeRef stats = IORegistryEntryCreateCFProperty(device,CFSTR("PerformanceStatistics"),NULL,0);
        if (stats) {
            double v;
            if (CFGetTypeID(stats)==CFDictionaryGetTypeID() &&
                numeric(CFDictionaryGetValue(stats,CFSTR("Device Utilization %")),kCFNumberDoubleType,&v)
                && v>=0 && v<=100) busy=v;
            CFRelease(stats);
        }
        io_iterator_t iterator;
        if (count && IORegistryEntryGetChildIterator(device,kIOServicePlane,&iterator)==KERN_SUCCESS) {
            io_object_t client;
            while (!next.incomplete && (client=IOIteratorNext(iterator))!=0) {
                observe(client,processes,count,state,&next,seconds);
                IOObjectRelease(client);
            }
            // Registry changes can invalidate a traversal before it ends.
            if (!IOIteratorIsValid(iterator)) next.incomplete=true;
            IOObjectRelease(iterator);
        }
        IOObjectRelease(device);
    }
    // A vanished or unreadable client also invalidates the surviving
    // client's apparent total for this PID. Keep the new baseline.
    for (size_t j=0;j<state->count;++j) {
        const Observation *old=&state->items[j];
        if (old->paired) continue;
        for (size_t i=0;i<count;++i)
            if (processes[i].pid==old->pid && processes[i].born==old->born) {
                processes[i].rate=-1;
                break;
            }
    }
    if (next.incomplete) {
        discard(&next);
        next=(AMGPUState){0};
        for (size_t i=0;i<count;++i) processes[i].rate=-1;
    } else {
        for (size_t i=0;i<count;++i) if (processes[i].rate<0) processes[i].rate=-1;
    }
    discard(state);
    *state=next;
    return busy;
}
#endif
