#if !defined(__APPLE__) || !defined(AM_LIVE_GUARD_TEST) || defined(NDEBUG)
#error Build both test sources on macOS with AM_LIVE_GUARD_TEST and assertions enabled
#endif
#define _DARWIN_C_SOURCE
#include "LiveGuard.h"
#include <assert.h>
#include <fcntl.h>
#include <limits.h>
#include <pthread.h>
#include <stdio.h>
#include <stdlib.h>
#include <string.h>
#include <sys/stat.h>
#include <unistd.h>

extern void am_live_guard_apple_fixture(void);

static char home[] = "/private/tmp/agentmeter-live-test.XXXXXXXX";
static char support[PATH_MAX];
static const char *const dirs[] = {
    ".codex", ".claude", ".gemini", ".grok", ".ollama", "synthetic support",
    "private", "private/etc", "Library", "Library/LaunchAgents", "Library/Preferences",
    "Library/Preferences/SystemConfiguration", "Library/Security", "Library/Security/Trust Settings"
};
static const struct {
    const char *file;
    uint32_t bit;
} files[] = {
    {".codex/config.toml", AM_GUARD_CODEX},
    {".claude/settings.json", AM_GUARD_CLAUDE},
    {".claude.json", AM_GUARD_CLAUDE_MCP},
    {".gemini/settings.json", AM_GUARD_GEMINI},
    {".grok/config.toml", AM_GUARD_GROK},
    {".ollama/server.json", AM_GUARD_OLLAMA},
    {"synthetic support/fleet-policy.json", AM_GUARD_POLICY},
    {"private/etc/hosts", AM_GUARD_HOSTS},
    {"Library/Preferences/SystemConfiguration/preferences.plist", AM_GUARD_PROXY}
};
#define LENGTH(x) (sizeof(x) / sizeof((x)[0]))

static void dummy(const char *file, int create) {
    int fd = open(file,O_WRONLY | O_APPEND | O_NOFOLLOW_ANY | (create ? O_CREAT | O_EXCL : 0),0600);
    assert(fd >= 0);
    assert(write(fd,"-",1) == 1);
    assert(close(fd) == 0);
}

static AMLiveNotice poll_guard(AMLiveGuard *g) {
    AMLiveNotice n = {UINT32_MAX,UINT32_MAX,UINT32_MAX};
    assert(am_live_guard_poll(g,&n) == 1);
    assert(!((n.active | n.lost | n.changed) & ~(uint32_t)AM_GUARD_ALL));
    return n;
}

// Allow delayed filesystem notifications but reject unexpected categories
// even when they arrive before the intended change.
static void expect(AMLiveGuard *g, uint32_t active, uint32_t changed, uint32_t lost) {
    uint32_t seen = 0, gaps = 0;
    for (int i = 0; i < 200; ++i) {
        AMLiveNotice n = poll_guard(g);
        seen |= n.changed;
        gaps |= n.lost;
        assert(!(seen & ~changed) && !(gaps & ~lost));
        if (n.active == active && seen == changed && gaps == lost) return;
        usleep(5000);
    }
    assert(0 && "Expected metadata notice not received");
}

static int open_count(void) {
    int count = 0;
    for (int i = 0; i < 1024; ++i) count += fcntl(i,F_GETFD) != -1;
    return count;
}

