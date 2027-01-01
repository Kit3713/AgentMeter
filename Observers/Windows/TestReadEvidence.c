/* No OS calls. The byte arrays model FileIo v2 64-bit metadata only. */
#include "ReadEvidence.h"
#include <assert.h>
#include <stdio.h>
#include <string.h>

enum { now=1800000000, pid=101, tid=202, maxRows=AM_ETW_BATCH_LIMIT };
static AMEtwWindow window;
static AMEtwRecord rows[maxRows];
static uint8_t data[maxRows][192];
static AMEtwReport report;

static void put(uint8_t *p,uint64_t value,unsigned width) {
    for (unsigned i=0;i<width;++i) { p[i]=(uint8_t)value; value>>=8; }
}
static void reset(void) {
    window=(AMEtwWindow){.authorized={pid,UINT64_C(133700000000000001)},.from=now,.until=now+60,
        .expires=now+60,.thread=tid,.epoch=5,.consent=1,.lifetimeVerified=1,.lossKnown=1,.synthetic=1};
    window.first=window.last=window.authorized;
}
static void op(unsigned code,uint64_t id,uint64_t file,const char *path) {
    unsigned i=window.attempted++;
    assert(i<maxRows);
    uint8_t *p=data[i];
    memset(p,0,sizeof data[i]);
    rows[i]=(AMEtwRecord){.epoch=5,.at=now+i/10,.sequence=i+1,.version=2,.pointerBytes=8,
        .headerPid=pid,.headerTid=tid,.opcode=(uint8_t)code,.data=p,
        .provider={0x39,0xdc,0xcb,0x90,0x3e,0x4a,0xd1,0x11,0x84,0xf4,0,0,0xf8,4,0x64,0xe3}};
    size_t offset=(code==67 || code==68) ? 8 : 0;
    put(p+offset,id,8);
    if (code==76) {
        rows[i].headerPid=4; rows[i].headerTid=0;
        put(p+8,file,8);
        rows[i].length=20;
        return;
    }
    put(p+offset+8,tid,8);
    put(p+offset+16,file,8);
    if (code==64) {
        rows[i].length=36+2*(strlen(path)+1);
        assert(rows[i].length<=sizeof data[i]);
        for (size_t j=0;path[j];++j) p[36+j*2]=(uint8_t)path[j];
    } else if (offset) {
        rows[i].length=48;
        put(p+40,16,4);
    } else rows[i].length=32;
}
static void readPair(uint64_t file) {
    op(67,0x102,file,NULL);
    op(76,0x102,3,NULL);
}
static void witness(const char *path,uint64_t file) {
    op(64,0x101,file,path);
    op(76,0x101,1,NULL);
    readPair(file);
}
static void sample(void) { reset(); witness("X:\\fixture\\.env",0x303); }

static void check(AMEtwCoverage coverage,unsigned reasons,size_t count) {
    am_reduce_windows_fixture(&window,rows,window.attempted,&report);
    assert(report.coverage==coverage && report.reasons==reasons && report.count==count);
    for (size_t i=0;i<count;++i) {
        assert(report.signals[i].pid==pid && report.signals[i].birth==window.authorized.birth);
        assert(report.signals[i].at>=now && report.signals[i].at<now+60);
        assert(!strcmp(report.signals[i].signal,"sshRead") ||
               !strcmp(report.signals[i].signal,"environmentRead"));
    }
    if (!count) {
        const uint8_t clean[sizeof report.signals]={0};
        assert(!memcmp(report.signals,clean,sizeof clean));
    }
}

