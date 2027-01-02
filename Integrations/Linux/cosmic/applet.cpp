// A native COSMIC panel client. The panel passes a private Wayland connection
// and embeds its decoration-free xdg_toplevel. No host display is requested.
#include "../native/Reading.h"
#include "QuotaMark.h"
#include <QApplication>
#include <QDateTime>
#include <QLineEdit>
#include <QMenu>
#include <QPointer>
#include <QProcess>
#include <QSettings>
#include <QTimer>
#include <QToolButton>
#include <QWidgetAction>
#include <cmath>
#include <memory>
#ifdef Q_OS_LINUX
#include <fcntl.h>
#include <sys/stat.h>
#endif

namespace {
using Glance::Request;
using Glance::Summary;

int panelSize(const QByteArray &size) {
    if (size == "XS") return 20;
    if (size == "S") return 24;
    if (size == "M") return 28;
    if (size == "L") return 32;
    if (size == "XL") return 36;
    return 24;
}

bool panelConnection() {
#ifdef Q_OS_LINUX
    bool ok = false;
    const int fd = qEnvironmentVariableIntValue("WAYLAND_SOCKET", &ok);
    struct stat info;
    if (!ok || fd < 3 || !qEnvironmentVariableIsSet("COSMIC_PANEL_SIZE") ||
        fstat(fd, &info) || !S_ISSOCK(info.st_mode)) return false;
    const int flags = fcntl(fd, F_GETFD);
    return flags >= 0 && fcntl(fd, F_SETFD, flags | FD_CLOEXEC) == 0;
#else
    return false;
#endif
}

QString percent(double left) {
    if (left > 0 && left < 1) return "<1%";
    if (left > 99 && left < 100) return ">99%";
    return QString::number(qRound(left)) + "%";
}

struct Plan {
    QString label;
    int provider, minutes;
    double left;
    qint64 reset;
    QString forecast;
};

struct Snapshot {
    Summary summary;
    QStringList metrics;
    QList<Plan> plans;
    bool partial = false, idle = false;
    qint64 received = 0;

    static Snapshot read(const Request &request, const QByteArray &line, qint64 now) {
        Snapshot result;
        result.summary = Glance::render(request, line, now);
        if (!result.summary.expires) return result;
        result.received = now;
        result.summary.expires = qMin(result.summary.expires, now + 65);
        const auto doc = QJsonDocument::fromJson(line).object();
        if (doc.value("metrics").toArray().size() > 8 || doc.value("quotas").toArray().size() > 32) {
            result.summary = Glance::render(request, {}, now);
            return result;
        }
        result.partial = doc.value("state") == "partial";
        result.idle = !result.partial && doc.value("waitingComplete").toBool()
            && doc.value("waiting").toInt(-1) == 0 && doc.value("busy").toInt(-1) == 0
            && doc.value("expired").toInt(-1) == 0;
        const auto metrics = doc.value("metrics").toArray();
        for (const auto &value : metrics) {
            if (result.metrics.size() >= 8) break;
            const auto row = value.toObject();
            if (row.value("id") == "quota.left" && !doc.value("quotas").toArray().isEmpty()) continue;
            const auto label = Glance::plain(row.value("label"));
            const auto text = Glance::plain(row.value("text"));
            if (!label.isEmpty() && !text.isEmpty()) result.metrics << label + "    " + text;
        }
        const auto plans = doc.value("quotas").toArray();
        for (const auto &value : plans) {
            if (result.plans.size() >= 32) break;
            const auto row = value.toObject();
            const double left = row.value("leftPct").toDouble(-1);
            const int provider = row.value("provider").toInt(-1);
            const int minutes = row.value("minutes").toInt();
            const auto reset = row.value("reset").toInteger();
            const auto label = Glance::plain(row.value("label"));
            if (!std::isfinite(left) || left < 0 || left > 100 || label.isEmpty() ||
                (minutes != 300 && minutes != 10080)) continue;
            if (reset > 0 && reset <= now) return expired(request);
            if (reset > 0) result.summary.expires = qMin(result.summary.expires, reset);
            const auto end = row.value("forecastUntil").toInteger();
            const auto forecast = end > now ? Glance::plain(row.value("forecast")) : QString();
            if (!forecast.isEmpty()) result.summary.expires = qMin(result.summary.expires, end);
            result.plans.append(Plan{label, provider, minutes, left, reset, forecast});
        }
        return result;
    }
    static Snapshot expired(const Request &request) {
        Snapshot r;
        r.summary = {QObject::tr("Reading expired"), request.target, 0};
        return r;
    }
};
}