static void invalid(void) {
    AMLiveNotice n = {1,2,3};
    assert(!am_live_guard_poll(NULL,&n) && !n.changed && !n.lost && !n.active);
    am_live_guard_stop(NULL);
    assert(!am_live_guard_start(home,support,0));
    assert(!am_live_guard_start(home,support,AM_GUARD_ALL | (1u<<31)));
    const char *paths[] = {NULL,"","/","relative","/./bad","/bad/../path","/bad//path","/bad/",
                           "/bad/\xc0\x80","/bad/\xed\xa0\x80"};
    for (size_t i = 0; i < LENGTH(paths); ++i) {
        assert(!am_live_guard_start(paths[i],support,AM_GUARD_CODEX));
        assert(!am_live_guard_start(home,paths[i],AM_GUARD_CODEX));
    }
    char longpath[PATH_MAX+1];
    memset(longpath,'x',PATH_MAX);
    longpath[0] = '/';
    longpath[PATH_MAX] = 0;
    assert(!am_live_guard_start(home,longpath,AM_GUARD_CODEX));
    char alias[PATH_MAX];
    assert(snprintf(alias,sizeof alias,"%s/alias",home) > 0);
    assert(!symlink("synthetic support","alias"));
    assert(!am_live_guard_start(alias,support,AM_GUARD_CODEX));
    assert(!am_live_guard_start(home,alias,AM_GUARD_POLICY));
    assert(!unlink("alias"));
}

static void *other_thread(void *context) {
    expect(context,AM_GUARD_ALL,AM_GUARD_AI,0);
    return NULL;
}

static void first_launch(void) {
    const uint32_t mask = AM_GUARD_POLICY | AM_GUARD_CODEX;
    assert(!rename("synthetic support","before"));
    AMLiveGuard *g = am_live_guard_start(home,support,mask);
    assert(g);
    expect(g,AM_GUARD_CODEX,0,0);
    dummy(".codex/config.toml",0);
    expect(g,AM_GUARD_CODEX,AM_GUARD_CODEX,0);
    assert(!rename("before","synthetic support"));
    expect(g,mask,AM_GUARD_POLICY,AM_GUARD_POLICY);
    dummy(files[6].file,0);
    expect(g,mask,AM_GUARD_POLICY,0);
    assert(!rename("synthetic support","before") && !symlink("before","synthetic support"));
    expect(g,AM_GUARD_CODEX,0,AM_GUARD_POLICY);
    dummy("before/fleet-policy.json",0);
    expect(g,AM_GUARD_CODEX,0,AM_GUARD_POLICY);
    assert(!unlink("synthetic support") && !rename("before","synthetic support"));
    expect(g,mask,0,AM_GUARD_POLICY);
    am_live_guard_stop(g);
}

static void categories(void) {
    AMLiveGuard *g = am_live_guard_start(home,support,AM_GUARD_ALL);
    assert(g && !am_live_guard_poll(g,NULL));
    expect(g,AM_GUARD_ALL,0,0);
    int event_only = 0;
    for (int i = 0; i < 1024; ++i) {
        int mode = fcntl(i,F_GETFL);
        if (mode >= 0 && (mode & O_EVTONLY)) {
            assert(fcntl(i,F_GETFD) & FD_CLOEXEC);
            ++event_only;
        }
    }
    assert(event_only == 11);
    dummy(".codex/config.toml.bak",1);
    dummy(".claude.json.swp",1);
    usleep(50000);
    expect(g,AM_GUARD_ALL,0,0);
    for (size_t i = 0; i < LENGTH(files); ++i) {
        dummy(files[i].file,0);
        expect(g,AM_GUARD_ALL,files[i].bit,0);
        expect(g,AM_GUARD_ALL,0,0);
    }
    dummy("Library/LaunchAgents/synthetic.plist",1);
    expect(g,AM_GUARD_ALL,AM_GUARD_STARTUP,0);
    dummy("Library/Security/Trust Settings/synthetic",1);
    expect(g,AM_GUARD_ALL,AM_GUARD_TRUST,0);
    assert(!unlink("Library/LaunchAgents/synthetic.plist"));
    assert(!unlink("Library/Security/Trust Settings/synthetic"));
    expect(g,AM_GUARD_ALL,AM_GUARD_TRUST | AM_GUARD_STARTUP,0);
    for (size_t i = 0; i < 64; ++i) dummy(files[i%6].file,0);
    pthread_t worker;
    assert(!pthread_create(&worker,NULL,other_thread,g));
    assert(!pthread_join(worker,NULL));
    expect(g,AM_GUARD_ALL,0,0);
    am_live_guard_stop(g);
    assert(!unlink(".codex/config.toml.bak") && !unlink(".claude.json.swp"));
}

