#include "PrivateReviewWindows.h"

#if defined(_WIN32) && defined(_MSC_VER)
// Scope the SDK declarations to this translation unit. Runtime use also
// requires build 22000 and successful activation of the desktop interface.
#ifndef NTDDI_VERSION
#define NTDDI_VERSION 0x0A00000B
#endif
#ifndef NOMINMAX
#define NOMINMAX
#endif
#include <windows.h>
#include <wtsapi32.h>
#include <roapi.h>
#include <windows.security.credentials.ui.h>
#include <UserConsentVerifierInterop.h>
#include <wrl/client.h>
#include <wrl/event.h>
#include <wrl/wrappers/corewrappers.h>
#define AM_WINDOWS_REVIEW 1
#endif

#include <QApplication>
#include <QDeadlineTimer>
#include <QEvent>
#include <QOperatingSystemVersion>
#include <QPointer>
#include <QScopeGuard>
#include <QSemaphore>
#include <QThread>
#include <QThreadPool>
#include <QTimer>
#include <QWidget>
#include <QWindow>
#include <atomic>
#include <memory>
#include <utility>

namespace PrivateReviewWindows {
namespace {
using Completion = std::function<void(bool)>;

#ifdef AM_WINDOWS_REVIEW
namespace Credentials = ABI::Windows::Security::Credentials::UI;
namespace Foundation = ABI::Windows::Foundation;
using Microsoft::WRL::ComPtr;
using Microsoft::WRL::Wrappers::HStringReference;

bool console(DWORD &id)
{
    return ProcessIdToSessionId(GetCurrentProcessId(), &id) && id && id != MAXDWORD
        && id == WTSGetActiveConsoleSessionId() && !GetSystemMetrics(SM_REMOTESESSION)
        && !GetSystemMetrics(SM_REMOTECONTROL);
}

bool inputDesktop(DWORD thread)
{
    BOOL receiving = FALSE;
    DWORD size = 0;
    const HDESK desk = GetThreadDesktop(thread);
    return desk && GetUserObjectInformationW(desk, UOI_IO, &receiving, sizeof receiving, &size)
        && size == sizeof receiving && receiving;
}

struct Anchor {
    HWND window;
    DWORD thread, session;
    bool foreground() const
    {
        DWORD pid = 0, current = 0;
        return window && GetWindowThreadProcessId(window, &pid) == thread && pid == GetCurrentProcessId()
            && GetForegroundWindow() == window && IsWindowVisible(window) && IsWindowEnabled(window)
            && !IsIconic(window) && console(current) && current == session && inputDesktop(thread);
    }
};

// Both calls run off the UI thread. Consume only the session state fields.
template<class T, class F>
bool sessionField(DWORD session, WTS_INFO_CLASS field, F check)
{
    LPWSTR data = nullptr;
    DWORD size = 0;
    if (!WTSQuerySessionInformationW(WTS_CURRENT_SERVER_HANDLE, session, field, &data, &size))
        return false;
    const auto cleanup = qScopeGuard([data] { if (data) WTSFreeMemory(data); });
    return data && size >= sizeof(T) && check(*reinterpret_cast<const T *>(data));
}

bool unlocked(DWORD session)
{
    return sessionField<USHORT>(session, WTSClientProtocolType, [](USHORT protocol) { return !protocol; })
        && sessionField<WTSINFOEXW>(session, WTSSessionInfoEx, [session](const WTSINFOEXW &details) {
            if (details.Level != 1) return false;
            const auto &state = details.Data.WTSInfoExLevel1;
            return state.SessionId == session && state.SessionState == WTSActive
                && state.SessionFlags == WTS_SESSIONSTATE_UNLOCK;
        });
}

struct Attempt {
    const QDeadlineTimer limit{30000, Qt::PreciseTimer};
    std::atomic_bool revoked{false};
    std::atomic_int result{0};
    QSemaphore wake;
    bool current() const { return !revoked.load() && !limit.hasExpired(); }
    void revoke() { if (!revoked.exchange(true)) wake.release(); }
};

// Only the worker waits. A late WinRT callback can wake the retired attempt
// but has no reference to any widget, UI callback or subsequent request.
template<class T>
bool completed(const std::shared_ptr<Attempt> &attempt,
               const ComPtr<Foundation::IAsyncOperation<T>> &op, T initial, T expected)
{
    ComPtr<IAsyncInfo> info;
    if (!op || FAILED(op.As(&info)) || !info) return false;
    const auto handler = Microsoft::WRL::Callback<Foundation::IAsyncOperationCompletedHandler<T>>(
        [attempt](Foundation::IAsyncOperation<T> *, AsyncStatus) -> HRESULT {
            attempt->wake.release();
            return S_OK;
        });
    if (!handler || FAILED(op->put_Completed(handler.Get())) || !attempt->current()
        || !attempt->wake.tryAcquire(1, int(attempt->limit.remainingTime())) || !attempt->current()) {
        info->Cancel();
        return false;
    }
    AsyncStatus status = AsyncStatus::Error;
    return info->get_Status(&status) == S_OK && status == AsyncStatus::Completed
        && op->GetResults(&initial) == S_OK && initial == expected && attempt->current();
}

bool verify(const std::shared_ptr<Attempt> &attempt, Anchor anchor)
{
    if (!attempt->current() || !anchor.foreground() || !unlocked(anchor.session)
        || FAILED(RoInitialize(RO_INIT_MULTITHREADED))) return false;
    const auto cleanup = qScopeGuard([] { RoUninitialize(); });
    const HStringReference name(RuntimeClass_Windows_Security_Credentials_UI_UserConsentVerifier);
    ComPtr<Credentials::IUserConsentVerifierStatics> verifier;
    ComPtr<IUserConsentVerifierInterop> desktop;
    if (RoGetActivationFactory(name.Get(), IID_PPV_ARGS(verifier.GetAddressOf())) != S_OK || !verifier
        || FAILED(verifier.As(&desktop)) || !desktop) return false;

    ComPtr<Foundation::IAsyncOperation<Credentials::UserConsentVerifierAvailability>> availability;
    if (verifier->CheckAvailabilityAsync(availability.GetAddressOf()) != S_OK
        || !completed(attempt, availability, Credentials::UserConsentVerifierAvailability_DeviceNotPresent,
                      Credentials::UserConsentVerifierAvailability_Available)
        || !unlocked(anchor.session) || !anchor.foreground() || !attempt->current()) return false;

    // https://learn.microsoft.com/windows/win32/api/userconsentverifierinterop/
    const HStringReference prompt(L"Verify your identity to review this private AgentMeter alert.");
    ComPtr<Foundation::IAsyncOperation<Credentials::UserConsentVerificationResult>> result;
    return desktop->RequestVerificationForWindowAsync(anchor.window, prompt.Get(),
               IID_PPV_ARGS(result.GetAddressOf())) == S_OK
        && completed(attempt, result, Credentials::UserConsentVerificationResult_Canceled,
                     Credentials::UserConsentVerificationResult_Verified)
        && unlocked(anchor.session) && attempt->current();
}

class Review;
QPointer<Review> pending;
std::weak_ptr<Attempt> inFlight;

// Register our own hidden message recipient so registration and cleanup
// cannot alter the dashboard's subscriptions. Only the visible alert HWND
// is ever passed to Windows Hello.
class Review final : public QWindow {
    QPointer<QWidget> owner;
    Completion done;
    const Anchor anchor;
    const std::shared_ptr<Attempt> attempt = std::make_shared<Attempt>();
    QTimer tick;
    QDeadlineTimer foregroundReturn{QDeadlineTimer::Forever};
    HWND listener = nullptr;

