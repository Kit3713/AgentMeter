#pragma once

#include "dashboardtheme.h"
#include "engine.h"
#include "testprofile.h"

#include <QtConcurrent/QtConcurrentRun>
#include <QtWidgets>

#include <algorithm>
#include <cmath>
#include <functional>
#include <utility>

// All data, period boundaries, comparisons, drill targets, column units and
// export snapshots come from the shared engine. The expiry timer clears
// sensitive detail without polling or contacting another machine.
class AnalyticsPanel final : public QWidget, public Dashboard::AccessibilityView
{
    Q_DISABLE_COPY_MOVE(AnalyticsPanel)
    Q_DECLARE_TR_FUNCTIONS(AnalyticsPanel)

    class HeatCells final : public QStyledItemDelegate
    {
        Q_DISABLE_COPY_MOVE(HeatCells)
    public:
        explicit HeatCells(QObject *parent) : QStyledItemDelegate(parent) {}
        void paint(QPainter *p, const QStyleOptionViewItem &option, const QModelIndex &index) const override
        {
            p->save();
            p->setRenderHint(QPainter::Antialiasing);
            const auto color = index.data(Qt::BackgroundRole).value<QBrush>();
            p->setBrush(color.style() == Qt::NoBrush ? QBrush(QColor(150, 158, 170, 26)) : color);
            const auto focus = QStyle::State_Selected | QStyle::State_MouseOver | QStyle::State_HasFocus;
            p->setPen(option.state & focus ? QPen(QColor("#eff8f8"), 1.5) : QPen(Qt::NoPen));
            const auto rect = option.rect.adjusted(1, 1, -1, -1);
            p->drawRoundedRect(rect, 3, 3);
            const auto marker=index.data(Qt::DisplayRole).toString();
            if (marker=="?") {
                p->setPen(Qt::black);
                p->drawText(rect,Qt::AlignCenter,marker);
            } else if (!marker.isEmpty()) {
                p->setBrush(QColor("#5fe1ca"));
                p->setPen(Qt::NoPen);
                p->drawEllipse(rect.center(), 2, 2);
            }
            p->restore();
        }
    };

    class RankBars final : public QStyledItemDelegate
    {
        Q_DISABLE_COPY_MOVE(RankBars)
    public:
        explicit RankBars(QObject *parent) : QStyledItemDelegate(parent) {}
        void paint(QPainter *p, const QStyleOptionViewItem &option, const QModelIndex &index) const override
        {
            QStyledItemDelegate::paint(p, option, index);
            const auto ratio = index.data(Qt::UserRole + 1).toDouble();
            if (ratio <= 0 || option.state.testFlag(QStyle::State_Selected)) return;
            auto rect = option.rect.adjusted(0, 2, 0, -2);
            rect.setWidth(qRound(rect.width() * ratio));
            p->save();
            p->setPen(Qt::NoPen);
            p->setBrush(QColor(95, 225, 202, 35));
            p->drawRoundedRect(rect, 4, 4);
            p->restore();
        }
    };

    QComboBox *mode = new QComboBox(this);
    QComboBox *group = new QComboBox(this);
    QComboBox *metric = new QComboBox(this);
    QCheckBox *compare = new QCheckBox(tr("Compare"), this);
    QToolButton *back = new QToolButton(this);
    QToolButton *period = new QToolButton(this);
    QToolButton *saved = new QToolButton(this);
    QMenu *openSaved = nullptr;
    QToolButton *filter = new QToolButton(this);
    QPushButton *refresh = new QPushButton(tr("Refresh"), this);
    QLabel *dates = new QLabel(this);
    QLabel *policy = new QLabel(this);
    QToolButton *retention = new QToolButton(this);
    QGridLayout *cards = new QGridLayout;
    QList<QLabel *> tiles;
    int tileCount = 0;
    int columns = 0;
    QLabel *message = new QLabel(this);
    QLabel *scopeNote = new QLabel(this);
    QWidget *receipt = new QWidget(this);
    QLabel *outcome = new QLabel(receipt);
    QLabel *activity = new QLabel(this);
    QLabel *hourReading = new QLabel(this);
    QLabel *breakdown = new QLabel(this);
    QLabel *timingTitle = new QLabel(this);
    QToolButton *lifetime = new QToolButton(this);
    QToolButton *earlier = new QToolButton(this);
    QToolButton *later = new QToolButton(this);
    QTableWidget *heatmap = new QTableWidget(7, 24, this);
    QTableWidget *rank = new QTableWidget(this);
    QTableWidget *timings = new QTableWidget(this);
    QJsonObject report, workspace, options;
    QList<QJsonObject> history;
    QTimer *detailTimer = new QTimer(this);
    quint64 revision = 0;
    bool loading = false;

    static QStringList arguments(const QJsonObject &selection)
    {
        QStringList flags;
        for (auto it = selection.constBegin(); it != selection.constEnd(); ++it) {
            flags.append(it.key());
            if (!it.value().toString().isEmpty()) flags.append(it.value().toString());
        }
        return flags;
    }

    static void populate(QComboBox *box, const QJsonArray &choices, const QString &id)
    {
        const QSignalBlocker blocker(box);
        box->clear();
        for (const QJsonValue item : choices) box->addItem(item["title"].toString(), item["id"].toString());
        box->setCurrentIndex(box->findData(id));
        box->setToolTip(box->currentText());
    }

