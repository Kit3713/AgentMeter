#include "GuardSeal.h"
#include <string.h>

#if defined(__APPLE__)
#include <CoreFoundation/CoreFoundation.h>
#include <Security/Security.h>
#elif defined(_WIN32)
#define WIN32_LEAN_AND_MEAN
#include <windows.h>
#include <bcrypt.h>
#elif defined(__linux__) && __has_include(<openssl/evp.h>) && __has_include(<openssl/rsa.h>)
#include <openssl/evp.h>
#include <openssl/rsa.h>
#if OPENSSL_VERSION_MAJOR >= 3
#define AM_GUARD_EVP 1
#include <dlfcn.h>
#include <pthread.h>

// Match FleetPrivacy.c. Loading is optional and only happens on the first
// valid request. Install the table atomically after every symbol resolves.
#define AM_GUARD_FUNCTIONS(F) \
    F(d2i_PublicKey) F(EVP_PKEY_free) F(EVP_PKEY_CTX_new_from_pkey) F(EVP_PKEY_CTX_free) \
    F(EVP_PKEY_public_check) F(EVP_PKEY_encrypt_init) F(EVP_PKEY_CTX_set_rsa_padding) \
    F(EVP_PKEY_CTX_set_rsa_oaep_md_name) F(EVP_PKEY_CTX_set_rsa_mgf1_md_name) F(EVP_PKEY_encrypt)

static pthread_once_t once = PTHREAD_ONCE_INIT;
static struct GuardProvider {
#define AM_FIELD(name) __typeof__(&name) name;
    AM_GUARD_FUNCTIONS(AM_FIELD)
#undef AM_FIELD
} provider;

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
        struct GuardProvider candidate = {0};
#define AM_RESOLVE(name) \
        candidate.name = (__typeof__(candidate.name))dlsym(library, #name); \
        if (!candidate.name) goto incomplete;
        AM_GUARD_FUNCTIONS(AM_RESOLVE)
#undef AM_RESOLVE
        provider = candidate;
        return;
    incomplete:
        dlclose(library);
    }
}
#undef AM_GUARD_FUNCTIONS
#endif
#endif

enum { modulusBytes = 384, payloadLimit = 300 };

