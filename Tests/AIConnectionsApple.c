// clang -std=c11 -Wall -Wextra -Werror -ISharedCore/include Tests/AIConnectionsApple.c -o "$scratch/check"
// The only real process queried is this executable. Only loopback sockets
// are opened. Wildcards, other addresses and failures are synthetic.
#if defined(__APPLE__)
#include "AIConnections.h"
#include <sys/socket.h>
#include <netinet/in.h>
#include <libproc.h>
#include <stdio.h>
#include <stdlib.h>
#include <string.h>
#include <unistd.h>

#define CHECK(condition) do { if (!(condition)) { \
    fprintf(stderr, "AIConnectionsApple check failed on line %d\n", __LINE__); exit(1); \
} } while (0)

enum { real_self, denied, replaced, gone, lost_list, churn, clipped, many, lost_socket };
static int fixture, lists, lifetimes, reads;
static struct proc_bsdinfo identity;

static int process_stub(int pid, int flavor, uint64_t arg, void *data, int size);
static int socket_stub(int pid, int fd, int flavor, void *data, int size);
#define proc_pidinfo process_stub
#define proc_pidfdinfo socket_stub
#include "../SharedCore/AIConnectionsApple.c"
#undef proc_pidinfo
#undef proc_pidfdinfo

static void classify(void) {
    struct socket_info s = {
        .soi_family = AF_INET, .soi_type = SOCK_STREAM,
        .soi_protocol = IPPROTO_TCP, .soi_kind = SOCKINFO_TCP
    };
    struct tcp_sockinfo *tcp = &s.soi_proto.pri_tcp;
    struct in_sockinfo *ip = &tcp->tcpsi_ini;
    ip->insi_vflag = INI_IPV4;
    tcp->tcpsi_state = TSI_S_LISTEN;
    CHECK(tcp_evidence(&s) == AM_AI_LISTEN_OTHER);
    ip->insi_laddr.ina_46.i46a_addr4.s_addr = htonl(0x7f00002a);
    CHECK(tcp_evidence(&s) == AM_AI_LISTEN_LOCAL);
    tcp->tcpsi_state = TSI_S_ESTABLISHED;
    CHECK(tcp_evidence(&s) < 0);
    ip->insi_faddr.ina_46.i46a_addr4.s_addr = htonl(0xc0000201);
    CHECK(tcp_evidence(&s) == AM_AI_TCP_OTHER);
    ip->insi_faddr.ina_46.i46a_addr4.s_addr = htonl(0x7f010203);
    CHECK(tcp_evidence(&s) == AM_AI_TCP_LOCAL);
    s.soi_family = AF_INET6;
    CHECK(tcp_evidence(&s) == AM_AI_TCP_LOCAL);
    ip->insi_vflag = INI_IPV6;
    ip->insi_faddr.ina_6.s6_addr[10] = ip->insi_faddr.ina_6.s6_addr[11] = 0xff;
    CHECK(tcp_evidence(&s) == AM_AI_TCP_LOCAL);
    ip->insi_faddr.ina_6.s6_addr[12] = 192;
    CHECK(tcp_evidence(&s) == AM_AI_TCP_OTHER);
    ip->insi_faddr.ina_6 = in6addr_loopback;
    CHECK(tcp_evidence(&s) == AM_AI_TCP_LOCAL);
    tcp->tcpsi_state = TSI_S_LISTEN;
    ip->insi_laddr.ina_6 = in6addr_any;
    ip->insi_vflag = INI_IPV4 | INI_IPV6;
    CHECK(tcp_evidence(&s) == AM_AI_LISTEN_OTHER);
    ip->insi_laddr.ina_6 = in6addr_loopback;
    CHECK(tcp_evidence(&s) == AM_AI_LISTEN_LOCAL);
    tcp->tcpsi_state = TSI_S_SYN_SENT;
    CHECK(tcp_evidence(&s) == 0);
    s.soi_type = SOCK_DGRAM;
    s.soi_protocol = IPPROTO_UDP;
    CHECK(tcp_evidence(&s) == 0);
}

static int process_stub(int pid, int flavor, uint64_t arg, void *data, int size) {
    CHECK(pid == getpid());
    if (fixture == real_self) return proc_pidinfo(pid, flavor, arg, data, size);
    if (flavor == PROC_PIDTBSDINFO) {
        CHECK(size == sizeof identity);
        struct proc_bsdinfo sample = identity;
        if (fixture == replaced && lifetimes++) sample.pbi_start_tvusec++;
        memcpy(data, &sample, sizeof sample);
        return sizeof sample;
    }
    CHECK(flavor == PROC_PIDLISTFDS);
    if (fixture == denied || (fixture == lost_list && lists++)) return 0;
    struct proc_fdinfo *table = data;
    int n = fixture == clipped ? fd_limit + 1 : fixture == many ? sockets_per_row + 1 : 2;
    CHECK(n * (int)sizeof *table <= size);
    for (int i = 0; i < n; ++i) {
        table[i].proc_fdtype = i >= 2 && fixture == clipped ? PROX_FDTYPE_VNODE : PROX_FDTYPE_SOCKET;
        table[i].proc_fd = i;
    }
    if (fixture == churn && lists++) table[1].proc_fd = 3;
    if (fixture == gone && lists++) {
        table[0].proc_fd = 4;
        table[1].proc_fd = 5;
    }
    return n * sizeof *table;
}