    void select(const QJsonObject &selection, bool goBack = false, const QString &name = {})
    {
        if (loading || !isVisible()) return;
        loading = true;
        setEnabled(false);
        message->setText(tr("Reading indexed activity…"));
        message->show();
        const auto requested = name.isEmpty() ? arguments(selection) : QStringList{"open", name};
        auto *watcher = new QFutureWatcher<QJsonObject>(this);
        const auto ready = [this, watcher, goBack, ticket = ++revision] {
            const auto result = watcher->result();
            watcher->deleteLater();
            loading = false;
            setEnabled(true);
            if (!isVisible()) return;
            if (ticket != revision) { select(options); return; }
            if (result.contains("error") || !result.value("workspace").isObject()) {
                if (workspace.contains("detailExpiresAt")) discardFleetDetails();
                else if (!report.isEmpty()) render();
                message->setText(result.value("error").toString(tr("Analytics unavailable.")));
                message->show();
                return;
            }
            const auto previous = options;
            report = result;
            workspace = report.value("workspace").toObject();
            options = workspace.value("selection").toObject();
            if (!scheduleExpiry()) return;
            if (goBack && !history.isEmpty()) history.removeLast();
            else if (!previous.isEmpty() && previous != options) {
                if (history.size() == 40) history.removeFirst();
                history.append(previous);
            }
            render();
        };
        connect(watcher, &QFutureWatcher<QJsonObject>::finished, this, ready);
        const auto query = [requested] {
            return Engine::query(QStringList{"analytics", "workspace"} + requested + QStringList{"--labels"});
        };
        watcher->setFuture(QtConcurrent::run(query));
    }

    void discardFleetDetails()
    {
        if (!workspace.contains("detailExpiresAt")) return;
        detailTimer->stop();
        ++revision;
        const auto dialogs = findChildren<QDialog *>(Qt::FindDirectChildrenOnly);
        for (auto *dialog : dialogs) if (dialog->isVisible()) dialog->reject();
        history.clear();
        options = workspace.value("detailFallback").toObject();
        report = {};
        workspace = {};
        render();
    }

    bool scheduleExpiry()
    {
        detailTimer->stop();
        if (!workspace.contains("detailExpiresAt")) return true;
        const auto expiry = workspace.value("detailExpiresAt").toInteger();
        const auto remaining = expiry * 1000 - QDateTime::currentMSecsSinceEpoch();
        if (remaining > 0) {
            detailTimer->start(int((std::min)(remaining, qint64(86400000))));
            return true;
        }
        discardFleetDetails();
        message->setText(tr("Fleet detail permission expired. Refresh to return to Fleet totals."));
        message->show();
        return false;
    }

    // A write has one outcome, even if its page is hidden while it runs.
    // Refresh independently so neither warnings nor a failed read erase it.
    void commit(const QStringList &args, const QString &progress,
                std::function<QString(const QJsonObject &)> describe)
    {
        if (loading || !isVisible()) return;
        ++revision;
        loading = true;
        setEnabled(false);
        outcome->setText(progress);
        receipt->show();
        auto *watcher = new QFutureWatcher<QJsonObject>(this);
        const auto complete = [this, watcher, describe = std::move(describe)] {
            const auto result = watcher->result();
            watcher->deleteLater();
            loading = false;
            setEnabled(true);
            outcome->setText(result.contains("error") ? result.value("error").toString() : describe(result));
            if (isVisible()) select(options);
        };
        connect(watcher, &QFutureWatcher<QJsonObject>::finished, this, complete);
        watcher->setFuture(QtConcurrent::run([args] { return Engine::query(args); }));
    }

    void change(const QString &key, const QString &value)
    {
        auto next = options;
        next.remove("--offset");
        next[key] = value;
        select(next);
    }

    void saveView()
    {
        auto *dialog = new QInputDialog(this);
        dialog->setAttribute(Qt::WA_DeleteOnClose);
        dialog->setWindowTitle(tr("Save dashboard"));
        dialog->setLabelText(tr("Name (1–48 lowercase letters, digits, hyphens or underscores)"));
        connect(dialog, &QInputDialog::textValueSelected, this, [this, ticket = revision](const QString &name) {
            if (ticket != revision) return;
            const auto savedView = [name](const QJsonObject &result) {
                return !name.isEmpty() && result.value("saved") == name
                    ? tr("Saved dashboard “%1”.").arg(name)
                    : tr("Save could not be verified. Check Views before retrying.");
            };
            commit(QStringList{"analytics", "save", name} + arguments(options), tr("Saving dashboard…"), savedView);
        });
        dialog->open();
    }

    void exportSnapshot(const QString &format)
    {
        const auto bytes = workspace.value(format).toString().toUtf8();
        const auto extension = format == "csv" ? tr("CSV files (*.csv)") : tr("JSON files (*.json)");
        const auto path = QFileDialog::getSaveFileName(this, tr("Export without names"),
                                                       "AgentMeter-analytics." + format, extension);
        if (path.isEmpty()) return;
        QSaveFile output(path);
        if (bytes.isEmpty() || !output.open(QIODevice::WriteOnly) || output.write(bytes) != bytes.size() || !output.commit()) {
            message->setText(tr("The export could not be saved."));
            message->show();
        }
    }

    void editFilter()
    {
        const auto fields = workspace.value("refinements").toArray();
        if (fields.isEmpty()) return;
        auto *dialog = new QDialog(this);
        dialog->setAttribute(Qt::WA_DeleteOnClose);
        dialog->setWindowTitle(tr("Filter recorded activity"));
        auto *form = new QFormLayout(dialog);
        auto *picker = new QComboBox(dialog);
        auto *input = new QLineEdit(dialog);
        auto *hint = new QLabel(dialog);
        hint->setTextFormat(Qt::PlainText);
        input->setMaxLength(512);
        for (const QJsonValue option : fields) picker->addItem(option["title"].toString());
        auto *actions = new QDialogButtonBox(QDialogButtonBox::Ok | QDialogButtonBox::Cancel, dialog);
        form->addRow(tr("Field"), picker);
        form->addRow(tr("Value"), input);
        form->addRow(hint);
        form->addRow(actions);
        const auto update = [fields, picker, input, hint, actions] {
            const auto selected = fields.at(picker->currentIndex()).toObject();
            hint->setText(selected.value("hint").toString());
            input->setText(selected.value("value").toString());
            actions->button(QDialogButtonBox::Ok)->setEnabled(!input->text().isEmpty());
        };
        update();
        connect(picker, &QComboBox::currentIndexChanged, dialog, update);
        connect(input, &QLineEdit::textChanged, dialog, [actions](const QString &text) {
            const auto value = text.trimmed();
            actions->button(QDialogButtonBox::Ok)->setEnabled(!value.isEmpty() && value != "-h" && !value.startsWith("--"));
        });
        connect(actions, &QDialogButtonBox::rejected, dialog, &QDialog::reject);
        connect(actions, &QDialogButtonBox::accepted, dialog, &QDialog::accept);
        connect(dialog, &QDialog::accepted, this, [this, fields, picker, input] {
            const auto selected = fields.at(picker->currentIndex()).toObject();
            auto next = selected.value("options").toObject();
            next[selected.value("id").toString()] = input->text().trimmed();
            select(next);
        });
        dialog->open();
    }

