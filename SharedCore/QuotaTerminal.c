#if defined(__linux__) || defined(__APPLE__)
#include "AgentMeterCore.h"
#include <fcntl.h>
#include <unistd.h>
#ifdef __APPLE__
#include <util.h>
#else
#include <pty.h>
#endif

// A private terminal for a single, optional provider check. Both descriptors
// belong to the caller. Never attach to an existing process or terminal.
int am_quota_terminal(int *master, int *slave) {
    struct winsize screen = {.ws_row = 48, .ws_col = 140};
    if (!master || !slave || openpty(master, slave, NULL, NULL, &screen) < 0) return -1;
    if (fcntl(*master, F_SETFD, FD_CLOEXEC) < 0 || fcntl(*slave, F_SETFD, FD_CLOEXEC) < 0) {
        close(*master);
        close(*slave);
        return -1;
    }
    return 0;
}
#endif

#ifdef _WIN32
#define WIN32_LEAN_AND_MEAN
#include <windows.h>
#include <stdint.h>
#include <limits.h>
#include <wchar.h>
#include "AgentMeterCore.h"

// Only the child created here owns this private pseudoconsole. There is no
// shell, existing terminal, inherited handle or input written to the client.
int am_quota_claude_windows(const uint16_t *path, const uint16_t *directory,
                            uint16_t *environment, uint8_t *out, int capacity,
                            int milliseconds, AMQuotaReady ready) {
    if (!path || !*path || !directory || !environment || !out || capacity <= 0 ||
        capacity > 262144 || milliseconds <= 0 || milliseconds > 30000) return -1;
    if (path[1] != L':' || (path[2] != L'\\' && path[2] != L'/')) return -1;
    HANDLE input = NULL, writer = NULL, reader = NULL, output = NULL;
    HPCON terminal = NULL;
    PROCESS_INFORMATION child = {0};
    STARTUPINFOEXW startup = {0};
    SIZE_T size = 0;
    COORD screen = {140, 48};
    int initialized = 0, result = -1, n = 0, parsed = 0;
    DWORD status = ERROR_SUCCESS;
    HRESULT hr;
    ULONGLONG started, last;
    // argv[0] must name the executable that was actually resolved. Keep all
    // arguments literal, including the empty allowlist argument to --tools.
    const wchar_t arguments[] = L"\" --safe-mode --strict-mcp-config --no-chrome --tools \"\" -- /usage";
    const size_t length = wcslen((LPCWSTR)path);
    if (length + 1 + ARRAYSIZE(arguments) > 32767 || wcschr((LPCWSTR)path, L'"')) return -1;
    wchar_t command[32768];
    command[0] = L'"';
    memcpy(command + 1, path, length * sizeof(wchar_t));
    memcpy(command + 1 + length, arguments, sizeof(arguments));
    if (!CreatePipe(&input, &writer, NULL, 0) || !CreatePipe(&reader, &output, NULL, 0)) goto done;
    hr = CreatePseudoConsole(screen, input, output, 0, &terminal);
    if (FAILED(hr)) { SetLastError((DWORD)hr); goto done; }
    InitializeProcThreadAttributeList(NULL, 1, 0, &size);
    if (!size) goto done;
    startup.lpAttributeList = HeapAlloc(GetProcessHeap(), 0, size);
    if (!startup.lpAttributeList || !InitializeProcThreadAttributeList(startup.lpAttributeList, 1, 0, &size))
        goto done;
    initialized = 1;
    if (!UpdateProcThreadAttribute(startup.lpAttributeList, 0, PROC_THREAD_ATTRIBUTE_PSEUDOCONSOLE,
                                   terminal, sizeof(terminal), NULL, NULL)) goto done;
    startup.StartupInfo.cb = sizeof(startup);
    // A redirected parent (CTest, service or GUI launched from a pipe) can
    // leak its standard handles into the new process even with inheritance
    // disabled. Explicit null handles let ConPTY supply all three endpoints.
    // https://github.com/microsoft/terminal/issues/11276
    startup.StartupInfo.dwFlags = STARTF_USESTDHANDLES;
    if (!CreateProcessW((LPCWSTR)path, command, NULL, NULL, FALSE,
                        EXTENDED_STARTUPINFO_PRESENT | CREATE_UNICODE_ENVIRONMENT,
                        environment, (LPCWSTR)directory, &startup.StartupInfo, &child)) goto done;
    CloseHandle(input);
    CloseHandle(output);
    input = output = NULL;
    started = last = GetTickCount64();
    while (GetTickCount64() - started < (ULONGLONG)milliseconds) {
        DWORD available = 0, read = 0;
        if (!PeekNamedPipe(reader, NULL, 0, NULL, &available, NULL)) break;
        if (available > 0) {
            if (available > (DWORD)(capacity - n)) { SetLastError(ERROR_INSUFFICIENT_BUFFER); goto done; }
            if (!ReadFile(reader, out + n, available, &read, NULL) || !read) break;
            n += (int)read;
            last = GetTickCount64();
            continue;
        }
        if (n != parsed && GetTickCount64() - last >= 600 && ready) {
            parsed = n;
            if (ready(out, n)) break;
        }
        // ConPTY can emit a final frame after the child has exited.
        if (WaitForSingleObject(child.hProcess, 50) == WAIT_OBJECT_0) {
            if (GetTickCount64() - last >= 600) break;
            Sleep(10);
        }
    }
    result = n;

done:
    // Preserve failures across cleanup. A client that rejected its arguments
    // may exit before conhost has delivered even the first full screen.
    if (result < 0) status = GetLastError();
    else if (child.hProcess && WaitForSingleObject(child.hProcess, 0) == WAIT_OBJECT_0) {
        DWORD code;
        if (GetExitCodeProcess(child.hProcess, &code) && code != 0) {
            status = code;
            result = -1;
        }
    }
    // Pre-24H2 ClosePseudoConsole waits for output to drain. Closing our read
    // side first prevents a final frame from blocking shutdown.
    if (reader) CloseHandle(reader);
    if (writer) CloseHandle(writer);
    if (input) CloseHandle(input);
    if (output) CloseHandle(output);
    if (child.hProcess && WaitForSingleObject(child.hProcess, 0) == WAIT_TIMEOUT) {
        TerminateProcess(child.hProcess, 1);
        WaitForSingleObject(child.hProcess, 1000);
    }
    if (child.hThread) CloseHandle(child.hThread);
    if (child.hProcess) CloseHandle(child.hProcess);
    if (terminal) ClosePseudoConsole(terminal);
    if (initialized) DeleteProcThreadAttributeList(startup.lpAttributeList);
    if (startup.lpAttributeList) HeapFree(GetProcessHeap(), 0, startup.lpAttributeList);
    SetLastError(status);
    return result;
}
#endif
