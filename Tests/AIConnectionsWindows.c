// Portable reducer fixtures. No OS process, socket, or network table is opened.
#define AM_AI_TCP_SYNTHETIC 1
#include "../SharedCore/AIConnectionsWindows.c"
#include <assert.h>

int main(void) {
    const uint8_t loop4[4]={127,18,0,2};
    const uint8_t other4[4]={192,0,2,1};
    const uint8_t all[16]={0};
    const uint8_t loop6[16]={0,0,0,0,0,0,0,0,0,0,0,0,0,0,0,1};
    const uint8_t other6[16]={0x20,1,0x0d,0xb8};
    const uint8_t mappedLoop[16]={0,0,0,0,0,0,0,0,0,0,255,255,127,0,0,1};
    const uint8_t mappedOther[16]={0,0,0,0,0,0,0,0,0,0,255,255,192,0,2,1};
    const uint8_t mappedAll[16]={0,0,0,0,0,0,0,0,0,0,255,255};
    assert(connection_kind(loop4,false,false)==AM_AI_TCP_LOCAL);
    assert(connection_kind(loop6,true,false)==AM_AI_TCP_LOCAL);
    assert(connection_kind(mappedLoop,true,true)==AM_AI_LISTEN_LOCAL);
    assert(connection_kind(mappedOther,true,false)==AM_AI_TCP_OTHER);
    assert(connection_kind(other6,true,true)==AM_AI_LISTEN_OTHER);
    assert(connection_kind(all,false,true)==AM_AI_LISTEN_OTHER);
    assert(connection_kind(all,true,true)==AM_AI_LISTEN_OTHER);
    assert(connection_kind(mappedAll,true,true)==AM_AI_LISTEN_OTHER);
    assert(connection_kind(mappedAll,true,false)==0);

    AMWindowsTarget targets[3]={{10,2,0,false},{20,1,0,false},{30,0,0,false}};
    AMAIConnection row={0};
    observe(targets,3,19,other4,false,false);
    observe(targets,3,31,other6,true,false);
    observe(targets,3,20,loop4,false,false);
    observe(targets,3,20,mappedLoop,true,false);
    observe(targets,3,20,other6,true,false);
    observe(targets,3,20,loop6,true,true);
    observe(targets,3,20,all,false,true);
    assert(targets[0].flags==0 && targets[2].flags==0);
    publish(&row,&targets[1],true,true,true);
    assert(row.coverage==1 && row.flags==(AM_AI_TCP_LOCAL|AM_AI_TCP_OTHER|AM_AI_LISTEN_LOCAL|AM_AI_LISTEN_OTHER));
    publish(&row,&targets[1],false,true,true);
    assert(row.coverage==0 && row.flags==0);
    publish(&row,&targets[1],true,false,false);
    assert(row.coverage==0 && row.flags==0);
    publish(&row,&targets[0],true,false,true);
    assert(row.coverage==2 && row.flags==0);
    observe(targets,3,10,other4,false,false);
    publish(&row,&targets[0],true,true,false);
    assert(row.coverage==2 && row.flags==AM_AI_TCP_OTHER);
    observe(targets,3,10,all,true,false);
    publish(&row,&targets[0],true,true,true);
    assert(row.coverage==2 && row.flags==AM_AI_TCP_OTHER);
    publish(&row,&targets[2],true,true,true);
    assert(row.coverage==1 && row.flags==0);
    return 0;
}