    void reviewRetention()
    {
        if (!workspace.contains("retention")) return;
        const auto current = workspace.value("retention").toObject().value("days").toString();
        auto *dialog = new QInputDialog(this);
        dialog->setAttribute(Qt::WA_DeleteOnClose);
        dialog->setWindowTitle(tr("Local history retention"));
        dialog->setLabelText(tr("Keep 1–36,500 local calendar days including today, or all.\n"
                                "The change affects all local profiles, including disabled profiles."));
        dialog->setTextValue(current);
        dialog->setOkButtonText(tr("Preview"));
        const auto preview = [this, current, ticket = revision](const QString &value) {
            if (ticket != revision) return;
            const auto days = value.trimmed().toLower();
            bool ok = false;
            const int count = days.toInt(&ok);
            if (days != "all" && (!ok || count < 1 || count > 36500 || QString::number(count) != days)) {
                message->setText(tr("Enter a day count from 1 through 36,500 or all."));
                message->show();
            } else if (days != current) {
                requestRetention(days);
            }
        };
        connect(dialog, &QInputDialog::textValueSelected, this, preview);
        dialog->open();
    }

    void requestRetention(const QString &days)
    {
        if (loading || !isVisible()) return;
        loading = true;
        setEnabled(false);
        message->setText(tr("Checking affected history…"));
        message->show();
        const QStringList args = {"index", "retention", "--days", days};
        auto *watcher = new QFutureWatcher<QJsonObject>(this);
        const auto ready = [this, watcher, days, args, ticket = ++revision] {
            const auto result = watcher->result();
            watcher->deleteLater();
            loading = false;
            setEnabled(true);
            if (!isVisible()) return;
            if (ticket != revision) { select(options); return; }
            render();
            if (result.contains("error")) {
                message->setText(result.value("error").toString());
                message->show();
                return;
            }
            const auto token = result.value("revision").toString();
            if (token.isEmpty() || result.value("applied").toBool(true) || !result.value("eventsToExpire").isDouble() ||
                !result.value("samplesToExpire").isDouble() || (days != "all" && !result.value("cutoff").isDouble())) {
                message->setText(tr("The selected policy could not be previewed."));
                message->show();
                return;
            }
            const auto cutoff = QDateTime::fromSecsSinceEpoch(result.value("cutoff").toInteger());
            auto choice = tr("Keep all future records.");
            if (days != "all") {
                choice = days == "1" ? tr("Keep today's records.") : tr("Keep %1 local calendar days.").arg(days);
                choice += tr(" Expire records before %1.").arg(QLocale().toString(cutoff, QLocale::ShortFormat));
            }
            auto *confirm = new QMessageBox(QMessageBox::Warning, tr("Change retention for all local profiles?"), {},
                                             QMessageBox::Cancel, this);
            confirm->setAttribute(Qt::WA_DeleteOnClose);
            confirm->setTextFormat(Qt::PlainText);
            confirm->setText(choice + tr("\nUsage records to expire  %1\nMachine samples to expire  %2")
                .arg(QLocale().toString(result.value("eventsToExpire").toInteger()),
                     QLocale().toString(result.value("samplesToExpire").toInteger())));
            confirm->setInformativeText(tr("A verified local backup will be created first. Expiration also removes "
                "related timing, quota and execution history. Source files and existing backups are unchanged. "
                "Extending retention cannot recover expired records."));
            auto *apply = confirm->addButton(tr("Back up and apply"), QMessageBox::DestructiveRole);
            confirm->setDefaultButton(QMessageBox::Cancel);
            const auto confirmed = [this, apply, args, ticket, token](QAbstractButton *button) {
                if (button != apply || ticket != revision) return;
                const auto verification = [](const QJsonObject &reply) {
                    const auto backup = reply.value("backup").toString();
                    if (!reply.value("applied").toBool() || backup.isEmpty())
                        return tr("Could not verify the outcome. Check index status before retrying.");
                    return tr("Retention updated. Verified backup\n%1\nUse agentmeter index restore with this backup to preview recovery.").arg(backup);
                };
                commit(args + QStringList{"--backup-first", "--revision", token, "--apply"},
                       tr("Verifying backup and updating retention…"), verification);
            };
            connect(confirm, &QMessageBox::buttonClicked, this, confirmed);
            confirm->open();
        };
        connect(watcher, &QFutureWatcher<QJsonObject>::finished, this, ready);
        watcher->setFuture(QtConcurrent::run([args] { return Engine::query(args); }));
    }

