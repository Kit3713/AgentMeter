#pragma once

// Included after the storage overview's date, counter and chart widgets.
// Queries always keep the selected absolute interval. A supplied Fleet
// snapshot never reaches an engine callback or requests local labels.
#include <QtWidgets>
#include <QtConcurrent/QtConcurrentRun>
#include <functional>

namespace DiskWidgets {
struct WriterRoute {
    qint64 from = 0, until = 0;
    QString by = "chain", filterBy, filter, title;
    bool wholeSamples = false;

    static bool group(const QString &name) {
        static const QStringList choices{"chain","run","category","tool","provider","folder","session","job"};
        return choices.contains(name);
    }
    static bool token(const QString &key) {
        if (key.size() != 16) return false;
        for (const auto ch : key) if (!(ch >= '0' && ch <= '9') && !(ch >= 'a' && ch <= 'f')) return false;
        return true;
    }
    bool valid() const { return from >= 0 && until > from && group(by); }
    static bool matchesSampling(const QJsonObject &data, bool whole) {
        const auto flag = data.value("wholeSamples");
        return flag.isUndefined() ? !whole : flag.isBool() && flag.toBool()==whole;
    }
    bool matches(const QJsonObject &data) const {
        return valid() && data.value("from").toInteger(-1)==from && data.value("until").toInteger(-1)==until &&
            data.value("by")==by && matchesSampling(data,wholeSamples);
    }
    static WriterRoute period(const QJsonObject &data) {
        WriterRoute value;
        value.from = data.value("from").toInteger(-1);
        value.until = data.value("until").toInteger(-1);
        value.wholeSamples = data.value("wholeSamples").toBool();
        return value;
    }
    static WriterRoute snapshot(const QJsonObject &data) {
        auto value = period(data);
        value.by = data.value("by").toString();
        value.filterBy = data.value("filterBy").toString();
        value.filter = data.value("filter").toString();
        value.title = data.value("filterTitle").toString();
        if (!value.filter.isEmpty() && (!group(value.filterBy) || !token(value.filter))) value.by.clear();
        return value;
    }
    WriterRoute focusing(const QJsonObject &row, bool finding = false) const {
        auto next = *this;
        next.filter = row.value("key").toString();
        next.filterBy = finding ? row.value("by").toString() : by;
        next.by = next.filterBy == "chain" ? "run" : "chain";
        next.title = row.value("title").toString();
        if (!group(next.filterBy) || !token(next.filter)) return {};
        return next;
    }
    QStringList arguments(bool labels) const {
        QStringList args{"storage","writers","--since",QString::number(from),"--until",QString::number(until),"--by",by};
        if (wholeSamples) args << "--whole-samples";
        if (labels) args << "--labels";
        args << "--limit" << "100" << "--json";
        if (!filter.isEmpty()) args << "--filter-by" << filterBy << "--filter" << filter;
        return args;
    }
};

class WriterBar final : public QStyledItemDelegate {
public:
    using QStyledItemDelegate::QStyledItemDelegate;
    QSize sizeHint(const QStyleOptionViewItem &option, const QModelIndex &index) const override {
        return QStyledItemDelegate::sizeHint(option,index) + QSize(0,12);
    }
    void paint(QPainter *p, const QStyleOptionViewItem &option, const QModelIndex &index) const override {
        QStyledItemDelegate::paint(p,option,index);
        const auto fraction = index.data(Qt::UserRole).toDouble();
        if (fraction <= 0) return;
        const auto bar = option.rect.adjusted(5,0,-5,-2);
        int width = qMax(1,qRound(qMax(0,bar.width())*fraction));
        const int start = option.direction == Qt::RightToLeft ? bar.right()-width+1 : bar.left();
        p->fillRect(start,bar.bottom()-2,width,3,QColor("#83B6FC"));
    }
};
}

