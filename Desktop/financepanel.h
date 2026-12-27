#pragma once

#include "engine.h"
#include "testprofile.h"
#include <QtConcurrent/QtConcurrentRun>
#include <QtWidgets>
#include <algorithm>
#include <functional>
#include <utility>

// The engine provides the measurement labels, coverage and budget states as
// well as the numbers. No provider or billing rules are repeated in Widgets.
class FinancePanel final : public QWidget {
    Q_DISABLE_COPY_MOVE(FinancePanel)
    QDateEdit *period = new QDateEdit;
    QComboBox *group = new QComboBox;
    QPushButton *reload = new QPushButton;
    QPushButton *settings = new QPushButton("Finance");
    QLabel *message = new QLabel;
    QLabel *coverage = new QLabel;
    QLabel *notice = new QLabel;
    QLabel *intro = new QLabel;
    QLabel *detail = new QLabel;
    QTabBar *sections = new QTabBar;
    QTableWidget *rows = new QTableWidget;
    QGridLayout *cards = new QGridLayout;
    QScrollArea *scroll = new QScrollArea;
    QWidget *page = new QWidget;
    QList<QLabel *> tiles;
    QJsonArray pages;
    QTimer debounce;
    int columns = 0;
    quint64 ticket = 0;

    static void setupLabel(QLabel *label) {
        label->setTextFormat(Qt::PlainText);
        label->setWordWrap(true);
        label->setMinimumWidth(0);
        label->setSizePolicy(QSizePolicy::Ignored, QSizePolicy::Preferred);
    }
    static void note(QLabel *label, const QString &text) {
        label->setText(text);
        label->setVisible(!text.isEmpty());
    }
    void arrangeCards() {
        const int widthPerCard = fontMetrics().horizontalAdvance("$999,999.000000") + 56;
        int count = 1;
        if (width() >= 4 * widthPerCard) count = 4;
        else if (width() >= 2 * widthPerCard) count = 2;
        if (count == columns) return;
        columns = count;
        for (auto *tile : std::as_const(tiles)) cards->removeWidget(tile);
        for (int i = 0; i < tiles.size(); ++i) {
            cards->addWidget(tiles.at(i), i / columns, i % columns);
            cards->setColumnStretch(i, i < columns ? 1 : 0);
        }
    }
    void selection() {
        const auto cell = rows->item(rows->currentRow(), 0);
        note(detail, cell ? cell->data(Qt::UserRole).toString() : QString());
    }
    void showSection() {
        const int index = sections->currentIndex();
        if (index < 0 || index >= pages.size()) return;
        group->setEnabled(index == 0);
        const QJsonObject page = pages.at(index).toObject();
        const auto values = page.value("rows").toArray();
        note(intro, page.value("note").toString());
        rows->setUpdatesEnabled(false);
        rows->setRowCount(0);
        rows->setRowCount(int(values.size()));
        const QStringList names{group->currentText(), "Budget", "Plan", "Scenario"};
        const QStringList labels{"API equivalent", "Used / limit", "Monthly fee", "Value"};
        rows->setHorizontalHeaderLabels({names.value(index), labels.value(index), index == 0 ? "Share" : "Used"});
        rows->setColumnHidden(2, index >= 2);
        int r = 0;
        for (const auto &entry : values) {
            const auto data = entry.toObject();
            const auto title = data.value("title").toString();
            const auto value = data.value("value").toString();
            const auto explanation = data.value("note").toString();
            const auto full = title + "   ·   " + value + "\n" + explanation + "\n" + data.value("detail").toString();
            auto *label = new QTableWidgetItem(title);
            label->setData(Qt::UserRole, full);
            label->setToolTip(full.toHtmlEscaped());
            label->setData(Qt::AccessibleDescriptionRole, explanation);
            rows->setItem(r, 0, label);
            auto *amount = new QTableWidgetItem(value);
            amount->setTextAlignment(Qt::AlignVCenter | Qt::AlignRight);
            rows->setItem(r, 1, amount);
            const auto fraction = data.value("fraction");
            if (index < 2 && fraction.isDouble()) {
                auto *bar = new QProgressBar(rows);
                bar->setRange(0, 1000);
                bar->setValue(qRound(fraction.toDouble() * 1000));
                bar->setAccessibleName((index == 0 ? "API share for " : "Budget usage for ") + title);
                const double pct = data.value("percentage").toDouble(100 * fraction.toDouble());
                bar->setFormat(QLocale().toString(pct, 'f', 1) + "%");
                bar->setStyleSheet("QProgressBar{border:0;background:#23262d;border-radius:4px;text-align:center;color:white;}"
                                    "QProgressBar::chunk{background:#15695e;border-radius:4px;}");
                bar->setAttribute(Qt::WA_TransparentForMouseEvents);
                rows->setCellWidget(r, 2, bar);
            } else if (index < 2) {
                rows->setItem(r, 2, new QTableWidgetItem("—"));
            }
            ++r;
        }
        rows->setUpdatesEnabled(true);
        rows->setVisible(!values.isEmpty());
        if (!values.isEmpty()) { rows->setCurrentCell(0, 0); selection(); }
        else note(detail, index == 0 ? "No records for this month. Choose another period or check the connected sources." : "");
    }
    void render(const QJsonObject &panel) {
        const auto summary = panel.value("cards").toArray();
        for (int i = 0; i < tiles.size(); ++i) {
            auto *tile = tiles.at(i);
            tile->setVisible(i < summary.size());
            if (i >= summary.size()) continue;
            const auto data = summary.at(i).toObject();
            const auto title = data.value("title").toString();
            const auto value = data.value("value").toString();
            const auto hint = data.value("note").toString();
            tile->setText(title.toHtmlEscaped() + "<br><big><b>" + value.toHtmlEscaped() +
                          "</b></big><br>" + hint.toHtmlEscaped());
            tile->setAccessibleName(title + " " + value + " " + hint);
        }
        note(coverage, panel.value("coverage").toString());
        note(notice, panel.value("notice").toString());
        pages = panel.value("sections").toArray();
        const QSignalBlocker quiet(sections);
        const int selected = (std::max)(0, sections->currentIndex());
        while (sections->count()) sections->removeTab(0);
        for (const auto &page : std::as_const(pages)) sections->addTab(page.toObject().value("title").toString());
        sections->setCurrentIndex((std::min)(selected, sections->count() - 1));
        sections->setVisible(!pages.isEmpty());
        if (pages.isEmpty()) {
            rows->hide();
            intro->hide();
            detail->hide();
        } else showSection();
    }