    void editDates()
    {
        auto *dialog = new QDialog(this);
        dialog->setAttribute(Qt::WA_DeleteOnClose);
        dialog->setWindowTitle(tr("Analysis period"));
        auto *form = new QFormLayout(dialog);
        auto *zone = new QLineEdit(report.value("timezone").toString(), dialog);
        zone->setPlaceholderText(tr("UTC or an IANA time zone"));
        form->addRow(tr("Time zone"), zone);
        const auto start = report.value("from").toInteger();
        const auto last = report.value("until").toInteger();
        const auto prior = report.value("comparison").toObject();
        const auto date = [dialog, zone, form](const QString &title, qint64 stamp) {
            auto *input = new QDateTimeEdit(dialog);
            input->setCalendarPopup(true);
            input->setDisplayFormat("yyyy-MM-dd HH:mm:ss");
            input->setTimeZone(QTimeZone(zone->text().toUtf8()));
            input->setDateTime(QDateTime::fromSecsSinceEpoch(stamp, input->timeZone()));
            form->addRow(title, input);
            return input;
        };
        auto *from = date(tr("From"), start);
        auto *until = date(tr("Until, exclusive"), last);
        auto *comparePeriod = new QCheckBox(tr("Choose comparison period"), dialog);
        comparePeriod->setChecked(!prior.isEmpty());
        form->addRow(comparePeriod);
        auto *priorFrom = date(tr("Earlier from"), prior.value("from").toInteger((std::max)(qint64(0), 2 * start - last)));
        auto *priorUntil = date(tr("Earlier until, exclusive"), prior.value("until").toInteger(start));
        for (auto *edit : {priorFrom, priorUntil}) {
            edit->setEnabled(comparePeriod->isChecked());
            connect(comparePeriod, &QCheckBox::toggled, edit, &QWidget::setEnabled);
        }
        auto *actions = new QDialogButtonBox(QDialogButtonBox::Ok | QDialogButtonBox::Cancel, dialog);
        form->addRow(actions);
        connect(zone, &QLineEdit::textChanged, dialog, [=](const QString &id) {
            const QTimeZone tz(id.toUtf8());
            actions->button(QDialogButtonBox::Ok)->setEnabled(tz.isValid());
            if (tz.isValid()) {
                for (auto *edit : {from, until, priorFrom, priorUntil}) edit->setTimeZone(tz);
            }
        });
        connect(actions, &QDialogButtonBox::rejected, dialog, &QDialog::reject);
        connect(actions, &QDialogButtonBox::accepted, dialog, &QDialog::accept);
        const auto apply = [this, from, until, priorFrom, priorUntil, comparePeriod, zone] {
            auto next = options;
            for (const auto key : {"--offset", "--compare", "--compare-since", "--compare-until"}) next.remove(key);
            next["--timezone"] = zone->text();
            next["--since"] = QString::number(from->dateTime().toSecsSinceEpoch());
            next["--until"] = QString::number(until->dateTime().toSecsSinceEpoch());
            if (comparePeriod->isChecked()) {
                next["--compare-since"] = QString::number(priorFrom->dateTime().toSecsSinceEpoch());
                next["--compare-until"] = QString::number(priorUntil->dateTime().toSecsSinceEpoch());
            }
            select(next);
        };
        connect(dialog, &QDialog::accepted, this, apply);
        dialog->open();
    }

    void showQuery()
    {
        const auto replay = workspace.value("replay").toObject();
        if (replay.isEmpty()) return;
        auto *dialog = new QDialog(this);
        dialog->setAttribute(Qt::WA_DeleteOnClose);
        dialog->setWindowTitle(replay.value("shell").toBool() ?
            tr("CLI query · Bash, Zsh or PowerShell") : tr("CLI arguments · JSON"));
        auto *layout = new QVBoxLayout(dialog);
        auto *note = new QLabel(dialog);
        note->setTextFormat(Qt::PlainText);
        note->setWordWrap(true);
        note->setText(replay.value("note").toString());
        layout->addWidget(note);
        auto *text = new QPlainTextEdit(dialog);
        text->setObjectName("analyticsQueryText");
        text->setAccessibleName(tr("CLI arguments for this chart"));
        text->setReadOnly(true);
        text->setFont(QFontDatabase::systemFont(QFontDatabase::FixedFont));
        text->setPlainText(replay.value("text").toString());
        layout->addWidget(text, 1);
        auto *close = new QDialogButtonBox(QDialogButtonBox::Close, dialog);
        connect(close, &QDialogButtonBox::rejected, dialog, &QDialog::reject);
        layout->addWidget(close);
        dialog->resize(560, 250);
        dialog->open();
    }

    void buildMenus()
    {
        for (auto *button : {period, saved, filter}) {
            button->setPopupMode(QToolButton::InstantPopup);
            button->setMenu(new QMenu(button));
        }
        openSaved = new QMenu(tr("Open dashboard"), saved->menu());
        const QList<std::pair<QString, QString>> ranges = {
            {tr("Today"), "today"}, {tr("Yesterday"), "yesterday"}, {tr("Last 24 hours"), "24h"},
            {tr("Last 7 days"), "7d"}, {tr("This month"), "month"}, {tr("All recorded"), "all"}
        };
        for (const auto &range : ranges) {
            period->menu()->addAction(range.first, this, [this, when = range.second] {
                auto next = options;
                for (const auto key : {"--offset", "--until", "--compare-since", "--compare-until"}) next.remove(key);
                if (when == "all") next.remove("--compare");
                next["--since"] = when;
                select(next);
            });
        }
        period->menu()->addSeparator();
        period->menu()->addAction(tr("Custom dates and comparison…"), this, &AnalyticsPanel::editDates);
    }