class StorageWriterDialog final : public QDialog {
    Q_DISABLE_COPY_MOVE(StorageWriterDialog)
    Q_DECLARE_TR_FUNCTIONS(StorageWriterDialog)
public:
    using Query = std::function<QJsonObject(const QStringList &)>;
    using Inspect = std::function<void(QStringList)>;
    using Route = DiskWidgets::WriterRoute;

    StorageWriterDialog(QWidget *parent, Route selected, Query read, const QJsonObject &seed = {})
        : QDialog(parent), query(std::move(read)), route(std::move(selected)) {
        setup();
        if (route.filter.isEmpty() && route.matches(seed)) cache.append({route.arguments(true),seed});
        request(route,0,false);
    }
    StorageWriterDialog(QWidget *parent, const QJsonObject &snapshot, Inspect inspect)
        : QDialog(parent), onInspect(std::move(inspect)), route(Route::snapshot(snapshot)), readOnly(true) {
        setWindowFlags(Qt::Widget);
        displayDates = DiskWidgets::DisplayDates(snapshot);
        setup();
        showRoute();
        display(snapshot,0);
    }
protected:
    void resizeEvent(QResizeEvent *event) override {
        QDialog::resizeEvent(event);
        if (!split) return;
        const bool compact = event->size().width() < Dashboard::typeSize(690);
        split->setOrientation(compact ? Qt::Vertical : Qt::Horizontal);
        split->setMinimumHeight(compact ? 395 : 170);
    }
    void hideEvent(QHideEvent *event) override {
        if (readOnly) for (auto *page : findChildren<QDialog *>(Qt::FindDirectChildrenOnly)) page->close();
        QDialog::hideEvent(event);
    }
    void keyPressEvent(QKeyEvent *event) override {
        if (readOnly && event->key() == Qt::Key_Escape) { event->ignore(); return; }
        QDialog::keyPressEvent(event);
    }
private:
    Query query;
    Inspect onInspect;
    Route route;
    bool readOnly = false, busy = false, transfers = false;
    DiskWidgets::DisplayDates displayDates;
    QList<QPair<Route,int>> past;
    QList<QPair<QStringList,QJsonObject>> cache;
    QJsonObject document;
    QJsonArray rows;
    QComboBox *groups = nullptr;
    QLabel *heading = nullptr, *period = nullptr, *filter = nullptr, *status = nullptr;
    QLabel *selectedName = nullptr, *selectedBytes = nullptr, *host = nullptr;
    QLabel *children = nullptr, *coverage = nullptr, *unlinked = nullptr, *point = nullptr;
    QLabel *notice = nullptr, *count = nullptr, *name = nullptr, *lineage = nullptr, *evidence = nullptr;
    QPushButton *back = nullptr, *reset = nullptr, *refresh = nullptr, *findings = nullptr, *info = nullptr, *drill = nullptr;
    QTreeWidget *ranking = nullptr;
    QFrame *summary = nullptr;
    QSplitter *split = nullptr;
    QScrollArea *details = nullptr;
    DiskWidgets::History *chart = nullptr;
    QGridLayout *metrics = nullptr;

