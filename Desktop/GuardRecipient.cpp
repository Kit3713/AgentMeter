#include "GuardRecipient.h"

#include <array>
#include <cstring>
#include <memory>
#include <mutex>

#if defined(Q_OS_WIN)
#include <qt_windows.h>
#include <bcrypt.h>
#include <ncrypt.h>
#elif defined(AGENTMETER_GUARD_OPENSSL) && (defined(Q_OS_LINUX) || defined(AM_GUARD_RECIPIENT_TEST_HOST))
#define AM_SESSION_RECIPIENT 1
#include <openssl/bn.h>
#include <openssl/core_names.h>
#include <openssl/crypto.h>
#include <openssl/evp.h>
#include <openssl/rsa.h>
#endif

namespace GuardRecipient {
namespace {
constexpr int modulusBytes = 384;

Result fail(const char *reason) { return {{}, QString::fromLatin1(reason)}; }
Result unavailable() { return fail("A protected operator key is unavailable on this computer."); }
Result cannotOpen() { return fail("This sealed review could not be opened with the selected operator key."); }

// One active operation. Never queue old approvals behind an OS dialog.
// The state lock is held only for a generation check or a session-key swap.
std::mutex state;
quint64 generation = 0;
#ifdef AM_SESSION_RECIPIENT
using Key = std::shared_ptr<EVP_PKEY>;
Key session;
#endif

#if defined(Q_OS_WIN) || defined(AM_SESSION_RECIPIENT)
constexpr int limit = 300;
std::mutex operation;
Result expired() { return fail("Review authorization expired. Request a new review."); }

struct Plaintext {
    std::array<unsigned char, modulusBytes> buffer{};
    ~Plaintext() {
#ifdef Q_OS_WIN
        SecureZeroMemory(buffer.data(), buffer.size());
#else
        OPENSSL_cleanse(buffer.data(), buffer.size());
#endif
    }
    Result result(size_t size, quint64 expected) const {
        if (size == 0 || size > limit) return cannotOpen();
        std::lock_guard<std::mutex> guard(state);
        if (expected != generation) return expired();
        return {QByteArray(reinterpret_cast<const char *>(buffer.data()), qsizetype(size)), {}};
    }
};
#endif

#ifdef Q_OS_WIN
// Never enumerate keys or open an arbitrary name from a remote report.
constexpr wchar_t keyName[] = L"AgentMeter.OperatorReview.RSA3072.v1";
constexpr DWORD protection = NCRYPT_UI_PROTECT_KEY_FLAG | NCRYPT_UI_FORCE_HIGH_PROTECTION_FLAG;

struct Handles {
    NCRYPT_PROV_HANDLE provider = 0;
    NCRYPT_KEY_HANDLE key = 0;
    ~Handles() {
        if (key) NCryptFreeObject(key);
        if (provider) NCryptFreeObject(provider);
    }
};

template <typename T> bool set(NCRYPT_HANDLE handle, LPCWSTR property, T value) {
    return NCryptSetProperty(handle, property, reinterpret_cast<PBYTE>(&value),
                            static_cast<DWORD>(sizeof(T)), 0) == ERROR_SUCCESS;
}

bool matches(NCRYPT_KEY_HANDLE key, LPCWSTR property, DWORD expected) {
    DWORD value = 0, bytes = 0;
    return NCryptGetProperty(key, property, reinterpret_cast<PBYTE>(&value), sizeof(value),
                             &bytes, NCRYPT_SILENT_FLAG) == ERROR_SUCCESS &&
           bytes == sizeof(value) && value == expected;
}

bool protectedKey(NCRYPT_KEY_HANDLE key) {
    // Policy includes variable-length trailing strings. Only read the fixed
    // version and flags, never a returned name, description or pointer.
    alignas(NCRYPT_UI_POLICY) std::array<unsigned char,4096> buffer{};
    DWORD size = 0;
    if (NCryptGetProperty(key, NCRYPT_UI_POLICY_PROPERTY, buffer.data(), DWORD(buffer.size()),
                          &size, NCRYPT_SILENT_FLAG) != ERROR_SUCCESS ||
        size < sizeof(NCRYPT_UI_POLICY) || size > buffer.size()) return false;
    NCRYPT_UI_POLICY policy{};
    std::memcpy(&policy, buffer.data(), sizeof(policy));
    return policy.dwVersion == 1 && policy.dwFlags == protection &&
           matches(key, NCRYPT_EXPORT_POLICY_PROPERTY, 0) &&
           matches(key, NCRYPT_KEY_USAGE_PROPERTY, NCRYPT_ALLOW_DECRYPT_FLAG) &&
           matches(key, NCRYPT_LENGTH_PROPERTY, modulusBytes * 8);
}

bool ownerWindow(HWND window) {
    DWORD process = 0;
    return window && GetWindowThreadProcessId(window, &process) != 0 &&
           process == GetCurrentProcessId() && IsWindowVisible(window);
}

bool acquire(Handles &handles, HWND window, bool pairing) {
    if (!ownerWindow(window) ||
        NCryptOpenStorageProvider(&handles.provider, MS_KEY_STORAGE_PROVIDER, 0) != ERROR_SUCCESS ||
        !set(handles.provider, NCRYPT_WINDOW_HANDLE_PROPERTY, window)) return false;
    auto &key = handles.key;
    const auto status = NCryptOpenKey(handles.provider, &key, keyName, 0, 0);
    if (status == NTE_BAD_KEYSET && pairing) {
        // No overwrite, machine-key or legacy export flags. An unrecognized
        // existing key cannot be replaced or silently downgraded.
        NCRYPT_UI_POLICY policy{1, protection, L"Protect AgentMeter operator reviews",
                                L"AgentMeter operator review", L"Open a sealed AgentMeter review."};
        if (NCryptCreatePersistedKey(handles.provider, &key, BCRYPT_RSA_ALGORITHM,
                                     keyName, 0, 0) != ERROR_SUCCESS ||
            !set(key, NCRYPT_WINDOW_HANDLE_PROPERTY, window) ||
            !set(key, NCRYPT_LENGTH_PROPERTY, DWORD(modulusBytes * 8)) ||
            !set(key, NCRYPT_KEY_USAGE_PROPERTY, DWORD(NCRYPT_ALLOW_DECRYPT_FLAG)) ||
            !set(key, NCRYPT_EXPORT_POLICY_PROPERTY, DWORD(0)) ||
            !set(key, NCRYPT_UI_POLICY_PROPERTY, policy) ||
            NCryptFinalizeKey(key, 0) != ERROR_SUCCESS) return false;
    } else if (status != ERROR_SUCCESS || !set(key, NCRYPT_WINDOW_HANDLE_PROPERTY, window)) {
        return false;
    }
    return protectedKey(key);
}

QByteArray publicPart(NCRYPT_KEY_HANDLE key) {
    constexpr size_t header = sizeof(BCRYPT_RSAKEY_BLOB);
    constexpr std::array<unsigned char,3> exponent{1,0,1};
    std::array<unsigned char,header + exponent.size() + modulusBytes> blob{};
    DWORD count = 0;
    if (NCryptExportKey(key, 0, BCRYPT_RSAPUBLIC_BLOB, nullptr, blob.data(), DWORD(blob.size()),
                        &count, NCRYPT_SILENT_FLAG) != ERROR_SUCCESS || count != blob.size()) return {};
    BCRYPT_RSAKEY_BLOB info{};
    std::memcpy(&info, blob.data(), header);
    if (info.Magic != BCRYPT_RSAPUBLIC_MAGIC || info.BitLength != modulusBytes * 8 ||
        info.cbPublicExp != exponent.size() || info.cbModulus != modulusBytes ||
        info.cbPrime1 || info.cbPrime2 ||
        std::memcmp(blob.data()+header, exponent.data(), exponent.size()) != 0) return {};
    return QByteArray(reinterpret_cast<const char *>(blob.data()+header+exponent.size()), modulusBytes);
}

Result perform(quintptr window, quint64 epoch, const QByteArray *expected, const QByteArray *sealed) {
    const auto owner = reinterpret_cast<HWND>(window);
    Handles handles;
    if (!acquire(handles, owner, !expected)) return unavailable();
    const auto modulus = publicPart(handles.key);
    if (modulus.isEmpty()) return unavailable();
    {
        std::lock_guard<std::mutex> guard(state);
        if (generation != epoch) return expired();
        if (!expected) return {modulus, {}};
    }
    if (*expected != modulus || !ownerWindow(owner)) return cannotOpen();
    // Reopen on every operation and never supply a PIN. This is the only
    // private-key call, with UI enabled and a verified high-protection policy.
    BCRYPT_OAEP_PADDING_INFO padding{BCRYPT_SHA256_ALGORITHM, nullptr, 0};
    Plaintext plain;
    auto input = *sealed;
    DWORD size = 0;
    if (NCryptDecrypt(handles.key, reinterpret_cast<PBYTE>(input.data()), DWORD(input.size()),
                      &padding, plain.buffer.data(), DWORD(plain.buffer.size()), &size,
                      NCRYPT_PAD_OAEP_FLAG) != ERROR_SUCCESS) return cannotOpen();
    return plain.result(size, epoch);
}
#elif defined(AM_SESSION_RECIPIENT)
// Session key stays in the provider's memory. No private encoding, file,
// keyring lookup, passphrase, persistent fallback or cross-process handle.
QByteArray publicPart(EVP_PKEY *key) {
    BIGNUM *n = nullptr, *e = nullptr;
    const bool valid = EVP_PKEY_get_bn_param(key, OSSL_PKEY_PARAM_RSA_N, &n) == 1 &&
                       EVP_PKEY_get_bn_param(key, OSSL_PKEY_PARAM_RSA_E, &e) == 1 &&
                       BN_num_bits(n) == modulusBytes * 8 && BN_is_word(e, RSA_F4);
    QByteArray value(modulusBytes, Qt::Uninitialized);
    const int length = valid ? BN_bn2binpad(n, reinterpret_cast<unsigned char *>(value.data()), modulusBytes) : -1;
    BN_free(n);
    BN_free(e);
    return length == modulusBytes ? value : QByteArray{};
}

Result perform(quintptr, quint64 epoch, const QByteArray *expected, const QByteArray *sealed) {
    Key key;
    {
        std::lock_guard<std::mutex> guard(state);
        if (generation != epoch) return expired();
        key = session;
    }
    if (!key) {
        if (expected) return fail("This desktop session has no operator key. Pair again for new reviews.");
        key = Key(EVP_PKEY_Q_keygen(nullptr, nullptr, "RSA", size_t(modulusBytes * 8)), EVP_PKEY_free);
        if (!key) return unavailable();
    }
    const auto modulus = publicPart(key.get());
    if (modulus.isEmpty()) return unavailable();
    {
        std::lock_guard<std::mutex> guard(state);
        if (generation != epoch) return expired();
        if (!expected) {
            session = key;
            return {modulus, {}};
        }
    }
    if (*expected != modulus) return cannotOpen();
    std::unique_ptr<EVP_PKEY_CTX, decltype(&EVP_PKEY_CTX_free)>
        context(EVP_PKEY_CTX_new_from_pkey(nullptr, key.get(), nullptr), EVP_PKEY_CTX_free);
    auto *ctx = context.get();
    Plaintext plain;
    size_t size = plain.buffer.size();
    if (!ctx || EVP_PKEY_decrypt_init(ctx) <= 0 ||
        EVP_PKEY_CTX_set_rsa_padding(ctx, RSA_PKCS1_OAEP_PADDING) <= 0 ||
        EVP_PKEY_CTX_set_rsa_oaep_md(ctx, EVP_sha256()) <= 0 ||
        EVP_PKEY_CTX_set_rsa_mgf1_md(ctx, EVP_sha256()) <= 0 ||
        EVP_PKEY_decrypt(ctx, plain.buffer.data(), &size,
                         reinterpret_cast<const unsigned char *>(sealed->constData()),
                         size_t(sealed->size())) <= 0) return cannotOpen();
    return plain.result(size, epoch);
}
#endif

Result request(quintptr window, const Approval &approval, const QByteArray *modulus, const QByteArray *sealed) {
#if defined(Q_OS_WIN) || defined(AM_SESSION_RECIPIENT)
    std::unique_lock<std::mutex> single(operation, std::try_to_lock);
    if (!single.owns_lock()) return fail("Another operator review is in progress.");
    quint64 epoch;
    {
        std::lock_guard<std::mutex> guard(state);
        epoch = generation;
    }
    if (!approval || !approval()) return expired();
    {
        std::lock_guard<std::mutex> guard(state);
        if (generation != epoch) return expired();
    }
    return perform(window, epoch, modulus, sealed);
#else
    Q_UNUSED(window)
    Q_UNUSED(approval)
    Q_UNUSED(modulus)
    Q_UNUSED(sealed)
    return unavailable();
#endif
}
} // namespace

bool supported() {
#if defined(Q_OS_WIN) || defined(AM_SESSION_RECIPIENT)
    return true;
#else
    return false;
#endif
}

QByteArray existingPublicKey() {
#if defined(Q_OS_WIN) || defined(AM_SESSION_RECIPIENT)
    std::unique_lock<std::mutex> single(operation, std::try_to_lock);
    if (!single.owns_lock()) return {};
#endif
#ifdef Q_OS_WIN
    Handles handles;
    if (NCryptOpenStorageProvider(&handles.provider, MS_KEY_STORAGE_PROVIDER, 0) != ERROR_SUCCESS ||
        NCryptOpenKey(handles.provider, &handles.key, keyName, 0, NCRYPT_SILENT_FLAG) != ERROR_SUCCESS ||
        !protectedKey(handles.key)) return {};
    return publicPart(handles.key);
#elif defined(AM_SESSION_RECIPIENT)
    std::lock_guard<std::mutex> guard(state);
    return session ? publicPart(session.get()) : QByteArray{};
#else
    return {};
#endif
}

Result pair(quintptr window, const Approval &approval) {
    return request(window, approval, nullptr, nullptr);
}

Result open(quintptr window, const QByteArray &modulus, const QByteArray &sealed, const Approval &approval) {
    if (modulus.size() != modulusBytes || sealed.size() != modulusBytes) return cannotOpen();
    return request(window, approval, &modulus, &sealed);
}

void forget() {
    std::lock_guard<std::mutex> guard(state);
    ++generation;
#ifdef AM_SESSION_RECIPIENT
    session.reset();
#endif
}
} // namespace GuardRecipient
