#if defined(__linux__) && !defined(_GNU_SOURCE)
#define _GNU_SOURCE
#endif
#include "AIConnections.h"

#if defined(__linux__) || defined(AM_AI_CONNECTIONS_FIXTURE)
#include "LinuxStorageIO.h"
#include <dirent.h>
#include <errno.h>
#include <fcntl.h>
#include <stdio.h>
#include <stdlib.h>
#include <string.h>
#include <sys/stat.h>
#include <time.h>
#include <unistd.h>

#ifdef AM_AI_CONNECTIONS_FIXTURE
#define PROC_ROOT "proc"
#else
#include <linux/magic.h>
#include <sys/vfs.h>
#define PROC_ROOT "/proc"
#endif
#define READ_ONLY (O_RDONLY | O_CLOEXEC | O_NOFOLLOW | O_NONBLOCK)

enum { PER_PROCESS = 4096, MAX_FDS = 16384, MAX_LINES = 8192, MAX_LINE = 512 };
enum { SEEN = 16, UNVERIFIED = 32 };

typedef struct {
    int dir, coverage;
    size_t offset, count;
} Owner;

// One allocation for a single explicit check. Only selected socket inode
// numbers enter the lookup. No table contents survive a line or a call.
typedef struct {
    uint64_t initial[MAX_FDS], sorted[MAX_FDS], final[PER_PROCESS];
    unsigned char states[MAX_FDS];
    size_t count;
} Sockets;

static int64_t milliseconds(void) {
    struct timespec t;
    if (clock_gettime(CLOCK_MONOTONIC,&t) || t.tv_sec < 0 || t.tv_sec > INT64_MAX/1000-2)
        return INT64_MAX;
    return (int64_t)t.tv_sec*1000 + t.tv_nsec/1000000;
}

static int compare_id(const void *a, const void *b) {
    uint64_t left = *(const uint64_t *)a, right = *(const uint64_t *)b;
    return (left > right) - (left < right);
}

static unsigned char *find_socket(Sockets *s, uint64_t id) {
    size_t low = 0, high = s->count;
    while (low < high) {
        size_t mid = low + (high-low)/2;
        if (s->sorted[mid] < id) low = mid+1;
        else high = mid;
    }
    return low < s->count && s->sorted[low] == id ? s->states+low : NULL;
}

static int decimal(const char *text, char suffix, uint64_t *value) {
    if (*text < '0' || *text > '9') return 0;
    uint64_t n = 0;
    do {
        unsigned digit = (unsigned)(*text++-'0');
        if (n > (UINT64_MAX-digit)/10) return 0;
        n = n*10+digit;
    } while (*text >= '0' && *text <= '9');
    if (*text != suffix || (suffix && text[1])) return 0;
    *value = n;
    return 1;
}

static int hex(const char *s, int digits, uint32_t *value) {
    uint32_t n = 0;
    for (int i = 0; i < digits; ++i) {
        int c = s[i];
        if (c >= '0' && c <= '9') c -= '0';
        else if (c >= 'A' && c <= 'F') c -= 'A'-10;
        else if (c >= 'a' && c <= 'f') c -= 'a'-10;
        else return 0;
        n = (n<<4) | (unsigned)c;
    }
    *value = n;
    return 1;
}

// procfs prints each network-order word as a native unsigned integer.
// Restore bytes one word at a time for both little- and big-endian hosts.
// https://docs.kernel.org/networking/proc_net_tcp.html
static int endpoint(const char *text, int words, int *scope) {
    unsigned char bytes[16] = {0};
    uint32_t part;
    if ((words!=1 && words!=4) || strlen(text)!=(size_t)words*8+5 ||
        text[words*8]!=':' || !hex(text+words*8+1,4,&part)) return 0;
    for (int i = 0; i < words; ++i) {
        if (!hex(text+i*8,8,&part)) return 0;
        memcpy(bytes+i*4,&part,4);
    }
    static const unsigned char zero[16] = {0}, local[16] = {[15]=1}, mapped[12] = {[10]=255,[11]=255};
    // An unspecified address is valid for a listener, never a verified peer.
    if (words==1 || !memcmp(bytes,mapped,sizeof mapped)) {
        const unsigned char *v4 = words==1 ? bytes : bytes+12;
        *scope = !memcmp(v4,zero,4) ? -1 : v4[0]==127;
    } else *scope = !memcmp(bytes,zero,sizeof zero) ? -1 : !memcmp(bytes,local,sizeof local);
    return 1;
}

