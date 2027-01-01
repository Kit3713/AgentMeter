#include "ReadEvidence.h"
#include <string.h>

/* https://learn.microsoft.com/windows/win32/etw/fileio */
static const uint8_t fileIo[16] = {
    0x39,0xdc,0xcb,0x90,0x3e,0x4a,0xd1,0x11,0x84,0xf4,0,0,0xf8,4,0x64,0xe3
};
enum { create = 64, cleanup = 65, closeFile = 66, readFile = 67, writeFile = 68, end = 76 };
enum { invalid = -1, ordinary, ssh, environment };

static uint32_t u32(const uint8_t *p) {
    return (uint32_t)p[0] | ((uint32_t)p[1]<<8) | ((uint32_t)p[2]<<16) | ((uint32_t)p[3]<<24);
}
static uint64_t u64(const uint8_t *p) {
    return u32(p) | ((uint64_t)u32(p+4)<<32);
}
static unsigned unit(const uint8_t *p, size_t at) {
    return p[at*2] | ((unsigned)p[at*2+1]<<8);
}
static int component(const uint8_t *p, size_t n, const char *ascii) {
    if (n != strlen(ascii)) return 0;
    for (size_t i=0; i<n; ++i) {
        unsigned c=unit(p,i);
        if (c>='A' && c<='Z') c+='a'-'A';
        if (c!=(unsigned)ascii[i]) return 0;
    }
    return 1;
}

/* Consume only the bounded UTF-16LE OpenPath field. Never retain a name.
 * Limit the prototype to drive-rooted or NT local-volume paths. */
static int category(const uint8_t *p, size_t bytes) {
    if (bytes<10 || bytes>2048 || bytes%2 || unit(p,bytes/2-1)!=0) return invalid;
    const size_t n=bytes/2-1;
    unsigned drive=unit(p,0);
    size_t start=0;
    if (((drive>='A' && drive<='Z') || (drive>='a' && drive<='z')) &&
        unit(p,1)==':' && unit(p,2)=='\\') start=3;
    else {
        const char prefix[]="\\device\\harddiskvolume";
        const size_t len=sizeof(prefix)-1;
        if (n<=len || !component(p,len,prefix)) return invalid;
        start=len;
        while (start<n && unit(p,start)>='0' && unit(p,start)<='9') ++start;
        if (start==len || start>=n || unit(p,start)!='\\') return invalid;
        ++start;
    }
    int sshParent=0;
    for (size_t i=start; i<=n; ++i) {
        unsigned c=unit(p,i);
        if (i!=n && c!='\\') {
            if (c<32 || c==':' || c=='/' || c=='*' || c=='?' || c=='"' ||
                c=='<' || c=='>' || c=='|') return invalid;
            continue;
        }
        if (i==start || unit(p,i-1)=='.' || unit(p,i-1)==' ') return invalid;
        if (i==n) {
            if (sshParent) return ssh;
            return component(p+2*start,i-start,".env") ? environment : ordinary;
        }
        sshParent=component(p+2*start,i-start,".ssh");
        start=i+1;
    }
    return invalid;
}

typedef struct { uint64_t object; int kind; } File;
typedef struct {
    uint64_t irp;
    unsigned operation;
    uint32_t asked;
    File *file;
} Pending;

static void remember(AMEtwReport *out,AMEtwTree tree,int64_t at,int kind) {
    const char *name=kind==ssh ? "sshRead" : "environmentRead";
    for (size_t i=0; i<out->count; ++i) {
        if (strcmp(out->signals[i].signal,name)) continue;
        --out->count;
        out->signals[i]=out->signals[out->count];
        break;
    }
    AMEtwReadSignal *s=&out->signals[out->count++];
    memset(s,0,sizeof *s);
    s->at=at;
    s->pid=tree.pid;
    s->birth=tree.birth;
    memcpy(s->signal,name,strlen(name)+1);
}

/* One verified issuing thread, serialized operations only. Completion can
 * occur in a different context. Match the IRP, never the completing PID. */
