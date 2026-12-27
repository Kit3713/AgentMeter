#pragma once

#include "engine.h"

#include <QtConcurrent/QtConcurrentRun>
#include <QtWidgets>

#include <functional>

// Plain-text presentation of Swift engine results. No query while hidden,
// no network refresh and no background changes to acknowledgements.
class IncidentsPanel final : public QWidget
{
    Q_DISABLE_COPY_MOVE(IncidentsPanel)
    Q_DECLARE_TR_FUNCTIONS(IncidentsPanel)

public:
    using Query = std::function<QJsonObject(const QStringList &)>;

    explicit IncidentsPanel(QWidget *parent = nullptr, Query request = {})
        : QWidget(parent), query(std::move(request))
    {
        if (!query) query = [](const QStringList &args) { return Engine::query(args); };
        auto layout = new QVBoxLayout(this);
        layout->setContentsMargins(0, 0, 0, 0);
        layout->setSpacing(8);

        auto filters = new QHBoxLayout;
        scope->addItems({tr("This machine"), tr("Fleet")});
        scope->setAccessibleName(tr("Incident scope"));
        scope->setToolTip(tr("Select Fleet, then a machine to include synchronized provider history."));
        scope->setObjectName("incidentScope");
        level->addItem(tr("All severities"), QString());
        level->addItem(tr("Warnings"), "warning");
        level->addItem(tr("For review"), "review");
        level->setAccessibleName(tr("Incident severity"));
        level->setObjectName("incidentSeverity");
        for (auto box : {scope, level}) {
            box->setSizeAdjustPolicy(QComboBox::AdjustToMinimumContentsLengthWithIcon);
            box->setMinimumContentsLength(4);
            box->setMaximumWidth(210);
            filters->addWidget(box, 1);
        }
        filters->addStretch();
        refresh->setObjectName("incidentRefresh");
        refresh->setToolTip(tr("Read cached measurements without contacting peers"));
        filters->addWidget(refresh);
        layout->addLayout(filters);

        auto dates = new QHBoxLayout;
        replay->setObjectName("incidentReplay");
        dates->addWidget(replay);
        until->setAccessibleName(tr("Replay window ending"));
        until->setCalendarPopup(true);
        until->setDateTime(QDateTime::currentDateTime().addSecs(-3600));
        until->setDisplayFormat(QLocale().dateTimeFormat(QLocale::ShortFormat));
        until->setMinimumDate(QDate(1970, 1, 2));
        until->hide();
        dates->addWidget(until);
        dates->addWidget(heading, 1);
        heading->setObjectName("chartTitle");
        heading->setAlignment(Qt::AlignRight | Qt::AlignVCenter);
        layout->addLayout(dates);
        layout->addWidget(period);
        layout->addWidget(status);
        status->setAccessibleName(tr("Incident query status"));
        status->setObjectName("status");
        status->hide();

        table->setObjectName("incidentTable");
        table->setAccessibleName(tr("Incidents in the selected period"));
        table->setColumnCount(4);
        table->setHorizontalHeaderLabels({tr("State"), tr("Finding"), tr("Observed"), tr("Baseline")});
        table->setSelectionMode(QAbstractItemView::SingleSelection);
        table->setSelectionBehavior(QAbstractItemView::SelectRows);
        table->setEditTriggers(QAbstractItemView::NoEditTriggers);
        table->setTabKeyNavigation(false);
        table->setAlternatingRowColors(true);
        table->setShowGrid(false);
        table->setWordWrap(false);
        table->setTextElideMode(Qt::ElideRight);
        table->verticalHeader()->hide();
        table->verticalHeader()->setDefaultSectionSize(fontMetrics().lineSpacing() * 2 + 16);
        table->horizontalHeader()->setMinimumSectionSize(32);
        table->horizontalHeader()->setSectionResizeMode(0, QHeaderView::ResizeToContents);
        table->horizontalHeader()->setSectionResizeMode(1, QHeaderView::Stretch);
        table->horizontalHeader()->setSectionResizeMode(2, QHeaderView::ResizeToContents);
        table->horizontalHeader()->setSectionResizeMode(3, QHeaderView::ResizeToContents);
        table->setMinimumHeight(108);
        layout->addWidget(table, 1);
        table->hide();

        auto scroll = new QScrollArea;
        scroll->setFrameShape(QFrame::NoFrame);
        scroll->setWidgetResizable(true);
        scroll->setAccessibleName(tr("Evidence and follow-up"));
        auto body = new QWidget;
        auto content = new QVBoxLayout(body);
        content->setContentsMargins(0, 0, 4, 0);
        content->setSpacing(8);
        detail->setObjectName("chartBox");
        auto details = new QVBoxLayout(detail);
        details->setContentsMargins(12, 10, 12, 12);
        details->setSpacing(6);
        auto titleRow = new QHBoxLayout;
        title->setObjectName("chartTitle");
        titleRow->addWidget(title, 1);
        action->setObjectName("incidentAction");
        action->setToolTip(tr("Change only this incident’s local notifications. Monitoring and jobs continue."));
        titleRow->addWidget(action);
        details->addLayout(titleRow);
        details->addWidget(subject);
        auto chart = new QGridLayout;
        for (int i = 0; i < 2; ++i) {
            const auto name = i == 0 ? tr("Observed") : tr("Baseline");
            labels[i] = new QLabel(name, detail);
            bars[i] = new QProgressBar(detail);
            bars[i]->setAccessibleName(name);
            bars[i]->setObjectName(i == 0 ? "incidentObserved" : "incidentBaseline");
            bars[i]->setRange(0, 1000);
            bars[i]->setTextVisible(false);
            bars[i]->setMaximumHeight(10);
            bars[i]->setSizePolicy(QSizePolicy::Ignored, QSizePolicy::Preferred);
            values[i] = new QLabel(detail);
            values[i]->setTextFormat(Qt::PlainText);
            values[i]->setAlignment(Qt::AlignRight | Qt::AlignVCenter);
            chart->addWidget(labels[i], i, 0);
            chart->addWidget(bars[i], i, 1);
            chart->addWidget(values[i], i, 2);
        }
        chart->setColumnStretch(1, 1);
        details->addLayout(chart);
        next->setObjectName("status");
        for (auto label : {samples, basis, cause, next}) details->addWidget(label);
        content->addWidget(detail);
        content->addWidget(gaps);
        content->addWidget(overhead);
        content->addStretch();
        detail->hide();
        scroll->setWidget(body);
        layout->addWidget(scroll, 1);

        const auto scopeChanged = [this] { requestPage(true); };
        connect(scope, &QComboBox::currentIndexChanged, this, scopeChanged);
        connect(level, &QComboBox::currentIndexChanged, this, scopeChanged);
        connect(replay, &QCheckBox::toggled, this, [this](bool checked) {
            until->setVisible(checked);
            requestPage(true);
        });
        connect(until, &QDateTimeEdit::dateTimeChanged, this, [this] {
            if (replay->isChecked() && isVisible()) {
                resetPage();
                message(tr("Refresh to replay the selected 15-minute window."));
            }
        });
        connect(refresh, &QPushButton::clicked, this, [this] { requestPage(); });
        connect(table, &QTableWidget::currentCellChanged, this, [this] { inspect(); });
        connect(action, &QPushButton::clicked, this, [this] {
            const auto row = selected();
            const auto operation = row.value("operation").toString();
            const auto id = row.value("id").toString();
            if (replay->isChecked() || id.isEmpty() ||
                (operation != "ack" && operation != "unack" && operation != "clear")) return;
            requestPage(false, {operation, id});
        });
        connect(reader, &QFutureWatcher<QJsonObject>::finished, this, [this] { finish(); });
    }

protected:
    void showEvent(QShowEvent *event) override
    {
        QWidget::showEvent(event);
        until->setMaximumDateTime(QDateTime::currentDateTime());
        requestPage();
    }

