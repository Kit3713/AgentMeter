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

int main(void) {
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
    CHECK(am_linux_io_tasks(12,1,43,"codex",&budget,b,4).written == -1);
    CHECK(am_linux_io_tasks(12,1,42,"other",&budget,b,4).written == -1);
    CHECK(am_linux_io_tasks(12,2,42,"codex",&budget,b,4).written == -1);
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

    folder("block");
    folder("block/nvme0n1");
    folder("block/nvme0n1/device");
    folder("block/nvme0n1/slaves");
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
    puts("PASS: paired Linux task and whole-device counter fixtures");
    return 0;
}
