// A separate desktop fixture. The Windows branch deliberately never supplies
// a real HWND or an approved operation to the Windows key storage provider.
#include "../Desktop/GuardRecipient.h"

#include <cstdio>
#include <cstdlib>
#include <memory>

#if defined(AGENTMETER_GUARD_OPENSSL) && (defined(Q_OS_LINUX) || defined(AM_GUARD_RECIPIENT_TEST_HOST))
#define AM_SESSION_FIXTURE 1
#include <openssl/bn.h>
#include <openssl/core_names.h>
#include <openssl/evp.h>
#include <openssl/param_build.h>
#include <openssl/rsa.h>
#endif

namespace {
void check(bool passed, int line) {
    if (!passed) {
        std::fprintf(stderr, "Guard recipient fixture failed at line %d\n", line);
        std::exit(1);
    }
}
#define CHECK(condition) check((condition), __LINE__)

void rejected(const GuardRecipient::Result &result) {
    CHECK(!result.ok() && result.data.isEmpty() && !result.error.isEmpty());
}

#ifdef AM_SESSION_FIXTURE
// Assemble a fresh public-only key from the exact bytes received by a
// reporter. The session's private handle never enters this test.
QByteArray seal(const QByteArray &modulus, const QByteArray &message, bool matchDigest = true) {
    using Context = std::unique_ptr<EVP_PKEY_CTX, decltype(&EVP_PKEY_CTX_free)>;
    using Number = std::unique_ptr<BIGNUM, decltype(&BN_free)>;
    CHECK(modulus.size() == 384);
    Number n(BN_bin2bn(reinterpret_cast<const unsigned char *>(modulus.constData()), 384, nullptr), BN_free);
    Number e(BN_new(), BN_free);
    CHECK(n && e && BN_num_bits(n.get()) == 3072 && BN_set_word(e.get(), 65537) == 1);
    std::unique_ptr<OSSL_PARAM_BLD, decltype(&OSSL_PARAM_BLD_free)>
        builder(OSSL_PARAM_BLD_new(), OSSL_PARAM_BLD_free);
    CHECK(builder && OSSL_PARAM_BLD_push_BN(builder.get(), OSSL_PKEY_PARAM_RSA_N, n.get()) == 1);
    CHECK(OSSL_PARAM_BLD_push_BN(builder.get(), OSSL_PKEY_PARAM_RSA_E, e.get()) == 1);
    std::unique_ptr<OSSL_PARAM, decltype(&OSSL_PARAM_free)>
        params(OSSL_PARAM_BLD_to_param(builder.get()), OSSL_PARAM_free);
    Context importKey(EVP_PKEY_CTX_new_from_name(nullptr, "RSA", nullptr), EVP_PKEY_CTX_free);
    EVP_PKEY *raw = nullptr;
    CHECK(params && importKey && EVP_PKEY_fromdata_init(importKey.get()) > 0);
    CHECK(EVP_PKEY_fromdata(importKey.get(), &raw, EVP_PKEY_PUBLIC_KEY, params.get()) > 0);
    std::unique_ptr<EVP_PKEY, decltype(&EVP_PKEY_free)> publicKey(raw, EVP_PKEY_free);
    Context encrypt(EVP_PKEY_CTX_new_from_pkey(nullptr, publicKey.get(), nullptr), EVP_PKEY_CTX_free);
    CHECK(encrypt && EVP_PKEY_encrypt_init(encrypt.get()) > 0);
    CHECK(EVP_PKEY_CTX_set_rsa_padding(encrypt.get(), RSA_PKCS1_OAEP_PADDING) > 0);
    CHECK(EVP_PKEY_CTX_set_rsa_oaep_md(encrypt.get(), EVP_sha256()) > 0);
    CHECK(EVP_PKEY_CTX_set_rsa_mgf1_md(encrypt.get(), matchDigest ? EVP_sha256() : EVP_sha384()) > 0);
    QByteArray result(384, Qt::Uninitialized);
    size_t length = 384;
    CHECK(EVP_PKEY_encrypt(encrypt.get(), reinterpret_cast<unsigned char *>(result.data()), &length,
                           reinterpret_cast<const unsigned char *>(message.constData()), size_t(message.size())) > 0);
    CHECK(length == 384);
    return result;
}

GuardRecipient::Approval once() {
    return [remaining = true]() mutable {
        const bool grant = remaining;
        remaining = false;
        return grant;
    };
}

void checkSession() {
    using namespace GuardRecipient;
    CHECK(supported());
    rejected(open(0, QByteArray(384, 0), QByteArray(384, 0), once()));
    const auto pairing = pair(0, once());
    CHECK(pairing.ok() && pairing.data.size() == 384);
    const auto modulus = pairing.data;
    CHECK(pair(0, once()).data == modulus);
    CHECK(existingPublicKey() == modulus);
    const QByteArray review("demo\0event", 10);
    auto sealed = seal(modulus, review);
    auto approval = once();
    CHECK(open(0, modulus, sealed, approval).data == review);
    rejected(open(0, modulus, sealed, approval));
    rejected(open(0, modulus, sealed, {}));
    rejected(open(0, modulus, sealed, [] { return false; }));
    const QByteArray minimum(1, '\0');
    CHECK(open(0, modulus, seal(modulus, minimum), once()).data == minimum);
    const QByteArray boundary(300, 'a');
    CHECK(open(0, modulus, seal(modulus, boundary), once()).data == boundary);
    rejected(open(0, modulus, seal(modulus, QByteArray(301, 'b')), once()));
    rejected(open(0, modulus, seal(modulus, review, false), once()));
    auto wrong = modulus;
    wrong[40] = char(wrong[40] ^ 1);
    rejected(open(0, wrong, sealed, once()));
    auto altered = sealed;
    altered[89] = char(altered[89] ^ 1);
    rejected(open(0, modulus, altered, once()));
    rejected(open(0, modulus, sealed, [] { forget(); return true; }));
    rejected(open(0, modulus, sealed, once()));
    const auto next = pair(0, once());
    CHECK(next.ok() && next.data != modulus);
    rejected(open(0, next.data, sealed, once()));
    forget();
    CHECK(existingPublicKey().isEmpty());
    std::puts("PASS session recipient, single-use approvals, bounded OAEP and rotation");
}
#endif
} // namespace

int main() {
    using namespace GuardRecipient;
    int consumed = 0;
    auto deny = [&consumed] { ++consumed; return false; };
    rejected(open(0, QByteArray(383, 0), QByteArray(384, 0), deny));
    rejected(open(0, QByteArray(384, 0), QByteArray(385, 0), deny));
    CHECK(consumed == 0);
    rejected(pair(0, {}));
    rejected(pair(0, deny));
    rejected(open(0, QByteArray(384, 0), QByteArray(384, 0), deny));
    CHECK(consumed == (supported() ? 2 : 0));
    forget();
#ifdef AM_SESSION_FIXTURE
    checkSession();
#elif defined(Q_OS_WIN)
    CHECK(supported());
    std::puts("PASS Windows invalid input and denied approval, no key store opened");
#else
    CHECK(!supported());
    std::puts("PASS unsupported provider, no private-key access");
#endif
}
