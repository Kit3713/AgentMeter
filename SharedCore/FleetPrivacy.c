#include "FleetPrivacy.h"

#if defined(__APPLE__)
#include <CommonCrypto/CommonHMAC.h>
#include <CommonCrypto/CommonDigest.h>
#elif defined(_WIN32)
#define WIN32_LEAN_AND_MEAN
#include <windows.h>
#include <bcrypt.h>
#elif defined(__linux__) && __has_include(<openssl/evp.h>)
#include <openssl/evp.h>
#if OPENSSL_VERSION_MAJOR >= 3
#define AM_FLEET_EVP 1
#include <dlfcn.h>
#include <pthread.h>

// Linux CLI packages use the OS implementation on demand. An older machine
// can still report aggregates without an OpenSSL 3 startup dependency.
static pthread_once_t once = PTHREAD_ONCE_INIT;
static __typeof__(&EVP_Q_mac) mac;
static __typeof__(&EVP_Q_digest) digest;
static void load_provider(void) {
    static const char *const paths[] = {
#if defined(__x86_64__)
        "/usr/lib/x86_64-linux-gnu/libcrypto.so.3",
#elif defined(__aarch64__)
        "/usr/lib/aarch64-linux-gnu/libcrypto.so.3",
#endif
        "/usr/lib64/libcrypto.so.3", "/lib64/libcrypto.so.3", "/usr/lib/libcrypto.so.3"
    };
    for (size_t i = 0; i < sizeof paths / sizeof *paths; ++i) {
        void *library = dlopen(paths[i], RTLD_NOW | RTLD_LOCAL);
        if (!library) continue;
        mac = (__typeof__(mac))dlsym(library, "EVP_Q_mac");
        digest = (__typeof__(&EVP_Q_digest))dlsym(library, "EVP_Q_digest");
        if (mac) return;
        digest = NULL;
        dlclose(library);
    }
}
#endif
#endif

// The updater supplies a read-only mapping of an already bounded release
// asset. Share the same OS providers as the existing Fleet integrity checks.
int32_t am_update_sha256(const uint8_t *input, size_t size, uint8_t *output, size_t capacity) {
    if (!input || !size || size > 192u * 1024u * 1024u || !output || capacity != 32) return 0;
#if defined(__APPLE__)
    return CC_SHA256(input, (CC_LONG)size, output) == output;
#elif defined(_WIN32)
    BCRYPT_ALG_HANDLE algorithm = NULL;
    BCRYPT_HASH_HANDLE hash = NULL;
    if (!BCRYPT_SUCCESS(BCryptOpenAlgorithmProvider(&algorithm, BCRYPT_SHA256_ALGORITHM, NULL, 0))) return 0;
    const int ok = BCRYPT_SUCCESS(BCryptCreateHash(algorithm, &hash, NULL, 0, NULL, 0, 0)) &&
                   BCRYPT_SUCCESS(BCryptHashData(hash, (PUCHAR)input, (ULONG)size, 0)) &&
                   BCRYPT_SUCCESS(BCryptFinishHash(hash, output, 32, 0));
    if (hash) BCryptDestroyHash(hash);
    BCryptCloseAlgorithmProvider(algorithm, 0);
    return ok;
#elif defined(AM_FLEET_EVP)
    if (pthread_once(&once, load_provider) || !digest) return 0;
    size_t written = 0;
    return digest(NULL, "SHA256", NULL, input, size, output, &written) && written == 32;
#else
    return 0;
#endif
}

int32_t am_fleet_hmac_sha256(const uint8_t *key, size_t key_count,
                             const uint8_t *input, size_t input_count,
                             uint8_t *output, size_t output_count) {
    // One bounded local finance file plus its revision domain. This is an
    // in-process limit. No file contents are added to Fleet packets.
    if (!key || !key_count || key_count > 1024 || !input || !input_count || input_count > 1048576 + 128 ||
        !output || output_count != 32) return 0;
#if defined(__APPLE__)
    CCHmac(kCCHmacAlgSHA256, key, key_count, input, input_count, output);
    return 1;
#elif defined(_WIN32)
    BCRYPT_ALG_HANDLE algorithm = NULL;
    BCRYPT_HASH_HANDLE hash = NULL;
    if (!BCRYPT_SUCCESS(BCryptOpenAlgorithmProvider(&algorithm, BCRYPT_SHA256_ALGORITHM,
                                                     NULL, BCRYPT_ALG_HANDLE_HMAC_FLAG))) return 0;
    const int ok = BCRYPT_SUCCESS(BCryptCreateHash(algorithm, &hash, NULL, 0, (PUCHAR)key,
                                                    (ULONG)key_count, 0)) &&
                   BCRYPT_SUCCESS(BCryptHashData(hash, (PUCHAR)input, (ULONG)input_count, 0)) &&
                   BCRYPT_SUCCESS(BCryptFinishHash(hash, output, 32, 0));
    if (hash) BCryptDestroyHash(hash);
    BCryptCloseAlgorithmProvider(algorithm, 0);
    return ok;
#elif defined(AM_FLEET_EVP)
    if (pthread_once(&once, load_provider) || !mac) return 0;
    size_t count = 0;
    return mac(NULL, "HMAC", NULL, "SHA256", NULL, key, key_count, input,
               input_count, output, 32, &count) == output && count == 32;
#else
    return 0;
#endif
}
