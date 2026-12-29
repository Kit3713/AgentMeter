#pragma once

#include "engine.h"
#include <QtConcurrent/QtConcurrentRun>
#include <QtWidgets>

// The engine has already selected and rolled up each branch. Expanding a row,
// changing columns or showing direct counters does not re-read the archive.
class ExecutionPanel final : public QWidget {
    Q_DISABLE_COPY_MOVE(ExecutionPanel)
    Q_DECLARE_TR_FUNCTIONS(ExecutionPanel)

    static constexpr int pageSize = 100;
    QComboBox *range = new QComboBox(this);
    QComboBox *state = new QComboBox(this);
    QComboBox *account = new QComboBox(this);
    QComboBox *mode = new QComboBox(this);
    QPushButton *refresh = new QPushButton(tr("Refresh"), this);
    QPushButton *focus = new QPushButton(tr("Focus branch"), this);
    QPushButton *reset = new QPushButton(tr("All branches"), this);
    QPushButton *previous = new QPushButton(tr("Previous"), this);
    QPushButton *next = new QPushButton(tr("Next"), this);
    QLabel *summary = new QLabel(this);
    QLabel *coverage = new QLabel(this);
    QLabel *detail = new QLabel(this);
    QLabel *page = new QLabel(this);
    QTreeWidget *tree = new QTreeWidget(this);
    QBoxLayout *controls = new QBoxLayout(QBoxLayout::LeftToRight);

    QJsonObject report;
    QString root;
    int offset = 0;
    int previousState = 0;
    quint64 generation = 0;
    bool running = false;

