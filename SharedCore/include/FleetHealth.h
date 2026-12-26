#ifndef AM_FLEET_HEALTH_H
#define AM_FLEET_HEALTH_H
#include <stdint.h>
#include <stddef.h>

// One assessment per signal. Input points are validated, increasing by UTC
// minute. Never interpolate missing readings or average across machines.
typedef struct {
    const char *metric, *unit, *state, *action;
    int rank, recentCount, baselineCount;
    double recent, baseline;
} AMHealth;

static inline double am_midpoint(double *v, int n) {
    if (!n) return -1;
    for (int i=1;i<n;i++) {
        double x=v[i]; int j=i;
        while (j>0 && v[j-1]>x) { v[j]=v[j-1]; --j; }
        v[j]=x;
    }
    return (v[n/2]+v[(n-1)/2])/2;
}

// Column zero is reserved for reporting quality. A rank of -1 omits the row.
static inline AMHealth am_health(int64_t now,int64_t stamp,const int64_t *rows,
                                int count,int column,int partial,int windows) {
    AMHealth h={"coverage","status","","",-1,0,0,-1,-1};
    if (column<0 || column>4 || count<0 || count>60 || (count && !rows)) return h;
    if (stamp>now+10 || stamp<now-150) {
        if (column) return h;
        h.rank=5;
        h.state=stamp>now?"clock-skew":"stale";
        h.action=stamp>now?"Verify both machines’ clocks.":"Check the watcher, SSH route or shared folder and refresh.";
        return h;
    }
    if (!column) {
        if (partial) {
            h.rank=3; h.state="partial";
            h.action="Check log access, import progress and report size before comparing totals.";
        } else if (!count) {
            h.rank=1; h.state="no-history";
            h.action="Enable minute history on the reporter or collect direct SSH samples.";
        }
        return h;
    }
    if (!count) return h;
    static const char *metrics[]={"","cpuPct","memoryBytes","writeBps","runtimeCPUPercent"};
    static const char *actions[]={"","Inspect the busiest provider and child processes.",
        "Compare model residency and worker counts. Check host memory pressure.",
        "Compare child writes with direct writes and whole-device counters.",
        "Compare runtime workers, loaded models and request volume."};
    const int pct=column==1 || column==4;
    h.metric=metrics[column]; h.unit=pct?"percent":column==2?"bytes":"bytes/s";
    double a[5], b[15];
    for (int i=0;i<count;i++) {
        const int64_t *p=rows+5*i;
        const int64_t age=stamp/60-p[0]/60;
        if (p[column]<0 || age<0 || age>=20) continue;
        const double value=p[column]/(pct?10.:1.);
        if (age<5) {
            if (h.recentCount<5) a[h.recentCount++]=value;
        } else if (h.baselineCount<15) b[h.baselineCount++]=value;
    }
    h.recent=am_midpoint(a,h.recentCount);
    h.baseline=am_midpoint(b,h.baselineCount);
    h.action=column==3 && windows ?
        "Windows transfers include network and device I/O. Compare physical disk writes." : actions[column];
    if (h.recentCount>=4 && pct && h.recent>=80) {
        h.rank=4; h.state="high";
    } else if (h.recentCount<4 || h.baselineCount<10) {
        h.rank=1; h.state="insufficient";
        h.action="Need 4 of 5 recent and 10 of 15 earlier minute samples. Check counter availability.";
    } else {
        const double delta=h.recent-h.baseline;
        const int shift=pct ? delta>=20 :
            column==2 ? delta>=536870912. && h.recent>=1.5*h.baseline :
                        delta>=1048576. && h.recent>=3*h.baseline;
        if (shift) { h.rank=2; h.state="increase"; }
        else { h.rank=0; h.state="within-range"; h.action="No threshold crossed in the sampled windows."; }
    }
    return h;
}
#endif
