// Only a private proc-shaped fixture is read. There are no socket calls,
// real process lookups or network requests in this test.
#ifndef _GNU_SOURCE
#define _GNU_SOURCE
#endif
#include <stdio.h>
#include <stdint.h>
#include <stdlib.h>
#include <string.h>
#include <time.h>
#include <unistd.h>
#include <sys/stat.h>

#define CHECK(condition) do { if (!(condition)) { fprintf(stderr,"AIConnectionsLinux line %d\n",__LINE__); exit(1); } } while (0)

static char scratch[]="/tmp/agentmeter-ai-connections-XXXXXX";
static const char *const folders[]={
    "proc", "proc/self", "proc/self/net", "proc/self/ns",
    "proc/17","proc/17/ns","proc/17/fd","proc/23","proc/23/ns","proc/23/fd"
};
static void cleanup(void) {
    const char *files[]={"proc/self/net/tcp","proc/self/net/tcp6","proc/self/ns/net",
        "proc/17/stat","proc/17/ns/net","proc/17/fd/1","proc/17/fd/2","proc/17/fd/3","proc/17/fd/4",
        "proc/23/stat","proc/23/ns/net","proc/23/fd/1"};
    for (size_t i=0;i<sizeof files/sizeof files[0];++i) remove(files[i]);
    for (size_t i=sizeof folders/sizeof folders[0];i>0;--i) rmdir(folders[i-1]);
    if (!chdir("/")) rmdir(scratch);
}

static void write_file(const char *path,const char *text) {
    FILE *file=fopen(path,"w");
    CHECK(file && fputs(text,file)>=0 && fclose(file)==0);
}

#define STAT(pid,name,ticks) #pid " (" name ") S 1 0 0 0 0 0 0 0 0 0 20 30 0 0 0 0 1 0 " #ticks " 12 12\n"
#define HEADER(remote) "  sl  local_address " remote " st tx_queue rx_queue tr tm->when retrnsmt uid timeout inode\n"
static const char *const tcp="proc/self/net/tcp", *const tcp6="proc/self/net/tcp6";
static int change;
static long clock_ms;
static FILE *fixture_stream(int fd,const char *mode) {
    // Change exactly one observation between the initial and final passes.
    if (change==1) write_file("proc/17/stat",STAT(17,"tool ) worker",43));
    if (change==2) CHECK(!unlink("proc/17/fd/2"));
    if (change==3) clock_ms=240;
    if (change==4) clock_ms=160;
    if (change==5) {
        CHECK(!unlink("proc/17/ns/net"));
        write_file("proc/17/ns/net","");
    }
    change=0;
    return fdopen(fd,mode);
}
static int fixture_time(clockid_t id,struct timespec *output) {
    (void)id;
    output->tv_sec=0;
    output->tv_nsec=clock_ms*1000000L;
    return 0;
}

#define AM_AI_CONNECTIONS_FIXTURE 1
#define fdopen fixture_stream
#define clock_gettime fixture_time
#include "../SharedCore/AIConnectionsLinux.c"
#undef clock_gettime
#undef fdopen

// Linux prints native 32-bit words for the network-order bytes.
static void address(char *dst,const unsigned char *bytes,int words) {
    for (int i=0;i<words;++i) {
        uint32_t word;
        memcpy(&word,bytes+i*4,4);
        snprintf(dst+i*8,9,"%08X",word);
    }
}
static void record(const char *path,const unsigned char *local,const unsigned char *peer,
                   int kind,unsigned uid,const char *inode) {
    char left[33],right[33];
    int words = path==tcp ? 1 : 4;
    address(left,local,words);
    address(right,peer,words);
    FILE *out=fopen(path,"a");
    CHECK(out && fprintf(out," 3: %s:1000 %s:%04X %02X 00000000:00000000 00:00000000 00000000 %u 0 %s 1 0\n",
                        left,right,kind==10 ? 0 : 256,kind,uid,inode)>0 && fclose(out)==0);
}

static void check_one(AMAIConnection row,int coverage,int flags) {
    row.flags=15;
    row.coverage=1;
    am_ai_connections(&row,1);
    CHECK(row.coverage==coverage && row.flags==flags);
}

