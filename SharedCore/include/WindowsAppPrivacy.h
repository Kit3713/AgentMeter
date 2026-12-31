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
#endif

#ifdef __cplusplus
}
#endif
#endif