static unsigned reduce(const AMEtwWindow *w,const AMEtwRecord *events,size_t n,AMEtwReport *out) {
    File files[AM_ETW_OPEN_LIMIT]={{0}};
    Pending pending={0};
    int64_t previous=w->from;
    for (size_t i=0; i<n; ++i) {
        const AMEtwRecord *e=&events[i];
        if (e->epoch!=w->epoch || e->at<previous || e->at>=w->until) return AM_ETW_UNVERIFIED;
        if (e->sequence!=i+1) return AM_ETW_DROPPED;
        if (memcmp(e->provider,fileIo,16) || e->version!=2 || e->pointerBytes!=8)
            return AM_ETW_UNSUPPORTED;
        previous=e->at;
        const uint8_t *p=e->data;
        if (!p) return AM_ETW_UNVERIFIED;
        if (e->opcode==end) {
            /* FileIo_OpEnd: IRP, pointer-sized ExtraInfo, NTSTATUS. */
            if (e->length!=20 || !pending.irp || pending.irp!=u64(p)) return AM_ETW_UNVERIFIED;
            uint64_t actual=u64(p+8);
            uint32_t status=u32(p+16);
            File *f=pending.file;
            if (status!=0 && (status>>30)!=3) return AM_ETW_UNVERIFIED;
            if (pending.operation==create && status!=0) f->object=0;
            if (pending.operation==readFile) {
                if (actual>pending.asked || (status!=0 && actual!=0)) return AM_ETW_UNVERIFIED;
                if (!status && actual && f->kind!=ordinary) remember(out,w->authorized,e->at,f->kind);
            }
            pending.irp=0;
            continue;
        }
        if (pending.irp || e->headerPid!=(uint32_t)w->authorized.pid || e->headerTid!=w->thread)
            return AM_ETW_UNVERIFIED;
        /* FileIo_ReadWrite prefixes the three pointer-sized fields with
         * a 64-bit offset. Create and SimpleOp start with the IRP. */
        switch (e->opcode) {
            case readFile: case writeFile:
                if (e->length!=48) return AM_ETW_UNVERIFIED;
                pending.asked=u32(p+40);
                p+=8;
                break;
            case create:
                if (e->length<38) return AM_ETW_UNVERIFIED;
                /* Explicit directory or reparse-point opens do not establish
                 * a regular file read, even for a matching final component. */
                if ((u32(p+24)&0x00200001u) || (u32(p+28)&0x410u)) return AM_ETW_UNVERIFIED;
                break;
            case cleanup: case closeFile:
                if (e->length!=32) return AM_ETW_UNVERIFIED;
                break;
            default: return AM_ETW_UNSUPPORTED; /* includes name changes */
        }
        const uint64_t irp=u64(p),thread=u64(p+8),object=u64(p+16);
        if (!irp || !object || thread!=w->thread) return AM_ETW_UNVERIFIED;
        File *file=NULL,*freeSlot=NULL;
        for (size_t j=0; j<AM_ETW_OPEN_LIMIT; ++j) {
            if (files[j].object==object) file=&files[j];
            if (!files[j].object) freeSlot=&files[j];
        }
        if (e->opcode==create) {
            if (file) return AM_ETW_UNVERIFIED;
            if (!freeSlot) return AM_ETW_LIMIT;
            file=freeSlot;
            file->kind=category(p+36,e->length-36);
            if (file->kind==invalid) return AM_ETW_UNVERIFIED;
            file->object=object;
        } else if (e->opcode==cleanup || e->opcode==closeFile) {
            if (file) file->object=0;
        } else if (!file) return AM_ETW_UNVERIFIED;
        pending.irp=irp;
        pending.operation=e->opcode;
        pending.file=file;
    }
    return pending.irp ? AM_ETW_UNVERIFIED : 0;
}

static int same(AMEtwTree a, AMEtwTree b) {
    return a.pid>0 && a.birth && a.pid==b.pid && a.birth==b.birth;
}

void am_reduce_windows_fixture(const AMEtwWindow *w,const AMEtwRecord *records,
                               size_t count,AMEtwReport *out) {
    if (!out) return;
    memset(out,0,sizeof *out);
    if (!w || w->synthetic!=1) { out->reasons=AM_ETW_UNSUPPORTED; return; }
    if (w->consent!=1 || w->expires<w->until) { out->reasons=AM_ETW_DENIED; return; }
    if (w->lifetimeVerified!=1 || !same(w->authorized,w->first) || !same(w->first,w->last) ||
        !w->thread || !w->epoch || w->from<1 || w->until<=w->from || w->until-w->from>60 ||
        (count && !records)) { out->reasons=AM_ETW_UNVERIFIED; return; }
    out->coverage=AM_ETW_PARTIAL;
    if (w->lossKnown!=1) out->reasons|=AM_ETW_UNVERIFIED;
    if (w->eventsLost || w->realtimeBuffersLost || w->logBuffersLost || w->attempted!=count)
        out->reasons|=AM_ETW_DROPPED;
    if (count>AM_ETW_BATCH_LIMIT) out->reasons|=AM_ETW_LIMIT;
    if (!out->reasons) out->reasons=reduce(w,records,count,out);
    if (!out->reasons) out->coverage=AM_ETW_COMPLETE;
    else {
        /* A gap may hide pointer reuse. Do not publish provisional links. */
        memset(out->signals,0,sizeof out->signals);
        out->count=0;
        if (out->reasons & AM_ETW_UNSUPPORTED) out->coverage=AM_ETW_UNAVAILABLE;
    }
}
