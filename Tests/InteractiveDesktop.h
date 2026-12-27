#pragma once

#include "../Desktop/testprofile.h"
#include <QtWidgets>
#include <algorithm>
#include <chrono>

// Only --test-dashboard, with a validated disposable profile and the
// offscreen Qt plugin. Drive the same Window and shortcuts as a normal launch.
class DesktopExercise final : public QObject {
    Q_DISABLE_COPY_MOVE(DesktopExercise)
    QWidget *window;
    QTimer timer;
    QDeadlineTimer deadline = QDeadlineTimer(std::chrono::seconds(30));
    int step = 0;
    bool scrolled = false;

    void fail(int line) {
        timer.stop();
        qWarning("Isolated dashboard assertion failed at InteractiveDesktop.h line %d, step %d", line, step);
        QCoreApplication::exit(3);
    }
    void press(int digit, bool shift = false) {
        const auto mods = shift ? Qt::ControlModifier | Qt::ShiftModifier : Qt::KeyboardModifiers(Qt::ControlModifier);
        QKeyEvent down(QEvent::KeyPress, Qt::Key_0 + digit, mods, QString::number(digit));
        QKeyEvent up(QEvent::KeyRelease, Qt::Key_0 + digit, mods, QString::number(digit));
        QCoreApplication::sendEvent(window->windowHandle(), &down);
        QCoreApplication::sendEvent(window->windowHandle(), &up);
    }
    void advance() {
        if (deadline.hasExpired()) return fail(__LINE__);
        if (step == 0) {
            if (!window->property("profileReady").toBool()) return;
            if (!window->windowTitle().contains("Test profile") || !window->isVisible()) return fail(__LINE__);
            auto *settings = window->findChild<QPushButton *>("dashboardSettings");
            auto *find = window->findChild<QPushButton *>("findReporters");
            if (!settings || settings->isEnabled() || !find || find->isEnabled()) return fail(__LINE__);
            // Make even an empty Analytics page taller than the viewport.
            // Scroll coverage must not depend on when its worker returns.
            window->resize(690, 300);
            window->activateWindow();
            ++step;
            return;
        }
        auto *navigation = window->findChild<QScrollArea *>("navigationScroll");
        auto *body = window->findChild<QScrollArea *>("dashboardScroll");
        auto *pages = window->findChild<QTabBar *>("dashboardPages");
        auto *topics = window->findChild<QTabBar *>("workspaceTopics");
        auto *chooser = window->findChild<QComboBox *>("workspaceChooser");
        if (!pages || !navigation || !body || !topics || !chooser || pages->count() != 9 ||
            topics->count() != 6 || chooser->count() != 6) return fail(__LINE__);
        if (step <= 9) {
            if (pages->currentIndex() != (std::max)(0, step - 2)) return fail(__LINE__);
            press(step++);
            return;
        }
        if (pages->currentIndex() != 8) return fail(__LINE__);
        if (step == 10) {
            if (window->width() > 690 || window->height() > 420 || !navigation->verticalScrollBar()->value())
                return fail(__LINE__);
            if (!body->verticalScrollBar()->maximum()) return; // wait for Qt's layout pass
        }
        if (step < 22) {
            const int index = (step - 10) % 6;
            const bool wide = step >= 16;
            const auto children = topics->parentWidget()->findChildren<QWidget *>(Qt::FindDirectChildrenOnly);
            int visible = 0;
            for (const auto *panel : children) {
                const auto section = panel->property("workspaceSection");
                if (!section.isValid() || !panel->isVisible()) continue;
                if (section.toInt() != index || panel->width() <= 0 || panel->height() <= 0) return fail(__LINE__);
                ++visible;
            }
            if (visible != 1 ||
                topics->currentIndex() != index || chooser->currentIndex() != index ||
                topics->isVisible() == chooser->isVisible()) return fail(__LINE__);
            if (wide && (!topics->isVisible() || body->horizontalScrollBar()->maximum())) return fail(__LINE__);
            if (body->verticalScrollBar()->value() || body->horizontalScrollBar()->value()) return fail(__LINE__);
            if (!wide) {
                for (auto *bar : {body->verticalScrollBar(), body->horizontalScrollBar()}) {
                    bar->setValue(bar->maximum());
                    scrolled |= bar->value() > 0;
                }
            }
            if (step == 15) window->resize(1360, 860);
            if (step != 21) press((index + 1) % 6 + 1, true);
            ++step;
            return;
        }
        if (step == 22) {
            if (!scrolled) return fail(__LINE__);
            auto *toggle = window->findChild<QPushButton *>("toggleWidget");
            if (!toggle) return fail(__LINE__);
            toggle->click();
            bool labeled = false;
            const auto windows = QApplication::topLevelWidgets();
            for (const auto *other : windows)
                if (other->isVisible() && other->windowTitle().contains("Test profile widget")) labeled = true;
            if (!labeled) return fail(__LINE__);
            toggle->click();
            window->hide();
            // The second independent window performs the whole exercise
            // before the harness requests this instance's restoration.
            deadline = QDeadlineTimer(std::chrono::seconds(45));
            QFile signal(TestProfile::data() + "/window-hidden");
            if (!signal.open(QIODevice::WriteOnly | QIODevice::NewOnly) || signal.write("ready") != 5)
                return fail(__LINE__);
            ++step;
            return;
        }
        // A second process must reopen the original window through showDashboard.
        if (!window->isVisible()) return;
        if (window->isMinimized() || topics->currentIndex() != 5) return fail(__LINE__);
        timer.stop();
        QCoreApplication::quit();
    }
public:
    explicit DesktopExercise(QWidget *target) : QObject(target), window(target) {
        connect(&timer, &QTimer::timeout, this, &DesktopExercise::advance);
        timer.start(std::chrono::milliseconds(75));
    }
};
