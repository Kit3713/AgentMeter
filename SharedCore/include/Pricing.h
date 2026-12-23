#ifndef AM_PRICING_H
#define AM_PRICING_H
#include <stdint.h>
#include <string.h>

// Standard API text rates in USD per million, 2026-12-23. Sources in METRICS.md.
// Keep rates on individual events. Applying a prompt tier after grouping is wrong.
typedef struct {
    const char *model;
    double input, read, output, write, extended;
    int threshold;
    double longInput, longOutput;
} AMRate;
static const AMRate am_rates[] = {
    {"gpt-6-3-astra",8,.4,40,10,20,272000,2,1.5},
    {"gpt-6-2-sol",2,.1,10,2.5,5,272000,2,1.5},
    {"gpt-6-1-terra",1,.05,5,1.25,2.5,272000,2,1.5},
    {"gpt-6-luna",.1,.01,.5,.125,.25,272000,2,1.5},
    {"gpt-5-4",2.5,.25,15,0,0,272000,2,1.5},
    {"claude-opus-5-6",4,.2,20,5,8,0,1,1},
    {"claude-opus-5-5",4,.2,20,5,8,0,1,1},
    {"claude-opus-5-5-high",4,.2,20,5,8,0,1,1},
    {"claude-opus-5",5,.5,25,6.25,10,0,1,1},
    {"claude-opus-4-8",5,.5,25,6.25,10,0,1,1},
    {"claude-opus-4-7",5,.5,25,6.25,10,0,1,1},
    {"claude-opus-4-6",5,.5,25,6.25,10,0,1,1},
    {"claude-opus-4-5",5,.5,25,6.25,10,0,1,1},
    {"claude-sonnet-5-6",2,.1,10,2.5,4,0,1,1},
    {"claude-sonnet-5-5",2,.1,10,2.5,4,0,1,1},
    {"claude-sonnet-5",2,.2,10,2.5,4,0,1,1},
    {"claude-sonnet-4-6",3,.3,15,3.75,6,0,1,1},
    {"claude-sonnet-4-5",3,.3,15,3.75,6,0,1,1},
    {"claude-haiku-5-5",.1,.01,.5,.125,.2,100000,5,5},
    {"gemini-4-neon",3,.15,15,0,0,0,1,1},
    {"gemini-4-carbon",4,.2,20,0,0,0,1,1},
    {"grok-4-7",2,.5,6,0,0,0,1,1},
    {"deepseek-flash",.15,.003,.6,0,0,-1,2,2},
    {"deepseek-v4-flash",.15,.003,.6,0,0,-1,2,2},
    {"deepseek-v4-pro",.66,.022,1.98,0,0,-1,2,2}
};

typedef struct {
    double input, read, output, write;
    int priced, assumed;
} AMCost;
static inline AMCost am_estimate(const char *model, int64_t at, int64_t fresh, int64_t cached,
                                 int64_t output, int64_t writes, int64_t shortWrites, int64_t hourWrites) {
    AMCost missing = {0,0,0,0,0,0};
    if (!model || at<0 || fresh<0 || cached<0 || output<0 || writes<0 || writes>fresh ||
        shortWrites<0 || hourWrites<0 || hourWrites>writes || shortWrites>writes-hourWrites) return missing;
    char key[96];
    size_t n = strlen(model);
    if (!n || n >= sizeof key) return missing;
    for (size_t i=0; i<=n; ++i) {
        char c = model[i];
        key[i] = c=='.' ? '-' : (c>='A' && c<='Z' ? (char)(c+32) : c);
    }
    for (size_t i=0; i<sizeof am_rates/sizeof am_rates[0]; ++i) {
        const AMRate *r = &am_rates[i];
        if (strcmp(key,r->model)) continue;
        int higher = r->threshold>0 && fresh>r->threshold-cached;
        if (r->threshold<0) {
            int hour = (int)(at/3600%24), day = (int)((at/86400+3)%7);
            higher = day<5 && ((hour>=1 && hour<4) || (hour>=6 && hour<10));
        }
        double inRate = (higher ? r->longInput : 1)/1e6;
        double outRate = (higher ? r->longOutput : 1)/1e6;
        // Writes are a subset of fresh input. Only replace their rate when
        // the vendor prices writes separately. Thinking is already in output.
        if (!r->write) writes = shortWrites = hourWrites = 0;
        AMCost cost = {
            (fresh-writes)*r->input*inRate, cached*r->read*inRate, output*r->output*outRate,
            ((writes-hourWrites)*r->write + hourWrites*r->extended)*inRate,
            1, writes-hourWrites>shortWrites || r->threshold<0
        };
        return cost;
    }
    return missing;
}
#endif
