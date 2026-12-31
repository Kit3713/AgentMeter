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
    {"gpt-6.3-astra",8,.4,40,10,20,272000,2,1.5},
    {"gpt-6.2-sol",2,.1,10,2.5,5,272000,2,1.5},
    {"gpt-6.1-terra",1,.05,5,1.25,2.5,272000,2,1.5},
    {"gpt-6-luna",.1,.01,.5,.125,.25,272000,2,1.5},
    {"gpt-5.4",2.5,.25,15,0,0,272000,2,1.5},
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
    {"grok-4.7",2,.5,6,0,0,0,1,1},
    {"gpt-6.2-astra",8,.4,40,10,20,272000,2,1.5},
    {"gpt-6-astra",10,1,50,12.5,25,272000,2,1.5},
    {"gpt-6.1-sol",2,.1,10,2.5,5,272000,2,1.5},
    {"gpt-6-sol",2,.2,10,2.5,5,272000,2,1.5},
    {"gpt-5.5",5,.5,30,0,0,272000,2,1.5},
    {"gpt-5.5-pro",30,30,180,0,0,272000,2,1.5},
    {"gpt-5.4-pro",30,30,180,0,0,272000,2,1.5},
    {"gpt-5.4-mini",.75,.075,4.5,0,0,0,1,1},
    {"gpt-5.4-nano",.2,.02,1.25,0,0,0,1,1},
    {"gpt-5.3-codex",1.75,.175,14,0,0,0,1,1},
    {"gpt-5.2-codex",1.75,.175,14,0,0,0,1,1},
    {"gpt-5.2",1.75,.175,14,0,0,0,1,1},
    {"gpt-5.2-pro",21,21,168,0,0,0,1,1},
    {"gpt-5.1",1.25,.125,10,0,0,0,1,1},
    {"gpt-5.1-codex",1.25,.125,10,0,0,0,1,1},
    {"gpt-5.1-codex-max",1.25,.125,10,0,0,0,1,1},
    {"gpt-5-codex",1.25,.125,10,0,0,0,1,1},
    {"gpt-5",1.25,.125,10,0,0,0,1,1},
    {"gpt-5.1-codex-mini",.25,.025,2,0,0,0,1,1},
    {"gpt-5-mini",.25,.025,2,0,0,0,1,1},
    {"gpt-5-pro",15,15,120,0,0,0,1,1},
    {"gpt-5-nano",.05,.005,.4,0,0,0,1,1},
    {"gpt-4.1",2,.5,8,0,0,0,1,1},
    {"o3",2,.5,8,0,0,0,1,1},
    {"gpt-4.1-mini",.4,.1,1.6,0,0,0,1,1},
    {"gpt-4.1-nano",.1,.025,.4,0,0,0,1,1},
    {"gpt-4o",2.5,1.25,10,0,0,0,1,1},
    {"gpt-4o-mini",.15,.075,.6,0,0,0,1,1},
    {"gpt-4o-search-preview",2.5,2.5,10,0,0,0,1,1},
    {"gpt-4o-mini-search-preview",.15,.15,.6,0,0,0,1,1},
    {"gpt-4",30,30,60,0,0,0,1,1},
    {"gpt-4-turbo",10,10,30,0,0,0,1,1},
    {"gpt-3.5-turbo",.5,.5,1.5,0,0,0,1,1},
    {"o1",15,7.5,60,0,0,0,1,1},
    {"o1-mini",1.1,.55,4.4,0,0,0,1,1},
    {"o3-mini",1.1,.55,4.4,0,0,0,1,1},
    {"o3-pro",20,20,80,0,0,0,1,1},
    {"o4-mini",1.1,.275,4.4,0,0,0,1,1},
    {"claude-fable-5-2",8,.2,40,10,16,0,1,1},
    {"claude-mythos-5-2",8,.2,40,10,16,0,1,1},
    {"claude-fable-5-1",10,.25,50,12.5,20,0,1,1},
    {"claude-mythos-5-1",10,.25,50,12.5,20,0,1,1},
    {"claude-fable-5",10,1,50,12.5,20,0,1,1},
    {"claude-mythos-5",10,1,50,12.5,20,0,1,1},
    {"claude-opus-4-1",15,1.5,75,18.75,30,0,1,1},
    {"claude-opus-4",15,1.5,75,18.75,30,0,1,1},
    {"claude-sonnet-4",3,.3,15,3.75,6,0,1,1},
    {"claude-haiku-4-5",1,.1,5,1.25,2,0,1,1},
    {"gemini-helium",1.5,.075,7.5,0,0,0,1,1},
    {"gemini-4-hydrogen",1.5,.075,7.5,0,0,0,1,1},
    {"gemini-3.8-flash",.75,.075,3.75,0,0,0,1,1},
    {"gemini-3.6-flash",.75,.075,3.75,0,0,0,1,1},
    {"gemini-3.5-flash-lite",.3,.03,2.5,0,0,0,1,1},
    {"gemini-3.1-flash-lite",.25,.025,1.5,0,0,0,1,1},
    {"gemini-3.1-pro-preview",2,.2,12,0,0,200000,2,1.5},
    {"gemini-3-flash-preview",.5,.05,3,0,0,0,1,1},
    {"gemini-2.5-flash-lite",.1,.01,.4,0,0,0,1,1},
    {"gemini-2.5-flash",.3,.03,2.5,0,0,0,1,1},
    {"gemini-2.5-pro",1.25,.125,10,0,0,200000,2,1.5},
    {"gemini-3.1-pro-preview-customtools",2,.2,12,0,0,200000,2,1.5},
    {"grok-4.5",2,.3,6,0,0,0,1,1},
    {"grok-4.20-non-reasoning",1.25,.2,2.5,0,0,0,1,1},
    {"grok-4.20-multi-agent",1.25,.2,2.5,0,0,0,1,1},
    {"grok-4.6",2,.5,6,0,0,0,1,1},
    {"grok-4.3",1.25,.2,2.5,0,0,0,1,1},
    {"grok-4.20",1.25,.2,2.5,0,0,0,1,1},
    {"grok-4.20-reasoning",1.25,.2,2.5,0,0,0,1,1},
    {"deepseek-flash",.15,.003,.6,0,0,-1,2,2},
    {"deepseek-v4-flash",.15,.003,.6,0,0,-1,2,2},
    {"deepseek-v4-pro",.66,.022,1.98,0,0,-1,2,2}
};

