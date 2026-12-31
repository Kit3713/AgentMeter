// Synthetic DiskIo completion ledger. Uses the portable reducer only.
// No OS event session, hardware queries or filesystem workload.
#include "StorageDiskAudit.h"
#include <assert.h>
#include <stdio.h>

static void event(AMDiskAuditTracker *t, int tick, int thread, int key, int bytes) {
    am_disk_audit_event(t,(AMDiskAuditEvent){
        .tick=tick, .request=key, .thread=thread, .bytes=bytes,
        .opcode=bytes ? AM_DISK_WRITE : AM_DISK_WRITE_INIT
    });
}

int main(void) {
    enum { directLost=1, childLost=2, invalid=4, eventsLost=8, buffersLost=16, contradiction=32 };
    for (int mode=0; mode<64; ++mode) {
        AMDiskAuditTracker *t=am_disk_audit_begin(100,20000);
        assert(t && am_disk_audit_target(t,71,AM_DISK_DIRECT) && am_disk_audit_target(t,72,AM_DISK_CHILD));
        int64_t total=0, direct=0, child=0, other=0, unmatched=0;
        for (int i=0; i<2000; ++i) {
            // Reuse request IDs. Shift which writes face each ambiguity.
            const int tick=100+5*i, bytes=1+(i*8117)%32000;
            const int actor=71+i%3, key=100+i%11, kind=(i+mode*79)%17;
            if (kind!=0) event(t,tick,actor,key,0);
            if (kind==1) event(t,tick+1,actor,key,0);
            event(t,kind==3 ? tick : tick+2,kind==2 ? 0 : actor,key,bytes);
            // The expected ledger uses the known event class directly.
            // Missing, duplicated, masked and tied requests remain outside
            // the linkable subset, as does every unrelated issuer (73).
            total+=bytes;
            if (kind<4 || actor==73) {
                other+=bytes;
                if (kind==2 || (kind<4 && actor!=73)) ++unmatched;
            } else if (actor==71) direct+=bytes;
            else child+=bytes;
        }
        assert(total==direct+child+other);
        if (!(mode&directLost)) am_disk_audit_confirm_writer(t,71,0);
        if (!(mode&childLost)) am_disk_audit_confirm_writer(t,72,1);
        if (mode&invalid) am_disk_audit_invalid(t);
        AMDiskAuditQuality q={!!(mode&eventsLost),!!(mode&buffersLost),total-!!(mode&contradiction),5000,0};
        AMDiskAuditTotals sums;
        AMDiskAuditCount entries[2];
        am_disk_audit_finish_writers(t,q,&sums,entries,2);
        assert(total==sums.observedWriteBytes && sums.completedWrites==2000 && sums.unmatchedWrites==unmatched);
        if ((mode&(invalid|eventsLost|buffersLost|contradiction)) ||
            ((mode&directLost) && (mode&childLost))) {
            assert(sums.directWriteBytes<0 && sums.childWriteBytes<0 && !entries[0].bytes && !entries[1].bytes);
        } else {
            assert(sums.directWriteBytes==(mode&directLost ? 0 : direct));
            assert(sums.childWriteBytes==(mode&childLost ? 0 : child));
            assert(sums.directWriteBytes==entries[0].bytes && sums.childWriteBytes==entries[1].bytes);
            assert(total-entries[0].bytes-entries[1].bytes==
                   other+(mode&directLost ? direct : 0)+(mode&childLost ? child : 0));
        }
    }
    puts("PASS 64 ETW ledger scenarios, 128000 synthetic completions");
}