class Panel final : public QToolButton {
    QProcess reader;
    QTimer clock, stopDeadline;
    std::unique_ptr<QSettings> prefs;
    Request request{"attention", "@local"};
    Snapshot frame;
    QPointer<QMenu> menu;
    bool percentage = true, reset = false, hideIdle = false, pending = false;
    bool validTarget = true;
    int colors = 0, preferredPlan = -1, preferredWindow = 0;
    qint64 deadline = 0;
    const QByteArray anchor = qgetenv("COSMIC_PANEL_ANCHOR");
    const bool horizontal = anchor != "Left" && anchor != "Right";
    const bool dark = qgetenv("COSMIC_PANEL_BACKGROUND") != "Light";
    const int side = panelSize(qgetenv("COSMIC_PANEL_SIZE"));

    static qint64 now() { return QDateTime::currentSecsSinceEpoch(); }
    const Plan *selected() const {
        for (const auto &plan : frame.plans) {
            if ((preferredPlan < 0 || plan.provider == preferredPlan) &&
                (preferredWindow == 0 || preferredWindow == plan.minutes))
                return &plan;
        }
        return nullptr;
    }
    QIcon mark(const Plan &plan) const {
        if (plan.provider < 0 || plan.provider > 4) return {};
        QImage pixels(80, 80, QImage::Format_RGBA8888);
        if (pixels.isNull() || !am_quota_mark(pixels.bits(), 80, plan.provider, plan.left, colors, dark))
            return {};
        return QIcon(QPixmap::fromImage(pixels));
    }
    void present(Snapshot next) {
        if (menu && (next.summary.expires == 0 || next.summary.info != frame.summary.info))
            menu->close();
        frame = std::move(next);
        const auto &item = frame.summary;
        const auto plan = selected();
        setIcon(plan ? mark(*plan) : QIcon::fromTheme("utilities-system-monitor"));
        QString text = item.main;
        const bool pinned = preferredPlan >= 0 || preferredWindow;
        if ((request.preset == "quota" || pinned) && plan) {
            text = percentage || icon().isNull() ? percent(plan->left) : QString();
            if (reset && plan->reset > 0)
                text += " " + QDateTime::fromSecsSinceEpoch(plan->reset).toString("ddd hh:mm");
        } else if (pinned && item.expires) text = tr("No plan data");
        if (frame.partial) text.prepend("◐ ");
        if (request.target != "@local")
            text.prepend((request.target == "@fleet" ? tr("Fleet") : request.target) + " · ");
        if (hideIdle && frame.idle) text.clear();
        if (!horizontal) text = icon().isNull() ? "AM" : "";
        QString label = item.info + " · " + item.main;
        if (plan) {
            label += " · " + plan->label + " · " + tr("%1 left").arg(percent(plan->left));
            if (!plan->forecast.isEmpty()) label += " · " + plan->forecast;
        }
        setAccessibleName(label);
        setToolTip("<span>" + label.toHtmlEscaped() + "</span>");
        setText(fontMetrics().elidedText(text, Qt::ElideRight, 230));
        setToolButtonStyle(this->text().isEmpty() ? Qt::ToolButtonIconOnly : Qt::ToolButtonTextBesideIcon);
        setFixedSize(side + 6 + (this->text().isEmpty() ? 0 : fontMetrics().horizontalAdvance(this->text()) + 9), side + 6);
    }
    void stopReader() {
        if (reader.state() != QProcess::NotRunning && !stopDeadline.isActive()) {
            stopDeadline.start();
            reader.terminate();
        }
    }
    void poll() {
        if (!validTarget) return;
        const auto time = now();
        if (frame.summary.expires && (time >= frame.summary.expires || time < frame.received))
            present(Snapshot::expired(request));
        if (time < deadline) return;
        if (reader.state() != QProcess::NotRunning) {
            stopReader();
            return;
        }
        pending = false;
        deadline = time + 15;
        reader.start("agentmeter", request.arguments() + QStringList{"--json", "--watch", "--interval", "30"});
    }
    void switchTo(Request next) {
        if (menu) menu->close();
        if (prefs) {
            prefs->setValue("preset", next.preset);
            prefs->setValue("target", next.target);
        }
        request = next;
        validTarget = true;
        present(Snapshot::read(request, {}, now()));
        pending = true;
        deadline = 0;
        poll();
    }
    void showReadings() {
        if (menu) { menu->close(); return; }
        menu = new QMenu(this);
        connect(menu, &QMenu::aboutToHide, menu, &QObject::deleteLater);
        menu->addSection(tr("AgentMeter"));
        auto line = [this](const QString &text, QIcon icon = {}) {
            auto *action = menu->addAction(icon, QString(text).replace("&", "&&"));
            action->setEnabled(false);
        };
        line(frame.summary.info);
        if (request.preset != "quota" || frame.plans.isEmpty()) line(frame.summary.main);
        for (const auto &metric : frame.metrics) line(metric);
        for (const auto &plan : frame.plans) {
            const auto duration = plan.minutes == 300 ? tr("5 h") : tr("7 days");
            QString info = plan.label + " · " + duration + " · " + tr("%1 left").arg(percent(plan.left));
            if (!plan.forecast.isEmpty()) info += " · " + plan.forecast;
            if (reset && plan.reset > 0)
                info += " · " + tr("Resets %1").arg(QDateTime::fromSecsSinceEpoch(plan.reset).toString("ddd hh:mm"));
            line(info, mark(plan));
        }
        auto *scope = menu->addMenu(tr("Computer"));
        for (const auto &name : QStringList{"@local", "@fleet"}) {
            auto *action = scope->addAction(name == "@local" ? tr("This computer") : tr("Fleet"));
            connect(action, &QAction::triggered, this, [this, name] { switchTo({request.preset, name}); });
        }
        auto *select = new QWidgetAction(scope);
        auto *edit = new QLineEdit;
        edit->setMaxLength(32);
        edit->setPlaceholderText(tr("Saved nickname + Enter"));
        edit->setAccessibleName(tr("Saved machine nickname"));
        if (request.scope() == "machine") edit->setText(request.target);
        select->setDefaultWidget(edit);
        scope->addAction(select);
        connect(edit, &QLineEdit::returnPressed, this, [this, edit] {
            auto parsed = Request::parse("agentmeter " + request.preset + " " + edit->text());
            if (parsed && parsed->scope() == "machine") switchTo(*parsed);
            else { edit->selectAll(); edit->setPlaceholderText(tr("Check nickname")); }
        });
        auto *views = menu->addMenu(tr("View"));
        views->setEnabled(validTarget);
        const QStringList names{tr("Needs attention"), tr("Plan limits"), tr("Build activity"),
                                tr("Local AI"), tr("Fleet summary")};
        for (int i = 0; i < names.size(); ++i) {
            auto *action = views->addAction(names[i]);
            action->setCheckable(true);
            action->setChecked(Glance::presets[i] == request.preset);
            connect(action, &QAction::triggered, this, [this, i] { switchTo({Glance::presets[i], request.target}); });
        }
        auto choice = [this](const QString &title, const QStringList &labels, const QList<int> &values,
                             const QString &key, int *preference) {
            auto *group = menu->addMenu(title);
            for (int i = 0; i < labels.size(); ++i) {
                const auto value = values.at(i);
                auto *action = group->addAction(labels[i]);
                action->setCheckable(true);
                action->setChecked(*preference == value);
                connect(action, &QAction::triggered, this, [this, key, preference, value] {
                    *preference = value;
                    prefs->setValue(key, value);
                    present(frame);
                });
            }
        };
        choice(tr("Panel plan"), {tr("First available"), "Codex", "Claude", "Antigravity",
                                  "Antigravity + Claude"},
               {-1, 0, 1, 2, 3}, "plan", &preferredPlan);
        choice(tr("Window"), {tr("First available"), tr("5 hours"), tr("7 days")},
               {0, 300, 10080}, "minutes", &preferredWindow);
        choice(tr("Quota colors"), {tr("Black and white"), tr("Gray"), tr("Mint"), tr("Sky"),
                                     tr("Amber"), tr("High contrast")},
               {0, 1, 2, 3, 4, 5}, "colors", &colors);
        auto toggle = [this](QString name, QString key, bool *value) {
            auto *action = menu->addAction(name);
            action->setCheckable(true);
            action->setChecked(*value);
            connect(action, &QAction::triggered, this, [this, key, value](bool checked) {
                *value = checked;
                prefs->setValue(key, checked);
                present(frame);
            });
        };
        toggle(tr("Percentage on panel"), "percentage", &percentage);
        toggle(tr("Show reset time"), "reset", &reset);
        toggle(tr("Hide text while idle"), "hideIdle", &hideIdle);
        const QPoint position = anchor == "Bottom" ? QPoint(0, 0) : QPoint(0, height());
        menu->popup(mapToGlobal(position));
    }

public:
    explicit Panel(bool test) {
        setWindowFlags(Qt::Window | Qt::FramelessWindowHint);
        setAttribute(Qt::WA_TranslucentBackground);
        setStyleSheet(QString("QToolButton { padding: 2px; border: none; border-radius: 6px; color: %1; } "
                              "QToolButton:hover, QToolButton:focus { background: rgba(127,127,127,0.28); }")
                              .arg(dark ? "#f3f5ff" : "#14151b"));
        setFocusPolicy(Qt::StrongFocus);
        setIconSize(QSize(side, side));
        connect(this, &QToolButton::clicked, this, &Panel::showReadings);
        if (test) return;
        prefs = std::make_unique<QSettings>("AgentMeter", "CosmicPanel");
        const auto p = prefs->value("preset", "attention").toString();
        const auto target = prefs->value("target", "@local").toString();
        auto selected = Request::parse("agentmeter " + p + " " + target);
        validTarget = selected && selected->preset == p && selected->target == target;
        if (validTarget) request = *selected;
        colors = qBound(0, prefs->value("colors", 0).toInt(), 5);
        preferredPlan = qBound(-1, prefs->value("plan", -1).toInt(), 3);
        preferredWindow = prefs->value("minutes", 0).toInt();
        if (preferredWindow != 300 && preferredWindow != 10080) preferredWindow = 0;
        percentage = prefs->value("percentage", true).toBool();
        reset = prefs->value("reset", false).toBool();
        hideIdle = prefs->value("hideIdle", false).toBool();
        auto env = QProcessEnvironment::systemEnvironment();
        env.remove("WAYLAND_SOCKET");
        env.remove("X_PRIVILEGED_WAYLAND_SOCKET");
        reader.setProcessEnvironment(env);
        reader.setStandardInputFile(QProcess::nullDevice());
        reader.setStandardErrorFile(QProcess::nullDevice());
        stopDeadline.setInterval(2000);
        stopDeadline.setSingleShot(true);
        connect(&stopDeadline, &QTimer::timeout, &reader, &QProcess::kill);
        connect(&reader, &QProcess::readyReadStandardOutput, this, [this] {
            while (reader.canReadLine()) {
                const auto line = reader.readLine(16386);
                if (pending || stopDeadline.isActive()) continue;
                if (line.size() > 16385 || !line.endsWith('\n')) { stopReader(); return; }
                deadline = now() + 65;
                present(Snapshot::read(request, line, now()));
            }
            if (reader.bytesAvailable() > 16384) stopReader();
        });
        connect(&reader, &QProcess::finished, this, [this] {
            stopDeadline.stop();
            if (pending) { deadline = 0; return; }
            present(Snapshot::read(request, {}, now()));
            deadline = now() + 30;
        });
        connect(&reader, &QProcess::errorOccurred, this, [this](QProcess::ProcessError error) {
            if (error == QProcess::FailedToStart) {
                stopDeadline.stop();
                present(Snapshot::read(request, {}, now()));
                deadline = now() + 30;
            }
        });
        if (validTarget) present(Snapshot::read(request, {}, now()));
        else {
            Snapshot error;
            error.summary = {tr("Check machine"), tr("Choose a computer in the panel"), 0};
            present(error);
        }
        connect(&clock, &QTimer::timeout, this, &Panel::poll);
        clock.start(1000);
        poll();
    }

