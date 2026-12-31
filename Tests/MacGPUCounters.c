// Exercise the actual GPU collector against synthetic registry properties.
// The IOKit entry points below are all replaced. No devices are enumerated.
#include <CoreFoundation/CoreFoundation.h>
#include <IOKit/IOKitLib.h>
#include <stdint.h>
#ifdef NDEBUG
#undef NDEBUG
#endif
#include <assert.h>

typedef struct { uint64_t client; int count; int64_t queues[3]; } Entry;
static Entry entries[2];
static unsigned clients=2,position;
static bool complete=true;

static CFTypeRef property(io_object_t index,CFStringRef key) {
    if (CFEqual(key,CFSTR("PerformanceStatistics"))) return NULL;
    assert(index>0 && index<=clients);
    if (CFEqual(key,CFSTR("IOUserClientCreator"))) return CFRetain(CFSTR("pid 10, synthetic"));
    assert(CFEqual(key,CFSTR("AppUsage")));
    Entry *entry=&entries[index-1];
    if (entry->count<0) return NULL;
    CFMutableArrayRef series=CFArrayCreateMutable(NULL,0,&kCFTypeArrayCallBacks);
    for (int i=0;i<entry->count;i++) {
        CFMutableDictionaryRef queue=CFDictionaryCreateMutable(NULL,0,&kCFTypeDictionaryKeyCallBacks,&kCFTypeDictionaryValueCallBacks);
        CFNumberRef value=CFNumberCreate(NULL,kCFNumberSInt64Type,&entry->queues[i]);
        CFDictionarySetValue(queue,CFSTR("accumulatedGPUTime"),value);
        CFArrayAppendValue(series,queue);
        CFRelease(value);
        CFRelease(queue);
    }
    return series;
}

#define IOServiceMatching(kind) NULL
#define IOServiceGetMatchingService(port,match) ((io_service_t)99)
#define IORegistryEntryCreateCFProperty(index,key,allocator,flags) property(index,key)
#define IORegistryEntryGetRegistryEntryID(index,out) ((*(out)=entries[(index)-1].client),KERN_SUCCESS)
#define IORegistryEntryGetChildIterator(device,plane,out) ((*(out)=1),position=0,KERN_SUCCESS)
#define IOIteratorNext(iterator) ((void)(iterator),position<clients ? ++position : 0)
#define IOIteratorIsValid(iterator) (complete)
#define IOObjectRelease(object) ((void)(object))
#include "../SharedCore/GPU.c"

static double poll(AMGPUState *state,uint64_t born,double seconds) {
    AMGPUProcess row={10,born,-1};
    assert(am_gpu_sample(state,&row,1,seconds)<0);
    return row.rate;
}

int main(void) {
    AMGPUState *state=am_gpu_create();
    assert(state);
    entries[0]=(Entry){1,2,{100000000,10000000}};
    entries[1]=(Entry){2,1,{20000000}};
    assert(poll(state,30,0)<0);
    entries[0]=(Entry){1,2,{300000000,50000000}};
    entries[1]=(Entry){2,1,{40000000}};
    assert(poll(state,30,2)==130);
    // An advancing second queue conceals a reset in the old summation.
    entries[0]=(Entry){1,2,{1000000,450000000}};
    entries[1].queues[0]+=10000000;
    assert(poll(state,30,2)<0);
    entries[0]=(Entry){1,2,{2000000,460000000}};
    entries[1].queues[0]+=5000000;
    assert(poll(state,30,2)==8);
    clients=1;
    assert(poll(state,30,2)<0);
    assert(poll(state,30,2)==0);
    clients=2;
    entries[1].client=3;
    assert(poll(state,30,2)<0);
    assert(poll(state,30,2)==0);
    entries[1].count=2;
    assert(poll(state,30,2)<0);
    assert(poll(state,30,2)==0);
    entries[1].count=-1;
    assert(poll(state,30,2)<0);
    entries[1].count=1;
    assert(poll(state,30,2)<0);
    assert(poll(state,31,2)<0);
    assert(poll(state,31,2)==0);
    complete=false;
    assert(poll(state,31,2)<0);
    complete=true;
    assert(poll(state,31,2)<0);
    assert(poll(state,31,2)==0);
    am_gpu_free(state);
    puts("Synthetic macOS GPU client and queue tests passed");
    return 0;
}
