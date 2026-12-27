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

int main(int argc, char **argv) {
    if (argc > 1) {
        DWORD mode;
        if (argc != 8 || strcmp(argv[1], "--safe-mode") || strcmp(argv[2], "--strict-mcp-config")
            || strcmp(argv[3], "--no-chrome") || strcmp(argv[4], "--tools") || *argv[5]
            || strcmp(argv[6], "--") || strcmp(argv[7], "/usage") ||
            !GetConsoleMode(GetStdHandle(STD_OUTPUT_HANDLE), &mode)) return 2;
        puts("SYNTHETIC-QUOTA");
        fflush(stdout);
        Sleep(6000);
        return 0;
    }
    wchar_t path[32768], dir[32768];
    uint8_t bytes[8192];
    DWORD len = GetModuleFileNameW(NULL, path, 32768);
    if (!len || len >= 32768) return 3;
    len = GetCurrentDirectoryW(32768, dir);
    if (!len || len >= 32768) return 4;
    LPWCH env = GetEnvironmentStringsW();
    if (!env) return 5;
    int n = am_quota_claude_windows((const uint16_t *)path, (const uint16_t *)dir,
                                  (uint16_t *)env, bytes, sizeof(bytes), 4000, ready);
    FreeEnvironmentStringsW(env);
    if (n <= 0 || !ready(bytes, n)) return 6;
    if (am_quota_claude_windows(NULL, NULL, NULL, bytes, sizeof(bytes), 1, ready) != -1) return 7;
    puts("PASS - isolated Windows console, arguments and bounded output");
    return 0;
}
