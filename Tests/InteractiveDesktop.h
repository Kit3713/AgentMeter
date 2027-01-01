#pragma once

#include "../Desktop/testprofile.h"
#include "../Desktop/workspace.h"
#include <QRawFont>
#include <QtWidgets>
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

    static bool realGlyphs(const QTabBar *tabs) {
        // A fontless offscreen platform gives all characters the same box.
        // Distinct glyphs also work for legitimate fixed-width fonts.
        const auto font = QRawFont::fromFont(tabs->font(), QFontDatabase::Latin);
        const auto ids = font.glyphIndexesForString(QStringLiteral("Wi"));
        return ids.size() == 2 && ids.first() && ids.last() && ids.first() != ids.last();
    }

    void fail(int line) {
        timer.stop();
        // A Windows GUI application may send Qt warnings to the debugger
        // instead of the console. Record only this fixed message and numbers.
        auto message = QByteArray("Isolated dashboard assertion failed at InteractiveDesktop.h line ")
                     + QByteArray::number(line) + ", step " + QByteArray::number(step);
        const auto *tabs = window->findChild<QTabBar *>("dashboardTabs");
        const auto *picker = window->findChild<QComboBox *>("dashboardChooser");
        if (tabs && picker && tabs->parentWidget()) {
            message += ", selectors " + QByteArray::number(int(tabs->isVisible())) + "/"
                     + QByteArray::number(int(picker->isVisible()))
                     + ", room " + QByteArray::number(tabs->parentWidget()->width())
                     + ", hint " + QByteArray::number(tabs->sizeHint().width())
                     + ", fonts " + QByteArray::number(int(realGlyphs(tabs)))
                     + ", tab width " + QByteArray::number(tabs->width());
        }
        QFile report(TestProfile::data() + "/window-failure");
        if (report.open(QIODevice::WriteOnly | QIODevice::NewOnly)) report.write(message);
        qWarning("%s", message.constData());
        QCoreApplication::exit(3);
    }
    void press(int key, bool shift = false) {
        const auto mods = shift ? Qt::ControlModifier | Qt::ShiftModifier : Qt::KeyboardModifiers(Qt::ControlModifier);
        const auto text = QString(QChar(key));
        QKeyEvent down(QEvent::KeyPress, key, mods, text);
        QKeyEvent up(QEvent::KeyRelease, key, mods, text);
        QCoreApplication::sendEvent(window->windowHandle(), &down);
        QCoreApplication::sendEvent(window->windowHandle(), &up);
    }

    // Changing the heading and the available width in the same event as
    // the tab list can resize the selector while it shows the compact view.
    // Use actual font metrics so this case runs on every platform.
    bool checkSelectorResize() {
        QWidget host(window), spacer(&host);
        Dashboard::SectionTabs bar(&host);
        QHBoxLayout row(&host);
        row.setContentsMargins(0, 0, 0, 0);
        row.setSpacing(0);
        row.addWidget(&spacer);
        row.addWidget(&bar, 1);
        auto *tabs = bar.findChild<QTabBar *>("dashboardTabs");
        auto *chooser = bar.findChild<QComboBox *>("dashboardChooser");
        if (!tabs || !chooser) return false;
        host.ensurePolished();
        bar.display(Dashboard::Page::History);
        const int usage = tabs->sizeHint().width();
        bar.display(Dashboard::Page::Agents);
        const int activity = tabs->sizeHint().width();
        spacer.setFixedWidth(usage - activity);
        host.resize(usage + 10, 80);
        host.show();
        if (!tabs->isVisible() || chooser->isVisible() || bar.width() >= usage) return false;
        spacer.setFixedWidth(0);
        bar.display(Dashboard::Page::History);
        row.activate();
        QCoreApplication::sendPostedEvents(&bar, QEvent::MetaCall);
        if (!tabs->isVisible() || chooser->isVisible()) return false;
        spacer.setFixedWidth(usage - activity);
        row.activate();
        if (tabs->isVisible() || !chooser->isVisible() || chooser->currentText() != "History") return false;

        // Change both the dashboard size and section before the next
        // layout. In the failing order, queued calls run before the parent
        // assigns Activity its 870 pixels on the wider toolbar.
        spacer.setFixedWidth(150);
        host.resize(690, 300);
        bar.display(Dashboard::Page::Management);
        row.activate();
        QCoreApplication::sendPostedEvents(&bar, QEvent::MetaCall);
        bar.layout()->activate();
        if (chooser->currentText() != "Management") return false;
        host.resize(1360, 860);
        spacer.setFixedWidth(490);
        bar.display(Dashboard::Page::Agents);
        QCoreApplication::sendPostedEvents(&bar, QEvent::MetaCall);
        row.activate();
        bar.layout()->activate();
        return tabs->isVisible() && !chooser->isVisible() && chooser->currentText() == "Agents"
            && tabs->width() >= tabs->sizeHint().width()
            && tabs->rect().contains(tabs->tabRect(0)) && tabs->rect().contains(tabs->tabRect(1));
    }

    struct Visit {
        int key;
        bool shift;
        const char *section;
        const char *tab;
        bool hasPanel;
    };
    // Cover all landing pages and contextual views, plus the direct shortcuts
    // supported before the navigation redesign. End on Management for reopen.
    static constexpr Visit visits[] = {
        {Qt::Key_1, false, "Activity", "Agents", false},
        {Qt::Key_2, false, "Usage", "History", false},
        {Qt::Key_3, false, "Performance", "Performance", false},
        {Qt::Key_4, false, "Storage", "Overview", true},
        {Qt::Key_BracketRight, true, "Storage", "Live I/O", false},
        {Qt::Key_5, false, "Local AI", "Overview", false},
        {Qt::Key_6, false, "Fleet", "Machines", false},
        {Qt::Key_7, false, "Diagnostics", "Overview", false},
        {Qt::Key_BracketRight, true, "Diagnostics", "Update Center", false},
        {Qt::Key_BracketRight, true, "Diagnostics", "System & drivers", false},
        {Qt::Key_BracketRight, true, "Diagnostics", "Incidents", true},
        {Qt::Key_BracketRight, true, "Diagnostics", "Overview", false},
        {Qt::Key_8, false, "Security & Privacy", "Security & Privacy", false},
        {Qt::Key_9, false, "Usage", "Analytics", true},
        {Qt::Key_BracketRight, true, "Usage", "Quotas", false},
        {Qt::Key_BracketLeft, true, "Usage", "Analytics", true},
        {Qt::Key_1, true, "Usage", "Analytics", true},
        {Qt::Key_2, true, "Activity", "Execution tree", true},
        {Qt::Key_3, true, "Diagnostics", "Incidents", true},
        {Qt::Key_4, true, "Local AI", "Model lab", true},
        {Qt::Key_5, true, "Usage", "Costs", true},
        {Qt::Key_6, true, "Fleet", "Management", true},
    };

    void advance() {
        if (deadline.hasExpired()) return fail(__LINE__);
        auto *heading = window->findChild<QLabel *>("heading");
        auto *tabs = window->findChild<QTabBar *>("dashboardTabs");
        auto *chooser = window->findChild<QComboBox *>("dashboardChooser");
        if (!heading || !tabs || !chooser) return fail(__LINE__);
        if (step == 0) {
            if (!window->property("profileReady").toBool()) return;
            if (!window->windowTitle().contains("Test profile") || !window->isVisible()) return fail(__LINE__);
            auto *settings = window->findChild<QPushButton *>("dashboardSettings");
            auto *find = window->findChild<QPushButton *>("findReporters");
            if (!settings || settings->isEnabled() || !find || find->isEnabled()) return fail(__LINE__);
            if (heading->text() != "Activity" || tabs->currentIndex() != 0 ||
                window->findChildren<QPushButton *>("nav").size() != 8) return fail(__LINE__);
            if (!realGlyphs(tabs)) return fail(__LINE__);
            if (!checkSelectorResize()) return fail(__LINE__);
            window->resize(690, 300);
            window->activateWindow();
            ++step;
            return;
        }
        auto *navigation = window->findChild<QScrollArea *>("navigationScroll");
        auto *body = window->findChild<QScrollArea *>("dashboardScroll");
        if (!navigation || !body) return fail(__LINE__);
        constexpr auto count = int(std::size(visits));
        const int index = step - 2;
        if (index >= 0 && index < count * 2) {
            const auto &expected = visits[index % count];
            const bool wide = index >= count;
            if (heading->text() != expected.section || tabs->tabText(tabs->currentIndex()).replace("&&","&") != expected.tab ||
                chooser->currentText() != expected.tab || chooser->currentIndex() != tabs->currentIndex()) return fail(__LINE__);
            const int shown = int(tabs->isVisible()) + int(chooser->isVisible());
            if (shown != int(tabs->count() > 1)) return fail(__LINE__);
            if (wide && chooser->isVisible()) return fail(__LINE__);
            if (tabs->isVisible() && tabs->width() < tabs->sizeHint().width()) return fail(__LINE__);
            int active = 0;
            for (auto *link : window->findChildren<QPushButton *>("nav")) {
                if (!link->isChecked()) continue;
                if (link->accessibleName() != expected.section) return fail(__LINE__);
                ++active;
            }
            if (active != 1) return fail(__LINE__);
            if (index==0) {
                // Moving through the rail must not start another view or a
                // machine request. A keyboard activation is a separate step.
                const auto links=window->findChildren<QPushButton *>("nav");
                auto *first=links.constFirst();
                first->setFocus(Qt::TabFocusReason);
                QKeyEvent down(QEvent::KeyPress,Qt::Key_Down,Qt::NoModifier);
                QCoreApplication::sendEvent(first,&down);
                if (window->focusWidget()!=links.at(1) || !first->isChecked() ||
                    heading->text()!="Activity") return fail(__LINE__);
                QKeyEvent home(QEvent::KeyPress,Qt::Key_Home,Qt::NoModifier);
                QCoreApplication::sendEvent(links.at(1),&home);
                if (window->focusWidget()!=first) return fail(__LINE__);
            }
            int visible = 0;
            for (const auto *panel : window->findChildren<QWidget *>()) {
                if (!panel->property("dashboardTool").isValid() || !panel->isVisible()) continue;
                if (panel->width() <= 0 || panel->height() <= 0) return fail(__LINE__);
                ++visible;
            }
            if (visible != int(expected.hasPanel)) return fail(__LINE__);
            if (wide && body->horizontalScrollBar()->maximum()) return fail(__LINE__);
            if (body->verticalScrollBar()->value() || body->horizontalScrollBar()->value()) return fail(__LINE__);
            if (!wide) {
                if (window->width() > 690 || window->height() > 420) return fail(__LINE__);
                if (expected.key == Qt::Key_7 && !navigation->verticalScrollBar()->value()) return fail(__LINE__);
                for (auto *bar : {body->verticalScrollBar(), body->horizontalScrollBar()}) {
                    bar->setValue(bar->maximum());
                    scrolled |= bar->value() > 0;
                }
            }
        }
        if (index + 1 < count * 2) {
            if (index + 1 == count) window->resize(1360, 860);
            const auto &next = visits[(index + 1) % count];
            press(next.key, next.shift);
            ++step;
            return;
        }
        if (index == count * 2 - 1) {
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
        if (window->isMinimized() || heading->text() != "Fleet" || chooser->currentText() != "Management")
            return fail(__LINE__);
        // Keep the owner and its socket alive through the second launcher's
        // acknowledgement. The harness also checks that the original live
        // CLI endpoint and collector survived the reopen before asking us to quit.
        if (!QFileInfo::exists(TestProfile::data() + "/window-checked")) return;
        timer.stop();
        QCoreApplication::quit();
    }
public:
    explicit DesktopExercise(QWidget *target) : QObject(target), window(target) {
        connect(&timer, &QTimer::timeout, this, &DesktopExercise::advance);
        timer.start(std::chrono::milliseconds(75));
    }
};