    static QString number(const QJsonValue &n) {
        return n.isDouble() ? QLocale().toString(n.toInteger()) : QStringLiteral("—");
    }
    static QString decimal(const QJsonValue &n, const QString &unit, int precision = 1) {
        return n.isDouble() ? QLocale().toString(n.toDouble(), 'f', precision) + unit : QStringLiteral("—");
    }
    static QString bytes(const QJsonValue &n) {
        return n.isDouble() ? QLocale().formattedDataSize(n.toInteger(), 1, QLocale::DataSizeSIFormat)
                            : QStringLiteral("—");
    }
    static QString price(const QJsonObject &t) {
        const auto usd = t.value("estimatedUSD");
        if (!usd.isDouble()) return QStringLiteral("—");
        QString label = usd.toDouble() > 0 && usd.toDouble() < .01
            ? QStringLiteral("<$0.01") : "$" + decimal(usd, {}, 2);
        if (t.value("pricedRecords").toInteger() < t.value("records").toInteger()) label += '*';
        return label;
    }
    QJsonObject selectedRow() const {
        const auto *item = tree->currentItem();
        return item ? item->data(0, Qt::UserRole).toJsonObject() : QJsonObject{};
    }
    QJsonObject totals(const QJsonObject &row) const {
        return row.value(mode->currentIndex() == 1 ? "direct" : "inclusive").toObject();
    }
    void selectionChanged() {
        const auto row = selectedRow();
        focus->setEnabled(!running && !row.isEmpty() && root != row.value("id").toString());
        if (row.isEmpty()) {
            detail->clear();
            return;
        }
        const auto t = totals(row);
        auto fields = QStringList{row.value("label").toString()};
        for (const auto &key : {"provider", "model"})
            if (row.contains(key)) fields << row.value(key).toString();
        fields << tr("Confidence %1").arg(row.value("confidence").toString());
        if (row.contains("elapsedSeconds")) fields << tr("%1 s elapsed").arg(number(row.value("elapsedSeconds")));
        if (row.contains("idleSeconds")) fields << tr("%1 s waiting").arg(number(row.value("idleSeconds")));
        if (row.contains("sinceActivitySeconds"))
            fields << tr("Last signal %1 s before query").arg(number(row.value("sinceActivitySeconds")));
        QStringList lines{fields.join("  ·  "), row.value("explanation").toString()};
        if (t.value("records").toInteger() > 0)
            lines << tr("Tool calls %1 (%2/%3 reported)  ·  %4 failed  ·  %5 blocked (%6/%3 stops)  ·  %7/%3 priced")
                .arg(number(t.value("toolCalls")), number(t.value("toolCallsKnown")), number(t.value("records")),
                     number(t.value("failed")), number(t.value("blocked")), number(t.value("stopKnown")),
                     number(t.value("pricedRecords")));
        if (t.value("processes").toInteger() > 0)
            lines << tr("%1  ·  %2 CPU (%3/%4 sampled)  ·  %5 RAM  ·  %6 read  ·  %7 written (%8/%4 sampled)")
                .arg(decimal(t.value("cpuCores"), tr(" cores"), 2), decimal(t.value("cpuPercent"), "%"),
                     number(t.value("cpuKnown")), number(t.value("processes")), bytes(t.value("memoryBytes")),
                     bytes(t.value("readBytes")), bytes(t.value("writtenBytes")), number(t.value("writtenKnown")));
        detail->setText(lines.join('\n'));
    }
    void refreshValues(QTreeWidgetItem *item) const {
        const auto row = item->data(0, Qt::UserRole).toJsonObject();
        if (row.isEmpty()) return; // Continuation headings have no counters.
        const auto t = totals(row);
        item->setText(2, number(t.value("total")));
        item->setText(3, price(t));
        item->setText(4, decimal(t.value("cpuPercent"), "%"));
        item->setText(5, bytes(t.value("memoryBytes")));
        item->setText(6, bytes(t.value("writtenBytes")));
    }
    void changeMode() {
        const QSignalBlocker quiet(tree);
        for (QTreeWidgetItemIterator it(tree); *it; ++it) refreshValues(*it);
        selectionChanged();
    }
    void render() {
        const auto selection = selectedRow().value("id").toString();
        const auto rows = report.value("rows").toArray();
        const auto earlier = report.value("continuationParents").toObject();
        const QSignalBlocker quiet(tree);
        tree->clear();
        QHash<QString, QTreeWidgetItem *> items;
        QTreeWidgetItem *current = nullptr;
        for (const auto &value : rows) {
            const auto row = value.toObject();
            const auto id = row.value("id").toString();
            const QStringList columns{row.value("label").toString(),
                                      row.value("outcome").toString(row.value("state").toString())};
            const auto parentID = row.value("parent").toString();
            auto *parent = items.value(parentID);
            if (!parent && earlier.contains(parentID)) {
                const auto context = earlier.value(parentID).toObject();
                const auto heading = tr("Continued from %1  ·  Parent level %2")
                    .arg(context.value("label").toString()).arg(context.value("depth").toInt() + 1);
                parent = new QTreeWidgetItem(tree, QStringList{heading});
                parent->setFirstColumnSpanned(true);
                parent->setFlags(Qt::ItemIsEnabled);
                parent->setToolTip(0, parentID);
                items.insert(parentID, parent);
            }
            auto *item = parent ? new QTreeWidgetItem(parent, columns) : new QTreeWidgetItem(tree, columns);
            items.insert(id, item);
            if (!current || id == selection) current = item;
            item->setData(0, Qt::UserRole, row);
            item->setToolTip(0, id + "\n" + row.value("explanation").toString());
            refreshValues(item);
            if (row.value("kind") == "session") {
                auto title = tree->font();
                title.setWeight(QFont::DemiBold);
                item->setFont(0, title);
            }
            for (int i = 2; i < tree->columnCount(); ++i)
                item->setTextAlignment(i, Qt::AlignRight | Qt::AlignVCenter);
        }
        tree->expandAll();
        tree->setCurrentItem(current);
        selectionChanged();
    }
    void display(const QJsonObject &result) {
        report = result;
        refresh->setEnabled(true);
        reset->setVisible(!root.isEmpty());
        previous->setEnabled(offset > 0);
        next->setEnabled(report.contains("nextOffset"));
        if (report.contains("error")) {
            summary->setText(report.value("error").toString());
            coverage->clear();
            page->clear();
            render();
            return;
        }
        {
            const auto active = account->currentText();
            const QSignalBlocker quiet(account);
            account->clear();
            account->addItem(tr("All accounts"));
            const auto accounts = report.value("accounts").toArray();
            for (const auto &key : accounts) account->addItem(key.toString());
            account->setCurrentIndex(qMax(0, account->findText(active)));
        }
        const auto c = report.value("coverage").toObject();
        const auto t = report.value("overall").toObject();
        const auto shown = report.value("rows").toArray().size();
        page->setText(tr("%1 of %2").arg(QLocale().toString(offset + shown), number(report.value("matches"))));
        QStringList fields;
        if (!root.isEmpty()) fields << root;
        if (shown == 0) fields << tr("No matching activity. Try another range or clear the filters.");
        else {
            fields << tr("%1 tokens").arg(number(t.value("total")))
                << tr("API estimate %1 (%2/%3 priced)").arg(price(t), number(t.value("pricedRecords")), number(t.value("records")))
                << tr("%1 CPU").arg(decimal(t.value("cpuPercent"), "%"))
                << tr("%1 RAM").arg(bytes(t.value("memoryBytes")));
        }
        summary->setText(fields.join("    ·    "));
        QStringList notes;
        if (c.value("partial").toBool()) notes << tr("Partial coverage");
        const auto at = QDateTime::fromSecsSinceEpoch(report.value("until").toInteger() - 1);
        notes << QLocale().toString(at, QLocale::ShortFormat);
        if (c.contains("sampleSeconds")) notes << tr("%1 s process I/O").arg(decimal(c.value("sampleSeconds"), {}));
        else notes << tr("Resources %1").arg(c.value("resources").toString());
        notes << tr("Unassigned processes %1").arg(number(c.value("unboundProcesses")))
              << tr("Branch includes descendants. * Incomplete pricing.");
        coverage->setText(notes.join("  ·  "));
        render();
    }
    QStringList arguments() const {
        QStringList args{"tree", "--details", "--since", range->currentData().toString(),
            "--limit", QString::number(pageSize), "--offset", QString::number(offset)};
        if (!root.isEmpty()) args << "--root" << root;
        else if (state->currentIndex() > 0) args << "--state" << state->currentData().toString();
        if (account->currentIndex() > 0) args << "--account" << account->currentText();
        return args;
    }
    void showBranch(const QString &id) {
        // A matching branch can contain descendants in different states.
        // Remember the outer filter even across multiple focus operations.
        const QSignalBlocker quiet(state);
        if (root.isEmpty() && !id.isEmpty()) previousState = state->currentIndex();
        if (!id.isEmpty()) state->setCurrentIndex(0);
        else if (!root.isEmpty()) state->setCurrentIndex(previousState);
        root = id;
        offset = 0;
        state->setEnabled(root.isEmpty());
        state->setToolTip(root.isEmpty() ? tr("Keep matching rows and their descendants") :
            tr("Focused branches show all states. All branches restores the previous filter."));
        reset->setVisible(!root.isEmpty());
        request();
    }
    void request() {
        ++generation;
        if (running || !isVisible()) return;
        running = true;
        for (auto *button : {refresh, focus, previous, next}) button->setEnabled(false);
        coverage->setText(tr("Reading indexed activity…"));
        const auto args = arguments();
        auto *query = new QFutureWatcher<QJsonObject>(this);
        const auto finished = [this, query, stamp = generation] {
            running = false;
            query->deleteLater();
            if (!isVisible()) return;
            if (stamp != generation) { request(); return; }
            display(query->result());
        };
        connect(query, &QFutureWatcher<QJsonObject>::finished, this, finished);
        const auto read = [args] { return Engine::query(args); };
        query->setFuture(QtConcurrent::run(read));
    }