int main(void) {
    CHECK(mkdtemp(scratch) && !chdir(scratch) && !atexit(cleanup));
    for (size_t i=0;i<sizeof folders/sizeof folders[0];++i) CHECK(!mkdir(folders[i],0700));
    write_file("proc/self/ns/net","");
    CHECK(!link("proc/self/ns/net","proc/17/ns/net"));
    CHECK(!link("proc/self/ns/net","proc/23/ns/net"));
    write_file("proc/17/stat",STAT(17,"tool ) worker",42));
    write_file("proc/23/stat",STAT(23,"test",90));
    AMAIConnection first={17,1,42,"tool ) worker",0,0}, other={23,1,90,"test",0,0};
    CHECK(!symlink("pipe:[12345]","proc/17/fd/1"));
    check_one(first,1,0);
    CHECK(!symlink("socket:[100]","proc/17/fd/2"));
    CHECK(!symlink("socket:[200]","proc/17/fd/3"));
    CHECK(!symlink("socket:[100]","proc/23/fd/1"));
    check_one(first,0,0);
    int dir=open("proc/17",READ_ONLY|O_DIRECTORY);
    size_t copied=0;
    int budget=1;
    uint64_t one=0;
    CHECK(dir>=0 && collect(dir,&one,&copied,&budget,100)==2 && budget==0 && copied<=1);
    CHECK(!close(dir));

    const unsigned char loop[]={127,42,0,2}, elsewhere[]={192,0,2,8}, zero[16]={0};
    const unsigned char six[16]={[15]=1}, mapped[16]={[10]=255,[11]=255,[12]=127,[15]=1};
    const unsigned char other6[16]={0x20,1,0x0d,0xb8,[15]=7};
    const unsigned uid=(unsigned)geteuid();
    write_file(tcp,HEADER("rem_address"));
    record(tcp,elsewhere,loop,1,uid,"100");
    record(tcp,zero,zero,10,uid,"200");
    record(tcp,elsewhere,elsewhere,1,uid,"999");
    check_one(first,2,AM_AI_TCP_LOCAL|AM_AI_LISTEN_OTHER);
    write_file(tcp6,HEADER("remote_address"));
    check_one(first,1,AM_AI_TCP_LOCAL|AM_AI_LISTEN_OTHER);
    AMAIConnection both[]={first,other};
    am_ai_connections(both,2);
    CHECK(both[0].coverage==1 && both[1].coverage==1 && both[1].flags==AM_AI_TCP_LOCAL);
    CHECK(!symlink("socket:[300]","proc/17/fd/4"));
    record(tcp6,other6,mapped,1,uid,"300");
    check_one(first,1,AM_AI_TCP_LOCAL|AM_AI_LISTEN_OTHER);

    write_file(tcp6,HEADER("remote_address"));
    record(tcp6,six,zero,10,uid,"300");
    check_one(first,1,AM_AI_TCP_LOCAL|AM_AI_LISTEN_LOCAL|AM_AI_LISTEN_OTHER);
    write_file(tcp,HEADER("rem_address"));
    record(tcp,loop,elsewhere,1,uid,"100");
    record(tcp,loop,zero,10,uid,"200");
    check_one(first,1,AM_AI_TCP_OTHER|AM_AI_LISTEN_LOCAL);
    write_file(tcp6,HEADER("remote_address"));
    record(tcp6,six,other6,1,uid,"300");
    write_file(tcp,HEADER("rem_address"));
    record(tcp,loop,loop,6,uid,"100");
    check_one(first,1,AM_AI_TCP_OTHER);
    write_file(tcp6,HEADER("remote_address"));
    record(tcp6,mapped,six,1,uid,"300");
    check_one(first,1,AM_AI_TCP_LOCAL);
    write_file(tcp6,HEADER("remote_address"));
    record(tcp6,zero,zero,10,uid,"300");
    check_one(first,1,AM_AI_LISTEN_OTHER);
    write_file(tcp6,HEADER("remote_address"));
    record(tcp6,mapped,zero,10,uid,"300");
    check_one(first,1,AM_AI_LISTEN_LOCAL);
    write_file(tcp6,HEADER("remote_address"));
    record(tcp6,six,zero,1,uid,"300");
    check_one(first,2,0);
    write_file(tcp6,HEADER("remote_address"));
    record(tcp6,mapped,six,1,uid,"300");

    // An unexpected source user, duplicate inode, bad row or truncated
    // file cannot masquerade as complete coverage or donate its flag.
    record(tcp,loop,elsewhere,1,uid^1,"200");
    check_one(first,2,AM_AI_TCP_LOCAL);
    record(tcp6,six,zero,10,uid,"300");
    check_one(first,2,0);
    write_file(tcp,HEADER("rem_address") "0: malformed\n");
    write_file(tcp6,HEADER("remote_address"));
    check_one(first,2,0);
    write_file(tcp,HEADER("rem_address"));
    record(tcp,loop,elsewhere,1,uid,"18446744073709551616");
    check_one(first,2,0);
    write_file(tcp,"bad header\n");
    check_one(first,2,0);
    write_file(tcp,HEADER("rem_address") "0: incomplete");
    check_one(first,2,0);
    FILE *out=fopen(tcp,"w");
    CHECK(out && fputs(HEADER("rem_address"),out)>=0);
    for (int i=0;i<=MAX_LINES;++i)
        CHECK(fputs("0: 00000000:0000 00000000:0000 06 0:0 0:0 0 0 0 0\n",out)>=0);
    CHECK(!fclose(out));
    check_one(first,2,0);

    write_file(tcp,HEADER("rem_address"));
    record(tcp,elsewhere,loop,1,uid,"100");
    record(tcp,zero,zero,10,uid,"200");
    AMAIConnection bad=first;
    bad.parent++;
    check_one(bad,0,0);
    bad=first;
    bad.name[0]='X';
    check_one(bad,0,0);
    memset(bad.name,'x',sizeof bad.name);
    check_one(bad,0,0);
    bad=first;
    bad.born++;
    check_one(bad,0,0);
    bad=first;
    bad.pid=71;
    check_one(bad,0,0);
    change=1;
    check_one(first,0,0);
    CHECK(!change);
    write_file("proc/17/stat",STAT(17,"tool ) worker",42));
    change=2;
    check_one(first,2,AM_AI_LISTEN_OTHER);
    change=3;
    check_one(first,0,0);
    clock_ms=0;
    change=4;
    check_one(first,2,0);
    clock_ms=0;
    change=5;
    check_one(first,0,0);
    check_one(first,0,0);
    CHECK(!unlink("proc/23/fd/1") && !rmdir("proc/23/fd"));
    check_one(other,0,0);
    am_ai_connections(NULL,1);
    am_ai_connections(&first,AM_AI_TCP_LIMIT+1);
    puts("PASS Linux AI socket flags, lifetime and namespace checks, churn and partial coverage");
    return 0;
}
