// Portable synthetic PMI v1 messages. No device or profile access.
#define AM_SYSTEM_POWER_FIXTURE 1
#include "../SharedCore/WindowsSystemPower.c"
#ifdef NDEBUG
#undef NDEBUG
#endif
#include <assert.h>
#include <stdio.h>

typedef struct {
    MeterCapabilities scope,report;
    MeterConfiguration config;
    MeterMeasurement measurement;
    uint32_t scopeBytes,reportBytes,configBytes,measurementBytes;
    unsigned scopes,reports,configs,readings;
    bool echo,scopeChanged;
} Fixture;

static Fixture ordinary(void) {
    Fixture f={0};
    f.scope.version=f.report.version=1;
    f.scope.size=f.scopeBytes=sizeof(f.scope);
    f.report.size=f.reportBytes=sizeof(f.report);
    f.scope.kind=pmiHardware;
    f.report.kind=pmiReported;
    f.report.value.reported.flags=pmiMeasures;
    f.report.value.reported.period=250;
    f.report.value.reported.minimum=500;
    f.report.value.reported.maximum=10000;
    f.config.version=1;
    f.config.size=f.configBytes=sizeof(f.config);
    f.config.average=1000;
    f.measurement.version=1;
    f.measurement.milliwatts=92374;
    f.measurementBytes=sizeof(f.measurement);
    return f;
}

static uint32_t reply(void *source,unsigned function,const void *input,uint32_t inLength,
                      void *output,uint32_t capacity) {
    Fixture *f=(Fixture *)source;
    if (function==0) {
        const MeterCapabilities *request=(const MeterCapabilities *)input;
        assert(inLength==152 && capacity>=152 && capacity<=4096);
        assert(request->version==1 && request->size==152);
        if (request->kind==1) {
            ++f->scopes;
            if (f->scopeChanged && f->scopes>1) {
                f->scope.value.hardware.count=1;
                f->scope.value.hardware.first='X';
            }
            memcpy(output,f->echo ? input : &f->scope,sizeof(f->scope));
            return f->scopeBytes;
        }
        assert(request->kind==0 && f->scopes==1);
        ++f->reports;
        memcpy(output,&f->report,sizeof(f->report));
        return f->reportBytes;
    }
    if (function==1) {
        const MeterConfiguration *request=(const MeterConfiguration *)input;
        assert(inLength==20 && capacity==20 && request->version==1 && request->size==20);
        assert(request->kind==0 && f->reports==1);
        ++f->configs;
        memcpy(output,&f->config,sizeof(f->config));
        return f->configBytes;
    }
    assert(function==3 && !input && !inLength && capacity==8 && f->reports==1);
    ++f->readings;
    memcpy(output,&f->measurement,sizeof(f->measurement));
    return f->measurementBytes;
}

static double sample(Fixture *first,Fixture *second,uint32_t *ms) {
    void *devices[]={first,second};
    *ms=UINT32_MAX;
    return system_input(devices,second ? 2 : 1,reply,ms);
}

static void reject(Fixture f,bool measurement) {
    uint32_t ms;
    assert(sample(&f,NULL,&ms)<0 && ms==0);
    assert(f.readings==(measurement ? 1u : 0u));
}

static void meter_selection(void) {
    uint32_t ms;
    assert(system_input(NULL,0,reply,&ms)<0 && ms==0);
    assert(system_input(NULL,9,reply,&ms)<0 && ms==0);
    Fixture a=ordinary(),b=ordinary();
    a.scope.value.hardware.count=1;
    a.scope.value.hardware.first='X';
    assert(sample(&a,&b,&ms)==92.374 && ms==1000);
    assert(a.scopes==1 && !a.reports && !a.configs && !a.readings);
    assert(b.readings==1 && b.configs==1 && b.scopes==2);
    a=ordinary(); b=ordinary();
    assert(sample(&a,&b,&ms)<0 && !ms && !a.readings && !b.readings);
    a=ordinary(); b=ordinary();
    b.scopeBytes=0;
    assert(sample(&a,&b,&ms)<0 && !ms && !a.readings && !b.readings);
    a=ordinary(); b=ordinary();
    b.report.value.reported.direction=1;
    a.report.value.reported.minimum=a.report.value.reported.maximum=2000;
    assert(sample(&a,&b,&ms)==92.374 && ms==2000);
    assert(a.readings==1 && !a.configs && !b.readings && !b.configs);
}

int main(void) {
    meter_selection();
    assert(meter_wait(1000,1000)==100 && meter_wait(1000,1099)==1);
    assert(!meter_wait(1000,1100) && !meter_wait(1000,5000) && !meter_wait(1000,999));
    // Unknown, missing, truncated, named or inconsistent scope never
    // reaches the measurement request, even on a single-meter machine.
#define BAD(field,value) do { Fixture f=ordinary(); f.field=(value); reject(f,false); } while (0)
    BAD(echo,true);
    BAD(scopeBytes,0);
    BAD(scopeBytes,4097);
    BAD(scope.size,16);
    BAD(scope.version,0);
    BAD(scope.kind,0);
    BAD(scope.value.hardware.count,1);
    BAD(scope.value.hardware.first,'X');
    BAD(reportBytes,0);
    BAD(report.version,2);
    BAD(report.kind,1);
    BAD(report.size,12);
    BAD(report.value.reported.flags,0);
    BAD(report.value.reported.flags,0x101);
    BAD(report.value.reported.flags,UINT32_MAX);
    BAD(report.value.reported.direction,1);
    BAD(report.value.reported.direction,2);
    BAD(report.value.reported.units,1);
    BAD(report.value.reported.period,0);
    BAD(report.value.reported.period,UINT32_MAX);
    BAD(report.value.reported.period,95001);
    BAD(report.value.reported.minimum,10001);
    BAD(configBytes,19);
    BAD(config.version,2);
    BAD(config.kind,1);
    BAD(config.size,0);
    BAD(config.average,0);
    BAD(config.average,499);
    BAD(config.average,10001);
    BAD(config.average,UINT32_MAX);
#undef BAD
    Fixture f=ordinary();
    f.report.value.reported.maximum=120000;
    f.config.average=95001;
    reject(f,false);
    f=ordinary(); f.scopeChanged=true; reject(f,true);
    f=ordinary(); f.measurementBytes=7; reject(f,true);
    f=ordinary(); f.measurement.version=2; reject(f,true);
    f=ordinary(); f.measurement.milliwatts=0; reject(f,true);
    f=ordinary(); f.measurement.milliwatts=UINT32_MAX; reject(f,true);
    f=ordinary(); f.measurement.milliwatts=250000001; reject(f,true);
    f=ordinary(); f.measurement.milliwatts=250000000;
    uint32_t ms;
    assert(sample(&f,NULL,&ms)==250000.0 && ms==1000);
    f=ordinary(); f.report.value.reported.maximum=95000;
    f.report.value.reported.period=f.config.average=95000;
    assert(sample(&f,NULL,&ms)==92.374 && ms==95000);
    puts("Windows whole-system power fixtures passed");
    return 0;
}
