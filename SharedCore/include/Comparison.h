#ifndef AGENT_METER_COMPARISON_H
#define AGENT_METER_COMPARISON_H
#include <stdint.h>

// One denominator per measure. A partial sample is never divided by all records.
// Compare within one scope and time range. A row is a logged record, not a task.
typedef struct {
    int64_t records, fresh, cached, output, priced;
    double usd;
    int64_t ttftMS, ttftSamples, turnMS, turnSamples, limited, stopSamples;
} AMModelTotals;

typedef struct {
    const char *key, *label;
    double value; // -1 is unavailable, including a zero denominator
    int64_t samples;
} AMReading;

#define AM_COMPARISON_COUNT 8
static inline AMReading am_reading(AMModelTotals t, int index) {
    const char *keys[] = {"records","freshPerRecord","outputPerRecord","cachePct",
                          "usdPerPricedRecord","firstTokenMs","turnMs","limitStopPct"};
    const char *labels[] = {"Records","Fresh input / record","Output / record","Input cached (%)",
                            "USD / priced record","First token (ms)","Turn time (ms)","Limit stops (%)"};
    AMReading r = {"","",-1,0};
    if (index<0 || index>=AM_COMPARISON_COUNT) return r;
    r.key=keys[index]; r.label=labels[index];
    r.samples=t.records;
    double sum=0, divisor=(double)t.records;
    switch (index) {
        case 0: sum=(double)t.records; divisor=1; break;
        case 1: sum=(double)t.fresh; break;
        case 2: sum=(double)t.output; break;
        case 3: sum=100.*t.cached; divisor=(double)t.fresh+t.cached; break;
        case 4: sum=t.usd; divisor=(double)(r.samples=t.priced); break;
        case 5: sum=(double)t.ttftMS; divisor=(double)(r.samples=t.ttftSamples); break;
        case 6: sum=(double)t.turnMS; divisor=(double)(r.samples=t.turnSamples); break;
        case 7: sum=100.*t.limited; divisor=(double)(r.samples=t.stopSamples); break;
    }
    if (divisor>0 && r.samples>0) r.value=sum/divisor;
    return r;
}

// Preserve the totals layout. The cache denominator is all input, but the
// sample count must include only records which explicitly report cache use.
static inline AMReading am_reading_with_cache(AMModelTotals t, int index, int64_t observed) {
    AMReading r = am_reading(t,index);
    if (index==3) {
        r.samples=observed;
        if (observed<=0) r.value=-1;
    }
    return r;
}

// A provider may display a request count in the same column as a percentage.
// Accept only unsigned, explicitly suffixed decimal percentages.
static inline double am_usage_percentage(const char *s) {
    if (!s) return -1;
    while (*s==' ') ++s;
    if (*s<'0' || *s>'9') return -1;
    double value=0;
    while (*s>='0' && *s<='9') {
        value=10*value+(*s++-'0');
        if (value>100) return -1;
    }
    if (*s=='.') {
        ++s;
        if (*s<'0' || *s>'9') return -1;
        double place=0.1;
        while (*s>='0' && *s<='9') {
            if (value==100 && *s!='0') return -1;
            value+=(*s++-'0')*place;
            place*=0.1;
        }
    }
    while (*s==' ') ++s;
    if (*s++!='%') return -1;
    while (*s==' ') ++s;
    return !*s && value<=100 ? value : -1;
}
#endif
