#ifndef AGENT_METER_MODEL_PROFILE_H
#define AGENT_METER_MODEL_PROFILE_H
#include <stdint.h>
#include <string.h>

// Only the category is retained. No arbitrary response text or tool payloads.
static inline int am_finish(const char *s) {
    if (!s || !*s) return 0;
    if (!strcmp(s,"stop") || !strcmp(s,"end_turn") || !strcmp(s,"stop_sequence") || !strcmp(s,"completed")) return 1;
    if (!strcmp(s,"length") || !strcmp(s,"max_tokens") || !strcmp(s,"max_output_tokens") || !strcmp(s,"model_context_window_exceeded")) return 2;
    if (!strcmp(s,"tool_use") || !strcmp(s,"tool_calls") || !strcmp(s,"function_call")) return 3;
    if (!strcmp(s,"content_filter") || !strcmp(s,"safety") || !strcmp(s,"refusal") || !strcmp(s,"prohibited_content")) return 4;
    if (!strcmp(s,"error") || !strcmp(s,"failed")) return 5;
    return 6;
}


// Fixed space per model, independent of how many usage events are indexed.
// Percentiles identify the containing bucket. Never interpolate synthetic timings.
#define AM_DIMENSIONS 13
#define AM_RATE_DIMENSION 10
typedef struct {
    int64_t bins[AM_DIMENSIONS][11], volume[3][11];
    int64_t minimum[AM_DIMENSIONS], maximum[AM_DIMENSIONS], samples[AM_DIMENSIONS];
} AMModelProfile;

static inline const char *am_dimension(int d) {
    static const char *names[] = {"inputWithReads","output","uncached","ttft-ms","turn-ms","total-ms",
        "load-ms","prefill-ms","eval-ms","queue-ms","prefill-tps","decode-tps","reported-tps"};
    return d >= 0 && d < AM_DIMENSIONS ? names[d] : "";
}
static inline const char *am_dimension_title(int d) {
    static const char *titles[] = {"Input incl. reads","Output","Excl. reads","First token","Turn time","Total time",
        "Model load","Prefill time","Decode time","Queue time","Prefill speed","Decode speed","Reported speed"};
    return d>=0 && d<AM_DIMENSIONS ? titles[d] : "";
}
static inline const char *am_dimension_unit(int d) {
    return d<3 ? "tokens" : d<AM_RATE_DIMENSION ? "ms" : "tok/s";
}
static inline int am_bin_count(int d) { return d == 0 ? 11 : 6; }
static inline int64_t am_bound(int d, int i) {
    static const int bounds[][10] = {
        {1000,8000,32000,64000,100000,128000,200000,256000,512000,1000000}, {64,256,1024,4096,8192},
        {256,1024,4096,16000,64000}, {250,500,1000,3000,10000},
        {1000,5000,15000,30000,60000}, {1000,5000,15000,30000,60000},
        {100,500,1000,5000,15000}, {50,100,250,1000,5000},
        {250,1000,5000,15000,60000}, {10,50,250,1000,5000},
        {50,100,500,1000,5000}, {5,10,25,50,100}, {5,10,25,50,100}
    };
    return d >= 0 && d < AM_DIMENSIONS && i >= 0 && i+1 < am_bin_count(d) ? bounds[d][i] : -1;
}
static inline void am_observe(AMModelProfile *p,int d,int64_t n) {
    if (n<0 || d<0 || d>=AM_DIMENSIONS) return;
    if (!p->samples[d] || n<p->minimum[d]) p->minimum[d]=n;
    if (!p->samples[d] || n>p->maximum[d]) p->maximum[d]=n;
    int i=0;
    while (i+1<am_bin_count(d) && n>am_bound(d,i)) ++i;
    ++p->bins[d][i];
    if (d<3) p->volume[d][i]+=n;
    ++p->samples[d];
}
static inline void am_merge_profile(AMModelProfile *a,const AMModelProfile *b) {
    for (int d=0;d<AM_DIMENSIONS;d++) {
        if (!b->samples[d]) continue;
        if (!a->samples[d] || b->minimum[d]<a->minimum[d]) a->minimum[d]=b->minimum[d];
        if (!a->samples[d] || b->maximum[d]>a->maximum[d]) a->maximum[d]=b->maximum[d];
        a->samples[d]+=b->samples[d];
        for (int i=0;i<am_bin_count(d);i++) {
            a->bins[d][i]+=b->bins[d][i];
            if (d<3) a->volume[d][i]+=b->volume[d][i];
        }
    }
}
static inline int am_percentile_bin(const AMModelProfile *p,int d,int percent) {
    if (d<0 || d>=AM_DIMENSIONS || !p->samples[d] || percent<1 || percent>100) return -1;
    int64_t rank=(p->samples[d]*percent+99)/100;
    for(int i=0;i<am_bin_count(d);i++) if ((rank-=p->bins[d][i])<=0) return i;
    return -1;
}
static inline int64_t am_volume(const AMModelProfile *p,int d,int bin) {
    return d>=0 && d<3 && bin>=0 && bin<am_bin_count(d) ? p->volume[d][bin] : 0;
}
static inline int64_t am_frequency(const AMModelProfile *p,int d,int bin) {
    return d>=0 && d<AM_DIMENSIONS && bin>=0 && bin<am_bin_count(d) ? p->bins[d][bin] : 0;
}
static inline int64_t am_extreme(const AMModelProfile *p,int d,int maximum) {
    if(d<0 || d>=AM_DIMENSIONS || !p->samples[d]) return -1;
    return maximum ? p->maximum[d] : p->minimum[d];
}

// Complete clock minutes only. A record belongs to its logged timestamp.
// Call with chronologically ordered records or ordered minute totals.
typedef struct {
    int64_t start, end, lastMinute, current, peak, peakAt, total, last;
} AMOutputPace;

static inline AMOutputPace am_pace_window(int64_t from, int64_t until) {
    AMOutputPace p = {0};
    p.start = ((from+59)/60)*60;
    p.end = (until/60)*60;
    p.lastMinute = -1;
    return p;
}
static inline void am_pace_add(AMOutputPace *p,int64_t when,int64_t output) {
    if (when<p->start || when>=p->end || output<0) return;
    int64_t minute=(when/60)*60;
    if (minute!=p->lastMinute) { p->current=0; p->lastMinute=minute; }
    p->current+=output;
    p->total+=output;
    if (minute==p->end-60) p->last+=output;
    if (p->current>p->peak) { p->peak=p->current; p->peakAt=minute; }
}
#endif
