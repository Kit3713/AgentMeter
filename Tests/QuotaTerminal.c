// Windows transport test. Launch this exact test executable, never a provider.
// Only a synthetic marker is returned through the isolated pseudoconsole.
#define WIN32_LEAN_AND_MEAN
#include <windows.h>
#include <stdio.h>
#include <string.h>
#include "AgentMeterCore.h"

static int ready(const uint8_t *bytes, int count) {
    const char marker[] = "SYNTHETIC-QUOTA";
    int size = (int)sizeof(marker) - 1;
    for (int i = 0; i + size <= count; ++i) if (!memcmp(bytes + i, marker, size)) return 1;
    return 0;
}

static int failure(int code, const char *step) {
    fprintf(stderr, "quota-terminal: %s failed (Win32 %lu)\n", step, (unsigned long)GetLastError());
    return code;
}

int main(int argc, char **argv) {
    if (argc > 1) {
        DWORD mode, count = 0;
        const char *expected[] = {"--safe-mode", "--strict-mcp-config", "--no-chrome", "--tools", "", "--", "/usage"};
        if (argc != 8) return 1000 + argc;
        for (int i = 1; i < argc; ++i) if (strcmp(argv[i], expected[i - 1])) return 1100 + i;
        HANDLE output = GetStdHandle(STD_OUTPUT_HANDLE);
        if (!GetConsoleMode(output, &mode)) return 1200 + (int)GetLastError();
        if (!GetConsoleMode(GetStdHandle(STD_INPUT_HANDLE), &mode)) return 1400 + (int)GetLastError();
        if (!GetConsoleMode(GetStdHandle(STD_ERROR_HANDLE), &mode)) return 1500 + (int)GetLastError();
        // A real CLI writes to the console handle. Use the same path without
        // CRT text-mode buffering, redirection or code page conversion.
        const wchar_t marker[] = L"SYNTHETIC-QUOTA";
        if (!WriteConsoleW(output, marker, ARRAYSIZE(marker) - 1, &count, NULL)
            || count != ARRAYSIZE(marker) - 1) return 1300 + (int)GetLastError();
        Sleep(6000);
        return 0;
    }
    wchar_t path[32768], dir[32768];
    static uint8_t bytes[262144];
    DWORD len = GetModuleFileNameW(NULL, path, 32768);
    if (!len || len >= 32768) return failure(3, "module filename");
    len = GetCurrentDirectoryW(32768, dir);
    if (!len || len >= 32768) return failure(4, "working directory");
    LPWCH env = GetEnvironmentStringsW();
    if (!env) return failure(5, "environment");
    int n = am_quota_claude_windows((const uint16_t *)path, (const uint16_t *)dir,
                                  (uint16_t *)env, bytes, sizeof(bytes), 4000, ready);
    DWORD status = GetLastError();
    FreeEnvironmentStringsW(env);
    if (n <= 0 || !ready(bytes, n)) {
        fprintf(stderr, "quota-terminal: missing synthetic marker. Bytes=%d, Win32/child status=%lu "
                "(1000+argc, 1100+argument, 1200+stdout, 1300+write, 1400+stdin, 1500+stderr).\n",
                n, (unsigned long)status);
        return 6;
    }
    if (am_quota_claude_windows(NULL, NULL, NULL, bytes, sizeof(bytes), 1, ready) != -1)
        return failure(7, "invalid arguments accepted");
    puts("PASS - isolated Windows console, arguments and bounded output");
    return 0;
}