    static QLabel *text(const QString &label, const char *key = "", bool wrap = false) {
        auto *view = new QLabel;
        view->setObjectName(key);
        view->setTextFormat(Qt::PlainText);
        view->setWordWrap(wrap);
        view->setText(label);
        return view;
    }
    static QPushButton *action(QBoxLayout *row, const QString &label, const char *key) {
        auto *control = new QPushButton(label);
        control->setAutoDefault(false);
        control->setObjectName(key);
        row->addWidget(control);
        return control;
    }
    static void highlight(QLabel *label, const QString &color = {}) {
        auto font = label->font();
        font.setWeight(QFont::DemiBold);
        label->setFont(font);
        if (!color.isEmpty()) label->setStyleSheet("color:" + color);
    }
    void setup() {
        setWindowTitle(tr("Writer activity"));
        setObjectName("storageWriterDialog");
        auto *body = new QVBoxLayout(this);
        const int inset = readOnly ? 4 : 16;
        body->setContentsMargins(inset,inset,inset,inset);
        body->setSpacing(9);
        auto *head = new QHBoxLayout;
        heading = text(tr("Writer activity"),"writerHeading");
        highlight(heading);
        head->addWidget(heading);
        period = text({},"writerPeriod",true);
        head->addWidget(period,1);
        if (!readOnly) {
            refresh = action(head,tr("Refresh"),"writerRefresh");
            connect(refresh,&QPushButton::clicked,this,[this] {
                cache.clear();
                request(route,ranking->currentIndex().row(),false);
            });
            auto *done = action(head,tr("Done"),"writerDone");
            connect(done,&QPushButton::clicked,this,&QDialog::accept);
        }
        body->addLayout(head);
        auto *tools = new QHBoxLayout;
        if (!readOnly) {
            back = action(tools,tr("Back"),"writerBack");
            connect(back,&QPushButton::clicked,this,[this]{
                if (busy || past.isEmpty()) return;
                const auto previous = past.takeLast();
                request(previous.first,previous.second,false);
            });
        }
        auto *caption = text(readOnly ? tr("By") : tr("Group by"));
        tools->addWidget(caption);
        groups = new QComboBox;
        groups->setObjectName("writerGroup");
        groups->setAccessibleName(tr("Group writers by"));
        caption->setBuddy(groups);
        groups->addItem(tr("Process chain"),"chain");
        groups->addItem(tr("Run"),"run");
        groups->addItem(tr("Category"),"category");
        groups->addItem(tr("Tool"),"tool");
        groups->addItem(tr("Provider"),"provider");
        groups->addItem(tr("Folder"),"folder");
        groups->addItem(tr("Session"),"session");
        groups->addItem(tr("Job"),"job");
        if (readOnly) {
            // The viewport can shrink before resizeEvent. Keep the full
            // option list in the popup without forcing its width on Fleet.
            groups->setMaximumWidth(groups->sizeHint().width() + Dashboard::typeSize(20));
            groups->setMinimumWidth(100);
            groups->setSizeAdjustPolicy(QComboBox::AdjustToMinimumContentsLengthWithIcon);
            groups->setMinimumContentsLength(5);
            groups->setSizePolicy(QSizePolicy::Ignored,QSizePolicy::Fixed);
        }
        tools->addWidget(groups,readOnly ? 1 : 0);
        connect(groups,&QComboBox::currentIndexChanged,this,[this](int){
            Route next = route;
            next.by = groups->currentData().toString();
            request(next);
        });
        filter = text({},"writerFilter");
        filter->setSizePolicy(QSizePolicy::Ignored,QSizePolicy::Preferred);
        // A managed report is immutable. Give an active group and its
        // reset action their own row so long filters remain readable.
        auto *selection = readOnly && !route.filter.isEmpty() ? new QHBoxLayout : tools;
        if (readOnly) {
            tools->addStretch();
            if (route.filter.isEmpty()) filter->hide();
        }
        selection->addWidget(filter,1);
        reset = action(selection,tr("All writers"),"writerReset");
        connect(reset,&QPushButton::clicked,this,[this]{
            request(Route::period(document));
        });
        findings = action(tools,tr("Findings"),"writerFindings");
        info = action(tools,tr("Coverage"),"writerInfo");
        connect(findings,&QPushButton::clicked,this,[this]{ showDetails(true); });
        connect(info,&QPushButton::clicked,this,[this]{ showDetails(false); });
        body->addLayout(tools);
        if (selection != tools) body->addLayout(selection);
        status = text({},"writerStatus",true);
        body->addWidget(status);
        summary = new QFrame;
        summary->setObjectName("writerSummary");
        summary->setStyleSheet("QFrame#writerSummary {background:#181E26;border:1px solid #2B3541;border-radius:10px;}"
                              "QFrame#writerSummary QLabel, QFrame#writerSummary QWidget#storageChart {background:transparent;}");
        auto *totals = new QGridLayout(summary);
        totals->setContentsMargins(12,10,12,10);
        totals->setVerticalSpacing(5);
        selectedName = text({}, "writerSelectedName", true);
        totals->addWidget(selectedName,0,0);
        totals->addWidget(text(tr("Host writes"),"",true),0,1);
        totals->addWidget(text(tr("Child share of all AI"),"",true),0,2);
        totals->addWidget(text(tr("Process coverage"),"",true),0,3);
        selectedBytes = text({},"writerSelected");
        host = text({},"writerHost");
        children = text({},"writerIndirect");
        coverage = text({},"writerCoverage",true);
        highlight(selectedBytes,"#83B6FC");
        highlight(host,Dashboard::activeColor().name());
        highlight(children,"#83B6FC");
        highlight(coverage);
        int n=0;
        for (auto *value : {selectedBytes,host,children,coverage}) {
            totals->setColumnStretch(n,1);
            totals->addWidget(value,1,n++);
        }
        chart = new DiskWidgets::History(summary);
        chart->setObjectName("writerChart");
        totals->addWidget(chart,2,0,1,4);
        point = text({},"writerPoint",true);
        chart->onInspect = [this](const QString &value){ point->setText(value); };
        totals->addWidget(point,3,0,1,4);
        unlinked = text({},"writerUnlinked",true);
        totals->addWidget(unlinked,4,0,1,4);
        body->addWidget(summary);
        split = new QSplitter;
        split->setChildrenCollapsible(false);
        auto *left = new QWidget;
        auto *list = new QVBoxLayout(left);
        list->setContentsMargins(0,0,5,0);
        count = text({},"writerCount",true);
        list->addWidget(count);
        ranking = new QTreeWidget;
        ranking->setAccessibleName(tr("Writers ranked by measured bytes"));
        ranking->setObjectName("writerRanking");
        ranking->setColumnCount(3);
        ranking->setRootIsDecorated(false);
        ranking->setIndentation(0);
        ranking->setAlternatingRowColors(false);
        ranking->setTextElideMode(Qt::ElideMiddle);
        ranking->setItemDelegateForColumn(0,new DiskWidgets::WriterBar(ranking));
        ranking->header()->setStretchLastSection(false);
        ranking->header()->setSectionResizeMode(0,QHeaderView::Stretch);
        ranking->header()->setSectionResizeMode(1,QHeaderView::ResizeToContents);
        ranking->header()->setSectionResizeMode(2,QHeaderView::ResizeToContents);
        connect(ranking,&QTreeWidget::currentItemChanged,this,[this]{ inspectSelection(); });
        list->addWidget(ranking);
        split->addWidget(left);
        details = new QScrollArea;
        details->setFrameShape(QFrame::NoFrame);
        details->setWidgetResizable(true);
        auto *content = new QWidget;
        auto *column = new QVBoxLayout(content);
        column->setContentsMargins(7,2,7,6);
        column->setSpacing(6);
        name = text({},"writerName",true);
        highlight(name);
        lineage = text({},"writerChain",true);
        lineage->setStyleSheet("color:#83B6FC");
        evidence = text({},"writerEvidence",true);
        evidence->setStyleSheet("color:#A6B2C2");
        for (auto *view : {name,lineage,evidence}) {
            view->setTextInteractionFlags(Qt::TextSelectableByMouse);
            column->addWidget(view);
        }
        drill = action(column,tr("Show chains"),"writerDrill");
        connect(drill,&QPushButton::clicked,this,[this]{
            const auto index = ranking->currentIndex().row();
            if (index >= 0 && index < rows.size()) request(route.focusing(rows[index].toObject()));
        });
        metrics = new QGridLayout;
        metrics->setColumnStretch(0,1);
        metrics->setVerticalSpacing(4);
        column->addLayout(metrics);
        column->addStretch();
        details->setWidget(content);
        split->addWidget(details);
        split->setStretchFactor(0,6);
        split->setStretchFactor(1,5);
        split->setSizes({450,370});
        body->addWidget(split,1);
        notice = text({},"writerCaveat",true);
        notice->setStyleSheet("color:#A6B2C2");
        body->addWidget(notice);
        summary->hide();
        split->hide();
        notice->hide();
        info->hide();
        findings->hide();
        if (!readOnly) resize(884,648);
    }