    ~Panel() override {
        reader.disconnect(this);
        if (reader.state() != QProcess::NotRunning) {
            reader.terminate();
            reader.waitForFinished(500);
        }
    }

    bool selfTest() {
        request = {"quota", "builder"};
        const auto at = now();
        QJsonObject doc{{"schema",1}, {"scope","machine"}, {"source","cached"}, {"host","builder"},
                        {"state","partial"}, {"preset","quota"}, {"ageSeconds",3},
                        {"compact","AG Claude/GPT 5h 25% left"}, {"validUntil",at+25},
                        {"quotas",QJsonArray{QJsonObject{{"provider",3},{"minutes",300},
                            {"label","AG Claude/GPT"},{"leftPct",25},{"reset",at+30},
                            {"forecastUntil",at+15},{"forecast","Early ≈2m left"}}}}};
        auto read = [&] { present(Snapshot::read(request, QJsonDocument(doc).toJson(), at)); };
        read();
        if (icon().isNull() || frame.plans.size() != 1 || !accessibleName().contains("25%")) return false;
        if (!accessibleName().contains("Early") || frame.summary.expires != at+15) return false;
        preferredPlan = 1;
        if (selected()) return false;
        preferredPlan = 3;
        preferredWindow = 10080;
        if (selected()) return false;
        preferredWindow = 300;
        if (!selected()) return false;
        doc["state"] = "denied";
        read();
        if (!frame.plans.isEmpty() || accessibleName().contains("25%")) return false;
        doc["state"] = "fresh";
        doc["host"] = "@local";
        read();
        return frame.plans.isEmpty() && !frame.summary.expires;
    }
};

int main(int argc, char **argv) {
    const bool test = argc == 2 && QByteArray(argv[1]) == "--self-test";
    if (!test) {
        if (argc != 1 || !panelConnection()) return 2;
        qputenv("QT_QPA_PLATFORM", "wayland");
        qputenv("QT_WAYLAND_DISABLE_WINDOWDECORATION", "1");
        qputenv("QT_WAYLAND_SHELL_INTEGRATION", "xdg-shell");
    } else {
        qputenv("QT_QPA_PLATFORM", "offscreen");
    }
    QApplication app(argc, argv);
    app.setDesktopFileName("io.github.kit3713.AgentMeter.Panel");
    Panel panel(test);
    if (test) return panel.selfTest() ? 0 : 1;
    panel.show();
    return app.exec();
}
