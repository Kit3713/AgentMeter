#if defined(_WIN32) || defined(AM_AI_TCP_SYNTHETIC)
#include "AIConnections.h"
#include <stdbool.h>
#include <stddef.h>
#include <string.h>

// The caller has already selected local AI lifetimes. Keep the process
// handles open while reading the two OS tables. Only four booleans survive.
typedef struct {
    uint32_t pid;
    int slot;
    int flags;
    bool incomplete;
} AMWindowsTarget;

// Windows supplies both address families in network byte order. A mapped
// IPv4 peer has the same scope as its IPv4 representation.
static int connection_kind(const uint8_t *ip, bool ipv6, bool listening) {
    static const uint8_t zero[16] = {0};
    if (ipv6 && !memcmp(ip,zero,10) && ip[10]==255 && ip[11]==255) {
        ip+=12;
        ipv6=false;
    }
    if (!listening && !memcmp(ip,zero,ipv6 ? 16 : 4)) return 0;
    const bool local=ipv6 ? (!memcmp(ip,zero,15) && ip[15]==1) : ip[0]==127;
    if (listening) return local ? AM_AI_LISTEN_LOCAL : AM_AI_LISTEN_OTHER;
    return local ? AM_AI_TCP_LOCAL : AM_AI_TCP_OTHER;
}

static void observe(AMWindowsTarget *targets, int count, uint32_t owner,
                    const uint8_t *address, bool ipv6, bool listening) {
    int lo=0,hi=count;
    while (lo<hi) {
        int mid=lo+(hi-lo)/2;
        if (targets[mid].pid<owner) lo=mid+1;
        else hi=mid;
    }
    if (lo==count || targets[lo].pid!=owner) return;
    const int kind=connection_kind(address,ipv6,listening);
    targets[lo].flags|=kind;
    if (!kind) targets[lo].incomplete=true;
}

static void publish(AMAIConnection *row, const AMWindowsTarget *target,
                    bool sameLifetime, bool v4, bool v6) {
    row->flags=0;
    row->coverage=0;
    if (sameLifetime && (v4 || v6)) {
        row->flags=target->flags;
        row->coverage=v4 && v6 && !target->incomplete ? 1 : 2;
    }
}
#endif

#if defined(_WIN32) && !defined(AM_AI_TCP_SYNTHETIC)
#ifndef _WIN32_WINNT
#define _WIN32_WINNT 0x0A00
#endif
#define WIN32_LEAN_AND_MEAN
#include <winsock2.h>
#include <ws2tcpip.h>
#include <windows.h>
#include <iphlpapi.h>
#include <stdlib.h>
#include "ProcessOwner.h"