static int socket_stub(int pid, int fd, int flavor, void *data, int size) {
    CHECK(pid == getpid() && flavor == PROC_PIDFDSOCKETINFO);
    if (fixture == real_self) return proc_pidfdinfo(pid, fd, flavor, data, size);
    CHECK(size == sizeof(struct socket_fdinfo));
    reads++;
    if (fixture == lost_socket && fd == 1) return 0;
    struct socket_info *s = &((struct socket_fdinfo *)data)->psi;
    s->soi_type = SOCK_STREAM;
    s->soi_protocol = IPPROTO_TCP;
    s->soi_family = AF_INET;
    s->soi_kind = SOCKINFO_TCP;
    s->soi_proto.pri_tcp.tcpsi_state = TSI_S_LISTEN;
    s->soi_proto.pri_tcp.tcpsi_ini.insi_vflag = INI_IPV4;
    return size;
}

static void check_row(AMAIConnection row, int flags, int coverage) {
    row.flags = row.coverage = -1;
    am_ai_connections(&row, 1);
    CHECK(row.flags == flags && row.coverage == coverage);
}

static void bound_checks(AMAIConnection row) {
    fixture = denied;
    check_row(row, 0, 0);
    fixture = replaced;
    check_row(row, 0, 0);
    fixture = gone;
    check_row(row, 0, 2);
    fixture = lost_list;
    lists = 0;
    check_row(row, 0, 0);
    lists = 0;
    for (fixture = churn; fixture <= lost_socket; ++fixture) check_row(row, AM_AI_LISTEN_OTHER, 2);
    fixture = many;
    reads = 0;
    AMAIConnection rows[AM_AI_TCP_LIMIT];
    for (int i = 0; i < AM_AI_TCP_LIMIT; ++i) rows[i] = row;
    am_ai_connections(rows, AM_AI_TCP_LIMIT);
    CHECK(reads == total_socket_reads && rows[0].coverage == 2 &&
          rows[AM_AI_TCP_LIMIT-1].coverage == 0 && rows[AM_AI_TCP_LIMIT-1].flags == 0);
    fixture = real_self;
}

static void loopback(AMAIConnection row, int family) {
    int local = socket(family, SOCK_STREAM, IPPROTO_TCP);
    CHECK(local >= 0);
    union { struct sockaddr sa; struct sockaddr_in v4; struct sockaddr_in6 v6; } address = {0};
    socklen_t size;
    if (family == AF_INET) {
        address.v4.sin_family = AF_INET;
        address.v4.sin_addr.s_addr = htonl(INADDR_LOOPBACK);
        address.v4.sin_len = sizeof address.v4;
        size = sizeof address.v4;
    } else {
        address.v6.sin6_family = AF_INET6;
        address.v6.sin6_addr = in6addr_loopback;
        address.v6.sin6_len = sizeof address.v6;
        size = sizeof address.v6;
    }
    CHECK(bind(local, &address.sa, size) == 0 && getsockname(local, &address.sa, &size) == 0);
    CHECK(family == AF_INET ? address.v4.sin_addr.s_addr == htonl(INADDR_LOOPBACK) :
          IN6_IS_ADDR_LOOPBACK(&address.v6.sin6_addr));
    CHECK(listen(local, 1) == 0);
    check_row(row, AM_AI_LISTEN_LOCAL, 1);
    int peer = socket(family, SOCK_STREAM, IPPROTO_TCP);
    CHECK(peer >= 0 && connect(peer, &address.sa, size) == 0);
    int accepted = accept(local, NULL, NULL);
    CHECK(accepted >= 0);
    check_row(row, AM_AI_LISTEN_LOCAL | AM_AI_TCP_LOCAL, 1);
    close(accepted);
    close(peer);
    close(local);
    check_row(row, 0, 1);
}

int main(void) {
    classify();
    CHECK(getuid() && getuid() == geteuid());
    CHECK(proc_pidinfo(getpid(), PROC_PIDTBSDINFO, 0, &identity, sizeof identity) == sizeof identity);
    AMAIConnection row = {.pid=getpid(), .parent=getppid(),
        .born=identity.pbi_start_tvsec*1000000 + identity.pbi_start_tvusec};
    strlcpy(row.name, identity.pbi_name[0] ? identity.pbi_name : identity.pbi_comm, sizeof row.name);
    am_ai_connections(NULL, 1);
    am_ai_connections(&row, AM_AI_TCP_LIMIT+1);
    check_row(row, 0, 1);
    AMAIConnection wrong = row;
    wrong.born++;
    check_row(wrong, 0, 0);
    wrong = row;
    wrong.parent++;
    check_row(wrong, 0, 0);
    wrong = row;
    memset(wrong.name, 'x', sizeof wrong.name);
    check_row(wrong, 0, 0);
    bound_checks(row);
    loopback(row, AF_INET);
    loopback(row, AF_INET6);
    puts("PASS • self-only IPv4/IPv6 loopback, synthetic classifications, scope and read bounds");
    return 0;
}
#endif
