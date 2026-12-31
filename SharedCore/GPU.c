#include "AgentMeterCore.h"
#ifdef __APPLE__
#include <CoreFoundation/CoreFoundation.h>
#include <IOKit/IOKitLib.h>
#include <stdlib.h>
#include <stdio.h>

typedef struct {
    uint64_t client, born, counter;
    int32_t pid;
    CFIndex queues;
} Observation;

struct AMGPUState {
    Observation *items;
    size_t count, capacity;
};

AMGPUState *am_gpu_create(void) { return calloc(1,sizeof(AMGPUState)); }
void am_gpu_free(AMGPUState *state) {
    if (state) free(state->items);
    free(state);
}

static bool numeric(CFTypeRef obj, CFNumberType type, void *out) {
    return obj && CFGetTypeID(obj)==CFNumberGetTypeID() && CFNumberGetValue(obj,type,out);
}
static bool counters(CFTypeRef usage, Observation *obs) {
    if (!usage || CFGetTypeID(usage)!=CFArrayGetTypeID()) return false;
    obs->queues = CFArrayGetCount(usage);
    for (CFIndex i=0;i<obs->queues;i++) {
        CFDictionaryRef queue = CFArrayGetValueAtIndex(usage,i);
        int64_t value;
        if (!queue || CFGetTypeID(queue)!=CFDictionaryGetTypeID() ||
            !numeric(CFDictionaryGetValue(queue,CFSTR("accumulatedGPUTime")),kCFNumberSInt64Type,&value) ||
            value<0 || UINT64_MAX-obs->counter<(uint64_t)value) return false;
        obs->counter += (uint64_t)value;
    }
    return obs->queues>0;
}
static void observe(io_object_t client, AMGPUProcess *processes, size_t count,
                    const AMGPUState *prior, AMGPUState *next, double seconds) {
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
    Observation obs = {.pid=pid,.born=p->born};
    if (IORegistryEntryGetRegistryEntryID(client,&obs.client)!=KERN_SUCCESS) return;
    CFTypeRef usage = IORegistryEntryCreateCFProperty(client,CFSTR("AppUsage"),NULL,0);
    if (!usage) return;
    bool ok = counters(usage,&obs);
    CFRelease(usage);
    if (!ok) return;
    if (next->count==next->capacity) {
        size_t cap = next->capacity ? next->capacity*2 : 16;
        if (cap<=next->capacity || cap>SIZE_MAX/sizeof(Observation)) return;
        Observation *items = realloc(next->items,cap*sizeof(Observation));
        if (!items) return;
        next->items=items;
        next->capacity=cap;
    }
    next->items[next->count++] = obs;
    for (size_t j=0;j<prior->count;j++) {
        const Observation *old = &prior->items[j];
        if (old->client!=obs.client || old->pid!=pid || old->born!=obs.born ||
            old->queues!=obs.queues) continue;
        double rate = am_gpu_rate(obs.counter,old->counter,seconds);
        if (rate>=0) p->rate = (p->rate<0 ? 0 : p->rate) + rate;
        break;
    }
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
            while ((client=IOIteratorNext(iterator))!=0) {
                observe(client,processes,count,state,&next,seconds);
                IOObjectRelease(client);
            }
            IOObjectRelease(iterator);
        }
        IOObjectRelease(device);
    }
    free(state->items);
    *state=next;
    return busy;
}
#endif
