#include "LinuxStorageIO.h"
#include <stdio.h>
#include <stdlib.h>
#include <sys/stat.h>
#include <unistd.h>

#ifndef AM_LINUX_IO_FIXTURE
#error "Build only against synthetic procfs and sysfs paths"
#endif

#define CHECK(x) do { if (!(x)) { fprintf(stderr,"StorageLinuxIO line %d: %s\n",__LINE__,#x); exit(1); } } while (0)

// Only remove objects this private test created, in reverse creation order.
static char scratch[] = "/tmp/agentmeter-counters-XXXXXX";
static const char *created[64];
static int objects;

static void cleanup(void) {
    while (objects) remove(created[--objects]);
    if (!chdir("/")) rmdir(scratch);
}
static void folder(const char *name) {
    CHECK(!mkdir(name,0700));
    created[objects++] = name;
}
static void write_text(const char *name,const char *text) {
    if (access(name,F_OK)) created[objects++] = name;
    FILE *out = fopen(name,"w");
    CHECK(out && fputs(text,out) >= 0 && !fclose(out));
}

#define S(pid,comm,ppid,born) #pid " (" comm ") S " #ppid " 0 0 0 0 0 0 0 0 0 20 30 0 0 0 0 1 0 " #born " 12 12\n"
#define IO(n) "rchar: 1\nwchar: 2\nsyscr: 1\nsyscw: 1\nread_bytes: 0\nwrite_bytes: " #n "\ncancelled_write_bytes: 88888\n"
#define BLOCK(n) " 5 0 6 0 1 0 " #n " 1 0 0 0 0 0 0 0 0 0\n"

static AMLinuxIOCounter timed_task(uint64_t id, uint64_t born, uint64_t tick, int64_t written) {
    AMLinuxIOCounter t = {.id=id, .generation=born, .inode=321, .written=written,
                          .capturedTicks=tick, .timeNamespace=12, .ticksPerSecond=100};
    return t;
}

static void test_new_threads(void) {
    AMLinuxIOCounter previous[] = {timed_task(12,42,100,1000)};
    AMLinuxIOCounter current[] = {timed_task(8,101,200,4096), timed_task(12,42,200,1050),
                                  timed_task(20,200,200,512)};
    current[0].read = 12;
    AMLinuxIOResult d = am_linux_io_delta(previous,1,current,3,0);
    CHECK(d.count == 3 && d.partial && d.written == 4096+50+512 && d.read == 12);
    CHECK(am_linux_io_delta(previous,1,current,3,1).written == -1);
    CHECK(am_linux_io_delta(previous,1,current,1,0).written == -1);
    CHECK(am_linux_io_delta(current,3,current,3,0).written == 0);
    // A start in the same tick is ambiguous. A previously missing thread
    // that predates the interval must never donate its lifetime counters.
    current[0].generation = 100;
    current[2].generation = 99;
    d = am_linux_io_delta(previous,1,current,3,0);
    CHECK(d.count == 1 && d.partial && d.written == 50 && !d.read);
    current[0].generation = 101;
    current[2].generation = 201;
    CHECK(am_linux_io_delta(previous,1,current,3,0).written == 50);
    current[2].generation = 200;
    current[0].timeNamespace = 0;
    CHECK(am_linux_io_delta(previous,1,current,3,0).written == 50);
    current[0].timeNamespace = 12;
    previous[0].timeNamespace = 13;
    CHECK(am_linux_io_delta(previous,1,current,3,0).written == 50);
    previous[0].timeNamespace = 12;
    previous[0].ticksPerSecond = 250;
    CHECK(am_linux_io_delta(previous,1,current,3,0).written == 50);
    previous[0].ticksPerSecond = 100;
    previous[0].capturedTicks = 0;
    CHECK(am_linux_io_delta(previous,1,current,3,0).written == 50);
    previous[0].capturedTicks = 100;
    previous[0].inode = 777;
    CHECK(am_linux_io_delta(previous,1,current,3,0).written == -1);
    previous[0].inode = 321;
    // One stable task, one replaced TID. Only the new lifetime after the
    // first poll can contribute initial charges. The old tail is unknown.
    AMLinuxIOCounter reused[] = {timed_task(8,51,100,2000),previous[0]};
    d = am_linux_io_delta(reused,2,current,2,0);
    CHECK(d.count == 2 && d.partial && d.written == 4096+50 && d.read == 12);
    CHECK(am_linux_io_delta(reused,2,current,2,1).written == -1);
    CHECK(am_linux_io_delta(reused,1,current,1,0).written == -1);
    current[0].generation = 100;
    CHECK(am_linux_io_delta(reused,2,current,2,0).written == 50);
    current[0].generation = 101;
    current[0].written = INT64_MAX;
    CHECK(am_linux_io_delta(previous,1,current,3,0).written == -1);
}