int32_t am_guard_seal(const uint8_t *modulus, size_t modulus_size,
                      const uint8_t *input, size_t input_size,
                      uint8_t *output, size_t output_size) {
    if (!modulus || modulus_size != modulusBytes || !input || !input_size ||
        input_size > payloadLimit || !output || output_size != modulusBytes) return 0;
    // Reject short, even and uniform placeholder values before key import.
    if (!(modulus[0] & 0x80u) || !(modulus[modulusBytes - 1] & 1u) ||
        memcmp(modulus, modulus + 1, modulusBytes - 1) == 0) return 0;

#if defined(__APPLE__) || defined(AM_GUARD_EVP)
    // PKCS #1 RSAPublicKey in DER. The leading 00 encodes a positive INTEGER.
    // Only the fixed public-key envelope is assembled here. All OAEP handling
    // and randomness are provided by the system encryption API.
    const uint8_t prefix[] = { 0x30, 0x82, 0x01, 0x8a, 0x02, 0x82, 0x01, 0x81, 0 };
    const uint8_t exponent[] = { 0x02, 0x03, 0x01, 0x00, 0x01 };
    uint8_t der[sizeof prefix + modulusBytes + sizeof exponent];
    memcpy(der, prefix, sizeof prefix);
    memcpy(der + sizeof prefix, modulus, modulusBytes);
    memcpy(der + sizeof prefix + modulusBytes, exponent, sizeof exponent);
#endif

#if defined(__APPLE__)
    const void *keys[] = { kSecAttrKeyType, kSecAttrKeyClass };
    const void *values[] = { kSecAttrKeyTypeRSA, kSecAttrKeyClassPublic };
    CFDictionaryRef attributes = CFDictionaryCreate(kCFAllocatorDefault, keys, values, 2,
        &kCFTypeDictionaryKeyCallBacks, &kCFTypeDictionaryValueCallBacks);
    CFDataRef encoded = CFDataCreate(kCFAllocatorDefault, der, sizeof der);
    SecKeyRef key = attributes && encoded ? SecKeyCreateWithData(encoded, attributes, NULL) : NULL;
    if (encoded) CFRelease(encoded);
    if (attributes) CFRelease(attributes);
    if (!key) return 0;
    SecKeyAlgorithm algorithm = kSecKeyAlgorithmRSAEncryptionOAEPSHA256;
    CFDataRef clear = CFDataCreateWithBytesNoCopy(kCFAllocatorDefault, input, (CFIndex)input_size, kCFAllocatorNull);
    CFDataRef sealed = clear && SecKeyGetBlockSize(key) == modulusBytes &&
        SecKeyIsAlgorithmSupported(key, kSecKeyOperationTypeEncrypt, algorithm)
        ? SecKeyCreateEncryptedData(key, algorithm, clear, NULL) : NULL;
    const int ok = sealed && CFDataGetLength(sealed) == modulusBytes;
    if (ok) memcpy(output, CFDataGetBytePtr(sealed), modulusBytes);
    if (sealed) CFRelease(sealed);
    if (clear) CFRelease(clear);
    CFRelease(key);
    return ok;
#elif defined(_WIN32)
    // BCRYPT_RSAPUBLIC_BLOB stores the big-endian exponent, then the modulus.
    struct {
        BCRYPT_RSAKEY_BLOB header;
        UCHAR bytes[3 + modulusBytes];
    } blob = { { BCRYPT_RSAPUBLIC_MAGIC, 3072, 3, modulusBytes, 0, 0 }, { 1, 0, 1 } };
    memcpy(blob.bytes + 3, modulus, modulusBytes);
    BCRYPT_ALG_HANDLE algorithm = NULL;
    BCRYPT_KEY_HANDLE key = NULL;
    BCRYPT_OAEP_PADDING_INFO padding = { BCRYPT_SHA256_ALGORITHM, NULL, 0 };
    UCHAR sealed[modulusBytes];
    ULONG written = 0;
    if (!BCRYPT_SUCCESS(BCryptOpenAlgorithmProvider(&algorithm, BCRYPT_RSA_ALGORITHM, NULL, 0))) return 0;
    const int ok = BCRYPT_SUCCESS(BCryptImportKeyPair(algorithm, NULL, BCRYPT_RSAPUBLIC_BLOB, &key,
        (PUCHAR)&blob, (ULONG)(sizeof blob.header + sizeof blob.bytes), 0)) &&
        BCRYPT_SUCCESS(BCryptEncrypt(key, (PUCHAR)input, (ULONG)input_size, &padding, NULL, 0,
                                    sealed, modulusBytes, &written, BCRYPT_PAD_OAEP)) &&
        written == modulusBytes;
    if (ok) memcpy(output, sealed, modulusBytes);
    if (key) BCryptDestroyKey(key);
    BCryptCloseAlgorithmProvider(algorithm, 0);
    return ok;
#elif defined(AM_GUARD_EVP)
    if (pthread_once(&once, load_provider) || !provider.d2i_PublicKey) return 0;
    const unsigned char *cursor = der;
    EVP_PKEY *key = provider.d2i_PublicKey(EVP_PKEY_RSA, NULL, &cursor, sizeof der);
    if (!key) return 0;
    EVP_PKEY_CTX *ctx = provider.EVP_PKEY_CTX_new_from_pkey(NULL, key, NULL);
    uint8_t sealed[modulusBytes];
    size_t written = sizeof sealed;
    const int ok = cursor == der + sizeof der && ctx &&
        provider.EVP_PKEY_public_check(ctx) == 1 &&
        provider.EVP_PKEY_encrypt_init(ctx) == 1 &&
        provider.EVP_PKEY_CTX_set_rsa_padding(ctx, RSA_PKCS1_OAEP_PADDING) > 0 &&
        provider.EVP_PKEY_CTX_set_rsa_oaep_md_name(ctx, "SHA256", NULL) > 0 &&
        provider.EVP_PKEY_CTX_set_rsa_mgf1_md_name(ctx, "SHA256", NULL) > 0 &&
        provider.EVP_PKEY_encrypt(ctx, sealed, &written, input, input_size) == 1 &&
        written == modulusBytes;
    if (ok) memcpy(output, sealed, modulusBytes);
    if (ctx) provider.EVP_PKEY_CTX_free(ctx);
    provider.EVP_PKEY_free(key);
    return ok;
#else
    return 0;
#endif
}