    void hideEvent(QHideEvent *event) override
    {
        ++generation;
        QWidget::hideEvent(event);
    }

    void resizeEvent(QResizeEvent *event) override
    {
        QWidget::resizeEvent(event);
        // Values always remain visible in the selected row's detail area.
        const int em = fontMetrics().horizontalAdvance('M');
        table->setColumnHidden(3, width() < 61 * em);
        table->setColumnHidden(2, width() < 48 * em);
    }

private:
    static QLabel *label()
    {
        auto result = new QLabel;
        result->setTextFormat(Qt::PlainText);
        result->setTextInteractionFlags(Qt::TextSelectableByMouse);
        result->setWordWrap(true);
        result->setSizePolicy(QSizePolicy::Ignored, QSizePolicy::Preferred);
        return result;
    }

    QJsonObject selected() const
    {
        const auto index = table->currentRow();
        return index >= 0 && index < rows.size() ? rows.at(index).toObject() : QJsonObject();
    }

    void message(const QString &text)
    {
        status->setText(text);
        status->setVisible(!text.isEmpty());
    }

    void resetPage()
    {
        rows = {};
        table->setRowCount(0);
        table->hide();
        detail->hide();
        for (auto item : {heading, period, gaps, overhead}) item->clear();
    }

    void inspect()
    {
        const auto item = selected();
        detail->setVisible(!item.isEmpty());
        if (item.isEmpty()) return;
        title->setText(item.value("badge").toString() + " · " + item.value("title").toString());
        subject->setText(item.value("scope").toString());
        samples->setText(item.value("samples").toString());
        basis->setText(item.value("basis").toString());
        cause->setText(item.value("cause").toString());
        next->setText(tr("Next check") + " · " + item.value("action").toString());
        action->setText(item.value("button").toString());
        action->setVisible(!action->text().isEmpty() && !replay->isChecked());
        const bool compare = item.value("previousFraction").isDouble();
        for (int i = 0; i < 2; ++i) {
            const auto ratio = item.value(i == 0 ? "currentFraction" : "previousFraction").toDouble();
            values[i]->setText(item.value(i == 0 ? "observed" : "baseline").toString());
            bars[i]->setValue(qRound(1000 * ratio));
            bars[i]->setAccessibleDescription(values[i]->text());
            bars[i]->setVisible(compare);
            labels[i]->setVisible(i == 0 || compare);
            values[i]->setVisible(i == 0 || compare);
        }
    }