// https://learn.microsoft.com/windows/win32/api/iphlpapi/nf-iphlpapi-getextendedtcptable
// https://learn.microsoft.com/windows/win32/api/tcpmib/ns-tcpmib-mib_tcp6row_owner_pid
// https://learn.microsoft.com/windows/win32/api/tcpmib/ns-tcpmib-mib_tcprow_owner_pid
static bool snapshot(AMWindowsTarget *targets,int count,bool ipv6) {
    const DWORD family=ipv6 ? AF_INET6 : AF_INET;
    const size_t offset=ipv6 ? offsetof(MIB_TCP6TABLE_OWNER_PID,table) : offsetof(MIB_TCPTABLE_OWNER_PID,table);
    const size_t stride=ipv6 ? sizeof(MIB_TCP6ROW_OWNER_PID) : sizeof(MIB_TCPROW_OWNER_PID);
    const DWORD limit=2*1024*1024;
    DWORD bytes=0;
    if (GetExtendedTcpTable(NULL,&bytes,FALSE,family,TCP_TABLE_OWNER_PID_ALL,0)!=ERROR_INSUFFICIENT_BUFFER ||
        bytes<offset || bytes>limit) return false;
    // Leave room for table churn. A second growth beyond the bound is a
    // coverage gap. Never retry indefinitely or inspect a truncated table.
    const DWORD capacity=bytes>limit-4096 ? limit : bytes+4096;
    void *data=malloc(capacity);
    if (!data) return false;
    bytes=capacity;
    bool valid=false;
    if (GetExtendedTcpTable(data,&bytes,FALSE,family,TCP_TABLE_OWNER_PID_ALL,0)==NO_ERROR &&
        bytes>=offset && bytes<=capacity) {
        const MIB_TCP6TABLE_OWNER_PID *six=(const MIB_TCP6TABLE_OWNER_PID *)data;
        const MIB_TCPTABLE_OWNER_PID *four=(const MIB_TCPTABLE_OWNER_PID *)data;
        const DWORD n=ipv6 ? six->dwNumEntries : four->dwNumEntries;
        valid=n<=32768 && n<=(bytes-offset)/stride;
        for (DWORD i=0; valid && i<n; ++i) {
            const DWORD state=ipv6 ? six->table[i].dwState : four->table[i].dwState;
            if (state!=MIB_TCP_STATE_ESTAB && state!=MIB_TCP_STATE_LISTEN) continue;
            const bool listener=state==MIB_TCP_STATE_LISTEN;
            if (ipv6) {
                const MIB_TCP6ROW_OWNER_PID *r=&six->table[i];
                observe(targets,count,r->dwOwningPid,listener ? r->ucLocalAddr : r->ucRemoteAddr,true,listener);
            } else {
                const MIB_TCPROW_OWNER_PID *r=&four->table[i];
                const DWORD *ip=listener ? &r->dwLocalAddr : &r->dwRemoteAddr;
                observe(targets,count,r->dwOwningPid,(const uint8_t *)ip,false,listener);
            }
        }
    }
    SecureZeroMemory(data,capacity);
    free(data);
    return valid;
}

// The desktop sampler records the raw GetProcessTimes creation FILETIME.
// https://learn.microsoft.com/windows/win32/api/processthreadsapi/nf-processthreadsapi-getprocesstimes
static bool matches(HANDLE process,const AMProcessOwner *user,uint64_t born) {
    FILETIME start,end,kernel,cpu;
    return process && born && am_process_owned_by(process,user) &&
        GetProcessTimes(process,&start,&end,&kernel,&cpu) &&
        (((uint64_t)start.dwHighDateTime<<32)|start.dwLowDateTime)==born &&
        WaitForSingleObject(process,0)==WAIT_TIMEOUT;
}

void am_ai_connections(AMAIConnection *rows,int32_t count) {
    if (!rows || count<1 || count>AM_AI_TCP_LIMIT) return;
    for (int i=0;i<count;++i) rows[i].coverage=rows[i].flags=0;
    AMProcessOwner user;
    if (!am_process_owner(GetCurrentProcess(),&user)) return;
    AMWindowsTarget targets[AM_AI_TCP_LIMIT];
    HANDLE handles[AM_AI_TCP_LIMIT]={0};
    int n=0;
    for (int i=0;i<count;++i) {
        if (rows[i].pid<=0 || !rows[i].born) continue;
        bool repeated=false;
        for (int j=0;j<count;++j)
            if (i!=j && rows[i].pid==rows[j].pid) { repeated=true; break; }
        if (repeated) continue;
        const DWORD pid=(DWORD)rows[i].pid;
        HANDLE handle=OpenProcess(PROCESS_QUERY_LIMITED_INFORMATION|SYNCHRONIZE,FALSE,pid);
        if (!matches(handle,&user,rows[i].born)) {
            if (handle) CloseHandle(handle);
            continue;
        }
        handles[i]=handle;
        int index=n++;
        while (index>0 && targets[index-1].pid>pid) {
            targets[index]=targets[index-1];
            --index;
        }
        const AMWindowsTarget target={pid,i,0,false};
        targets[index]=target;
    }
    if (n) {
        const bool v4=snapshot(targets,n,false);
        const bool v6=snapshot(targets,n,true);
        for (int k=0;k<n;++k) {
            const int i=targets[k].slot;
            const bool valid=matches(handles[i],&user,rows[i].born);
            publish(&rows[i],&targets[k],valid,v4,v6);
            CloseHandle(handles[i]);
        }
    }
    SecureZeroMemory(&user,sizeof(user));
}
#endif
