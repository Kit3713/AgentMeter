#pragma once

#include <functional>

class QWidget;

namespace PrivateReviewWindows {
// Fast, noninteractive GUI eligibility only. This never authenticates.
bool localConsole();
// GUI thread only. Call from a deliberate action in a visible review window.
// The result is for this request alone. Delivery is asynchronous and stops
// with the owner. The caller still checks its selected alert and authority.
void request(QWidget *owner, std::function<void(bool)> completion);
void cancel(QWidget *owner);
}