    void displayMenus()
    {
        auto *menu = saved->menu();
        menu->clear();
        openSaved->clear();
        menu->addAction(tr("Save dashboard as…"), this, &AnalyticsPanel::saveView);
        if (workspace.contains("replay"))
            menu->addAction(tr("Show CLI query…"), this, &AnalyticsPanel::showQuery)->setObjectName("analyticsQuery");
        const auto names = workspace.value("saved").toArray();
        if (!names.isEmpty()) {
            menu->addMenu(openSaved);
            for (const auto &item : names) {
                const auto name = item.toString();
                openSaved->addAction(name, this, [this, name] { select({}, false, name); });
            }
        }
        if (!TestProfile::interactive() && workspace.contains("retention"))
            menu->addAction(tr("History retention…"), this, &AnalyticsPanel::reviewRetention);
        if (!TestProfile::interactive()) {
            menu->addSeparator();
            menu->addAction(tr("Export CSV without names…"), this, [this] { exportSnapshot("csv"); });
            menu->addAction(tr("Export JSON without names…"), this, [this] { exportSnapshot("json"); });
        }
        auto *remove = filter->menu();
        remove->clear();
        const auto chips = workspace.value("filters").toArray();
        filter->setVisible(!workspace.value("refinements").toArray().isEmpty());
        filter->setText(chips.isEmpty() ? tr("Filter") : tr("Filters %1").arg(chips.size()));
        remove->addAction(tr("Add or edit filter…"), this, &AnalyticsPanel::editFilter);
        if (!chips.isEmpty()) remove->addSeparator();
        QStringList labels;
        for (const QJsonValue chip : chips) {
            const auto label = chip["title"].toString();
            const auto next = chip["options"].toObject();
            labels << label;
            remove->addAction(tr("Remove %1").arg(QString(label).replace("&", "&&")), this,
                              [this, next] { select(next); });
        }
        const auto previous = workspace.value("baseline").toString();
        QString text = workspace.value("range").toString() + "  ·  " + report.value("timezone").toString();
        if (!previous.isEmpty()) text += tr("\nEarlier  %1").arg(previous);
        if (!labels.isEmpty()) text += "\n" + labels.join("    ");
        dates->setText(text);
    }

    void arrangeCards()
    {
        if (tileCount < 1) return;
        const int widthPerTile = fontMetrics().horizontalAdvance("999,999,999.000") + 52;
        const int count = width() > tileCount * widthPerTile ? tileCount : width() > 2 * widthPerTile ? 2 : 1;
        if (columns == count) return;
        columns = count;
        for (auto *label : std::as_const(tiles)) cards->removeWidget(label);
        for (int i = 0; i < tiles.size(); ++i) {
            cards->setColumnStretch(i, i < count ? 1 : 0);
            if (i < tileCount) {
                const int span = i == tileCount - 1 && i % count == 0 ? count : 1;
                cards->addWidget(tiles.at(i), i / count, i % count, 1, span);
            }
        }
    }

    void displayCards()
    {
        const auto values = workspace.value("cards").toArray();
        const auto hint = report.value("overall").toObject().value("hint").toString();
        tileCount = int((std::min)(values.size(), tiles.size()));
        const QStringList colors = {"#5fe1ca", "#ff9a65", "#73baff", "#c4a1ff"};
        for (int i = 0; i < tiles.size(); ++i) {
            auto *label = tiles.at(i);
            label->setVisible(i < tileCount);
            if (i >= tileCount) continue;
            const auto entry = values.at(i).toObject();
            const auto title = entry.value("title").toString();
            const auto amount = entry.value("value").toString();
            const auto detail = entry.value("detail").toString();
            const auto tint = i == tileCount - 1 ? colors.last() : colors.at(i);
            label->setText(title.toHtmlEscaped() + "<br><span style='font-size:" +
                           QString::number(Dashboard::typeSize(18)) + "px;font-weight:600;color:" +
                           tint + "'>" + amount.toHtmlEscaped() + "</span><br>" + detail.toHtmlEscaped());
            label->setToolTip(hint);
            label->setAccessibleName(title + " " + amount + " " + detail);
        }
        columns = 0;
        arrangeCards();
    }

    void applyAccessibility() override {
        displayCards();
        refreshCaption();
    }

    void refreshCaption() {
        auto *cell=heatmap->currentItem();
        if (!cell && Dashboard::accessibility.showChartValues) cell=heatmap->item(0,0);
        const auto reading=cell ? cell->data(Qt::AccessibleTextRole).toString() : QString();
        hourReading->setText(reading);
        hourReading->setVisible(!reading.isEmpty());
    }

    void displayHeatmap()
    {
        const QSignalBlocker quiet(heatmap);
        heatmap->clearContents();
        const auto cells = report.value("heatmap").toArray();
        double peak = 0;
        for (const QJsonValue entry : cells) peak = (std::max)(peak, entry["value"].toDouble());
        if (peak<=0) peak=1;
        for (const QJsonValue entry : cells) {
            const int day = entry["weekday"].toInt() - 1;
            const int hour = entry["hour"].toInt(-1);
            if (day < 0 || day >= 7 || hour < 0 || hour >= 24) continue;
            auto *item = new QTableWidgetItem;
            const auto value = entry["value"];
            QColor color("#ce8745");
            if (value.isDouble()) {
                color = QColor("#5fe1ca");
                color.setAlphaF(float(0.18 + 0.82 * std::sqrt(value.toDouble() / peak)));
                if (value.toDouble() == 0) item->setText("•");
            }
            if (entry["state"].toString() != "empty") {
                item->setBackground(color);
                if (!value.isDouble()) item->setText("?");
            }
            item->setTextAlignment(Qt::AlignCenter);
            const auto dayName = heatmap->verticalHeaderItem(day)->text();
            const auto hint = dayName + " " + QString::number(hour) + ":00\n" + entry["hint"].toString();
            item->setToolTip(hint);
            item->setData(Qt::AccessibleTextRole, hint);
            item->setData(Qt::UserRole, entry["destination"].toObject());
            heatmap->setItem(day, hour, item);
        }
        refreshCaption();
    }