static int header(char *line) {
    static const char *const titles[] = {"sl","local_address","rem_address","st","tx_queue","rx_queue",
                                         "tr","tm->when","retrnsmt","uid","timeout","inode"};
    char *save = NULL;
    for (size_t i = 0; i < sizeof titles/sizeof titles[0]; ++i) {
        char *cell = strtok_r(i ? NULL : line," \t\n",&save);
        if (!cell || (strcmp(cell,titles[i]) && (i!=2 || strcmp(cell,"remote_address")))) return 0;
    }
    return 1;
}

static int observe(Sockets *s, char *line, int words) {
    char *save = NULL, *fields[10];
    for (int i = 0; i < 10; ++i) {
        fields[i] = strtok_r(i ? NULL : line," \t\n",&save);
        if (!fields[i]) return 0;
    }
    uint64_t inode, uid, slot;
    if (!decimal(fields[9],0,&inode)) return 0;
    unsigned char *state = inode ? find_socket(s,inode) : NULL;
    if (!state) return 1; // Never decode other processes' endpoints.
    uint32_t kind;
    int local, peer;
    if (*state || !decimal(fields[0],':',&slot) || !decimal(fields[7],0,&uid) || uid!=geteuid() ||
        !endpoint(fields[1],words,&local) || !endpoint(fields[2],words,&peer) ||
        strlen(fields[3])!=2 || !hex(fields[3],2,&kind) || kind<1 || kind>13 || (kind==1 && peer<0)) {
        *state = UNVERIFIED;
        return 1;
    }
    // TCP_ESTABLISHED uses the remote endpoint. TCP_LISTEN uses the local
    // binding. Any wildcard is outside the loopback-only classification.
    *state = SEEN;
    if (kind==1) *state |= peer ? AM_AI_TCP_LOCAL : AM_AI_TCP_OTHER;
    if (kind==10) *state |= local>0 ? AM_AI_LISTEN_LOCAL : AM_AI_LISTEN_OTHER;
    return 1;
}

static int table(int root, Sockets *s, int words, int64_t until) {
    if (milliseconds()>=until) return 0;
    int file = openat(root,words==1 ? "self/net/tcp" : "self/net/tcp6",READ_ONLY);
    if (file<0) return 0;
    struct stat info;
    FILE *stream = !fstat(file,&info) && S_ISREG(info.st_mode) ? fdopen(file,"r") : NULL;
    if (!stream) { close(file); return 0; }
    char line[MAX_LINE];
    int coverage = 0;
    if (fgets(line,sizeof line,stream) && strchr(line,'\n') && header(line)) {
        coverage = 1;
        for (int n = 0; ; ++n) {
            if (milliseconds()>=until) { coverage=2; break; }
            if (!fgets(line,sizeof line,stream)) {
                if (ferror(stream) || !feof(stream)) coverage=2;
                break;
            }
            if (n>=MAX_LINES || !strchr(line,'\n')) { coverage=2; break; }
            if (!observe(s,line,words)) coverage=2;
        }
    }
    fclose(stream);
    return coverage;
}

static int same_namespace(int fd,const char *name,const struct stat *net) {
    struct stat ns;
    return !fstatat(fd,name,&ns,0) && ns.st_dev==net->st_dev && ns.st_ino==net->st_ino;
}

static int current(int fd, const AMAIConnection *row, const struct stat *net) {
    struct stat info;
    return !fstat(fd,&info) && info.st_uid==geteuid() && same_namespace(fd,"ns/net",net) &&
           am_linux_io_birth_at(fd,row->pid,row->parent,row->name)==row->born;
}

// Never follow an application descriptor. Inspect only the kernel's
// socket:[inode] marker, discarding every other link without opening it.
static int collect(int proc, uint64_t *ids, size_t *count, int *budget, int64_t until) {
    *count=0;
    int fd = openat(proc,"fd",READ_ONLY | O_DIRECTORY);
    if (fd<0) return 0;
    DIR *folder = fdopendir(fd);
    if (!folder) { close(fd); return 0; }
    int coverage=1, visited=0;
    for (;;) {
        if (milliseconds()>=until) { coverage=2; break; }
        errno=0;
        struct dirent *entry = readdir(folder);
        if (!entry) { if (errno) coverage=2; break; }
        const char *key = entry->d_name;
        if (!strcmp(key,".") || !strcmp(key,"..")) continue;
        if (*budget<=0 || ++visited>PER_PROCESS) { coverage=2; break; }
        --*budget;
        uint64_t id;
        if (!decimal(key,0,&id) || id>INT32_MAX) { coverage=2; continue; }
        char link[32];
        ssize_t n = readlinkat(fd,key,link,sizeof link-1);
        if (n<=0) { coverage=2; continue; }
        link[n]=0;
        if (strncmp(link,"socket:",7)) continue;
        if ((size_t)n==sizeof link-1 || link[7]!='[' || !decimal(link+8,']',&id) || !id) {
            coverage=2;
            continue;
        }
        ids[(*count)++]=id;
    }
    closedir(folder);
    qsort(ids,*count,sizeof *ids,compare_id);
    return coverage;
}

