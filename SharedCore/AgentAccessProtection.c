#include "AgentAccessProtection.h"

#if defined(_WIN32)
#define WIN32_LEAN_AND_MEAN
#include <windows.h>
#include <dpapi.h>
#include <shlobj.h>
#include <string.h>
#include <wchar.h>
#endif

size_t am_access_local_data(uint16_t *output, size_t capacity) {
#if defined(_WIN32)
    if (!output || capacity < 2) return 0;
    PWSTR root = NULL;
    size_t count = 0;
    if (SUCCEEDED(SHGetKnownFolderPath(&FOLDERID_LocalAppData, KF_FLAG_DONT_VERIFY, NULL, &root)) && root) {
        size_t length = wcslen(root);
        if (length < capacity) {
            memcpy(output, root, (length + 1) * sizeof(*output));
            count = length;
        }
    }
    CoTaskMemFree(root);
    return count;
#else
    (void)output; (void)capacity;
    return 0;
#endif
}

enum { clear_limit = 512, sealed_limit = 8192, bucket_count = 24 };

static size_t bucket(int seal, int32_t slot, const uint8_t *input, size_t length,
                     uint8_t *output, size_t capacity) {
    if (slot < 0 || slot >= bucket_count || !input || !output || !length ||
        length > (seal ? clear_limit : sealed_limit) ||
        capacity != (seal ? sealed_limit : clear_limit)) return 0;
#if defined(_WIN32)
    // Public purpose and slot binding, never a key or identifying information.
    // DPAPI supplies all key management. Omit CRYPTPROTECT_LOCAL_MACHINE.
    uint8_t purpose[] = "AgentMeter/access-counts/v1/";
    purpose[sizeof purpose - 1] = (uint8_t)slot;
    DATA_BLOB context = { (DWORD)sizeof purpose, purpose };
    DATA_BLOB source = { (DWORD)length, (BYTE *)input };
    DATA_BLOB result = { 0, NULL };
    const DWORD flags = CRYPTPROTECT_UI_FORBIDDEN;
    const BOOL ok = seal ? CryptProtectData(&source, NULL, &context, NULL, NULL, flags, &result)
                         : CryptUnprotectData(&source, NULL, &context, NULL, NULL, flags, &result);
    size_t written = 0;
    if (result.pbData) {
        if (ok && result.cbData && result.cbData <= capacity) {
            written = result.cbData;
            memcpy(output, result.pbData, written);
        }
        SecureZeroMemory(result.pbData, result.cbData);
        LocalFree(result.pbData);
    }
    return written;
#else
    return 0;
#endif
}

size_t am_access_bucket_seal(int32_t slot, const uint8_t *input, size_t length,
                             uint8_t *output, size_t capacity) {
    return bucket(1, slot, input, length, output, capacity);
}

size_t am_access_bucket_open(int32_t slot, const uint8_t *input, size_t length,
                             uint8_t *output, size_t capacity) {
    return bucket(0, slot, input, length, output, capacity);
}