int main(void) {
    test_new_threads();
    CHECK(mkdtemp(scratch) && !chdir(scratch));
    CHECK(!atexit(cleanup));
    folder("proc");
    folder("proc/12");
    folder("proc/12/task");
    folder("proc/12/task/12");
    folder("proc/12/task/18");
    write_text("proc/12/stat",S(12,"codex",1,42));
    write_text("proc/12/io",IO(0));
    write_text("proc/12/task/12/stat",S(12,"codex",1,42));
    write_text("proc/12/task/12/io",IO(0));
    write_text("proc/12/task/18/stat",S(18,"name ) with gap",1,44));
    write_text("proc/12/task/18/io",IO(0));
    folder("proc/20");
    folder("proc/20/task");
    folder("proc/20/task/20");
    write_text("proc/20/stat",S(20,"compiler",12,48));
    write_text("proc/20/task/20/stat",S(20,"compiler",12,48));
    write_text("proc/20/task/20/io",IO(0));
    AMLinuxIOCounter a[4],b[4],x[4],y[4];
    int32_t budget = 100;
    AMLinuxIOResult p = am_linux_io_tasks(12,1,42,"codex",&budget,a,4);
    CHECK(p.count == 2 && !p.partial && p.written == 0 && budget == 98);
    CHECK(am_linux_io_tasks(20,12,48,"compiler",&budget,x,4).count == 1);
    write_text("proc/20/task/20/io",IO(65536));
    CHECK(am_linux_io_tasks(20,12,48,"compiler",&budget,y,4).count == 1);
    CHECK(am_linux_io_delta(x,1,y,1,0).written == 65536);
    // wait() transfers the child's accounting to /proc/12/io. Neither
    // leader nor worker wrote those bytes. Only count the actual worker.
    write_text("proc/12/io",IO(69632));
    write_text("proc/12/task/18/io",IO(4096));
    CHECK(am_linux_io_tasks(12,1,42,"codex",&budget,b,4).written == 4096);
    CHECK(am_linux_io_delta(a,2,b,2,0).written == 4096);
    const int32_t unused = budget;
    CHECK(am_linux_io_tasks(12,1,43,"codex",&budget,b,4).written == -1);
    CHECK(am_linux_io_tasks(12,1,42,"other",&budget,b,4).written == -1);
    CHECK(am_linux_io_tasks(12,2,42,"codex",&budget,b,4).written == -1);
    CHECK(budget == unused);
    write_text("proc/12/task/18/stat",S(18,"reused",1,73));
    write_text("proc/12/task/18/io",IO(99999));
    CHECK(am_linux_io_tasks(12,1,42,"codex",&budget,b,4).count == 2);
    p = am_linux_io_delta(a,2,b,2,0);
    CHECK(p.partial && p.count == 1 && p.written == 0);
    budget = 1;
    p = am_linux_io_tasks(12,1,42,"codex",&budget,b,4);
    CHECK(p.count == 1 && p.partial && !budget);
    CHECK(am_linux_io_tasks(12,1,42,"codex",&budget,b,4).written == -1);
    write_text("proc/12/task/18/io","read_bytes: 0\ncancelled_write_bytes: 99999\n");
    budget = 10;
    p = am_linux_io_tasks(12,1,42,"codex",&budget,b,4);
    CHECK(p.count == 1 && p.partial && p.written == 0);
    budget = 100;
    const char *bad[] = {"read_bytes: 1\nwrite_bytes: 5\nwrite_bytes: 8\n",
                         "read_bytes: 1\nread_bytes: 2\nwrite_bytes: 8\n",
                         "read_bytes: 1\nwrite_bytes: 9223372036854775808\n",
                         "read_bytes: 1\nwrite_bytes: -42\n",
                         "read_bytes: 1\nwrite_bytes: 4",
                         "read_bytes: 0\ncancelled_write_bytes: 99\n"};
    for (size_t i = 0; i < sizeof(bad)/sizeof(*bad); i++) {
        write_text("proc/12/task/18/io",bad[i]);
        p = am_linux_io_tasks(12,1,42,"codex",&budget,b,4);
        CHECK(p.count == 1 && p.partial && p.written == 0);
    }
    write_text("proc/12/task/18/io","read_bytes: 13\nwrite_bytes: 23\ncancelled_write_bytes: 400\n");
    p = am_linux_io_tasks(12,1,42,"codex",&budget,b,4);
    CHECK(p.count == 2 && !p.partial && p.read == 13 && p.written == 23);
    write_text("proc/12/task/18/stat",S(18,"before-owner",1,40));
    CHECK(am_linux_io_tasks(12,1,42,"codex",&budget,b,4).count == 1);
    write_text("proc/12/task/18/stat","18 (malformed) S 1 0 x 0 0 0 0 0 0 0 20 30 0 0 0 0 1 0 73 12 12\n");
    CHECK(am_linux_io_tasks(12,1,42,"codex",&budget,b,4).count == 1);
    write_text("proc/12/task/18/stat","18 (valid) S 1 0 0 0 -1 0 0 0 0 0 20 30 0 0 0 0 1 0 73 12 12\n");
    CHECK(am_linux_io_tasks(12,1,42,"codex",&budget,b,4).count == 2);

    folder("block");
    folder("block/nvme0n1");
    folder("block/nvme0n1/device");
    folder("block/nvme0n1/slaves");
    write_text("block/nvme0n1/hidden","0\n");
    folder("block/nvme0c5n1");
    folder("block/nvme0c5n1/device");
    folder("block/nvme0c5n1/slaves");
    write_text("block/nvme0c5n1/stat",BLOCK(100));
    folder("block/sdb");
    folder("block/sdb/device");
    folder("block/sdb/slaves");
    write_text("block/sdb/hidden","1\n");
    folder("block/sda");
    folder("block/sda/device");
    folder("block/sda/slaves");
    folder("block/dm-0");
    folder("block/dm-0/device");
    folder("block/dm-0/slaves");
    folder("block/dm-0/slaves/sda");
    folder("block/sda1");
    folder("block/sda1/device");
    write_text("block/sda1/partition","1\n");
    write_text("block/nvme0n1/dev","259:0\n");
    write_text("block/nvme0n1/diskseq","81\n");
    write_text("block/nvme0n1/stat",BLOCK(100));
    write_text("block/sda/dev","8:0\n");
    write_text("block/sda/diskseq","82\n");
    write_text("block/sda/stat",BLOCK(100));
    write_text("block/dm-0/stat",BLOCK(200));
    p = am_linux_io_disks(a,4);
    CHECK(p.count == 2 && !p.partial && p.written == 200*512);
    write_text("block/nvme0n1/stat",BLOCK(220));
    CHECK(am_linux_io_disks(b,4).written == 320*512);
    CHECK(am_linux_io_delta(a,2,b,2,1).written == 120*512);
    // A healthy sum must not mask one member resetting or being replaced.
    write_text("block/sda/stat",BLOCK(0));
    CHECK(am_linux_io_disks(b,4).written == 220*512);
    CHECK(am_linux_io_delta(a,2,b,2,1).written == -1);
    write_text("block/sda/stat",BLOCK(110));
    write_text("block/sda/diskseq","83\n");
    CHECK(am_linux_io_disks(b,4).written == 330*512);
    CHECK(am_linux_io_delta(a,2,b,2,1).written == -1);
    CHECK(am_linux_io_disks(b,1).written == -1);
    write_text("block/nvme0n1/hidden","unreadable\n");
    CHECK(am_linux_io_disks(b,4).written == -1);
    write_text("block/nvme0n1/hidden","0\n");
    write_text("block/sda/diskseq","83\n84\n");
    CHECK(am_linux_io_disks(b,4).written == -1);
    write_text("block/sda/diskseq","");
    CHECK(am_linux_io_disks(b,4).written == -1);
    CHECK(!unlink("block/sda/diskseq"));
    CHECK(am_linux_io_disks(b,4).written == 330*512);
    CHECK(b[0].generation == b[0].inode);
    puts("PASS: paired Linux task and whole-device counter fixtures");
    return 0;
}