void am_ai_connections(AMAIConnection *rows, int32_t count) {
    if (!rows || count<1 || count>AM_AI_TCP_LIMIT) return;
    for (int i=0;i<count;++i) rows[i].flags = rows[i].coverage = 0;
    int64_t start=milliseconds();
    if (start==INT64_MAX || getuid()!=geteuid()) return;
    int root=open(PROC_ROOT,READ_ONLY | O_DIRECTORY);
    if (root<0) return;
#ifndef AM_AI_CONNECTIONS_FIXTURE
    struct statfs mount;
    if (fstatfs(root,&mount) || mount.f_type!=PROC_SUPER_MAGIC) { close(root); return; }
#endif
    struct stat net;
    if (fstatat(root,"self/ns/net",&net,0)) { close(root); return; }
    Sockets *s=calloc(1,sizeof *s);
    if (!s) { close(root); return; }
    Owner owners[AM_AI_TCP_LIMIT]={0};
    int budget=MAX_FDS;
    for (int i=0;i<count;++i) {
        AMAIConnection *row=rows+i;
        Owner *owner=owners+i;
        owner->dir=-1;
        if (row->pid<=0 || row->parent<0 || !row->born || !row->name[0] ||
            !memchr(row->name,0,sizeof row->name) || budget<=0 || milliseconds()>=start+70) continue;
        char pid[16];
        snprintf(pid,sizeof pid,"%d",row->pid);
        owner->dir=openat(root,pid,READ_ONLY | O_DIRECTORY);
        if (owner->dir<0 || !current(owner->dir,row,&net)) continue;
        owner->offset=s->count;
        owner->coverage=collect(owner->dir,s->initial+s->count,&owner->count,&budget,start+70);
        s->count+=owner->count;
    }
    int v4=0,v6=0;
    if (s->count) {
        memcpy(s->sorted,s->initial,s->count*sizeof *s->sorted);
        qsort(s->sorted,s->count,sizeof *s->sorted,compare_id);
        v4=table(root,s,1,start+110);
        v6=table(root,s,4,start+150);
    }
    // Confirm ownership again after reading the namespace-wide tables.
    // Retain positives only for sockets seen on both sides of the read.
    budget=MAX_FDS;
    for (int i=0;i<count;++i) {
        AMAIConnection *row=rows+i;
        Owner *owner=owners+i;
        if (owner->dir<0) continue;
        size_t n=0;
        const int after = owner->coverage && budget>0 && milliseconds()<start+230 && current(owner->dir,row,&net) ?
            collect(owner->dir,s->final,&n,&budget,start+230) : 0;
        if (after && current(owner->dir,row,&net) && (!owner->count || v4 || v6)) {
            row->coverage=owner->coverage==1 && after==1 &&
                (!owner->count || (v4==1 && v6==1)) ? 1 : 2;
            const uint64_t *initial=s->initial+owner->offset;
            size_t a=0,b=0;
            while (a<owner->count && b<n) {
                if (initial[a]!=s->final[b]) {
                    row->coverage=2;
                    if (initial[a]<s->final[b]) ++a;
                    else ++b;
                    continue;
                }
                const unsigned char *status=find_socket(s,initial[a]);
                if (!status || *status==UNVERIFIED) row->coverage=2;
                else row->flags |= *status & (AM_AI_TCP_LOCAL|AM_AI_TCP_OTHER|AM_AI_LISTEN_LOCAL|AM_AI_LISTEN_OTHER);
                ++a;
                ++b;
            }
            if (a!=owner->count || b!=n) row->coverage=2;
        }
        close(owner->dir);
    }
    if (getuid()!=geteuid() || !same_namespace(root,"self/ns/net",&net))
        for (int i=0;i<count;++i) rows[i].flags = rows[i].coverage = 0;
    free(s);
    close(root);
}
#endif