    using Reply = std::function<void(const QJsonObject &)>;
    void request(QStringList arguments, Reply finished) {
        if (!isVisible()) return;
        debounce.stop();
        arguments.prepend("finance");
        const bool report = arguments.contains("--panel");
        const auto issued = ++ticket;
        reload->setEnabled(false);
        settings->setEnabled(false);
        period->setEnabled(report);
        group->setEnabled(report && sections->currentIndex() == 0);
        note(message, report ? "Reading this month’s usage…" : "Checking local settings…");
        auto *watcher = new QFutureWatcher<QJsonObject>(this);
        const auto receive = [this, watcher, issued, report, finished = std::move(finished)] {
            watcher->deleteLater();
            if (ticket != issued || !isVisible()) return;
            period->setEnabled(true);
            group->setEnabled(sections->currentIndex() == 0);
            settings->setEnabled(!TestProfile::interactive());
            reload->setEnabled(true);
            const auto response = watcher->result();
            if (response.contains("error")) {
                if (report) render({});
                note(message, response.value("error").toString());
                return;
            }
            note(message, {});
            finished(response);
        };
        connect(watcher, &QFutureWatcher<QJsonObject>::finished, this, receive);
        const auto query = [arguments] { return Engine::query(arguments); };
        watcher->setFuture(QtConcurrent::run(query));
    }
    void refresh(const QString &status = {}) {
        debounce.stop();
        const auto display = [this, status](const QJsonObject &panel) {
            render(panel);
            note(message, status);
        };
        request({"--panel", "--month", period->date().toString("yyyy-MM"), "--by", group->currentData().toString(),
                 "--limit", "100"}, display);
    }
    void review(const QStringList &args) {
        const auto ask = [this, args](const QJsonObject &result) {
            if (!result.value("changed").toBool()) { note(message, "No changes to apply."); return; }
            const auto revision = result.value("revision").toString();
            if (revision.isEmpty()) { note(message, "Unable to verify the preview."); return; }
            const auto before = result.value("previous").toObject().value("summary").toString();
            const auto after = result.value("proposed").toObject().value("summary").toString();
            const auto target = result.value("target").toString();
            const auto text = "Current\n" + before + "\n\nProposed\n" + after +
                "\n\nAgentMeter will back up and replace " + target + " on this machine.";
            QMessageBox preview(QMessageBox::Question, "Apply local finance settings?", text,
                                QMessageBox::Apply | QMessageBox::Cancel, this);
            preview.setDefaultButton(QMessageBox::Cancel);
            preview.setTextFormat(Qt::PlainText);
            if (preview.exec() != QMessageBox::Apply) return;
            const auto applied = [this](const QJsonObject &saved) {
                QString status = "Settings saved. Restore earlier settings from the Finance menu.";
                if (saved.value("restart").toBool()) status += " Reopen AgentMeter to use dated prices throughout the app.";
                refresh(status);
            };
            request(args + QStringList{"--apply", "--revision", revision}, applied);
        };
        request(args, ask);
    }
    void choose(bool history) {
        const auto file = QFileDialog::getOpenFileName(this, "Preview local settings", {}, "JSON files (*.json)");
        if (file.isEmpty()) return;
        QStringList args = {"configure", "--file", file};
        if (history) args << "--history";
        review(args);
    }
    void restore() {
        const auto list = [this](const QJsonObject &result) {
            QStringList names;
            const auto entries = result.value("backups").toArray();
            for (const auto &name : entries) names << name.toString();
            if (names.isEmpty()) { note(message, "There are no saved finance backups."); return; }
            const auto selected = QInputDialog::getItem(this, "Restore local settings", "Preview a backup", names, 0, false);
            if (!selected.isEmpty()) review({"restore", selected});
        };
        request({"backups"}, list);
    }
    void adjust() {
        QDialog dialog(this);
        dialog.setWindowTitle("Monthly assumptions");
        QFormLayout form(&dialog);
        form.setRowWrapPolicy(QFormLayout::WrapLongRows);
        form.addRow(new QLabel("Blank amounts keep your existing settings."));
        QLineEdit budget, power, hardware;
        QCheckBox remove("Remove the overall API budget");
        QSpinBox months;
        QDateEdit from(period->date());
        QDoubleSpinBox share;
        from.setDisplayFormat("MMMM yyyy");
        months.setRange(1, 600);
        months.setValue(36);
        share.setRange(0, 100);
        share.setValue(100);
        form.addRow("API budget in USD", &budget);
        form.addRow(&remove);
        form.addRow("Electricity in USD per kWh", &power);
        form.addRow("Hardware purchase in USD", &hardware);
        form.addRow("Lifetime in months", &months);
        form.addRow("First month", &from);
        form.addRow("Share for AI (%)", &share);
        QDialogButtonBox buttons(QDialogButtonBox::Ok | QDialogButtonBox::Cancel);
        buttons.button(QDialogButtonBox::Ok)->setText("Preview");
        form.addRow(&buttons);
        connect(&buttons, &QDialogButtonBox::accepted, &dialog, &QDialog::accept);
        connect(&buttons, &QDialogButtonBox::rejected, &dialog, &QDialog::reject);
        const auto sync = [&] {
            budget.setEnabled(!remove.isChecked());
            const bool machine = !hardware.text().isEmpty();
            months.setEnabled(machine);
            from.setEnabled(machine);
            share.setEnabled(machine);
            buttons.button(QDialogButtonBox::Ok)->setEnabled(machine || remove.isChecked() ||
                                                            !budget.text().isEmpty() || !power.text().isEmpty());
        };
        connect(&remove, &QCheckBox::toggled, &dialog, sync);
        for (auto *field : {&hardware, &budget, &power}) connect(field, &QLineEdit::textChanged, &dialog, sync);
        sync();
        if (dialog.exec() != QDialog::Accepted) return;
        const auto decimal = [](const QLineEdit &field) {
            return field.text().trimmed().replace(QLocale().decimalPoint(), ".");
        };
        QStringList args = {"set"};
        if (remove.isChecked() || !budget.text().isEmpty()) args << "--api-budget" << (remove.isChecked() ? "off" : decimal(budget));
        if (!power.text().isEmpty()) args << "--kwh-usd" << decimal(power);
        if (!hardware.text().isEmpty()) {
            args << "--hardware-usd" << decimal(hardware) << "--months" << QString::number(months.value())
                 << "--from" << from.date().toString("yyyy-MM") << "--share" << QString::number(share.value());
        }
        review(args);
    }

