// A short-lived test-only writer. No shell, provider code, or path arguments.
// Each role stays alive after fsync so both samples cover the same lifetime.
#if defined(_WIN32)
#define _CRT_SECURE_NO_WARNINGS
#include <io.h>
#include <process.h>
#include <windows.h>
#define QA_BIN(name) ".\\" name ".exe"
#define QA_PID _getpid
#define QA_SYNC(f) _commit(_fileno(f))
static void pause_tick(void) { Sleep(10); }
#else
#define _POSIX_C_SOURCE 200809L
#include <sys/wait.h>
#include <time.h>
#include <unistd.h>
#define QA_BIN(name) "./" name
#define QA_PID getpid
#define QA_SYNC(f) fsync(fileno(f))
static void pause_tick(void) {
    const struct timespec tick = {0, 10000000};
    nanosleep(&tick, NULL);
}
#endif
#include <errno.h>
#include <stdint.h>
#include <stdio.h>
#include <stdlib.h>
#include <string.h>

typedef struct {
    const char *name, *ready, *output, *done, *child, *next;
    unsigned blocks;
} Role;

// Exactly 3 MiB of payload. Keep every role and both totals distinct.
static const Role roles[] = {
    {"agent", "agent.pid", "agent.bin", "agent.done", QA_BIN("amqa-build"), "build", 4},
    {"build", "build.pid", "build.bin", "build.done", QA_BIN("amqa-compile"), "compiler", 8},
    {"compiler", "compiler.pid", "compiler.bin", "compiler.done", NULL, NULL, 16},
    {"other", "other.pid", "other.bin", "other.done", NULL, NULL, 20}
};

static int present(const char *path) {
    FILE *file = fopen(path, "rb");
    return file && fclose(file) == 0;
}

static int mark(const char *path) {
    FILE *file = fopen(path, "wbx");
    return file && fclose(file) == 0;
}

static intptr_t launch(const Role *role) {
    if (!role->child) return 0;
#if defined(_WIN32)
    return _spawnl(_P_NOWAIT, role->child, role->child, role->next, (char *)NULL);
#else
    const pid_t pid = fork();
    if (pid == 0) {
        execl(role->child, role->child, role->next, (char *)NULL);
        _exit(7);
    }
    return pid;
#endif
}

static int joined(intptr_t child) {
    if (!child) return 1;
    int status = 0;
#if defined(_WIN32)
    return _cwait(&status, child, _WAIT_CHILD) != -1 && status == 0;
#else
    pid_t result;
    do { result = waitpid((pid_t)child, &status, 0); } while (result < 0 && errno == EINTR);
    return result == child && WIFEXITED(status) && WEXITSTATUS(status) == 0;
#endif
}

static int produce(const Role *role) {
    FILE *file = fopen(role->output, "wbx");
    if (!file) return 0;
    uint32_t buffer[16384], state = role->blocks;
    int ok = 1;
    for (unsigned n = 0; ok && n < role->blocks; ++n) {
        for (size_t i = 0; i < sizeof buffer / sizeof *buffer; ++i) {
            state = state * 1664525u + 1013904223u;
            buffer[i] = state;
        }
        ok = fwrite(buffer, 1, sizeof buffer, file) == sizeof buffer;
    }
    ok = ok && fflush(file) == 0 && QA_SYNC(file) == 0;
    if (fclose(file) != 0 || !ok) return 0;
    return mark(role->done);
}

int main(int argc, char **argv) {
    if (argc != 2 || !getenv("AGENTMETER_TEST_HOME") || !present(".agentmeter-test")) return 2;
    if (!strcmp(argv[1], "--plan")) {
        for (size_t i = 0; i < sizeof roles / sizeof *roles; ++i)
            printf("%s %u\n", roles[i].name, roles[i].blocks);
        return 0;
    }
    const Role *role = NULL;
    for (size_t i = 0; i < sizeof roles / sizeof *roles; ++i)
        if (!strcmp(roles[i].name, argv[1])) role = &roles[i];
    if (!role) return 2;
#if defined(__linux__)
    // A new scope can have an empty io.stat until its first charge. Only
    // the optional cgroup fixture primes the disk before publishing its PID.
    if (role == &roles[0] && present(".cgroup-prime")) {
        const Role prime = {"prime", NULL, "prime.bin", "prime.done", NULL, NULL, 1};
        if (!produce(&prime)) return 8;
    }
#endif
    FILE *ready = fopen(role->ready, "wbx");
    if (!ready || fprintf(ready, "%ld", (long)QA_PID()) <= 0 || fclose(ready) != 0) return 3;
    intptr_t child = launch(role);
    if (child == -1) return 4;
    int wrote = 0;
    for (int tick = 0; tick < 2000; ++tick) {
        if (present("finish")) break;
        if (!wrote && present("begin")) {
            if (!produce(role)) break;
            wrote = 1;
        }
#if defined(__linux__)
        if (wrote && present("reap")) {
            if (!strcmp(role->name, "compiler")) break;
            if (child && !strcmp(role->name, "build")) {
                if (!joined(child) || !mark("reaped")) return 6;
                child = 0;
            }
        }
#endif
        pause_tick();
    }
    return joined(child) && wrote ? 0 : 5;
}
