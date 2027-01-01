// Noninteractive refusal paths only. Never show a dialog or request real
// credentials, even if this executable is run outside the test runner.
#include "../Desktop/PrivateReviewWindows.h"
#include <QApplication>
#include <QDialog>
#include <QThread>
#include <QTimer>
#include <cstdio>

int main(int argc, char **argv)
{
    qputenv("QT_QPA_PLATFORM", "offscreen");
    QApplication app(argc, argv);
    if (QGuiApplication::platformName() != QStringLiteral("offscreen")) return 2;
    app.setQuitOnLastWindowClosed(false);
    if (PrivateReviewWindows::localConsole()) return 3;

    QDialog hidden;
    QWidget child(&hidden);
    int callbacks = 0;
    bool failed = false;
    const auto rejected = [&](bool verified) {
        ++callbacks;
        if (verified || QThread::currentThread() != app.thread()) failed = true;
    };
    PrivateReviewWindows::request(nullptr, rejected);
    PrivateReviewWindows::request(&hidden, rejected);
    PrivateReviewWindows::request(&child, rejected);
    PrivateReviewWindows::cancel(&hidden);
    PrivateReviewWindows::cancel(nullptr);
    PrivateReviewWindows::request(&hidden, {});
    {
        QDialog removed;
        PrivateReviewWindows::request(&removed, [&](bool) { failed = true; });
    }
    if (callbacks || failed) return 4;
    QTimer::singleShot(150, &app, &QCoreApplication::quit);
    app.exec();
    if (failed || callbacks != 3) return 5;
    std::puts("PASS private review refuses absent, offscreen and destroyed owners without prompting");
    return 0;
}