    static void put(QTableWidget *table, int row, int column, const QString &value, const QString &hint)
    {
        auto *item = new QTableWidgetItem(value);
        if (column) item->setTextAlignment(Qt::AlignRight | Qt::AlignVCenter);
        item->setToolTip("<qt>" + hint.toHtmlEscaped().replace("\n", "<br>") + "</qt>");
        table->setItem(row, column, item);
    }

    static void fit(QTableWidget *table)
    {
        auto *head = table->horizontalHeader();
        const int rest = head->length() - head->sectionSize(0);
        table->setColumnWidth(0, (std::max)(140, table->viewport()->width() - rest));
    }

    void displayRows()
    {
        const auto rows = report.value("rows").toArray();
        const auto matches = report.value("matches").toInteger();
        const auto offset = report.value("offset").toInteger();
        const bool paired = workspace.contains("baseline");
        const auto title = group->currentText();
        breakdown->setText(rows.isEmpty() ? tr("No matching observations") :
            tr("%1  ·  %2–%3 of %4").arg(title).arg(offset + 1).arg(offset + rows.size()).arg(matches));
        const auto action = workspace.value("lifetimes").toObject();
        lifetime->setText(action.value("title").toString());
        lifetime->setToolTip(action.value("hint").toString());
        lifetime->setVisible(!action.isEmpty());
        earlier->setVisible(workspace.contains("previousPage"));
        later->setVisible(workspace.contains("nextPage"));
        rank->clearContents();
        rank->setRowCount(int(rows.size()));
        rank->setColumnHidden(2, !paired);
        rank->setColumnHidden(3, !paired);
        double peak = 0;
        for (const QJsonValue entry : rows) peak = (std::max)(peak, entry["value"].toDouble());
        if (peak<=0) peak=1;
        bool hasDetails = false;
        for (int row = 0; row < rows.size(); ++row) {
            const auto entry = rows.at(row).toObject();
            const auto hint = entry.value("key").toString() + "\n" + entry.value("hint").toString();
            put(rank, row, 0, entry.value("displayKey").toString(entry.value("key").toString()), hint);
            int column = 1;
            for (const auto key : {"reading", "earlier", "change", "reporting", "detail"})
                put(rank, row, column++, entry.value(key).toString(), hint);
            if (!entry.value("detail").toString().isEmpty()) hasDetails = true;
            rank->item(row, 0)->setData(Qt::UserRole, entry.value("destination").toObject());
            rank->item(row, 0)->setData(Qt::UserRole + 1, entry.value("value").toDouble() / peak);
        }
        rank->setColumnHidden(5, !hasDetails);
        rank->setVisible(!rows.isEmpty());
        const auto measures = workspace.value("timings").toArray();
        timings->setVisible(!measures.isEmpty());
        timingTitle->setVisible(!measures.isEmpty());
        timings->setRowCount(int(measures.size()));
        for (int row = 0; row < measures.size(); ++row) {
            const auto entry = measures.at(row).toObject();
            const auto name = entry.value("name").toString() + " · " + entry.value("unit").toString();
            const auto hint = tr("Ranges contain the ranked observation. Missing measurements are excluded.");
            put(timings, row, 0, name, hint);
            int column = 1;
            for (const auto key : {"samples", "p50", "p90", "p95", "p99"})
                put(timings, row, column++, entry.value(key).toString(), hint);
        }
        timings->setMinimumHeight(timings->rowCount() * timings->verticalHeader()->defaultSectionSize() + 55);
        fit(rank);
        fit(timings);
    }

    void render()
    {
        populate(mode, workspace.value("modes").toArray(), workspace.value("mode").toString());
        populate(group, workspace.value("groups").toArray(), report.value("by").toString());
        populate(metric, workspace.value("metrics").toArray(), report.value("metric").toString());
        back->setEnabled(!history.isEmpty());
        compare->setChecked(workspace.contains("baseline"));
        compare->setEnabled(workspace.value("canCompare").toBool());
        scopeNote->setText(workspace.value("scopeNote").toString());
        scopeNote->setVisible(!scopeNote->text().isEmpty());
        displayMenus();
        displayCards();
        const auto summary = workspace.value("retention").toObject().value("summary").toString();
        policy->setText(tr("Local history · %1").arg(summary));
        policy->setVisible(!summary.isEmpty());
        retention->setVisible(!TestProfile::interactive() && !summary.isEmpty());
        QStringList warnings;
        for (const auto &source : {report, report.value("comparison").toObject()}) {
            const auto notices = source.value("warnings").toArray();
            for (const auto &notice : notices) warnings.append(notice.toString());
        }
        warnings.removeDuplicates();
        message->setText(warnings.join(" "));
        message->setVisible(!warnings.isEmpty());
        displayHeatmap();
        displayRows();
    }

    void drill(const QTableWidgetItem *item)
    {
        if (!item) return;
        const auto next = item->data(Qt::UserRole).toJsonObject();
        if (!next.isEmpty()) select(next);
    }

protected:
    bool eventFilter(QObject *watched, QEvent *event) override
    {
        if (event->type() == QEvent::Resize) {
            if (watched == rank->viewport()) fit(rank);
            if (watched == timings->viewport()) fit(timings);
        }
        return QWidget::eventFilter(watched, event);
    }

    void resizeEvent(QResizeEvent *event) override
    {
        QWidget::resizeEvent(event);
        arrangeCards();
    }