    // A hidden panel exercises the actual controls without issuing queries
    // or changing the running panel's selection and preview.
    static bool navigationTest() {
        ExecutionPanel test;
        const QJsonObject owner{{"id","CC-main"},{"label","CC-main"},{"state","busy"}};
        const QJsonObject helper{{"id","CC-main/helper-one"},{"parent","CC-main"},{"label","Helper one"},
                                 {"depth",1},{"state","unknown"},{"direct",QJsonObject{{"total",17}}}};
        QJsonObject document{{"accounts",QJsonArray{"CC"}},{"rows",QJsonArray{owner,helper}},{"matches",2}};
        test.display(document);
        test.state->setCurrentIndex(test.state->findData("busy"));
        test.account->setCurrentIndex(1);
        auto *first = test.tree->topLevelItem(0);
        if (!first || !first->childCount()) return false;
        test.tree->setCurrentItem(first->child(0));
        test.offset = pageSize;
        test.focus->click();
        const auto args = test.arguments();
        if (test.offset || test.state->isEnabled() || test.state->currentIndex() || args.contains("--state")
            || !args.contains("--root") || !args.contains("CC-main/helper-one") || !args.contains("CC")) return false;
        test.showBranch("pid-7@10");
        test.reset->click();
        if (!test.root.isEmpty() || !test.state->isEnabled() || !test.arguments().contains("busy")) return false;
        test.focus->click();
        test.range->setCurrentIndex(2);
        if (!test.root.isEmpty() || !test.arguments().contains("busy") || !test.arguments().contains("today"))
            return false;

        auto another = helper;
        another["id"] = "CC-main/helper-two";
        document["rows"] = QJsonArray{helper,another};
        document["matches"] = pageSize + 2;
        document["continuationParents"] = QJsonObject{{"CC-main",QJsonObject{{"label","CC-main"},{"depth",0}}}};
        test.offset = pageSize;
        test.display(document);
        auto *heading = test.tree->topLevelItem(0);
        if (!heading || test.tree->topLevelItemCount() != 1 || heading->childCount() != 2 ||
            !heading->text(0).contains("CC-main") || heading->flags().testFlag(Qt::ItemIsSelectable) ||
            heading->data(0,Qt::UserRole).isValid()) return false;
        test.mode->setCurrentIndex(1);
        return test.tree->currentItem() == heading->child(0) && test.selectedRow() == helper &&
            heading->text(2).isEmpty() && heading->child(0)->text(2) == number(17);
    }

protected:
    void showEvent(QShowEvent *event) override {
        QWidget::showEvent(event);
        request();
    }
    void hideEvent(QHideEvent *event) override {
        ++generation;
        QWidget::hideEvent(event);
    }
    void resizeEvent(QResizeEvent *event) override {
        QWidget::resizeEvent(event);
        const auto width = event->size().width();
        controls->setDirection(width < 640 ? QBoxLayout::TopToBottom : QBoxLayout::LeftToRight);
        controls->setStretch(0, width < 640 ? 1 : 2);
        tree->setColumnHidden(3, width < 550);
        tree->setColumnHidden(4, width < 470);
        tree->setColumnHidden(5, width < 660);
        tree->setColumnHidden(6, width < 790);
    }

public:
    bool readyForTest() const { return !running && !report.isEmpty(); }