int main(void) {
    reset(); check(AM_ETW_COMPLETE,0,0);
    sample(); check(AM_ETW_COMPLETE,0,1);
    assert(!strcmp(report.signals[0].signal,"environmentRead"));
    witness("\\Device\\HarddiskVolume4\\fixture\\.SSH\\example",0x404);
    readPair(0x303);
    rows[9].at=now+1;
    check(AM_ETW_COMPLETE,0,2);
    assert(!strcmp(report.signals[0].signal,"sshRead") && report.signals[1].at==now+1);
    /* A successful open, write, empty read or failed request is insufficient. */
    sample(); window.attempted=2; check(AM_ETW_COMPLETE,0,0);
    sample(); rows[2].opcode=68; check(AM_ETW_COMPLETE,0,0);
    sample(); put(data[3]+8,0,8); check(AM_ETW_COMPLETE,0,0);
    put(data[3]+16,UINT32_C(0xc0000022),4); check(AM_ETW_COMPLETE,0,0);
    reset(); witness("X:\\fixture\\.env.example",12);
    witness("X:\\fixture\\.ssh-old\\example",13); check(AM_ETW_COMPLETE,0,0);

    /* Retire before object reuse. Never use a cached name after a gap. */
    sample(); op(65,44,0x303,NULL); op(76,44,0,NULL);
    op(66,45,0x303,NULL); op(76,45,0,NULL);
    witness("X:\\fixture\\ordinary",0x303); check(AM_ETW_COMPLETE,0,1);
    witness("X:\\fixture\\.env",0x303); check(AM_ETW_PARTIAL,AM_ETW_UNVERIFIED,0);
    sample(); op(66,45,0x303,NULL); op(76,45,0,NULL);
    readPair(0x303); check(AM_ETW_PARTIAL,AM_ETW_UNVERIFIED,0);
    sample(); op(71,46,0x303,NULL); check(AM_ETW_UNAVAILABLE,AM_ETW_UNSUPPORTED,0);
    sample(); rows[0].version=3; check(AM_ETW_UNAVAILABLE,AM_ETW_UNSUPPORTED,0);
    sample(); rows[3].provider[1]^=1; check(AM_ETW_UNAVAILABLE,AM_ETW_UNSUPPORTED,0);
    sample(); rows[2].pointerBytes=4; check(AM_ETW_UNAVAILABLE,AM_ETW_UNSUPPORTED,0);

    sample(); window.synthetic=0; check(AM_ETW_UNAVAILABLE,AM_ETW_UNSUPPORTED,0);
    sample(); window.consent=0; check(AM_ETW_UNAVAILABLE,AM_ETW_DENIED,0);
    sample(); window.expires--; check(AM_ETW_UNAVAILABLE,AM_ETW_DENIED,0);
    sample(); window.last.birth++; check(AM_ETW_UNAVAILABLE,AM_ETW_UNVERIFIED,0);
    sample(); window.first.pid++; check(AM_ETW_UNAVAILABLE,AM_ETW_UNVERIFIED,0);
    sample(); window.lifetimeVerified=0; check(AM_ETW_UNAVAILABLE,AM_ETW_UNVERIFIED,0);
    sample(); window.lossKnown=0; check(AM_ETW_PARTIAL,AM_ETW_UNVERIFIED,0);
    sample(); window.eventsLost=1; check(AM_ETW_PARTIAL,AM_ETW_DROPPED,0);
    sample(); window.logBuffersLost=1; check(AM_ETW_PARTIAL,AM_ETW_DROPPED,0);
    sample(); window.realtimeBuffersLost=1; check(AM_ETW_PARTIAL,AM_ETW_DROPPED,0);
    sample(); rows[3].sequence=3; check(AM_ETW_PARTIAL,AM_ETW_DROPPED,0);
    sample(); am_reduce_windows_fixture(&window,rows,3,&report);
    assert(report.coverage==AM_ETW_PARTIAL && report.reasons==AM_ETW_DROPPED && report.count==0);
    sample(); window.attempted--; check(AM_ETW_PARTIAL,AM_ETW_UNVERIFIED,0);
    sample(); rows[2].headerPid++; check(AM_ETW_PARTIAL,AM_ETW_UNVERIFIED,0);
    sample(); rows[2].headerTid++; check(AM_ETW_PARTIAL,AM_ETW_UNVERIFIED,0);
    sample(); rows[3].epoch++; check(AM_ETW_PARTIAL,AM_ETW_UNVERIFIED,0);
    sample(); rows[3].at=window.until; check(AM_ETW_PARTIAL,AM_ETW_UNVERIFIED,0);
    sample(); data[0][24]=1; check(AM_ETW_PARTIAL,AM_ETW_UNVERIFIED,0);
    sample(); data[0][29]=4; check(AM_ETW_PARTIAL,AM_ETW_UNVERIFIED,0);
    sample(); rows[2].opcode=64; check(AM_ETW_PARTIAL,AM_ETW_UNVERIFIED,0);
    sample(); rows[3]=rows[2]; rows[3].sequence=4; check(AM_ETW_PARTIAL,AM_ETW_UNVERIFIED,0);
    sample(); data[2][16]++; check(AM_ETW_PARTIAL,AM_ETW_UNVERIFIED,0);
    sample(); data[3][0]++; check(AM_ETW_PARTIAL,AM_ETW_UNVERIFIED,0);
    sample(); data[3][8]=17; check(AM_ETW_PARTIAL,AM_ETW_UNVERIFIED,0);
    sample(); data[1][19]=0xc0; check(AM_ETW_PARTIAL,AM_ETW_UNVERIFIED,0);
    reset(); witness("X:\\fixture\\..\\.env",42); check(AM_ETW_PARTIAL,AM_ETW_UNVERIFIED,0);
    reset(); witness("X:\\fixture\\.env:stream",42); check(AM_ETW_PARTIAL,AM_ETW_UNVERIFIED,0);
    sample(); data[0][rows[0].length-2]=42; check(AM_ETW_PARTIAL,AM_ETW_UNVERIFIED,0);
    for (size_t i=0;i<4;++i) {
        sample();
        size_t original=rows[i].length;
        for (size_t length=0;length<original;++length) {
            rows[i].length=length;
            check(AM_ETW_PARTIAL,AM_ETW_UNVERIFIED,0);
        }
    }
    sample(); window.attempted=AM_ETW_BATCH_LIMIT+1; check(AM_ETW_PARTIAL,AM_ETW_LIMIT,0);
    reset();
    for (unsigned i=1;i<=AM_ETW_OPEN_LIMIT+1;++i) witness("X:\\fixture\\.env",i);
    check(AM_ETW_PARTIAL,AM_ETW_LIMIT,0);
    puts("PASS Windows synthetic FileIo coverage and categorical read evidence");
    return 0;
}