    void showEvent(QShowEvent *event) override
    {
        QWidget::showEvent(event);
        select(options);
    }
    void hideEvent(QHideEvent *event) override
    {
        ++revision;
        discardFleetDetails();
        const auto dialogs = findChildren<QDialog *>(Qt::FindDirectChildrenOnly);
        for (auto *dialog : dialogs) if (dialog->isVisible()) dialog->reject();
        QWidget::hideEvent(event);
    }

public:
    explicit AnalyticsPanel(QWidget *parent = nullptr) : QWidget(parent)
    {
        detailTimer->setSingleShot(true);
        detailTimer->setTimerType(Qt::PreciseTimer);
        connect(detailTimer, &QTimer::timeout, this, [this] { scheduleExpiry(); });
        auto *layout = new QVBoxLayout(this);
        layout->setSpacing(8);
        layout->setContentsMargins(0, 0, 0, 0);
        auto *scope = new QHBoxLayout;
        mode->setObjectName("analyticsMode");
        group->setObjectName("analyticsGroup");
        metric->setObjectName("analyticsMetric");
        mode->setAccessibleName(tr("Data source"));
        group->setAccessibleName(tr("Breakdown"));
        metric->setAccessibleName(tr("Measurement"));
        for (auto *box : {mode, group, metric}) {
            box->setSizeAdjustPolicy(QComboBox::AdjustToMinimumContentsLengthWithIcon);
            box->setMinimumContentsLength(3);
            box->setStyleSheet("QComboBox { padding:7px 14px 7px 6px; }");
            box->setSizePolicy(QSizePolicy::Ignored, QSizePolicy::Preferred);
            scope->addWidget(box, 1);
        }
        layout->addLayout(scope);
        auto *bar = new QHBoxLayout;
        back->setObjectName("analyticsBack");
        back->setArrowType(Qt::LeftArrow);
        back->setAccessibleName(tr("Back"));
        back->setToolTip(tr("Previous selection"));
        back->setEnabled(false);
        for (auto *button : {period, saved, filter}) {
            button->setStyleSheet("QToolButton { padding:5px 13px 5px 7px; border:1px solid #454851; border-radius:5px; }"
                                  "QToolButton:hover, QToolButton:focus { border-color:#5fe1ca; }");
        }
        period->setText(tr("Period"));
        saved->setObjectName("analyticsViews");
        saved->setText(tr("Views"));
        saved->setToolTip(tr("Save, open and export dashboards"));
        filter->setObjectName("analyticsFilter");
        filter->hide();
        compare->setObjectName("analyticsCompare");
        compare->setToolTip(tr("Compare with the preceding interval of equal duration"));
        refresh->setObjectName("analyticsRefresh");
        buildMenus();
        bar->addWidget(back);
        bar->addWidget(period);
        bar->addWidget(compare);
        bar->addStretch();
        bar->addWidget(saved);
        bar->addWidget(refresh);
        layout->addLayout(bar);
        auto *notice = new QHBoxLayout(receipt);
        notice->setContentsMargins(0, 0, 0, 0);
        outcome->setObjectName("analyticsOutcome");
        outcome->setTextFormat(Qt::PlainText);
        outcome->setTextInteractionFlags(Qt::TextSelectableByMouse | Qt::TextSelectableByKeyboard);
        outcome->setSizePolicy(QSizePolicy::Ignored, QSizePolicy::Preferred);
        outcome->setWordWrap(true);
        auto *dismiss = new QToolButton(receipt);
        dismiss->setText(tr("Dismiss"));
        dismiss->setAccessibleName(tr("Dismiss result"));
        connect(dismiss, &QToolButton::clicked, receipt, &QWidget::hide);
        notice->addWidget(outcome, 1);
        notice->addWidget(dismiss);
        receipt->hide();
        layout->addWidget(receipt);
        auto *scroll = new QScrollArea(this);
        scroll->setWidgetResizable(true);
        scroll->setFrameShape(QFrame::NoFrame);
        scroll->setAccessibleName(tr("Analytics results"));
        scroll->setMinimumHeight(180);
        layout->addWidget(scroll, 1);
        auto *body = new QWidget;
        auto *charts = new QVBoxLayout(body);
        charts->setContentsMargins(0, 0, 4, 0);
        charts->setSpacing(8);
        scroll->setWidget(body);
        for (auto *label : {dates, message, scopeNote, activity, breakdown, timingTitle, policy}) {
            label->setTextFormat(Qt::PlainText);
            label->setWordWrap(true);
            label->setSizePolicy(QSizePolicy::Ignored, QSizePolicy::Preferred);
        }
        auto *selected = new QHBoxLayout;
        selected->addWidget(dates, 1);
        selected->addWidget(filter);
        charts->addLayout(selected);
        for (int i = 0; i < 4; ++i) {
            auto *tile = new QLabel(body);
            tile->setObjectName(i ? "tile" : "analyticsSummary");
            tile->setTextFormat(Qt::RichText);
            tile->setStyleSheet("QLabel { background:#1e1f24; border:1px solid #303138; border-radius:9px; padding:10px; color:#babcc5; }");
            tile->setSizePolicy(QSizePolicy::Ignored, QSizePolicy::Preferred);
            tile->setMinimumHeight(3 * fontMetrics().lineSpacing() + 28);
            tile->setWordWrap(true);
            tile->hide();
            tiles.append(tile);
        }
        charts->addLayout(cards);
        scopeNote->setObjectName("analyticsScope");
        scopeNote->hide();
        charts->addWidget(scopeNote);
        message->setStyleSheet("QLabel { color:#ffb570; }");
        charts->addWidget(message);
        activity->setText(tr("Activity by hour   ·   Empty = no records    ? = unknown    Dot = zero"));
        charts->addWidget(activity);
        heatmap->setObjectName("analyticsHeatmap");
        heatmap->setAccessibleName(tr("Usage by weekday and hour. Activate a cell to filter."));
        heatmap->setStyleSheet("QHeaderView::section { padding:1px; }");
        heatmap->setItemDelegate(new HeatCells(heatmap));
        heatmap->setMouseTracking(true);
        QStringList hours;
        for (int i = 0; i < 24; ++i) hours.append(i % 3 == 0 ? QString::number(i) : QString());
        heatmap->setHorizontalHeaderLabels(hours);
        heatmap->setVerticalHeaderLabels({tr("Mon"), tr("Tue"), tr("Wed"), tr("Thu"), tr("Fri"), tr("Sat"), tr("Sun")});
        heatmap->horizontalHeader()->setMinimumSectionSize(10);
        heatmap->horizontalHeader()->setSectionResizeMode(QHeaderView::Stretch);
        heatmap->verticalHeader()->setSectionResizeMode(QHeaderView::Fixed);
        heatmap->verticalHeader()->setMinimumSectionSize(14);
        heatmap->verticalHeader()->setDefaultSectionSize((std::max)(16, fontMetrics().height() + 2));
        heatmap->setFixedHeight(7 * heatmap->verticalHeader()->defaultSectionSize() +
                                heatmap->horizontalHeader()->sizeHint().height() + 6);
        heatmap->setCursor(Qt::PointingHandCursor);
        charts->addWidget(heatmap);
        hourReading->setObjectName("hourReading");
        hourReading->setTextFormat(Qt::PlainText);
        hourReading->setWordWrap(true);
        hourReading->hide();
        charts->addWidget(hourReading);
        connect(heatmap,&QTableWidget::currentItemChanged,this,[this] { refreshCaption(); });
        auto *heading = new QHBoxLayout;
        breakdown->setObjectName("chartTitle");
        heading->addWidget(breakdown, 1);
        lifetime->setObjectName("analyticsLifetime");
        lifetime->hide();
        heading->addWidget(lifetime);
        earlier->setText(tr("Previous"));
        later->setText(tr("Next"));
        heading->addWidget(earlier);
        heading->addWidget(later);
        charts->addLayout(heading);
        rank->setObjectName("analyticsRank");
        rank->setItemDelegateForColumn(0, new RankBars(rank));
        rank->setAccessibleName(tr("Breakdown. Activate a row to inspect it."));
        rank->setCursor(Qt::PointingHandCursor);
        timings->setObjectName("analyticsTimings");
        timings->setAccessibleName(tr("Timing distributions"));
        for (auto *table : {heatmap, rank, timings}) {
            table->setEditTriggers(QAbstractItemView::NoEditTriggers);
            table->setTabKeyNavigation(false);
            table->setSelectionMode(QAbstractItemView::SingleSelection);
            table->setShowGrid(false);
            if (table == heatmap) continue;
            table->setColumnCount(6);
            table->verticalHeader()->hide();
            table->setSelectionBehavior(QAbstractItemView::SelectRows);
            table->setAlternatingRowColors(true);
            table->setWordWrap(false);
            table->horizontalHeader()->setMinimumSectionSize(95);
            table->horizontalHeader()->setSectionResizeMode(QHeaderView::ResizeToContents);
            table->horizontalHeader()->setSectionResizeMode(0, QHeaderView::Interactive);
            table->viewport()->installEventFilter(this);
        }
        rank->horizontalHeader()->setSectionResizeMode(5, QHeaderView::Interactive);
        rank->setColumnWidth(5, 190);
        rank->setHorizontalHeaderLabels({tr("Selection"), tr("Current"), tr("Earlier"), tr("Change"),
                                         tr("Reporting"), tr("Detail")});
        rank->setMinimumHeight(125);
        charts->addWidget(rank, 2);
        auto *retentionRow = new QHBoxLayout;
        retention->setObjectName("analyticsRetention");
        retention->setText(tr("Review retention…"));
        connect(retention, &QToolButton::clicked, this, &AnalyticsPanel::reviewRetention);
        policy->hide();
        retention->hide();
        retentionRow->addWidget(policy, 1);
        retentionRow->addWidget(retention);
        charts->addLayout(retentionRow);
        timingTitle->setText(tr("Timing distributions  ·  Each range contains the ranked observation."));
        charts->addWidget(timingTitle);
        timings->setHorizontalHeaderLabels({tr("Measurement"), tr("Samples"), "P50", "P90", "P95", "P99"});
        charts->addWidget(timings, 1);
        auto *note = new QLabel(tr("End time is exclusive. * Partial coverage. A dash means unavailable. Gaps between records cannot establish idle time."), this);
        note->setWordWrap(true);
        note->setSizePolicy(QSizePolicy::Ignored, QSizePolicy::Preferred);
        charts->addWidget(note);

        connect(mode, &QComboBox::activated, this, [this](int index) {
            select(workspace.value("modes").toArray().at(index)["options"].toObject());
        });
        connect(group, &QComboBox::activated, this, [this] { change("--by", group->currentData().toString()); });
        connect(metric, &QComboBox::activated, this, [this] { change("--metric", metric->currentData().toString()); });
        connect(back, &QToolButton::clicked, this, [this] { if (!history.isEmpty()) select(history.last(), true); });
        connect(lifetime, &QToolButton::clicked, this, [this] {
            const auto target = workspace.value("lifetimes").toObject().value("options").toObject();
            if (!target.isEmpty()) select(target);
        });
        connect(earlier, &QToolButton::clicked, this, [this] { select(workspace.value("previousPage").toObject()); });
        connect(later, &QToolButton::clicked, this, [this] { select(workspace.value("nextPage").toObject()); });
        connect(compare, &QCheckBox::clicked, this, [this](bool enabled) {
            auto next = options;
            for (const auto key : {"--compare", "--compare-since", "--compare-until", "--offset"}) next.remove(key);
            if (enabled) next["--compare"] = "";
            select(next);
        });
        connect(refresh, &QPushButton::clicked, this, [this] { select(options); });
        const auto inspectRow = [this](int row, int) { drill(rank->item(row, 0)); };
        const auto inspectCell = [this](int row, int column) { drill(heatmap->item(row, column)); };
        connect(rank, &QTableWidget::cellActivated, this, inspectRow);
        connect(rank, &QTableWidget::cellClicked, this, inspectRow);
        connect(heatmap, &QTableWidget::cellActivated, this, inspectCell);
        connect(heatmap, &QTableWidget::cellClicked, this, inspectCell);
    }
};
