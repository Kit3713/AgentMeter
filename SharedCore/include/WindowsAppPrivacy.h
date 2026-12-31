#ifndef AM_WINDOWS_APP_PRIVACY_H
#define AM_WINDOWS_APP_PRIVACY_H
#include <stdbool.h>
#include <stdint.h>
#ifdef __cplusplus
extern "C" {
#endif

#ifdef _WIN32
// No caller-supplied package families, file names or paths. The adapter
// examines only the known install locations of these desktop applications.
enum {
    AM_APP_CODEX_DESKTOP=1, AM_APP_CHATGPT, AM_APP_CLAUDE_DESKTOP,
    AM_APP_CURSOR, AM_APP_ANTIGRAVITY, AM_APP_OLLAMA, AM_APP_LMSTUDIO,
    AM_APP_WINDSURF, AM_APP_GPT4ALL
};
// True denotes registration for the current user. A returned byte count of
// zero means the manifest could not be checked, even if registered.
bool am_windows_app_package(int32_t app, uint8_t *manifest, uint32_t *bytes);
bool am_windows_app_desktop(int32_t app);

// The inventory reader accepts additional fixed tool IDs. These do not
// extend the package or application privacy allowlists above.
enum {
    AM_TOOL_GROK=100, AM_TOOL_AGY, AM_TOOL_ANTIGRAVITY_IDE,
    AM_TOOL_GEMINI_DESKTOP, AM_TOOL_ZED, AM_TOOL_VSCODE,
    AM_TOOL_OPENCODE, AM_TOOL_COPILOT, AM_TOOL_CLAUDE,
    AM_TOOL_CODEX, AM_TOOL_GEMINI, AM_TOOL_LLAMA
};
bool am_windows_tool_version(int32_t tool, char *version, uint32_t capacity);
// Local review only. Returns a verified protected Microsoft executable
// and the current version of a matching per-user portable registration.
// No launcher, package path, registry key or command input is accepted.
bool am_windows_winget_candidate(int32_t tool, char *version, uint32_t capacity,
                                 uint16_t *executable, uint32_t characters);
#endif

#ifdef __cplusplus
}
#endif
#endif