    bool nativeEvent(const QByteArray &type, void *message, qintptr *result) override
    {
        const auto *msg = static_cast<const MSG *>(message);
        if (msg && (msg->message == WM_WTSSESSION_CHANGE || msg->message == WM_QUERYENDSESSION
            || (msg->message == WM_POWERBROADCAST && msg->wParam == PBT_APMSUSPEND)))
            attempt->revoke();
        return QWindow::nativeEvent(type, message, result);
    }

    bool eventFilter(QObject *watched, QEvent *event) override
    {
        if (watched == owner && (event->type() == QEvent::Hide || event->type() == QEvent::Close
            || event->type() == QEvent::ParentChange || event->type() == QEvent::WinIdChange
            || (event->type() == QEvent::WindowStateChange && owner && owner->isMinimized()))) attempt->revoke();
        return false;
    }

    void deliver()
    {
        const int answer = attempt->result.load();
        if (!answer && attempt->current()) return;
        // Windows can complete the operation just before it dismisses the
        // secure surface. Never release while that surface still has focus.
        const bool live = answer == 1 && owner && owner->isVisible() && attempt->current()
            && owner->internalWinId() == reinterpret_cast<WId>(anchor.window);
        const bool release = live && owner->isActiveWindow() && anchor.foreground() && attempt->current();
        if (live && !release) {
            if (foregroundReturn.isForever()) foregroundReturn.setRemainingTime(300);
            if (!foregroundReturn.hasExpired()) return;
        }
        tick.stop();
        attempt->revoke();
        if (owner) owner->removeEventFilter(this);
        pending.clear();
        deleteLater();
        if (owner) done(release);
    }

public:
    Review(QWidget *widget, Completion callback, Anchor target)
        : owner(widget), done(std::move(callback)), anchor(target)
    {
        widget->installEventFilter(this);
        connect(widget, &QObject::destroyed, this, [this] { attempt->revoke(); });
        connect(qApp, &QCoreApplication::aboutToQuit, this, [this] {
            attempt->revoke();
            tick.stop();
            deleteLater();
        });
        connect(&tick, &QTimer::timeout, this, [this] { deliver(); });
    }
    ~Review() override
    {
        attempt->revoke();
        if (listener) WTSUnRegisterSessionNotification(listener);
    }
    void begin()
    {
        tick.start(40);
        setFlags(Qt::Tool | Qt::WindowDoesNotAcceptFocus);
        const auto handle = reinterpret_cast<HWND>(winId());
        if (!handle || !WTSRegisterSessionNotification(handle, NOTIFY_FOR_THIS_SESSION)) {
            attempt->revoke();
            return;
        }
        listener = handle;
        inFlight = attempt;
        if (!QThreadPool::globalInstance()->tryStart([attempt=attempt, anchor=anchor] {
            bool ok = false;
            try { ok = verify(attempt, anchor); }
            catch (...) { /* Every activation or provider failure leaves the alert sealed. */ }
            attempt->result.store(ok ? 1 : -1);
        })) attempt->revoke();
    }
    void cancelFor(QWidget *widget) { if (owner == widget) attempt->revoke(); }
};
#endif
}

bool localConsole()
{
#ifdef AM_WINDOWS_REVIEW
    DWORD session = 0;
    return qApp && QThread::currentThread() == qApp->thread()
        && QGuiApplication::platformName() == QStringLiteral("windows")
        && QOperatingSystemVersion::current() >= QOperatingSystemVersion::Windows11
        && console(session) && inputDesktop(GetCurrentThreadId());
#else
    return false;
#endif
}

void request(QWidget *owner, Completion done)
{
    if (!done || !qApp) return;
#ifdef AM_WINDOWS_REVIEW
    DWORD session = 0;
    if (owner && localConsole() && !pending && inFlight.expired() && owner->isWindow()
        && owner->isVisible() && owner->isActiveWindow() && console(session)) {
        Anchor anchor{reinterpret_cast<HWND>(owner->internalWinId()), GetCurrentThreadId(), session};
        if (anchor.foreground()) {
            auto *job = new Review(owner, std::move(done), anchor);
            pending = job;
            job->begin();
            return;
        }
    }
#endif
    QObject *context = owner ? static_cast<QObject *>(owner) : qApp;
    QTimer::singleShot(0, context, [done=std::move(done)] { done(false); });
}

void cancel(QWidget *owner)
{
#ifdef AM_WINDOWS_REVIEW
    if (owner && qApp && QThread::currentThread() == qApp->thread() && pending)
        pending->cancelFor(owner);
#else
    Q_UNUSED(owner)
#endif
}
}