    // Qt's minimum layout height excludes extra lines in wrapping labels.
    // Preserve their space when the surrounding dashboard scrolls vertically.
    void fitHeight() {
        if (!isVisible() || !page->layout()) return;
        const int inner = scroll->viewport()->width();
        if (inner <= 0) return;
        const int preferred = page->layout()->heightForWidth(inner);
        if (preferred <= 0) return;
        const int flexible = rows->isHidden() ? 0 : (std::max)(0, rows->sizeHint().height() - rows->minimumHeight());
        const int needed = preferred - flexible;
        if (needed != page->minimumHeight()) page->setMinimumHeight(needed);
    }
    bool eventFilter(QObject *object, QEvent *event) override {
        if ((object == page && event->type() == QEvent::LayoutRequest)
            || (object == scroll->viewport() && event->type() == QEvent::Resize)) {
            fitHeight();
        }
        return QWidget::eventFilter(object, event);
    }
    void showEvent(QShowEvent *event) override {
        QWidget::showEvent(event);
        period->setMaximumDate(QDate::currentDate());
        arrangeCards();
        refresh();
    }
    void hideEvent(QHideEvent *event) override {
        ++ticket;
        debounce.stop();
        QWidget::hideEvent(event);
    }
    void resizeEvent(QResizeEvent *event) override {
        QWidget::resizeEvent(event);
        arrangeCards();
        fitHeight();
    }
public:
    FinancePanel() {
        auto *main = new QVBoxLayout(this);
        main->setContentsMargins(0, 0, 0, 0);
        main->setSpacing(10);
        auto *controls = new QHBoxLayout;
        period->setAccessibleName("Report month");
        period->setDisplayFormat("MMM yyyy");
        reload->setIcon(style()->standardIcon(QStyle::SP_BrowserReload));
        reload->setAccessibleName("Refresh finance report");
        reload->setToolTip("Refresh finance report");
        period->setDateRange(QDate(1970, 1, 1), QDate::currentDate());
        period->setDate(QDate::currentDate());
        group->setAccessibleName("Group equivalents by");
        for (const auto &key : {"Provider","Account","Model","Project","Task","Agent","Session"}) {
            group->addItem(key, QString::fromLatin1(key).toLower());
        }
        if (TestProfile::interactive()) {
            settings->setEnabled(false);
            settings->setToolTip("Configuration is disabled in a test profile.");
        } else {
            auto *menu = new QMenu(settings);
            menu->addAction("Set budget and local costs…", this, &FinancePanel::adjust);
            menu->addSeparator();
            menu->addAction("Import finance settings…", this, [this] { choose(false); });
            menu->addAction("Import dated prices…", this, [this] { choose(true); });
            menu->addAction("Restore a backup…", this, &FinancePanel::restore);
            settings->setMenu(menu);
        }
        controls->addWidget(period);
        controls->addWidget(group);
        controls->addStretch(1);
        controls->addWidget(reload);
        controls->addWidget(settings);
        main->addLayout(controls);
        scroll->setWidgetResizable(true);
        scroll->setHorizontalScrollBarPolicy(Qt::ScrollBarAlwaysOff);
        scroll->setFrameShape(QFrame::NoFrame);
        auto *layout = new QVBoxLayout(page);
        layout->setContentsMargins(0, 0, 0, 0);
        layout->setSpacing(10);
        scroll->setWidget(page);
        main->addWidget(scroll, 1);
        page->installEventFilter(this);
        scroll->viewport()->installEventFilter(this);
        for (auto *label : {message, coverage, notice, intro, detail}) {
            setupLabel(label);
            label->hide();
        }
        layout->addWidget(message);
        for (int i = 0; i < 4; ++i) {
            auto *tile = new QLabel(page);
            tile->setTextFormat(Qt::RichText);
            tile->setObjectName("tile");
            tile->setMinimumHeight(3 * fontMetrics().lineSpacing() + 36);
            tile->setSizePolicy(QSizePolicy::Ignored, QSizePolicy::Preferred);
            tile->setWordWrap(false);
            tile->hide();
            tiles.append(tile);
        }
        layout->addLayout(cards);
        layout->addWidget(coverage);
        notice->setObjectName("status");
        layout->addWidget(notice);
        sections->setUsesScrollButtons(true);
        sections->setAccessibleName("Finance detail");
        sections->setObjectName("financeSections");
        layout->addWidget(sections);
        layout->addWidget(intro);
        rows->setColumnCount(3);
        rows->verticalHeader()->hide();
        rows->horizontalHeader()->setSectionResizeMode(0, QHeaderView::Stretch);
        rows->horizontalHeader()->setSectionResizeMode(1, QHeaderView::ResizeToContents);
        rows->setColumnWidth(2, 94);
        rows->setAlternatingRowColors(true);
        rows->setSelectionMode(QAbstractItemView::SingleSelection);
        rows->setSelectionBehavior(QAbstractItemView::SelectRows);
        rows->setEditTriggers(QAbstractItemView::NoEditTriggers);
        rows->setAccessibleName("Financial breakdown");
        rows->setMinimumHeight(138);
        rows->setObjectName("financeRows");
        layout->addWidget(rows, 1);
        detail->setTextInteractionFlags(Qt::TextSelectableByMouse | Qt::TextSelectableByKeyboard);
        detail->setObjectName("tile");
        layout->addWidget(detail);
        auto *footer = new QLabel("USD · Estimates, ledger entries, plan fees and local costs can overlap. Review them separately.");
        setupLabel(footer);
        layout->addWidget(footer);
        debounce.setSingleShot(true);
        debounce.setInterval(std::chrono::milliseconds(160));
        const auto changed = [this] {
            if (!isVisible()) return;
            ++ticket;
            debounce.start();
        };
        connect(group, &QComboBox::currentIndexChanged, this, changed);
        connect(period, &QDateEdit::dateChanged, this, changed);
        connect(&debounce, &QTimer::timeout, this, [this] { refresh(); });
        connect(reload, &QPushButton::clicked, this, [this] { refresh(); });
        connect(sections, &QTabBar::currentChanged, this, &FinancePanel::showSection);
        connect(rows, &QTableWidget::currentCellChanged, this, &FinancePanel::selection);
    }
};