    // The isolated workspace smoke test exercises the same signal paths as
    // keyboard selection, with no additional file or network requests.
    bool selfTest() {
        if (!readyForTest() || report.contains("error") || !tree->topLevelItemCount()) return false;
        auto *first = tree->topLevelItem(0);
        auto *target = first->childCount() ? first->child(0) : first;
        tree->setCurrentItem(nullptr);
        tree->setCurrentItem(target);
        const auto row = selectedRow();
        if (row.isEmpty() || !detail->text().contains(row.value("label").toString())) return false;
        mode->setCurrentIndex(1);
        if (selectedRow() != row || tree->currentItem()->text(2) != number(row.value("direct").toObject().value("total")))
            return false;
        mode->setCurrentIndex(0);
        return selectedRow() == row && tree->currentItem()->text(2) == number(row.value("inclusive").toObject().value("total"))
            && tree->viewport()->width() > 0 && tree->viewport()->height() > 0 && refresh->isVisibleTo(this)
            && navigationTest();
    }

    ExecutionPanel() {
        setObjectName("executionPanel");
        auto *body = new QVBoxLayout(this);
        body->setContentsMargins(0, 0, 0, 0);
        auto *filters = new QHBoxLayout;
        auto *actionsBar = new QHBoxLayout;
        controls->addLayout(filters, 2);
        controls->addLayout(actionsBar, 1);
        range->addItem(tr("15 minutes"), "15m");
        range->addItem(tr("Last hour"), "1h");
        range->addItem(tr("Today"), "today");
        range->addItem(tr("7 days"), "7d");
        range->addItem(tr("Yesterday"), "yesterday");
        range->setCurrentIndex(1);
        range->setAccessibleName(tr("Execution time range"));
        state->addItem(tr("All states"));
        for (const auto &key : {"busy", "recent", "waiting", "finished", "unknown"}) {
            auto text = QString::fromLatin1(key);
            text[0] = text.at(0).toUpper();
            state->addItem(text, key);
        }
        state->setAccessibleName(tr("State of matching branches"));
        state->setToolTip(tr("Keep matching rows and their descendants"));
        account->addItem(tr("All accounts"));
        account->setAccessibleName(tr("Account key"));
        mode->addItems({tr("Branch"), tr("Direct")});
        mode->setObjectName("executionCounterScope");
        mode->setAccessibleName(tr("Counter scope"));
        mode->setToolTip(tr("Branch includes descendants. Direct counts only this row."));
        const auto filter = [this] { showBranch({}); };
        for (auto *combo : {range, state, account, mode}) {
            combo->setSizeAdjustPolicy(QComboBox::AdjustToMinimumContentsLengthWithIcon);
            combo->setMinimumContentsLength(6);
            combo->setSizePolicy(QSizePolicy::Ignored, QSizePolicy::Fixed);
            if (combo == mode) actionsBar->addWidget(combo, 1);
            else {
                filters->addWidget(combo, 1);
                connect(combo, &QComboBox::currentIndexChanged, this, filter);
            }
        }
        connect(mode, &QComboBox::currentIndexChanged, this, &ExecutionPanel::changeMode);
        actionsBar->addWidget(refresh);
        connect(refresh, &QPushButton::clicked, this, [this] { request(); });
        body->addLayout(controls);
        for (auto *label : {summary, detail, coverage, page}) {
            label->setTextFormat(Qt::PlainText);
            label->setWordWrap(true);
            label->setSizePolicy(QSizePolicy::Ignored, QSizePolicy::Preferred);
        }
        summary->setObjectName("tile");
        summary->setAccessibleName(tr("Matched execution totals"));
        detail->setObjectName("executionDetails");
        detail->setAccessibleName(tr("Selected execution measurements"));
        detail->setTextInteractionFlags(Qt::TextSelectableByMouse | Qt::TextSelectableByKeyboard);
        body->addWidget(summary);
        tree->setObjectName("executionTree");
        tree->setHeaderLabels({tr("Execution"), tr("State"), tr("Tokens"), tr("API est."),
                               tr("CPU"), tr("Memory"), tr("Written")});
        tree->setAccessibleName(tr("Execution tree. Select a row to inspect its usage and evidence."));
        tree->setUniformRowHeights(true);
        tree->setStyleSheet("QTreeWidget::item { padding: 4px 5px; }");
        tree->setIndentation(16);
        tree->header()->setStretchLastSection(false);
        tree->header()->setSectionResizeMode(0, QHeaderView::Stretch);
        for (int i = 1; i < tree->columnCount(); ++i)
            tree->header()->setSectionResizeMode(i, QHeaderView::ResizeToContents);
        connect(tree, &QTreeWidget::itemSelectionChanged, this, [this] { selectionChanged(); });
        body->addWidget(tree, 1);
        body->addWidget(detail);
        auto *actions = new QHBoxLayout;
        actions->addWidget(focus);
        actions->addWidget(reset);
        actions->addWidget(page, 1);
        previous->setAccessibleName(tr("Previous page"));
        next->setAccessibleName(tr("Next page"));
        previous->setToolTip(tr("Previous page"));
        next->setToolTip(tr("Next page"));
        previous->setText({});
        next->setText({});
        previous->setIcon(style()->standardIcon(QStyle::SP_ArrowBack));
        next->setIcon(style()->standardIcon(QStyle::SP_ArrowForward));
        actions->addWidget(previous);
        actions->addWidget(next);
        reset->hide();
        for (auto *button : {focus, previous, next}) button->setEnabled(false);
        connect(focus, &QPushButton::clicked, this, [this] {
            showBranch(selectedRow().value("id").toString());
        });
        connect(reset, &QPushButton::clicked, this, filter);
        connect(previous, &QPushButton::clicked, this, [this] { offset = qMax(0, offset - pageSize); request(); });
        connect(next, &QPushButton::clicked, this, [this] { offset = report.value("nextOffset").toInt(); request(); });
        body->addLayout(actions);
        body->addWidget(coverage);
    }
};