    void showRoute() {
        using namespace DiskWidgets;
        const QSignalBlocker guard(groups);
        groups->setCurrentIndex(groups->findData(route.by));
        groups->setToolTip(groups->currentText());
        period->setText(displayDates.period(route.from, route.until-1) +
            (route.wholeSamples ? tr(" · Complete samples only") : QString()));
        filter->setText(route.filter.isEmpty() ? QString() : route.title.isEmpty() ? tr("Selected group") : route.title);
        filter->setToolTip(Qt::convertFromPlainText(filter->text()));
        reset->setVisible(!route.filter.isEmpty());
        groups->setEnabled(!busy);
        reset->setEnabled(!busy);
        if (back) back->setEnabled(!busy && !past.isEmpty());
        if (refresh) refresh->setEnabled(!busy);
    }
    void request(Route next, int index = 0, bool remember = true) {
        if (busy || !next.valid()) return;
        if (readOnly) {
            // The owner decides how to authorize a new request. Keep this
            // snapshot's group label in place even if the request is refused.
            showRoute();
            if (onInspect && !document.isEmpty() && next.arguments(false) != route.arguments(false)) {
                const auto send = onInspect;
                send(next.arguments(false));
            }
            return;
        }
        if (remember && !document.isEmpty() && next.arguments(true) != route.arguments(true)) {
            if (past.size() == 6) past.removeFirst();
            past.append({route,ranking->currentIndex().row()});
        }
        route = next;
        const auto args = route.arguments(true);
        for (const auto &cached : cache) {
            if (cached.first == args) { showRoute(); display(cached.second,index); return; }
        }
        busy = true;
        showRoute();
        summary->hide();
        split->hide();
        notice->hide();
        findings->hide();
        info->hide();
        status->setText(tr("Reading saved writer activity…"));
        status->show();
        auto *watcher = new QFutureWatcher<QJsonObject>(this);
        connect(watcher,&QFutureWatcherBase::finished,this,[this,watcher,args,index]{
            const auto value = watcher->result();
            watcher->deleteLater();
            busy = false;
            showRoute();
            if (display(value,index)) {
                if (cache.size() == 6) cache.removeFirst();
                cache.append({args,value});
            }
        });
        watcher->setFuture(QtConcurrent::run([read=query,args]{ return read(args); }));
    }
    bool display(const QJsonObject &value, int index) {
        using namespace DiskWidgets;
        if (!route.matches(value) || !value.value("rows").isArray() || value.value("rows").toArray().size() > 100 ||
            !value.value("summary").isObject() || value.contains("error")) {
            document = {};
            summary->hide();
            split->hide();
            status->setText(value.value("error").toString(tr("The writer report did not match this selection.")));
            status->show();
            return false;
        }
        document = value;
        rows = value.value("rows").toArray();
        const auto totals = value.value("summary").toObject();
        transfers = value.value("ioKind") == "transfer";
        heading->setText(transfers ? tr("Transfer activity") : tr("Writer activity"));
        selectedName->setText(transfers ? tr("Selected transfers") : tr("Selected writes"));
        selectedBytes->setText(bytes(totals.value("selectedWriteBytes")));
        host->setText(bytes(totals.value("hostWriteBytes")));
        children->setText(percent(totals.value("indirectPct")));
        coverage->setText(percent(totals.value("observerCoveragePct")) + (totals.value("partial").toBool() ? tr(" · Partial") : QString()));
        unlinked->setText(tr("Unlinked AI activity · %1").arg(bytes(totals.value("unlinkedWriteBytes"))));
        chart->set(value.value("series").toArray(),value.value("bucket") == "hour",selectedName->text(),true,displayDates);
        if (transfers)
            notice->setText(tr("Transfers can include network traffic. These counters cannot identify disk writes or SSD wear."));
        else if (totals.value("comparison") == "inclusive-children")
            notice->setText(tr("Older Linux counters can count child writes twice. Narrow the period to newer readings for write ratios."));
        else
            notice->setText(tr("Process counters can include deferred writes across drives. A process link cannot prove file ownership or SSD wear."));
        const int matches = value.value("matches").toInt(int(rows.size()));
        count->setText(value.value("limited").toBool() ? tr("Showing %1 of %2 results").arg(rows.size()).arg(matches) :
            tr("%1 results").arg(rows.size()));
        {
            const QSignalBlocker guard(ranking);
            ranking->clear();
            ranking->setHeaderLabels({groups->currentText(),transfers ? tr("Transfers") : tr("Writes"),tr("Share")});
            double largest = 1;
            for (const auto &entry : rows) largest = qMax(largest,entry.toObject().value("writeBytes").toDouble());
            for (const auto &entry : rows) {
                const auto data = entry.toObject();
                const auto title = data.value("title").toString(tr("Unknown"));
                const auto amount = data.value("writeBytes");
                auto *item = new QTreeWidgetItem(ranking,{title,bytes(amount),percent(data.value("sharePct"))});
                item->setData(0,Qt::UserRole,amount.toDouble()/largest);
                item->setToolTip(0,Qt::convertFromPlainText(title + '\n' + data.value("subtitle").toString()));
                item->setTextAlignment(1,Qt::AlignRight|Qt::AlignVCenter);
                item->setTextAlignment(2,Qt::AlignRight|Qt::AlignVCenter);
            }
            if (!rows.isEmpty()) ranking->setCurrentItem(ranking->topLevelItem(qBound(0,index,int(rows.size())-1)));
        }
        if (!rows.isEmpty()) inspectSelection();
        else status->setText(totals.value("legacySamples").toInt() ?
            tr("Earlier readings contain totals only. Writer details appear as new samples arrive.") :
            tr("No writer records for this selection. Try a different grouping or time window."));
        status->setVisible(rows.isEmpty());
        split->setVisible(!rows.isEmpty());
        summary->show();
        notice->show();
        info->show();
        findings->setVisible(!value.value("findings").toArray().isEmpty());
        return true;
    }
    void inspectSelection() {
        using namespace DiskWidgets;
        const int index = ranking->currentIndex().row();
        if (index < 0 || index >= rows.size()) return;
        const auto data = rows[index].toObject();
        name->setText(data.value("title").toString(tr("Unknown")));
        QStringList chain;
        for (const auto &link : data.value("chain").toArray()) chain << link.toString();
        lineage->setText(chain.join(" → "));
        lineage->setVisible(!lineage->text().isEmpty() && lineage->text() != name->text());
        evidence->setText(data.value("evidence").toString());
        evidence->setVisible(!evidence->text().isEmpty());
        auto target = route.focusing(data);
        drill->setText(target.by == "run" ? tr("Show runs") : tr("Show chains"));
        drill->setToolTip(route.filter.isEmpty() ? tr("Filter this period to the selected group.") : tr("Replace the current filter with this group."));
        drill->setVisible(target.valid() && target.arguments(false) != route.arguments(false));
        while (auto *cell = metrics->takeAt(0)) { delete cell->widget(); delete cell; }
        int line=0;
        auto add = [&](const QString &title, const QString &detail) {
            if (detail.isEmpty()) return;
            auto *key = text(title,"",true);
            key->setStyleSheet("color:#A6B2C2");
            auto *current = text(detail,"writerMetric",true);
            current->setAlignment(Qt::AlignRight|Qt::AlignVCenter);
            metrics->addWidget(key,line,0);
            metrics->addWidget(current,line++,1);
        };
        add(transfers ? tr("Transfers") : tr("Process writes"),bytes(data.value("writeBytes")));
        add(tr("Share of selection"),percent(data.value("sharePct")));
        add(tr("Direct apps"),bytes(data.value("directWriteBytes")));
        add(tr("Child processes"),bytes(data.value("childWriteBytes")));
        add(transfers ? tr("Inbound transfers") : tr("Reads"),bytes(data.value("readBytes")));
        add(tr("Provider"),data.value("provider").toString());
        add(tr("Category"),data.value("category").toString());
        add(tr("Role"),data.value("role").toString());
        if (data.value("peakWriteBps").isDouble()) add(tr("Peak"),bytes(data.value("peakWriteBps"))+"/s");
        if (data.value("peakAt").isDouble()) add(tr("Peak at"),displayDates.stamp(data.value("peakAt")));
        add(tr("First seen"),displayDates.stamp(data.value("firstAt")));
        add(tr("Last seen"),displayDates.stamp(data.value("lastAt")));
        add(tr("Samples"),counter(data,"samples"));
        add(tr("Child runs"),(data.value("runsLimited").toBool() ? QStringLiteral("≥") : QString()) + counter(data,"runs"));
        details->verticalScrollBar()->setValue(0);
    }
    void showDetails(bool highlights) {
        using namespace DiskWidgets;
        auto *page = new QDialog(this);
        page->setAttribute(Qt::WA_DeleteOnClose);
        page->setWindowTitle(highlights ? tr("What stands out") : tr("Whole period"));
        auto *layout = new QVBoxLayout(page);
        auto *scroll = new QScrollArea;
        scroll->setWidgetResizable(true);
        auto *content = new QWidget;
        auto *column = new QVBoxLayout(content);
        auto note = [column](const QString &msg){
            auto *item = text(msg,"",true);
            item->setTextInteractionFlags(Qt::TextSelectableByMouse);
            column->addWidget(item);
        };
        if (highlights) {
            for (const auto &entry : document.value("findings").toArray()) {
                const auto row = entry.toObject();
                const auto target = route.focusing(row,true);
                note(row.value("title").toString());
                note(row.value("detail").toString());
                if (target.valid() && target.arguments(false) != route.arguments(false)) {
                    auto *inspect = action(column,tr("Inspect"),"writerFindingInspect");
                    connect(inspect,&QPushButton::clicked,this,[this,page,target]{ page->close(); request(target); });
                }
            }
        } else {
            const auto values = document.value("summary").toObject();
            note(tr("Host writes · %1").arg(bytes(values.value("hostWriteBytes"))));
            note(tr("Host coverage · %1").arg(percent(values.value("coveragePct"))));
            note((transfers ? tr("AI transfers · %1") : tr("AI process writes · %1")).arg(bytes(values.value("aiWriteBytes"))));
            note(tr("Process coverage · %1").arg(percent(values.value("observerCoveragePct"))));
            note(tr("Tracked · %1").arg(bytes(values.value("trackedWriteBytes"))));
            note(tr("Unlinked · %1").arg(bytes(values.value("unlinkedWriteBytes"))));
            note(tr("Linked share of AI activity · %1").arg(percent(values.value("breakdownPct"))));
            note(tr("Selected direct · %1").arg(bytes(values.value("selectedDirectWriteBytes"))));
            note(tr("Selected children · %1").arg(bytes(values.value("selectedChildWriteBytes"))));
            note(tr("Child runs · %1").arg(counter(values,"runs")));
            for (const auto &entry : document.value("notes").toArray()) note(entry.toString());
        }
        column->addStretch();
        scroll->setWidget(content);
        layout->addWidget(scroll);
        auto *buttons = new QDialogButtonBox(QDialogButtonBox::Close);
        connect(buttons,&QDialogButtonBox::rejected,page,&QDialog::reject);
        layout->addWidget(buttons);
        page->resize(430,370);
        page->open();
    }
};
