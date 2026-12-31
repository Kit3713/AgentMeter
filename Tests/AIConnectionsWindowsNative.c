// Windows CI fixture for the real adapter. No arguments, app discovery,
// remote endpoints, client connections, accepted sockets or traffic.
// MSIX declaration fixtures live in Portable/WindowsAppPrivacyTests.swift.
#ifndef _WIN32_WINNT
#define _WIN32_WINNT 0x0A00
#endif
#define WIN32_LEAN_AND_MEAN
#include <winsock2.h>
#include <ws2tcpip.h>
#include <windows.h>
#include <stdbool.h>
#include <stdio.h>
#include <string.h>
#include "AIConnections.h"

enum { unavailable = -1, closed = 0, listening = AM_AI_LISTEN_LOCAL };

static bool check_self(int32_t pid,uint64_t born,int expected) {
    // Allow bounded kernel table propagation on a busy runner. Stale or
    // missing identities must be rejected immediately, even with a listener.
    for (unsigned attempt=0;attempt<8;++attempt) {
        if (attempt) Sleep(25);
        AMAIConnection records[3],original[3];
        memset(records,0x5a,sizeof(records));
        AMAIConnection *self=&records[1];
        self->pid=pid;
        self->parent=0;
        self->born=born;
        self->name[sizeof(self->name)-1]=0;
        self->flags=self->coverage=-1;
        memcpy(original,records,sizeof(records));
        am_ai_connections(self,1);

        // Only the two output integers may change. In particular the input
        // label cannot be repurposed for addresses, ports, users or paths.
        original[1].flags=self->flags;
        original[1].coverage=self->coverage;
        if (memcmp(original,records,sizeof(records))!=0) {
            fputs("Adapter modified data outside the evidence fields\n",stderr);
            return false;
        }
        if (expected==unavailable) {
            if (self->coverage==0 && self->flags==0) return true;
            fputs("An unverified process lifetime produced evidence\n",stderr);
            return false;
        }
        if (self->coverage<0 || self->coverage>2 ||
            (self->flags!=0 && self->flags!=AM_AI_LISTEN_LOCAL)) {
            fputs("Unexpected coverage or non-loopback evidence\n",stderr);
            return false;
        }
        // A missing address family can leave valid positive evidence under
        // partial coverage. A zero flag alone never establishes absence.
        if (self->coverage!=0 && self->flags==expected) return true;
    }
    fputs(expected==listening ? "Missing self listener\n" : "Close not reflected in snapshot\n",stderr);
    return false;
}

static bool ipv6_unavailable(int error) {
    return error==WSAEAFNOSUPPORT || error==WSAEPROTONOSUPPORT || error==WSAEADDRNOTAVAIL;
}

static bool exercise(int32_t pid,uint64_t born,int family) {
    const bool ipv6=family==AF_INET6;
    SOCKET listener=socket(family,SOCK_STREAM,IPPROTO_TCP);
    if (listener==INVALID_SOCKET) {
        if (!ipv6 || !ipv6_unavailable(WSAGetLastError())) return false;
        puts("IPv6 unavailable on this runner");
        return true;
    }

    // Port zero requests an ephemeral port. Neither bind address is a
    // wildcard. Nothing connects to this listener, even on the same host.
    int bound;
    if (ipv6) {
        const struct in6_addr loopback=IN6ADDR_LOOPBACK_INIT;
        struct sockaddr_in6 local={0};
        local.sin6_family=AF_INET6;
        local.sin6_addr=loopback;
        bound=bind(listener,(const struct sockaddr *)&local,sizeof(local));
    } else {
        struct sockaddr_in local={0};
        local.sin_family=AF_INET;
        local.sin_addr.s_addr=htonl(INADDR_LOOPBACK);
        bound=bind(listener,(const struct sockaddr *)&local,sizeof(local));
    }
    if (bound==SOCKET_ERROR) {
        const bool skip=ipv6 && ipv6_unavailable(WSAGetLastError());
        if (skip) puts("IPv6 loopback unavailable on this runner");
        return closesocket(listener)==0 && skip;
    }
    const bool ok=listen(listener,1)==0 &&
        check_self(pid,born,listening) &&
        check_self(pid,born-1,unavailable) &&
        check_self(pid,0,unavailable);
    return closesocket(listener)==0 && ok && check_self(pid,born,closed);
}

int main(void) {
    FILETIME start,end,kernel,user;
    const DWORD pid=GetCurrentProcessId();
    if (!pid || pid>INT32_MAX ||
        !GetProcessTimes(GetCurrentProcess(),&start,&end,&kernel,&user)) return 1;
    const uint64_t born=((uint64_t)start.dwHighDateTime<<32)|start.dwLowDateTime;
    if (born<=1) return 2;
    WSADATA data;
    if (WSAStartup(MAKEWORD(2,2),&data)!=0) return 3;
    int status=0;
    if (!exercise((int32_t)pid,born,AF_INET)) status=4;
    else if (!exercise((int32_t)pid,born,AF_INET6)) status=5;
    if (WSACleanup()!=0) return 6;
    if (status==4) fputs("Windows IPv4 self-only listener check failed\n",stderr);
    else if (status==5) fputs("Windows IPv6 self-only listener check failed\n",stderr);
    else puts("Windows self-only listener and lifetime checks passed");
    return status;
}
