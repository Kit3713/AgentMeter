#include "LinuxRuntime.h"
#include <stdio.h>
#include <stdlib.h>
#include <string.h>
#include <sys/stat.h>
#include <unistd.h>

#ifndef AM_LINUX_RUNTIME_FIXTURE
#error "This test requires a synthetic cgroup filesystem"
#endif

#define CHECK(x) do { if (!(x)) { fprintf(stderr,"LinuxRuntime line %d: %s\n",__LINE__,#x); exit(1); } } while (0)
#define SLICE "cgroup/user.slice/user-93214.slice"
#define MANAGER SLICE "/user@93214.service"
#define APP MANAGER "/app.slice"
#define UNIT APP "/whisper-api.service"
#define SECOND "cgroup/system.slice/whisper-api.service"

static char root[] = "/tmp/agentmeter-runtime-XXXXXX";
static const char *created[128];
static size_t objects;
static void cleanup(void) {
    while (objects) remove(created[--objects]);
    if (!chdir("/")) rmdir(root);
}
static void folder(const char *path) {
    CHECK(!mkdir(path,0755) && !chmod(path,0755));
    created[objects++] = path;
}
static void put(const char *path, const char *text) {
    if (access(path,F_OK)) created[objects++] = path;
    FILE *out = fopen(path,"w");
    CHECK(out && fputs(text,out) >= 0 && !fclose(out) && !chmod(path,0644));
}

static const AMLinuxIOCounter disks[] = {
    {.id=8ULL<<32, .inode=100, .generation=1},
    {.id=(8ULL<<32)|16, .inode=101, .generation=2}
};
static AMLinuxServiceSet capture(void) {
    AMLinuxServiceSet result;
    am_linux_service_capture(&result,disks,2);
    return result;
}
static AMLinuxServiceMetric row(const AMLinuxServiceSet *a, const AMLinuxServiceSet *b, double seconds) {
    AMLinuxServiceMetric result[AM_LINUX_SERVICE_COUNT];
    CHECK(am_linux_service_metrics(a,b,seconds,result,AM_LINUX_SERVICE_COUNT) == 1);
    CHECK(!strcmp(am_linux_service_name(result->index),"whisper-api.service"));
    return result[0];
}