    void render(const QJsonObject &page)
    {
        const auto previous = selected().value("id").toString();
        if (scope->currentIndex() == 1) {
            const QSignalBlocker quiet(scope);
            while (scope->count() > 2) scope->removeItem(2);
            const auto hosts = page.value("machines").toArray();
            for (const auto &host : hosts) {
                if (host.isString()) scope->addItem(tr("Host · ") + host.toString(), host.toString());
            }
        }
        heading->setText(page.value("heading").toString());
        period->setText(page.value("period").toString());
        const auto notes = page.value("gaps").toArray();
        QStringList lines;
        for (const auto &note : notes) lines.append(note.toString());
        gaps->setText(lines.join('\n'));
        gaps->setVisible(!lines.isEmpty());
        overhead->setText(page.value("overhead").toString());
        overhead->setVisible(!overhead->text().isEmpty());

        const QSignalBlocker quiet(table);
        rows = page.value("rows").toArray();
        int index = 0, preferred = 0;
        table->setRowCount(int(rows.size()));
        for (const auto &entry : std::as_const(rows)) {
            const auto row = entry.toObject();
            const QStringList cells{row.value("badge").toString(),
                row.value("title").toString() + '\n' + row.value("scope").toString(),
                row.value("observed").toString(), row.value("baseline").toString()};
            for (int i = 0; i < cells.size(); ++i) {
                auto cell = new QTableWidgetItem(cells.at(i));
                cell->setToolTip(cells.at(i).toHtmlEscaped());
                if (i > 1) cell->setTextAlignment(Qt::AlignRight | Qt::AlignVCenter);
                table->setItem(index, i, cell);
            }
            if (row.value("id").toString() == previous) preferred = index;
            ++index;
        }
        if (!rows.isEmpty()) table->setCurrentCell(preferred, 0);
        table->setVisible(!rows.isEmpty());
        inspect();
        message(rows.isEmpty() ? page.value("empty").toString() : QString());
    }

    void requestPage(bool reset = false, const QStringList &change = {})
    {
        if (reset) resetPage();
        if (!isVisible() || busy) return;
        busy = true;
        requestGeneration = generation;
        controls(false);
        message(tr("Reading cached measurements…"));
        QStringList options;
        if (scope->currentIndex() == 1) options << "--fleet";
        if (scope->currentIndex() > 1) options << "--host" << scope->currentData().toString();
        QStringList args{"incidents", "--display", "--limit", "200"};
        args += options;
        if (!level->currentData().toString().isEmpty()) args << "--severity" << level->currentData().toString();
        if (replay->isChecked()) args << "--at" << QString::number(until->dateTime().toSecsSinceEpoch());
        const auto run = query;
        const auto read = [run, args, options, change] {
            if (!change.isEmpty()) {
                const auto result = run(QStringList{"incidents"} + change + options);
                if (result.contains("error")) return result;
            }
            return run(args);
        };
        reader->setFuture(QtConcurrent::run(read));
    }

    void controls(bool enabled)
    {
        for (auto item : {scope, level}) item->setEnabled(enabled);
        replay->setEnabled(enabled);
        until->setEnabled(enabled);
        refresh->setEnabled(enabled);
        action->setEnabled(enabled);
    }

    void finish()
    {
        busy = false;
        controls(true);
        if (!isVisible()) return;
        if (requestGeneration != generation) { requestPage(); return; }
        const auto result = reader->result();
        if (!result.value("display").isObject()) {
            message(result.value("error").toString(tr("No incident result. Try refreshing.")));
            action->setEnabled(false);
            return;
        }
        render(result.value("display").toObject());
    }

    Query query;
    QComboBox *scope = new QComboBox(this), *level = new QComboBox(this);
    QPushButton *refresh = new QPushButton(tr("Refresh"), this), *action = new QPushButton(this);
    QCheckBox *replay = new QCheckBox(tr("Replay"), this);
    QDateTimeEdit *until = new QDateTimeEdit(this);
    QTableWidget *table = new QTableWidget(this);
    QFrame *detail = new QFrame(this);
    QLabel *heading = label(), *period = label(), *status = label(), *gaps = label(), *overhead = label();
    QLabel *title = label(), *subject = label(), *samples = label(), *basis = label(), *cause = label(), *next = label();
    QLabel *labels[2], *values[2];
    QProgressBar *bars[2];
    QFutureWatcher<QJsonObject> *reader = new QFutureWatcher<QJsonObject>(this);
    QJsonArray rows;
    quint64 generation = 0, requestGeneration = 0;
    bool busy = false;
};
