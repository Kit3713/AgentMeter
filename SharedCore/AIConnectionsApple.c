#if defined(__APPLE__)
#include "AIConnections.h"
#include <sys/socket.h>
#include <netinet/in.h>
#include <sys/proc.h>
#include <libproc.h>
#include <string.h>
#include <time.h>
#include <unistd.h>

// Like the Mac resource collector, this is a best-effort libproc snapshot.
// Apple marks these SDK interfaces subject to change. A denied read or an
// unexpected record size never means the application had no connections.
// https://github.com/apple-oss-distributions/xnu/blob/main/bsd/kern/proc_info.c
// https://github.com/apple-oss-distributions/xnu/blob/main/bsd/kern/socket_info.c
enum { fd_limit = 2048, sockets_per_row = 256, total_socket_reads = 1024, budget_ns = 180000000 };

static int same_process(const AMAIConnection *row, uid_t uid) {
    const size_t length = strnlen(row->name, sizeof row->name);
    if (row->pid <= 0 || row->parent < 0 || !row->born || !length || length == sizeof row->name ||
        uid != getuid() || uid != geteuid()) return 0;
    struct proc_bsdinfo info = {0};
    if (proc_pidinfo(row->pid, PROC_PIDTBSDINFO, 0, &info, sizeof info) != sizeof info ||
        info.pbi_pid != (uint32_t)row->pid || info.pbi_ppid != (uint32_t)row->parent ||
        info.pbi_status == SZOMB || info.pbi_uid != uid || info.pbi_ruid != uid ||
        info.pbi_start_tvsec == 0 || info.pbi_start_tvsec != row->born / 1000000 ||
        info.pbi_start_tvusec != row->born % 1000000) return 0;
    const char *name = info.pbi_name[0] ? info.pbi_name : info.pbi_comm;
    const size_t size = info.pbi_name[0] ? sizeof info.pbi_name : sizeof info.pbi_comm;
    return strnlen(name, size) == length && !memcmp(name, row->name, length);
}

// The kernel reports bytes copied, so reserve one extra slot to detect
// truncation. Keep only socket descriptor numbers until the row is checked.
static int socket_list(int32_t pid, int32_t *sockets, int *partial) {
    struct proc_fdinfo list[fd_limit + 1];
    int bytes = proc_pidinfo(pid, PROC_PIDLISTFDS, 0, list, sizeof list);
    if (bytes <= 0 || (size_t)bytes > sizeof list || bytes % sizeof list[0]) return -1;
    int count = bytes / sizeof list[0], n = 0;
    if (count > fd_limit) {
        *partial = 1;
        count = fd_limit;
    }
    for (int i = 0; i < count; ++i) {
        if (list[i].proc_fdtype != PROX_FDTYPE_SOCKET) continue;
        if (n == sockets_per_row || list[i].proc_fd < 0) {
            *partial = 1;
            break;
        }
        sockets[n++] = list[i].proc_fd;
    }
    return n;
}

// An established socket describes a peer. A listening socket describes a
// local bind, possibly a wildcard. Neither implies traffic or reachability.
static int tcp_evidence(const struct socket_info *socket) {
    if ((socket->soi_family != AF_INET && socket->soi_family != AF_INET6) ||
        socket->soi_type != SOCK_STREAM) return 0;
    if (socket->soi_kind != SOCKINFO_TCP || socket->soi_protocol != IPPROTO_TCP) return -1;
    const struct tcp_sockinfo *tcp = &socket->soi_proto.pri_tcp;
    const int listening = tcp->tcpsi_state == TSI_S_LISTEN;
    if (!listening && tcp->tcpsi_state != TSI_S_ESTABLISHED)
        return tcp->tcpsi_state >= TSI_S_CLOSED && tcp->tcpsi_state <= TSI_S_TIME_WAIT ? 0 : -1;

    const struct in_sockinfo *ip = &tcp->tcpsi_ini;
    const int version = ip->insi_vflag & (INI_IPV4 | INI_IPV6);
    if (!version || (socket->soi_family == AF_INET && !(version & INI_IPV4))) return -1;
    const struct in6_addr *address = listening ? &ip->insi_laddr.ina_6 : &ip->insi_faddr.ina_6;
    int loopback;
    if (socket->soi_family == AF_INET || version == INI_IPV4 || IN6_IS_ADDR_V4MAPPED(address)) {
        // XNU stores IPv4 in the last four bytes, including for IPv4 peers
        // of a dual-stack socket. All of 127/8 is loopback.
        struct in_addr v4;
        memcpy(&v4, address->s6_addr + 12, sizeof v4);
        if (!listening && v4.s_addr == INADDR_ANY) return -1;
        loopback = (ntohl(v4.s_addr) >> 24) == IN_LOOPBACKNET;
    } else {
        if (!listening && IN6_IS_ADDR_UNSPECIFIED(address)) return -1;
        loopback = IN6_IS_ADDR_LOOPBACK(address);
    }
    if (listening) return loopback ? AM_AI_LISTEN_LOCAL : AM_AI_LISTEN_OTHER;
    return loopback ? AM_AI_TCP_LOCAL : AM_AI_TCP_OTHER;
}

void am_ai_connections(AMAIConnection *rows, int32_t count) {
    if (!rows || count <= 0 || count > AM_AI_TCP_LIMIT) return;
    const uint64_t start = clock_gettime_nsec_np(CLOCK_MONOTONIC);
    const uid_t uid = getuid();
    int remaining = total_socket_reads;
    for (int32_t i = 0; i < count; ++i) {
        AMAIConnection *row = &rows[i];
        row->flags = row->coverage = 0;
        if (!uid || !remaining || !start || clock_gettime_nsec_np(CLOCK_MONOTONIC) - start >= budget_ns ||
            !same_process(row, uid)) continue;
        int32_t before[sockets_per_row], after[sockets_per_row];
        unsigned char evidence[sockets_per_row] = {0};
        int partial = 0;
        int n = socket_list(row->pid, before, &partial);
        if (n < 0) continue;
        for (int j = 0; j < n; ++j) {
            if (!remaining || clock_gettime_nsec_np(CLOCK_MONOTONIC) - start >= budget_ns) {
                partial = 1;
                break;
            }
            --remaining;
            struct socket_fdinfo info = {0};
            if (proc_pidfdinfo(row->pid, before[j], PROC_PIDFDSOCKETINFO, &info, sizeof info) != sizeof info) {
                partial = 1;
                continue;
            }
            const int value = tcp_evidence(&info.psi);
            if (value < 0) partial = 1;
            else evidence[j] = (unsigned char)value;
        }
        const int m = socket_list(row->pid, after, &partial);
        if (m < 0 || !same_process(row, uid)) continue;
        // Descriptor churn is partial. Discard any positive whose descriptor
        // is already gone, even if the process lifetime still matches.
        const int changed = m != n || memcmp(before, after, (size_t)n * sizeof before[0]);
        if (changed) partial = 1;
        for (int j = 0; j < n; ++j) {
            if (!evidence[j]) continue;
            if (changed) {
                int k = 0;
                while (k < m && after[k] != before[j]) ++k;
                if (k == m) continue;
            }
            row->flags |= evidence[j];
        }
        row->coverage = partial ? 2 : 1;
    }
}
#endif
