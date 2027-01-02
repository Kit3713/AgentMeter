#pragma once

#include <QByteArray>
#include <QString>
#include <functional>

// Desktop-only. The GUI authenticates the human before starting one worker
// operation. It supplies an expiring, request-bound, single-use validator
// and checks the selected reporter and review lifetime again on completion.
// The callback only consumes an approval. Never block waiting for the UI.
namespace GuardRecipient {
using Approval = std::function<bool()>;

struct Result {
    QByteArray data;
    QString error;
    bool ok() const { return error.isEmpty() && !data.isEmpty(); }
};

bool supported();
// Lookup only the public half of an existing protected key on explicit Review.
// This never creates a key, prompts, signs or opens a report.
QByteArray existingPublicKey();
// Big-endian RSA-3072 public modulus. The exponent is always 65537.
Result pair(quintptr window, const Approval &consumeApproval);
// One OAEP SHA-256 / MGF1 SHA-256 ciphertext, empty label. Plaintext is
// opaque to this layer. The receiving view must discard it after review.
Result open(quintptr window, const QByteArray &expectedModulus, const QByteArray &ciphertext,
            const Approval &consumeApproval);
// Cancels delivery of in-flight results and releases the Linux session key.
// Does not delete a Windows user key or wait for an outstanding OS dialog.
void forget();
}