typedef struct {
    double input, read, output, write;
    int priced, assumed;
    double cacheEffect;
} AMCost;
static inline int am_rate_count(void) { return (int)(sizeof am_rates/sizeof am_rates[0]); }
static inline AMRate am_rate_at(int i) {
    AMRate empty={NULL,0,0,0,0,0,0,0,0};
    return i>=0 && i<am_rate_count() ? am_rates[i] : empty;
}
// Only a complete Gregorian date can inherit a snapshot family's rate.
// Inputs have exactly 8 (Claude) or 10 (GPT) characters after the dash.
static inline int am_snapshot_date(const char *p,int separated) {
    int date=0;
    for (int i=0;i<(separated ? 10:8);i++) {
        if (separated && (i==4 || i==7)) {
            if (p[i]!='-') return 0;
        } else {
            if (p[i]<'0' || p[i]>'9') return 0;
            date=date*10+(p[i]-'0');
        }
    }
    const int year=date/10000,month=(date/100)%100,day=date%100;
    if (!year || !month || month>12 || !day) return 0;
    const int days[]={0,31,28,31,30,31,30,31,31,30,31,30,31};
    const int leap=year%4==0 && (year%100!=0 || year%400==0);
    return day<=days[month]+(month==2 && leap);
}
static inline AMRate am_find_rate(const char *model) {
    char key[96];
    size_t n = model ? strlen(model) : 0;
    if (!n || n>=sizeof key) return am_rate_at(-1);
    for (size_t i=0;i<=n;i++) {
        char c=model[i];
        key[i]=c>='A' && c<='Z' ? (char)(c+32) : c;
    }
    if (!strncmp(key,"claude-",7)) {
        for(size_t i=0;i<n;i++) if (key[i]=='.') key[i]='-';
        if (n>9 && key[n-9]=='-' && am_snapshot_date(key+n-8,0)) key[n-9]=0;
    }
    if (!strncmp(key,"gpt-",4) && n>11 && key[n-11]=='-' && am_snapshot_date(key+n-10,1)) key[n-11]=0;
    if (!strncmp(key,"grok-",5) && n>7 && !strcmp(key+n-7,"-latest")) key[n-7]=0;
    const char *lookup=!strncmp(key,"models/gemini-",14) ? key+7 : key;
    for (int i=0;i<am_rate_count();i++)
        if (!strcmp(lookup,am_rates[i].model)) return am_rates[i];
    return am_rate_at(-1);
}
static inline AMCost am_quote(AMRate rate, int64_t at, int64_t fresh, int64_t cached,
                                 int64_t output, int64_t writes, int64_t shortWrites, int64_t extendedWrites) {
    AMCost missing = {0};
    if (at<0 || fresh<0 || cached<0 || output<0 || writes<0 || writes>fresh ||
        shortWrites<0 || extendedWrites<0 || extendedWrites>writes || shortWrites>writes-extendedWrites) return missing;
    const AMRate *r=&rate;
    int higher = r->threshold>0 && fresh>r->threshold-cached;
    if (r->threshold<0) {
        int hour = (int)(at/3600%24), day = (int)((at/86400+3)%7);
        higher = day<5 && ((hour>=1 && hour<4) || (hour>=6 && hour<10));
    }
    double inRate = (higher ? r->longInput : 1)/1e6;
    double outRate = (higher ? r->longOutput : 1)/1e6;
    // Writes are a subset of fresh input. Only replace their rate when
    // the vendor prices writes separately. Thinking is already in output.
    if (!r->write) writes = shortWrites = extendedWrites = 0;
    const int64_t shortBilled = writes-extendedWrites;
    // Ordinary input and output cancel in the all-fresh comparison. Price
    // just the changed tokens so a large output cannot erase a small saving.
    const double effect = cached*(r->input-r->read) + shortBilled*(r->input-r->write)
                        + extendedWrites*(r->input-r->extended);
    AMCost cost = {
        (fresh-writes)*r->input*inRate, cached*r->read*inRate, output*r->output*outRate,
        (shortBilled*r->write + extendedWrites*r->extended)*inRate,
        1, shortBilled>shortWrites || r->threshold<0, effect*inRate
    };
    return cost;
}
// The catalog and event calculator use the same dated base rate. A row
// with no model has no rate. Tier multipliers still apply per request.
static inline AMRate am_rate_for_time(const char *model, int64_t at) {
    AMRate rate=am_find_rate(model);
    if (rate.model && at>=1798761600 && (!strcmp(rate.model,"gemini-3.8-flash") || !strcmp(rate.model,"gemini-3.6-flash"))) {
        rate.input*=2; rate.read*=2; rate.output*=2;
    }
    return rate;
}
static inline AMCost am_estimate(const char *model, int64_t at, int64_t fresh, int64_t cached,
                                 int64_t output, int64_t writes, int64_t shortWrites, int64_t extendedWrites) {
    AMRate rate=am_rate_for_time(model,at);
    AMCost missing={0};
    if (!rate.model) return missing;
    return am_quote(rate,at,fresh,cached,output,writes,shortWrites,extendedWrites);
}
#endif