int main(void) {
    CHECK(mkdtemp(root) && !chdir(root) && !atexit(cleanup));
    CHECK(!am_linux_service_name(-1) && !am_linux_service_name(AM_LINUX_SERVICE_COUNT));
    AMLinuxServiceMetric metrics[AM_LINUX_SERVICE_COUNT];
    AMLinuxServiceSet a = capture();
    CHECK(am_linux_service_metrics(NULL,&a,1,metrics,AM_LINUX_SERVICE_COUNT) < 0);
    folder("cgroup");
    folder("cgroup/system.slice");
    folder("cgroup/user.slice");
    folder(SLICE);
    folder(MANAGER);
    folder(APP);
    // Neither a substring nor an unlisted generic server is an AI service.
    folder(APP "/private-whisper-api.service");
    put(APP "/private-whisper-api.service/cgroup.events","populated 1\n");
    put(APP "/private-whisper-api.service/memory.current","100000\n");
    folder(APP "/python.service");
    put(APP "/python.service/cgroup.events","populated 1\n");
    put(APP "/python.service/memory.current","100000\n");
    a = capture();
    CHECK(am_linux_service_metrics(NULL,&a,1,metrics,AM_LINUX_SERVICE_COUNT) == 0);

    // Match a user manager's public counters without reading processes,
    // arguments, membership lists or nested worker groups.
    folder(UNIT);
    put(UNIT "/cgroup.events","populated 1\nfrozen 0\n");
    put(UNIT "/memory.current","1048576\n");
    put(UNIT "/cpu.stat","usage_usec 4000000\nuser_usec 1234\nsystem_usec 4567\n");
    folder(UNIT "/worker");
    put(UNIT "/worker/memory.current","987654321\n");
    a = capture();
    AMLinuxServiceMetric first = row(NULL,&a,1);
    CHECK(first.memory == 1048576 && first.cpu < 0 && first.read < 0 && first.written < 0);
    put(UNIT "/cpu.stat","usage_usec 7000000\n");
    AMLinuxServiceSet b = capture();
    AMLinuxServiceMetric result = row(&a,&b,2);
    CHECK(result.memory == 1048576 && result.cpu == 150 && result.read < 0 && result.written < 0);
    CHECK(row(&a,&b,0).cpu < 0 && row(&a,&b,96).cpu < 0 && row(&b,&a,1).cpu < 0);
    CHECK(row(&b,&b,1).cpu == 0);
    b.groups[0].inode++;
    CHECK(row(&a,&b,1).cpu < 0);
    put(UNIT "/cpu.stat","usage_usec 100\nusage_usec 110\n");
    b = capture();
    CHECK(row(&a,&b,1).cpu < 0);
    put(UNIT "/cpu.stat","usage_usec 9999999999999999999999\n");
    b = capture();
    CHECK(row(&a,&b,1).cpu < 0);
    put(UNIT "/cpu.stat","usage_usec 7000000\n");
    CHECK(!chmod(UNIT "/memory.current",0600));
    b = capture();
    CHECK(row(&a,&b,2).memory < 0 && row(&a,&b,2).cpu == 150);
    put(UNIT "/memory.current","0\n");

    put(UNIT "/io.stat","8:16 rbytes=200 wbytes=300 rios=2\n8:0 wbytes=20 rbytes=10\n");
    a = capture();
    put(UNIT "/io.stat","8:0 rbytes=50 wbytes=90\n8:16 rbytes=300 wbytes=600 dios=1\n");
    b = capture();
    result = row(&a,&b,2);
    CHECK(result.memory == 0 && result.read == 140 && result.written == 370);
    CHECK(row(&b,&b,2).written == 0 && row(&b,&a,2).written < 0);
    b.groups[0].disks[0].generation++;
    CHECK(row(&a,&b,2).written < 0);
    const char *unavailable[] = {
        "", "8:0 rbytes=40 wbytes=70\n", "8:0 rbytes=40 wbytes=70\n8:16 rbytes=200 wbytes=450",
        "8:0 rbytes=40 wbytes=70\n8:16 rbytes=200 wbytes=450\n253:0 rbytes=240 wbytes=520\n",
        "8:0 rbytes=40 wbytes=70\n8:16 rbytes=200 wbytes=450 wbytes=0\n",
        "8:0 rbytes=40 wbytes=70\n8:16 rbytes=200 wbytes=-1\n",
        "8:0 rbytes=40 wbytes=70\n8:0 rbytes=200 wbytes=450\n",
        "8:0 rbytes=40 wbytes=70\n8:16 rbytes=200 wbytes=9223372036854775808\n"
    };
    for (size_t i=0;i<sizeof unavailable/sizeof unavailable[0];i++) {
        put(UNIT "/io.stat",unavailable[i]);
        b = capture();
        result = row(&a,&b,1);
        CHECK(result.written < 0 && result.read < 0 && result.memory == 0);
    }
    put(UNIT "/cgroup.events","populated 0\n");
    b = capture();
    CHECK(am_linux_service_metrics(&a,&b,1,metrics,AM_LINUX_SERVICE_COUNT) == 0);
    put(UNIT "/cgroup.events","populated 1\npopulated 0\n");
    b = capture();
    CHECK(am_linux_service_metrics(&a,&b,1,metrics,AM_LINUX_SERVICE_COUNT) < 0);
    put(UNIT "/cgroup.events","populated 1\n");
    folder(SECOND);
    put(SECOND "/cgroup.events","populated 1\n");
    put(SECOND "/memory.current","800\n");
    b = capture();
    CHECK(am_linux_service_metrics(&a,&b,1,metrics,AM_LINUX_SERVICE_COUNT) < 0);
    put(UNIT "/cgroup.events","populated 0\n");
    b = capture();
    CHECK(row(&a,&b,1).memory == 800 && row(&a,&b,1).cpu < 0);

    // Reject aliases, including a symlink to an otherwise valid group.
    CHECK(!symlink("whisper-api.service","cgroup/system.slice/vllm.service"));
    created[objects++] = "cgroup/system.slice/vllm.service";
    b = capture();
    CHECK(row(NULL,&b,1).memory == 800);
    CHECK(am_linux_service_metrics(&a,&b,1,metrics,1) < 0);
    puts("PASS Linux service aggregates, scope, continuity and missing counters");
    return 0;
}