static void replacement(void) {
    const char *file = files[0].file;
    const uint32_t bit = AM_GUARD_CODEX;
    AMLiveGuard *g = am_live_guard_start(home,support,bit);
    assert(g);
    dummy(files[1].file,0);
    expect(g,bit,0,0);
    dummy(".codex/temporary",1);
    assert(!rename(".codex/temporary",file));
    expect(g,bit,bit,bit);
    dummy(file,0);
    expect(g,bit,bit,0);
    assert(!chmod(file,0640));
    expect(g,bit,bit,bit);
    assert(!unlink(file));
    expect(g,0,bit,bit);
    dummy(file,1);
    expect(g,bit,bit,bit);
    // The leaf itself gets no rename when a parent is replaced.
    assert(!rename(".codex","original"));
    assert(!mkdir(".codex",0700));
    dummy(file,1);
    expect(g,bit,bit,bit);
    dummy("original/config.toml",0);
    expect(g,bit,0,0);
    assert(!unlink("original/config.toml") && !rmdir("original"));
    am_live_guard_stop(g);
}

static void unsafe(void) {
    uint32_t bit = AM_GUARD_CODEX;
    const char *file = files[0].file;
    AMLiveGuard *g = am_live_guard_start(home,support,bit);
    assert(g);
    assert(!rename(".codex","saved"));
    assert(!symlink("saved",".codex"));
    AMLiveNotice gap = poll_guard(g);
    assert(!gap.active && gap.lost == bit);
    dummy("saved/config.toml",0);
    expect(g,0,0,bit);
    assert(!unlink(".codex") && !rename("saved",".codex"));
    expect(g,bit,0,bit);
    assert(!link(file,"neighbor"));
    gap = poll_guard(g);
    assert(!gap.active && gap.lost == bit);
    assert(!unlink(file));
    assert(!symlink("../neighbor",file));
    dummy("neighbor",0);
    expect(g,0,0,bit);
    assert(!unlink(file) && !mkfifo(file,0600));
    expect(g,0,0,bit);
    assert(!unlink(file) && !mkdir(file,0700));
    expect(g,0,0,bit);
    assert(!rmdir(file) && !rename("neighbor",file));
    expect(g,bit,0,bit);
    am_live_guard_stop(g);
}

int main(void) {
    am_live_guard_apple_fixture();
    assert(mkdtemp(home) && !chdir(home));
    assert(snprintf(support,sizeof support,"%s/synthetic support",home) > 0);
    for (size_t i = 0; i < LENGTH(dirs); ++i) assert(!mkdir(dirs[i],0700));
    invalid();
    AMLiveGuard *empty = am_live_guard_start(home,support,AM_GUARD_CODEX);
    assert(empty);
    expect(empty,0,0,0);
    for (size_t i = 0; i < LENGTH(files); ++i) dummy(files[i].file,1);
    expect(empty,AM_GUARD_CODEX,AM_GUARD_CODEX,AM_GUARD_CODEX);
    am_live_guard_stop(empty);
    int before = open_count();
    first_launch();
    categories();
    replacement();
    unsafe();
    for (int i = 0; i < 64; ++i) {
        AMLiveGuard *g = am_live_guard_start(home,support,AM_GUARD_ALL);
        assert(g && poll_guard(g).active == AM_GUARD_ALL);
        assert(open_count() == before + 12);
        am_live_guard_stop(g);
    }
    assert(open_count() == before);
    for (size_t i = 0; i < LENGTH(files); ++i) assert(!unlink(files[i].file));
    for (size_t i = LENGTH(dirs); i; --i) assert(!rmdir(dirs[i-1]));
    assert(!chdir("/private/tmp") && !rmdir(home));
    puts("PASS macOS LiveGuard: 11 private fixtures, writes, coalescing, replacement, gaps, unsafe paths, cancellation");
    return 0;
}
