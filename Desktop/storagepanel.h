#pragma once

#include "engine.h"
#include "dashboardtheme.h"
#include "storageaudit.h"
#include <QtConcurrent/QtConcurrentRun>
#include <QtWidgets>
#include <algorithm>
#include <cmath>
#include <functional>

// Present the engine's counters without converting application activity into
// device wear, extrapolating gaps, or walking directories from the UI.
namespace DiskWidgets {

inline QString number(double n, int precision = 1)
{
    QLocale locale;
    auto formatted = locale.toString(n, 'f', precision);
    if (precision > 0) {
        while (formatted.endsWith(locale.zeroDigit())) formatted.chop(locale.zeroDigit().size());
        if (formatted.endsWith(locale.decimalPoint())) formatted.chop(locale.decimalPoint().size());
    }
    return formatted;
}

inline QString bytes(const QJsonValue &value)
{
    if (!value.isDouble() || value.toDouble() < 0) return QStringLiteral("—");
    static const QStringList units{"B","KB","MB","GB","TB","PB","EB"};
    auto n = value.toDouble();
    int index = 0;
    while (n >= 1000 && index + 1 < units.size()) { n /= 1000; ++index; }
    return number(n, n < 10 ? 2 : 1) + " " + units.at(index);
}

inline QString percent(const QJsonValue &value)
{
    if (!value.isDouble()) return QStringLiteral("—");
    const auto n = value.toDouble();
    return (n > 0 && n < 0.1 ? "<" + number(0.1) : number(n)) + QLocale().percent();
}

inline QString deviceWrites(const QJsonObject &reading)
{
    const auto value = reading.value("hostBytesWritten");
    const auto exact = reading.value("hostBytesWrittenExact").toString();
    return value.isDouble() || exact.isEmpty() ? bytes(value) : exact + " B";
}

inline QString counter(const QJsonObject &reading, const QString &key)
{
    const auto value = reading.value(key);
    return value.isDouble() ? QLocale().toString(value.toInteger())
                            : reading.value(key + "Exact").toString(QStringLiteral("—"));
}

inline QString endurance(const QJsonObject &reading)
{
    const auto used = reading.value("percentUsed");
    const bool lowerBound = used.isDouble() && reading.value("percentUsedAtLeast").toBool();
    return (lowerBound ? QStringLiteral("≥") : QString()) + percent(used);
}

inline QString duration(const QJsonValue &value)
{
    const auto n = value.toDouble();
    if (n <= 0) return QCoreApplication::translate("StoragePanel", "No time measured");
    if (n < 60) return number(n) + " s";
    if (n < 3600) return number(n / 60) + " min";
    return number(n / 3600) + " h";
}

struct DisplayDates {
    QTimeZone zone;
    QString name;

    DisplayDates() = default;
    explicit DisplayDates(const QJsonObject &report) {
        const auto selection = report.value("selections").toObject();
        const auto requested = selection.value("--timezone").toString(report.value("timeZone").toString());
        if (requested.isEmpty() || requested.size() > 64) return;
        const auto id = requested.toUtf8();
        if (id != "UTC" && !QTimeZone::isTimeZoneIdAvailable(id)) return;
        zone = id == "UTC" ? QTimeZone::utc() : QTimeZone(id);
        if (zone.isValid()) name = requested;
    }
    QDateTime at(qint64 stamp) const {
        if (zone.isValid()) return QDateTime::fromSecsSinceEpoch(stamp,zone);
        return QDateTime::fromSecsSinceEpoch(stamp);
    }
    QString stamp(const QJsonValue &value) const {
        if (!value.isDouble()) return QStringLiteral("—");
        return QLocale().toString(at(value.toInteger()),QLocale::ShortFormat);
    }
    QString period(const QJsonValue &start,const QJsonValue &end) const {
        return stamp(start) + " – " + stamp(end) + (name.isEmpty() ? QString() : " · " + name);
    }
};

inline QString date(const QJsonValue &value) { return DisplayDates().stamp(value); }

class History final : public QWidget {
    Q_DECLARE_TR_FUNCTIONS(History)
    QList<QJsonObject> rows;
    DisplayDates displayDates;
    bool hourly = false, inspectionOnly = false;
    int selected = -1, hot = -1, picked = -1;
    QString appSeries;
    double maximum = 0;
    bool known = false;

    int hit(qreal x) const {
        if (rows.isEmpty() || x < 0 || x >= width()) return -1;
        auto i = int(x * rows.size() / width());
        return isRightToLeft() ? int(rows.size()) - i - 1 : i;
    }
    QString label(int i, bool full = false) const {
        const auto time = displayDates.at(rows[i].value("from").toInteger());
        if (full) return hourly ? QLocale().toString(time, QLocale::ShortFormat)
                                : QLocale().toString(time.date(), QLocale::ShortFormat);
        if (hourly) return QLocale().toString(time.time(), QLocale::ShortFormat);
        if (rows.size() <= 8) return QLocale().dayName(time.date().dayOfWeek(), QLocale::ShortFormat);
        return QLocale().toString(time.date(), QLocale::ShortFormat);
    }
    void describe() {
        const auto i = hot >= 0 ? hot : selected >= 0 ? selected : picked;
        QString detail, evidence;
        if (i >= 0 && i < rows.size()) {
            const auto &row = rows[i];
            detail = tr("%1 · Host %2 · %3 %4").arg(label(i,true),bytes(row.value("hostWriteBytes")),
                                                    appSeries,bytes(row.value("aiWriteBytes")));
            evidence = tr("Direct %1 · Child %2").arg(bytes(row.value("directWriteBytes")),bytes(row.value("childWriteBytes")));
            if (!inspectionOnly) evidence += tr("\nHost coverage %1 · App coverage %2")
                .arg(percent(row.value("coveragePct")),percent(row.value("observerCoveragePct")));
        } else if (inspectionOnly && !rows.isEmpty()) {
            detail = isRightToLeft() ? tr("Host on right · Selection on left · Select an interval for details")
                                     : tr("Host on left · Selection on right · Select an interval for details");
        } else if (!rows.isEmpty()) {
            detail = displayDates.period(rows.first().value("from"),rows.last().value("until").toInteger() - 1);
        } else {
            detail = tr("No recorded intervals");
        }
        const auto instructions = inspectionOnly ? tr("Select a bar or use arrow keys to inspect an interval. Dots mark missing readings.")
            : tr("Select a bar or press Enter to filter writers. Escape clears the filter. Dots mark missing readings.");
        setAccessibleDescription(evidence.isEmpty() ? detail : detail + '\n' + evidence);
        setToolTip(accessibleDescription() + '\n' + instructions);
        if (onInspect) onInspect(detail);
        update();
    }
    void choose(int i) {
        picked = picked == i ? -1 : i;
        selected = picked;
        hot = -1;
        describe();
        if (onChoose) onChoose(picked);
    }
public:
    std::function<void(const QString &)> onInspect;
    std::function<void(int)> onChoose;
    explicit History(QWidget *parent) : QWidget(parent) {
        setObjectName("storageChart");
        setFocusPolicy(Qt::StrongFocus);
        setMouseTracking(true);
        setMinimumHeight(88);
        setSizePolicy(QSizePolicy::Expanding, QSizePolicy::Preferred);
    }
    void clearSelection() { picked = selected = hot = -1; describe(); }
    void set(const QJsonArray &values, bool hours, const QString &app, bool inspect = false,
             const DisplayDates &calendar = {}) {
        rows.clear();
        displayDates = calendar;
        inspectionOnly = inspect;
        hot = selected = picked = -1;
        appSeries = app;
        hourly = hours;
        maximum = 0;
        known = false;
        for (const auto &item : values) {
            rows.append(item.toObject());
            if (inspect) rows.last()["aiWriteBytes"] = item.toObject().value("writeBytes");
            for (const auto &key : {"hostWriteBytes","aiWriteBytes"}) {
                const auto amount = rows.last().value(key);
                if (!amount.isDouble()) continue;
                known = true;
                maximum = (std::max)(maximum, amount.toDouble());
            }
        }
        setAccessibleName((hours ? tr("Host writes and %1 by hour") : tr("Host writes and %1 by day")).arg(appSeries));
        setMinimumHeight(70 + fontMetrics().height());
        describe();
    }
protected:
    void mouseMoveEvent(QMouseEvent *event) override {
        const int i = hit(event->position().x());
        if (i != hot) { hot = i; describe(); }
    }
    void leaveEvent(QEvent *) override { hot = -1; describe(); }
    void mousePressEvent(QMouseEvent *event) override {
        if (event->button() == Qt::LeftButton && known) choose(hit(event->position().x()));
    }
    void keyPressEvent(QKeyEvent *event) override {
        if (!known) { QWidget::keyPressEvent(event); return; }
        const int last = int(rows.size()) - 1;
        if (event->key() == Qt::Key_Left || event->key() == Qt::Key_Right) {
            const bool forward = (event->key() == Qt::Key_Right) != isRightToLeft();
            selected = selected < 0 ? (forward ? 0 : last) : qBound(0, selected + (forward ? 1 : -1), last);
        } else if (event->key() == Qt::Key_Home) selected = 0;
        else if (event->key() == Qt::Key_End) selected = last;
        else if (event->key() == Qt::Key_Escape) { choose(-1); return; }
        else if (event->key() == Qt::Key_Return || event->key() == Qt::Key_Enter) {
            if (selected >= 0) choose(selected);
            return;
        }
        else { QWidget::keyPressEvent(event); return; }
        hot = -1;
        describe();
    }
    void focusInEvent(QFocusEvent *) override { update(); }
    void focusOutEvent(QFocusEvent *) override { update(); }
    void paintEvent(QPaintEvent *) override {
        QPainter p(this);
        p.setRenderHint(QPainter::Antialiasing);
        if (hasFocus()) {
            p.setPen(Dashboard::activeColor());
            p.drawRoundedRect(rect().adjusted(1,1,-1,-1), 4, 4);
        }
        if (!known) {
            p.setPen(Dashboard::muted);
            p.drawText(rect(), Qt::AlignCenter | Qt::TextWordWrap, tr("No write measurements in this period."));
            return;
        }
        const auto count = int(rows.size());
        const auto step = qreal(width()) / count;
        const auto h = height() - fontMetrics().height() - 8;
        const auto bar = qBound(0.25, step * 0.34, 30.0);
        const auto offset = (bar + qMin(3.0,step * 0.08)) / 2;
        p.setPen(QColor(255,255,255,34));
        for (int y : {2, h/2, h}) p.drawLine(0,y,width(),y);
        int caption = 0;
        for (int i=0; i<count; ++i) caption = qMax(caption, fontMetrics().horizontalAdvance(label(i)) + 4);
        const int stride = qMax(1, qCeil(caption / step));
        const auto active = hot >= 0 ? hot : selected >= 0 ? selected : picked;
        for (int i=0; i<count; ++i) {
            const auto center = (isRightToLeft() ? count - 1 - i : i) * step + step / 2;
            p.setPen(Qt::NoPen);
            for (int side=0; side<2; ++side) {
                const auto value = rows[i].value(side ? "aiWriteBytes" : "hostWriteBytes");
                const auto x = center + ((side == 1) != isRightToLeft() ? offset : -offset);
                if (!value.isDouble()) {
                    p.setBrush(Dashboard::muted);
                    p.drawEllipse(QPointF(x,h-2),qMin(2.0,bar/2),2.0);
                    continue;
                }
                auto color = side ? QColor("#83B6FC") : Dashboard::activeColor();
                if (active >= 0 && active != i) color.setAlpha(115);
                p.setBrush(color);
                const auto bh = qMax(2.0, (h-2) * value.toDouble() / qMax(1.0, maximum));
                p.drawRoundedRect(QRectF(x-bar/2,h-bh,bar,bh), qMin(4.0,bar/3), qMin(4.0,bar/3));
            }
            if (i % stride == 0) {
                p.setPen(Dashboard::muted);
                const auto left = qBound(0, qRound(center - caption / 2.0), qMax(0,width()-caption));
                p.drawText(QRect(left,h+4,caption,fontMetrics().height()), Qt::AlignCenter, label(i));
            }
        }
    }
};
}

#include "storagewriters.h"

class StoragePanel final : public QWidget {
    Q_DISABLE_COPY_MOVE(StoragePanel)
    Q_DECLARE_TR_FUNCTIONS(StoragePanel)
public:
    using Query = std::function<QJsonObject(const QStringList &)>;
    using Inspect = std::function<void(QStringList)>;
    StoragePanel(QWidget *parent, const QJsonObject &snapshot, Inspect inspect)
        : StoragePanel(parent,[](const QStringList &) { return QJsonObject{{"error","Read-only snapshot"}}; }) {
        readOnly = true;
        displayDates = DiskWidgets::DisplayDates(snapshot);
        onInspect = std::move(inspect);
        for (QWidget *control : QList<QWidget *>{period,ranges,dates,alert,reload,measure,examine,rescan,
                 findChild<QPushButton *>("storageAddFolder"),findChild<QPushButton *>("storageDiskAudit")}) {
            if (!control) continue;
            control->hide();
            control->setEnabled(false);
            QObject::disconnect(control,nullptr,this,nullptr);
        }
        report = snapshot;
        displayReport({});
    }
    explicit StoragePanel(QWidget *parent = nullptr, Query request = {})
        : QWidget(parent), query(std::move(request)) {
        if (!query) query = [](const QStringList &args) { return Engine::query(args); };
        setObjectName("storageOverview");
        setSizePolicy(QSizePolicy::Expanding, QSizePolicy::Minimum);
        setStyleSheet(QString::fromUtf8(R"(
            QWidget#storageOverview, QWidget#storageChart { background:transparent; }
            QFrame#storageSurface { background:#181E26; border:1px solid #2B3541; border-radius:12px; }
            QFrame#storageSurface QLabel { color:#EDF2F8; background:transparent; }
            QLabel[role="muted"] { color:#A6B2C2; }
            QFrame#storageSurface QLabel[role="muted"] { color:#A6B2C2; }
            QFrame#storageSurface QLabel[role="title"] { font-weight:600; }
            QFrame#storageSurface QLabel[role="value"] { font-size:@metricpx; font-weight:600; }
            QFrame#storageSurface QLabel[role="host"] { color:@accent; font-size:@metricpx; font-weight:600; }
            QPushButton, QComboBox, QDateEdit { border:1px solid #364352; border-radius:6px; padding:5px 9px; background:#242D38; }
            QComboBox { padding-right:20px; }
            QPushButton[link="true"] { background:transparent; border-color:transparent; color:@accent; padding:3px; }
            QPushButton:focus, QComboBox:focus, QDateEdit:focus, QPushButton:hover { border-color:@accent; }
            QProgressBar { border:none; border-radius:3px; background:#35414F; }
            QProgressBar::chunk { background:#83B6FC; border-radius:3px; }
        )").replace("@metric",QString::number(Dashboard::typeSize(26))).replace("@accent",Dashboard::activeColor().name()));
        auto layout = new QVBoxLayout(this);
        layout->setSizeConstraint(QLayout::SetNoConstraint);
        layout->setContentsMargins(0,0,0,0);
        layout->setSpacing(8);
        auto tools = line(layout);
        period = new QComboBox(this);
        period->setObjectName("storagePeriod");
        period->setAccessibleName(tr("Storage period"));
        period->addItem(tr("24 hours"),"24h");
        period->addItem(tr("7 days"),"7d");
        period->addItem(tr("30 days"),"30d");
        period->addItem(tr("90 days"),"90d");
        period->addItem(tr("Custom dates"),"custom");
        period->setCurrentIndex(1);
        tools->addWidget(period);
        ranges = new QWidget(this);
        auto *segments = new QHBoxLayout(ranges);
        segments->setContentsMargins(0,0,0,0);
        segments->setSpacing(3);
        auto *group = new QButtonGroup(ranges);
        for (int i=0; i<period->count(); ++i) {
            auto *b = new QPushButton(i == 4 ? tr("Custom") : period->itemText(i),ranges);
            b->setCheckable(true);
            b->setChecked(i == period->currentIndex());
            b->setStyleSheet("QPushButton:checked { color:"+Dashboard::activeColor().name()+"; background:#213E3E; }");
            group->addButton(b,i);
            segments->addWidget(b);
        }
        connect(group,&QButtonGroup::idClicked,period,&QComboBox::setCurrentIndex);
        connect(period,&QComboBox::currentIndexChanged,this,[group](int i) {
            if (auto *button = group->button(i)) button->setChecked(true);
        });
        tools->addWidget(ranges);
        tools->addStretch();
        alert = button(tools, tr("Weekly alert"), "storageBudget");
        reload = button(tools, tr("Refresh"), "storageRefresh");
        reload->setToolTip(tr("Read saved history without scanning folders or checking devices."));
        dates = new QWidget(this);
        auto calendar = new QHBoxLayout(dates);
        calendar->setContentsMargins(0,0,0,0);
        since = new QDateEdit(QDate::currentDate().addDays(-6), dates);
        through = new QDateEdit(QDate::currentDate(), dates);
        since->setObjectName("storageSince");
        through->setObjectName("storageThrough");
        for (auto *field : {since,through}) {
            field->setCalendarPopup(true);
            field->setDateRange(QDate(1970,1,1), QDate::currentDate());
            field->setDisplayFormat(QLocale().dateFormat(QLocale::ShortFormat));
            calendar->addWidget(field);
        }
        since->setAccessibleName(tr("First day"));
        through->setAccessibleName(tr("Last day, inclusive"));
        auto apply = button(calendar,tr("Apply dates"),"storageApply");
        layout->addWidget(dates);
        dates->hide();
        message = label(layout,{}, "muted", "storageStatus");
        message->hide();
        findingBox = new QFrame(this);
        findingBox->setObjectName("storageSurface");
        auto *findingLayout = new QHBoxLayout(findingBox);
        findingLayout->setContentsMargins(13,9,13,9);
        auto *copy = new QVBoxLayout;
        copy->setSpacing(3);
        findingTitle = label(copy,{},"title","storageFindingTitle");
        findingDetail = label(copy,{},"muted","storageFindingDetail");
        findingLayout->addLayout(copy,1);
        findingAmount = caption(findingLayout,{},"title",0,"storageFindingAmount");
        auto *findingButton = button(findingLayout,tr("Inspect"),"storageWriterFinding",true);
        connect(findingButton,&QPushButton::clicked,this,[this]{ openWriters(true); });
        layout->addWidget(findingBox);
        findingBox->hide();
        grid = new QGridLayout;
        grid->setSpacing(10);
        layout->addLayout(grid);
        auto history = surface();
        auto head = line(history);
        caption(head,tr("Measured host writes"),"muted",1);
        coverage = caption(head,{}, "muted",0,"storageCoverage");
        auto values = line(history);
        host = caption(values,{}, "host",1,"storageHostWrites");
        measured = caption(values,{}, "muted");
        auto *legend = line(history);
        auto *hostLegend = caption(legend,tr("■ Host"),"muted");
        hostLegend->setStyleSheet("color:" + Dashboard::activeColor().name());
        appLegend = caption(legend,{},"muted",1,"storageAppLegend");
        appLegend->setStyleSheet("color:#83B6FC");
        appCoverage = caption(legend,{},"muted",0,"storageAppCoverage");
        chart = new DiskWidgets::History(this);
        history->addWidget(chart,1);
        inspected = label(history,{}, "muted","storageDate");
        chart->onInspect = [this](const QString &value){ inspected->setText(value); };
        chart->onChoose = [this](int index){ filterWriters(index); };
        auto footprint = surface();
        auto size = line(footprint);
        caption(size,tr("AI tool folders"),"title",1);
        footprintDetails = button(size,tr("Details"),"storageDataDetails",true);
        auto total = line(footprint);
        occupied = caption(total,{}, "value",1,"storageFootprint");
        proportion = caption(total,{}, "muted",0,"storageProportion");
        proportion->setToolTip(tr("Space allocated to known AI tool folders on the home volume at the last scan."));
        footprintBar = gauge();
        footprint->addWidget(footprintBar);
        dataGrowth = label(footprint,{}, "muted","storageDataGrowth");
        capacity = label(footprint,{}, "muted","storageCapacity");
        change = label(footprint,{}, "muted","storageGrowth");
        auto scan = line(footprint);
        measure = button(scan,tr("Measure AI data"),"storageMeasure");
        measure->setToolTip(tr("Read sizes of supported AI data folders on this computer. No files are changed."));
        sample = caption(scan,{}, "muted",1,"storageMeasuredAt");
        sample->setWordWrap(true);
        auto sources = surface();
        auto kind = line(sources);
        activity = caption(kind,{}, "title",1);
        ai = caption(kind,{}, "title",0,"storageAI");
        direct = reading(sources,tr("Direct apps"),"storageDirect");
        child = reading(sources,tr("Child processes"),"storageChildren");
        indirect = label(sources,{},"title","storageIndirect");
        indirect->setStyleSheet("color:#83B6FC;");
        indirect->hide();
        childNotice = label(sources,tr("Child tracking was off for some readings."),"muted","storageChildNotice");
        childNotice->hide();
        auto *divider = new QFrame;
        divider->setFixedHeight(1);
        divider->setStyleSheet("background:#35414F");
        sources->addWidget(divider);
        monitor = reading(sources,tr("AgentMeter"),"storageMonitor");
        match = label(sources,{}, "muted","storageMatch");
#if defined(Q_OS_WIN) || defined(Q_OS_LINUX) || defined(Q_OS_MACOS)
        auto *audit = button(sources,tr("Check disk writes…"),"storageDiskAudit",true);
        connect(audit,&QPushButton::clicked,this,[this]{
#if defined(Q_OS_WIN)
            constexpr auto mode = StorageAuditDialog::Mode::WindowsEvents;
#elif defined(Q_OS_LINUX)
            constexpr auto mode = StorageAuditDialog::Mode::LinuxGroups;
#else
            constexpr auto mode = StorageAuditDialog::Mode::MacCounters;
#endif
            auto *dialog = new StorageAuditDialog(this,query,[]{ return am_engine_cancel_disk_audit(); },DiskWidgets::bytes,mode);
            dialog->setAttribute(Qt::WA_DeleteOnClose);
            dialog->open();
        });
#endif
        auto table = surface();
        auto writers = line(table);
        writerTitle = caption(writers,{}, "title",1);
        more = button(writers,tr("Show all"),"storageMore",true);
        explore = button(writers,tr("Explore…"),"storageExplore");
        explore->setToolTip(tr("Inspect writer chains, tools, runs and project activity"));
        connect(explore,&QPushButton::clicked,this,[this]{ openWriters(false); });
        auto *scope = line(table);
        writerDates = caption(scope,{}, "muted",1,"storageWriterDates");
        writerDates->setWordWrap(true);
        allDates = button(scope,tr("All dates"),"storageAllDates",true);
        writerDates->hide();
        allDates->hide();
        ranked = new QVBoxLayout;
        ranked->setSpacing(7);
        table->addLayout(ranked);
        peak = label(table,{}, "muted","storagePeak");
        auto health = surface();
        auto device = line(health);
        caption(device,tr("Drive health"),"title",1);
        examine = button(device,tr("Check now"),"storageHealth");
        auto healthInfo = button(device,tr("Details"),"storageHealthDetails",true);
        examine->setToolTip(tr("Read device counters once without elevation or a disk test. This may wake a sleeping drive."));
        healthState = label(health,{}, "muted","storageHealthState");
        deviceDelta = label(health,{},"muted","storageDeviceDelta");
        deviceDelta->hide();
        label(health,tr("Wear is a drive-wide estimate. Per-app wear is unavailable."),"muted","storageWear");
        auto folders = surface();
        auto controls = line(folders);
        caption(controls,tr("Build folders"),"title",1)->setWordWrap(true);
        rescan = button(controls,tr("Scan now"),"storageScan");
        auto add = button(controls,tr("Add folder…"),"storageAddFolder");
        auto detail = line(folders);
        folder = new QComboBox(this);
        folder->setSizeAdjustPolicy(QComboBox::AdjustToMinimumContentsLengthWithIcon);
        folder->setMinimumContentsLength(5);
        folder->setAccessibleName(tr("Development folder"));
        folder->setObjectName("storageFolder");
        detail->addWidget(folder,1);
        folderDetails = button(detail,tr("Details"),"storageFolderDetails",true);
        sizeOnDisk = label(folders,{}, "muted","storageFolderSize");
        auto noteRow = line(layout);
        auto note = button(noteRow,tr("Measurement details"),"storageNotes",true);
        noteRow->addStretch();
        layout->addStretch();
        connect(period,&QComboBox::currentIndexChanged,this,[this] {
            const bool custom = period->currentData() == "custom";
            dates->setVisible(custom);
            if (custom) status(tr("Apply dates to update the report."));
            else load();
        });
        for (auto *field : {since,through}) connect(field,&QDateEdit::dateChanged,this,[this] {
            if (dates->isVisible()) status(tr("Apply dates to update the report."));
        });
        connect(apply,&QPushButton::clicked,this,[this]{ load(); });
        connect(reload,&QPushButton::clicked,this,[this]{ load(); });
        connect(alert,&QPushButton::clicked,this,[this]{ budgetEditor(); });
        connect(measure,&QPushButton::clicked,this,[this]{
            load({"footprint","scan"},tr("Measuring local AI data…"));
        });
        connect(footprintDetails,&QPushButton::clicked,this,[this]{ dataInfo(); });
        connect(more,&QPushButton::clicked,this,[this]{ allWriters = !allWriters; listWriters(); });
        connect(allDates,&QPushButton::clicked,this,[this]{ filterWriters(-1); });
        connect(examine,&QPushButton::clicked,this,[this]{
            load({"health","--refresh"},tr("Reading device health…"));
        });
        connect(healthInfo,&QPushButton::clicked,this,[this]{ deviceInfo(); });
        connect(add,&QPushButton::clicked,this,[this]{ chooseFolder(); });
        connect(rescan,&QPushButton::clicked,this,[this]{
            const auto id = folder->currentData().toString();
            if (!id.isEmpty()) load({"folders","scan","--id",id,"--labels"},tr("Measuring folder sizes…"));
        });
        connect(folder,&QComboBox::currentIndexChanged,this,[this]{ folderSummary(); });
        connect(folderDetails,&QPushButton::clicked,this,[this]{ folderInfo(); });
        connect(note,&QPushButton::clicked,this,[this]{ measurementInfo(); });
        arrange(true);
    }

    QSize minimumSizeHint() const override {
        const int height = layout()->hasHeightForWidth() ? layout()->minimumHeightForWidth(qMax(360,width())) : layout()->minimumSize().height();
        return {320,qMax(height,layout()->minimumSize().height())};
    }
protected:
    void showEvent(QShowEvent *event) override { QWidget::showEvent(event); if (!readOnly) load(); }
    void hideEvent(QHideEvent *event) override {
        if (readOnly) for (auto *page : findChildren<QDialog *>(Qt::FindDirectChildrenOnly)) page->close();
        QWidget::hideEvent(event);
    }
    void resizeEvent(QResizeEvent *event) override {
        QWidget::resizeEvent(event);
        const bool narrow = event->size().width() < Dashboard::typeSize(730);
        if (narrow != compact) arrange(narrow);
        const bool segmented = event->size().width() >= Dashboard::typeSize(680);
        ranges->setVisible(!readOnly && segmented);
        period->setVisible(!readOnly && !segmented);
    }
private:
    Query query;
    Inspect onInspect;
    bool readOnly = false;
    DiskWidgets::DisplayDates displayDates;
    QFrame *findingBox = nullptr;
    QLabel *findingTitle = nullptr, *findingDetail = nullptr, *findingAmount = nullptr, *indirect = nullptr;
    QPushButton *explore = nullptr;
    QJsonObject report, writerReport;
    QList<QPair<int,QJsonObject>> intervals;
    QGridLayout *grid = nullptr;
    QList<QFrame *> cards;
    QVBoxLayout *ranked = nullptr;
    DiskWidgets::History *chart = nullptr;
    QComboBox *period = nullptr, *folder = nullptr;
    QDateEdit *since = nullptr, *through = nullptr;
    QWidget *dates = nullptr, *ranges = nullptr;
    QLabel *message = nullptr, *coverage = nullptr, *host = nullptr, *measured = nullptr, *inspected = nullptr;
    QLabel *appLegend = nullptr, *appCoverage = nullptr, *writerDates = nullptr, *deviceDelta = nullptr;
    QLabel *occupied = nullptr, *proportion = nullptr, *capacity = nullptr, *change = nullptr, *sample = nullptr;
    QLabel *dataGrowth = nullptr;
    QLabel *activity = nullptr, *ai = nullptr, *direct = nullptr, *child = nullptr, *monitor = nullptr, *childNotice = nullptr;
    QLabel *match = nullptr, *writerTitle = nullptr, *peak = nullptr, *healthState = nullptr, *sizeOnDisk = nullptr;
    QProgressBar *footprintBar = nullptr;
    QPushButton *alert = nullptr, *reload = nullptr, *measure = nullptr, *footprintDetails = nullptr;
    QPushButton *more = nullptr, *examine = nullptr, *rescan = nullptr, *folderDetails = nullptr;
    QPushButton *allDates = nullptr;
    bool compact = false, running = false, allWriters = false;
    QStringList displayed;

    void arrange(bool stacked) {
        compact = stacked;
        for (auto *box : cards) grid->removeWidget(box);
        for (int i=0; i<cards.size(); ++i) grid->addWidget(cards[i],stacked ? i : i/2,stacked ? 0 : i%2);
        grid->setColumnStretch(0,1);
        grid->setColumnStretch(1,stacked ? 0 : 1);
        grid->setHorizontalSpacing(stacked ? 0 : 10);
        updateGeometry();
    }
    QVBoxLayout *surface() {
        auto *box = new QFrame(this);
        box->setObjectName("storageSurface");
        auto *layout = new QVBoxLayout(box);
        layout->setContentsMargins(14,12,14,12);
        layout->setSpacing(7);
        cards.append(box);
        return layout;
    }
    static QHBoxLayout *line(QBoxLayout *layout) {
        auto *row = new QHBoxLayout;
        row->setSpacing(8);
        layout->addLayout(row);
        return row;
    }
    static QLabel *caption(QBoxLayout *row, const QString &value, const char *role, int stretch = 0, const char *name = "") {
        auto *item = new QLabel(value);
        item->setTextFormat(Qt::PlainText);
        item->setObjectName(name);
        item->setProperty("role", role);
        row->addWidget(item, stretch);
        return item;
    }
    static QLabel *label(QBoxLayout *row, const QString &value, const char *role, const char *name) {
        auto *item = caption(row,value,role,0,name);
        item->setWordWrap(true);
        return item;
    }
    static QLabel *reading(QVBoxLayout *box, const QString &text, const char *key) {
        auto *row = line(box);
        caption(row,text,"muted",1);
        return caption(row,{},"reading",0,key);
    }
    static QPushButton *button(QBoxLayout *layout, const QString &text, const char *name, bool link = false) {
        auto *item = new QPushButton(text);
        item->setObjectName(name);
        item->setProperty("link",link);
        layout->addWidget(item);
        return item;
    }
    static QProgressBar *gauge() {
        auto *bar = new QProgressBar;
        bar->setRange(0,1000);
        bar->setTextVisible(false);
        bar->setFixedHeight(6);
        return bar;
    }
    static QString difference(const QJsonValue &value) {
        if (!value.isDouble()) return tr("Change unavailable");
        if (!value.toDouble()) return tr("No net change");
        return (value.toDouble() > 0 ? tr("%1 added") : tr("%1 freed")).arg(DiskWidgets::bytes(qAbs(value.toDouble())));
    }
    void status(const QString &text, bool failure = false) {
        message->setStyleSheet(failure ? "color:#FFC473" : "color:#A6B2C2");
        message->setText(text);
        message->setVisible(!text.isEmpty());
    }
    void setBusy(bool active) {
        running = active;
        for (auto *button : findChildren<QPushButton *>())
            if (button->window() == window()) button->setEnabled(!active);
        for (auto *box : {period,folder}) box->setEnabled(!active);
        dates->setEnabled(!active);
        chart->setEnabled(!active);
    }

    void filterWriters(int index) {
        if (running) return;
        const auto series = report.value("series").toArray();
        allWriters = false;
        writerReport = {};
        if (index < 0 || index >= series.size()) {
            chart->clearSelection();
            listWriters();
            return;
        }
        const auto row = series[index].toObject();
        if (readOnly) {
            const auto range = DiskWidgets::WriterRoute::period(row);
            const auto send = onInspect;
            if (range.valid() && send)
                send({"storage","--since",QString::number(range.from),"--until",QString::number(range.until),"--json"});
            return;
        }
        for (const auto &cached : intervals) if (cached.first == index) {
            writerReport = cached.second;
            status({});
            listWriters();
            return;
        }
        // Load only the chosen interval. A normal overview would also read
        // the weekly budget, device comparisons and folder metadata.
        const auto target = DiskWidgets::WriterRoute::period(row);
        if (!target.valid()) { chart->clearSelection(); listWriters(); return; }
        const auto args = target.arguments(true);
        setBusy(true);
        status(tr("Reading writers for this interval…"));
        auto *watcher = new QFutureWatcher<QJsonObject>(this);
        connect(watcher,&QFutureWatcherBase::finished,this,[this,watcher,target,index] {
            const auto value = watcher->result();
            watcher->deleteLater();
            setBusy(false);
            if (value.contains("error") || !value.value("rows").isArray() || value.value("by") != target.by ||
                value.value("from").toInteger() != target.from || value.value("until").toInteger() != target.until) {
                chart->clearSelection();
                status(value.value("error").toString(tr("No writer report available.")),true);
            } else {
                status({});
                writerReport = value;
                if (intervals.size() == 4) intervals.removeFirst();
                intervals.append({index,value});
            }
            listWriters();
            chart->setFocus(Qt::OtherFocusReason);
        });
        watcher->setFuture(QtConcurrent::run([read=query,args]{ return read(args); }));
    }

    void load(QStringList action = {}, QString progress = {}) {
        if (running || readOnly) return;
        QStringList args{"storage","--labels","--json","--since"};
        if (period->currentData() == "custom") {
            if (since->date() > through->date()) {
                status(tr("Choose an end date on or after the start date."),true);
                return;
            }
            if (since->date().daysTo(through->date()) >= 366) {
                status(tr("Choose a range of 366 days or less."),true);
                return;
            }
            args << since->date().toString(Qt::ISODate);
            if (through->date() < QDate::currentDate()) args << "--until" << through->date().addDays(1).toString(Qt::ISODate);
        } else args << period->currentData().toString();
        setBusy(true);
        const auto selected = folder->currentData().toString();
        status(progress.isEmpty() ? tr("Reading storage history…") : progress);
        auto watcher = new QFutureWatcher<QJsonObject>(this);
        connect(watcher,&QFutureWatcherBase::finished,this,[this,watcher,args,selected] {
            auto value = watcher->result();
            watcher->deleteLater();
            setBusy(false);
            if (value.contains("error") || !value.value("summary").isObject()) {
                status(value.value("error").toString(tr("Storage history unavailable.")),true);
                if (displayed != args) { report = {}; displayReport({}); }
                return;
            }
            displayed = args;
            status(value.take("_issue").toString(),true);
            const auto id = value.take("_added").toString(selected);
            report = value;
            displayReport(id);
        });
        watcher->setFuture(QtConcurrent::run([read=query,action,args] {
            QString issue, added;
            if (!action.isEmpty()) {
                const auto response = read(QStringList{"storage"} + action + QStringList{"--json"});
                issue = response.value("error").toString();
                if (issue.isEmpty() && action.value(0) == "folders" && action.value(1) == "add") {
                    if (response.value("added").toBool()) added = response.value("id").toString();
                    if (added.isEmpty()) issue = tr("Could not confirm the new folder.");
                    else issue = read({"storage","folders","scan","--id",added,"--labels","--json"}).value("error").toString();
                }
            }
            auto updated = read(args);
            if (!issue.isEmpty()) updated["_issue"] = issue;
            if (!added.isEmpty()) updated["_added"] = added;
            return updated;
        }));
    }

    static QString drivePrefix(const QJsonObject &item, int index, qsizetype count) {
        static const QRegularExpression token("\\A[0-9a-f]{32}\\z");
        const auto id = item.value("driveID").toString();
        if (token.match(id).hasMatch()) return tr("Drive %1 · ").arg(id.left(8).toUpper());
        return count > 1 ? tr("Reading %1 · ").arg(index+1) : QString();
    }
    static QString condition(const QJsonObject &item) {
        const auto state = item.value("state").toString();
        if (state == "denied") return tr("Access denied");
        if (state == "unavailable") return tr("Unavailable");
        if (state == "stale") {
            const auto previous = item.value("observedHealth").toString();
            if (previous == "warning") return tr("Stale · Warning at last check");
            if (previous == "failed") return tr("Stale · Last check failed");
            return tr("Stale · Current health unknown");
        }
        const auto health = item.value("health").toString();
        return health == "passed" ? tr("Passed") : health == "failed" ? tr("Failed") :
            health == "warning" ? tr("Warning") : health == "no-warning" ? tr("No warning") : tr("Unknown");
    }
    static QString nativeState(const QJsonObject &disk) {
        const auto state = disk.value("native").toObject().value("state").toString();
        if (state == "denied") return tr("Device access denied");
        if (state == "unavailable") return tr("Device counters unavailable");
        if (state == "timeout") return tr("Device check timed out");
        if (state == "not-checked") return tr("No device check yet");
        if (state == "partial") return tr("Some devices could not be checked");
        if (state == "stale") return tr("Last device check is stale");
        return {};
    }
    void displayReport(const QString &id) {
        using namespace DiskWidgets;
        intervals.clear();
        const auto summary = report.value("summary").toObject();
        const auto budget = report.value("budget").toObject();
        const bool warning = budget.value("warning").toBool();
        const bool storage = report.value("ioKind") == "storage";
        const bool aiAlert = storage && budget.value("aiPct").toDouble(-1) > budget.value("hostPct").toDouble(-1);
        alert->setText(!warning ? tr("Weekly alert") : aiAlert ? tr("AI alert · %1").arg(percent(budget.value("aiPct")))
                                                             : tr("Host alert · %1").arg(percent(budget.value("hostPct"))));
        alert->setToolTip(tr("Weekly write alert · %1").arg(budget.value("weeklyBytes").isDouble()
                              ? bytes(budget.value("weeklyBytes")) : tr("Off")));
        alert->setStyleSheet(warning ? "color:#FFC473;" : "");
        host->setText(bytes(summary.value("hostWriteBytes")));
        coverage->setText(tr("%1 coverage").arg(percent(summary.value("coveragePct"))));
        measured->setText(duration(summary.value("measuredSeconds")));
        const bool transfers = report.value("ioKind") == "transfer";
        const auto app = transfers ? tr("AI transfers") : storage ? tr("AI writes") : tr("AI activity");
        appLegend->setText("■ " + app);
        appCoverage->setText(tr("App coverage %1").arg(percent(summary.value("observerCoveragePct"))));
        chart->set(report.value("series").toArray(),report.value("bucket") == "hour",app,false,displayDates);
        const auto data = report.value("footprint").toObject();
        const bool partial = data.value("state") == "partial"
            || (data.value("partial").toBool() && data.value("allocatedBytes").isDouble());
        const auto share = data.value("sharePct");
        const auto disk = report.value("devices").toObject();
        QJsonObject system;
        for (const auto &v : disk.value("volumes").toArray()) if (v.toObject().value("role") == "system") system = v.toObject();
        occupied->setText(bytes(data.value("allocatedBytes")));
        proportion->setText(!partial && share.isDouble() ? tr("%1 of used space").arg(percent(share)) :
                            partial ? tr("Partial scan") : data.value("state") == "not-scanned"
                                ? tr("Known AI folders") : tr("Share unknown"));
        footprintBar->setVisible(!partial && share.isDouble());
        footprintBar->setValue(qRound(qBound(0.0,share.toDouble(),100.0)*10));
        footprintBar->setAccessibleName(proportion->text());
        const auto rows = data.value("rows").toArray();
        const auto largest = rows.isEmpty() ? QJsonObject{} : rows.first().toObject();
        if (data.value("growthBytes").isDouble()) {
            auto growth = tr("AI folders since last full scan · %1").arg(difference(data.value("growthBytes")));
            if (!partial && data.value("homeUsedChangeBytes").isDouble())
                growth += "\n" + tr("Home volume over same scans · %1").arg(difference(data.value("homeUsedChangeBytes")));
            const auto leader = data.value("largestIncrease").toObject();
            const auto name = leader.value("label").toString();
            if (!partial && !name.isEmpty() && leader.value("growthBytes").toInteger()>0)
                growth += "\n" + tr("Largest increase · %1 · %2").arg(name,difference(leader.value("growthBytes")));
            dataGrowth->setText(growth);
        }
        else if (largest.value("allocatedBytes").isDouble())
            dataGrowth->setText(tr("Largest measured · %1 · %2").arg(largest.value("label").toString(),bytes(largest.value("allocatedBytes"))));
        else dataGrowth->setText(data.value("state") == "not-scanned"
            ? (readOnly ? tr("No AI folder scan in this snapshot.") :
                tr("Measure known AI folders on your home volume. Shared projects are tracked separately.")) : QString());
        dataGrowth->setVisible(!dataGrowth->text().isEmpty());
        capacity->setText(tr("System available · %1 of %2").arg(bytes(system.value("availableBytes")),bytes(system.value("totalBytes"))));
        change->setText(tr("System change in period · %1").arg(difference(summary.value("spaceChangeBytes"))));
        change->setToolTip(tr("Change in available space between the first and last readings in this period."));
        sample->setText(data.value("at").isDouble() ? (data.value("stale").toBool() ? tr("Stale · ") : QString()) + displayDates.stamp(data.value("at")) :
                        data.value("state") == "unavailable" ? tr("Unavailable") : tr("No scan yet"));
        const auto scans = data.value("schedule").toObject().value("everyHours");
        if (scans.isDouble()) sample->setText(sample->text() + tr(" · Every %1 h").arg(scans.toInt()));
        activity->setText(transfers ? tr("AI app transfers") : storage ? tr("AI app writes") : tr("AI app activity"));
        writerTitle->setText(transfers ? tr("Top transfers") : storage ? tr("Top writers") : tr("Top processes"));
        ai->setText(bytes(summary.value("aiWriteBytes")));
        direct->setText(bytes(summary.value("directWriteBytes")));
        child->setText(bytes(summary.value("childWriteBytes")));
        indirect->setVisible(summary.value("indirectPct").isDouble());
        indirect->setText((transfers ? tr("%1 of AI transfers came from child processes.") :
            tr("%1 of AI process writes came from child processes.")).arg(percent(summary.value("indirectPct"))));
        childNotice->setVisible(summary.value("directOnly").toBool());
        monitor->setText(bytes(summary.value("monitorWriteBytes")));
        const auto pct = summary.value("aiSharePct");
        const auto mode = summary.value("comparison").toString();
        if (transfers) match->setText(tr("Transfers can include network traffic. Disk share is unavailable."));
        else if (mode == "inclusive-children") match->setText(tr("Older Linux counters can count child writes twice. Write ratios are unavailable."));
        else if (mode == "different-scopes") match->setText(tr("The process and host counters cover different activity."));
        else if (mode == "no-host-writes") match->setText(tr("No host writes in the matched intervals."));
        else if (storage && report.value("comparable").toBool() && pct.isDouble())
            match->setText((mode == "legacy-window" ? tr("Process / host ratio · %1 · %2 in older windows")
                                                    : tr("Process / host ratio · %1 · %2 matched"))
                           .arg(percent(pct),duration(summary.value("matchedSeconds"))));
        else match->setText(tr("No comparable host and process samples."));
        writerReport = {};
        listWriters();
        const auto devices = disk.value("devices").toArray();
        const auto alerts = disk.value("alerts").toObject();
        const int current = alerts.value("current").toInt(), historical = alerts.value("historical").toInt();
        healthState->setStyleSheet(current || historical ? "color:#FFC473;" : "");
        QString status = nativeState(disk);
        deviceDelta->hide();
        if (status.isEmpty()) status = tr("No device reading");
        if (!devices.isEmpty()) {
            QStringList readings;
            for (int i=0; i<devices.size() && i<2; ++i) {
                const auto item = devices[i].toObject();
                auto line = drivePrefix(item,i,devices.size());
                if (item.value("origin") == "imported") line += tr("Imported · ");
                line += condition(item);
                if (item.value("percentUsed").isDouble()) line += tr(" · %1 endurance used").arg(endurance(item));
                if (item.value("state") == "stale") line += " · " + displayDates.stamp(item.value("sampledAt"));
                readings << line;
            }
            if (devices.size() > 2) {
                if (current || historical)
                    readings << tr("Alerts across readings · %1 current · %2 historical").arg(current).arg(historical);
                readings << tr("See all %1 readings in Details.").arg(QLocale().toString(int(devices.size())));
            }
            status = readings.join('\n');
            const auto delta = devices.first().toObject().value("change").toObject();
            const bool prior = delta.value("state") == "historical";
            if (devices.size() == 1 && (delta.value("state") == "measured" || prior) && deviceWrites(delta) != "—") {
                const auto pattern = prior ? tr("Last interval · %1 in %2") : tr("Drive writes · %1 in %2");
                deviceDelta->setText(pattern.arg(deviceWrites(delta),duration(delta.value("seconds"))));
                deviceDelta->show();
            }
        }
        const auto checks = disk.value("schedule").toObject().value("everyHours");
        if (checks.isDouble()) status += tr("\nChecks every %1 h").arg(checks.toInt());
        healthState->setText(status);
        {
            QSignalBlocker guard(folder);
            folder->clear();
            for (const auto &v : report.value("folders").toObject().value("folders").toArray()) {
                const auto entry = v.toObject();
                if (!entry.value("id").toString().isEmpty())
                    folder->addItem(entry.value("alias").toString(tr("Folder")),entry.value("id").toString());
            }
            if (folder->count()) folder->setCurrentIndex(qMax(0,folder->findData(id)));
        }
        folderSummary();
    }

    static QJsonObject writerFinding(const QJsonObject &source) {
        const auto items = source.value("findings").toArray();
        if (!items.isEmpty()) return items.first().toObject();
        return source.value("writerFinding").toObject();
    }
    void openWriters(bool finding) {
        if (running) return;
        const auto &source = writerReport.isEmpty() ? report : writerReport;
        auto target = DiskWidgets::WriterRoute::period(source);
        if (!target.valid()) return;
        if (finding) {
            const auto focused = target.focusing(writerFinding(source),true);
            if (focused.valid()) target = focused;
        }
        if (readOnly) {
            const auto send = onInspect;
            if (send) send(target.arguments(false));
            return;
        }
        auto *dialog = new StorageWriterDialog(this,target,query,writerReport);
        dialog->setAttribute(Qt::WA_DeleteOnClose);
        dialog->open();
    }
    void listWriters() {
        using namespace DiskWidgets;
        while (auto *item = ranked->takeAt(0)) { delete item->widget(); delete item; }
        const bool filtered = !writerReport.isEmpty();
        const auto &source = filtered ? writerReport : report;
        const auto values = source.value(filtered ? "rows" : "writers").toArray();
        const auto finding = writerFinding(source);
        const bool range = DiskWidgets::WriterRoute::period(source).valid();
        explore->setVisible(range);
        findingTitle->setText(finding.value("title").toString());
        findingDetail->setText(finding.value("detail").toString());
        findingDetail->setVisible(!findingDetail->text().isEmpty());
        findingAmount->setText(bytes(finding.value("writeBytes")));
        findingAmount->setVisible(finding.value("writeBytes").isDouble());
        findingBox->setVisible(range && !findingTitle->text().isEmpty());
        writerDates->setVisible(filtered);
        allDates->setVisible(filtered);
        if (filtered) writerDates->setText(displayDates.stamp(source.value("from")) + " – " + displayDates.stamp(source.value("until").toInteger() - 1));
        const auto summary = source.value("summary").toObject();
        peak->setText(summary.value("peakWriteBps").isDouble() ?
            tr("Peak %1/s · %2").arg(bytes(summary.value("peakWriteBps")),displayDates.stamp(summary.value("peakAt"))) : QString());
        peak->setVisible(!peak->text().isEmpty());
        more->setVisible(values.size() > 3);
        more->setText(allWriters ? tr("Show fewer") : tr("Show %1").arg(QLocale().toString(int(values.size()))));
        double largest = 0;
        for (const auto &v : values) largest = qMax(largest,v.toObject().value("writeBytes").toDouble());
        const bool legacy = summary.value("legacySamples").toInt() > 0;
        if (values.isEmpty()) {
            const auto reason = legacy ? tr("Earlier readings include totals only. Writer names appear as new samples arrive.") :
                summary.value("aiWriteBytes").toDouble() > 0 ? tr("AI activity was measured without individual writer names.") :
                tr("No attributed processes in this period.");
            label(ranked,reason,"muted","storageNoWriters");
        } else if (legacy) label(ranked,tr("Earlier readings contribute to totals only."),"muted","storageWriterCoverage");
        else if (source.value("writersLimited").toBool() || source.value("limited").toBool())
            label(ranked,tr("Only the largest writer groups are listed."),"muted","storageWriterCoverage");
        for (int i=0; i<values.size() && (allWriters || i < 3); ++i) {
            const auto data = values.at(i).toObject();
            const auto written = data.value("writeBytes");
            auto *container = new QWidget;
            container->setStyleSheet("background:transparent");
            auto *row = new QHBoxLayout(container);
            row->setContentsMargins(0,0,0,0);
            row->setSpacing(6);
            const auto name = data.value("name").toString(tr("Unknown"));
            const auto provider = data.value("provider").toString();
            const auto display = data.value("title").toString(
                data.value("role") == "child" && !provider.isEmpty() ? name + " · " + provider : name);
            auto *item = caption(row,display,"reading",1,"storageWriter");
            item->setSizePolicy(QSizePolicy::Ignored,QSizePolicy::Preferred);
            item->setWordWrap(true);
            item->setToolTip(Qt::convertFromPlainText(display));
            caption(row,data.value("role") == "child" ? tr("Child") : tr("Direct"),"muted");
            auto *bar = gauge();
            bar->setFixedWidth(54);
            bar->setAccessibleName(name + " · " + bytes(written));
            bar->setValue(largest > 0 && written.isDouble() ? qRound(1000 * written.toDouble() / largest) : 0);
            row->addWidget(bar);
            auto *amount = caption(row,bytes(written),"reading");
            amount->setMinimumWidth(fontMetrics().horizontalAdvance("999.9 GB"));
            amount->setAlignment(Qt::AlignRight | Qt::AlignVCenter);
            ranked->addWidget(container);
        }
    }

    QJsonObject currentFolder() const {
        for (const auto &v : report.value("folders").toObject().value("folders").toArray())
            if (v.toObject().value("id") == folder->currentData().toString()) return v.toObject();
        return {};
    }
    void folderSummary() {
        using namespace DiskWidgets;
        const auto current = currentFolder();
        const auto present = !current.isEmpty();
        for (QWidget *w : QList<QWidget *>{folder,folderDetails}) w->setVisible(present);
        rescan->setVisible(present && !readOnly);
        if (!present) {
            sizeOnDisk->setText(readOnly ? tr("No build folders in this snapshot.") :
                tr("Choose a build folder to track growth. Scans are manual by default."));
            return;
        }
        const auto state = current.value("state").toString();
        folder->setToolTip(Qt::convertFromPlainText(folder->currentText()));
        if (state == "unavailable") sizeOnDisk->setText(tr("Unavailable"));
        else if (current.value("partial").toBool()) sizeOnDisk->setText(tr("Partial scan"));
        else if (state == "unscanned") sizeOnDisk->setText(tr("Not scanned"));
        else if (state == "outsideRange") sizeOnDisk->setText(tr("No scan in this period."));
        else sizeOnDisk->setText((state == "stale" ? tr("Stale · ") : QString())
            + tr("%1 on disk · %2").arg(bytes(current.value("allocatedBytes")),difference(current.value("allocatedGrowthBytes"))));
        if (current.value("scheduled").toBool()) {
            sizeOnDisk->setText(sizeOnDisk->text() + tr(" · Every %1 h").arg(current.value("everyHours").toInt()));
        }
    }
    void chooseFolder() {
        auto *dialog = new QFileDialog(this,tr("Measure a development folder"));
        dialog->setAttribute(Qt::WA_DeleteOnClose);
        dialog->setFileMode(QFileDialog::Directory);
        dialog->setOption(QFileDialog::ShowDirsOnly);
        dialog->setLabelText(QFileDialog::Accept,tr("Add and scan"));
        connect(dialog,&QFileDialog::fileSelected,this,[this](const QString &path) {
            if (!path.isEmpty()) load({"folders","add","--path",path,"--apply"},tr("Adding and scanning folder…"));
        });
        dialog->open();
    }
    QDialogButtonBox *details(const QString &title, const QStringList &lines) {
        auto *dialog = new QDialog(this);
        dialog->setAttribute(Qt::WA_DeleteOnClose);
        dialog->setWindowTitle(title);
        auto *layout = new QVBoxLayout(dialog);
        auto *body = new QPlainTextEdit(dialog);
        body->setPlainText(lines.join('\n'));
        body->setAccessibleName(title);
        body->setReadOnly(true);
        body->setTabChangesFocus(true);
        body->setObjectName("storageDetailsText");
        layout->addWidget(body);
        auto *actions = new QDialogButtonBox(QDialogButtonBox::Close,dialog);
        connect(actions,&QDialogButtonBox::rejected,dialog,&QDialog::reject);
        layout->addWidget(actions);
        dialog->resize(445,305);
        dialog->open();
        return actions;
    }

    void scheduleEditor(QDialogButtonBox *footer, const QJsonObject &saved, const QStringList &prefix,
                        const QString &name, const QString &description) {
        auto *layout = qobject_cast<QVBoxLayout *>(footer->window()->layout());
        auto *settings = new QVBoxLayout;
        layout->insertLayout(layout->count()-1,settings);
        footer->window()->resize(495,460);
        if (saved.value("state") == "unavailable" && prefix.first() != "folders") {
            label(settings,tr("Schedule unavailable. Refresh the report and try again."),"muted","");
            return;
        }
        label(settings,description,"muted","");
        if (saved.value("nextAt").isDouble())
            label(settings,tr("Next scheduled check · %1").arg(DiskWidgets::date(saved.value("nextAt"))),"muted","");
        auto *controls = line(settings);
        auto *schedule = new QComboBox;
        schedule->setObjectName("storage" + name + "Schedule");
        schedule->setAccessibleName(prefix.first() == "health" ? tr("Drive check schedule") :
            prefix.first() == "footprint" ? tr("AI folder scan schedule") : tr("Folder scan schedule"));
        schedule->addItem(tr("Manual only"),"off");
        schedule->addItem(tr("Every 6 hours"),"6");
        schedule->addItem(tr("Every 24 hours"),"24");
        const auto hours = saved.value("everyHours");
        const auto value = hours.isDouble() ? QString::number(hours.toInt()) : QStringLiteral("off");
        schedule->setCurrentIndex(schedule->findData(value));
        controls->addWidget(schedule,1);
        auto *save = button(controls,tr("Save schedule"),"");
        save->setObjectName("storage" + name + "SaveSchedule");
        save->setEnabled(false);
        connect(schedule,&QComboBox::currentIndexChanged,save,[save,schedule,value]{
            save->setEnabled(schedule->currentIndex() >= 0 && schedule->currentData().toString() != value);
        });
        connect(save,&QPushButton::clicked,this,[this,footer,prefix,schedule]{
            const auto hours = schedule->currentData().toString();
            footer->window()->close();
            load(prefix + QStringList{"--every-hours",hours,"--apply"},tr("Updating schedule…"));
        });
    }

    void savedSchedule(QStringList &lines, const QJsonObject &report) const {
        if (!readOnly) return;
        const auto rule = report.value("schedule").toObject();
        const auto state = rule.value("state").toString();
        if (state == "manual") lines << tr("Schedule · Manual only");
        else if (state == "unavailable") lines << tr("Schedule · Unavailable");
        else if (state == "enabled") {
            const auto hours = rule.value("everyHours").toInt();
            if (hours != 6 && hours != 24) return;
            lines << tr("Schedule · Every %1 hours").arg(hours);
            if (rule.value("nextAt").isDouble())
                lines << tr("Next check due · %1").arg(displayDates.stamp(rule.value("nextAt")));
            if (rule.value("lastAttempt").isDouble())
                lines << tr("Last scheduled attempt · %1").arg(displayDates.stamp(rule.value("lastAttempt")));
        }
    }
    void recentScans(QStringList &lines, const QJsonObject &report) const {
        using namespace DiskWidgets;
        const auto history = report.value("history").toArray();
        if (history.size() < 2) return;
        lines << QString() << tr("Recent space on disk");
        for (int i=int(history.size())-1; i>=0 && i>=int(history.size())-7; --i) {
            const auto entry = history[i].toObject();
            const auto amount = entry.value("partial").toBool() ? tr("Incomplete") : bytes(entry.value("allocatedBytes"));
            lines << displayDates.stamp(entry.value("at")) + " · " + amount;
        }
    }
    void dataInfo() {
        using namespace DiskWidgets;
        const auto data = report.value("footprint").toObject();
        QStringList lines{tr("Measured allocation · %1").arg(bytes(data.value("allocatedBytes"))),
            tr("Total used at scan · %1").arg(bytes(data.value("usedBytes"))),
            tr("Logical size · %1").arg(bytes(data.value("logicalBytes"))),
            tr("AI folders since last complete scan · %1").arg(difference(data.value("growthBytes"))),
            tr("Last scan · %1").arg(displayDates.stamp(data.value("at")))};
        if (data.value("homeUsedChangeBytes").isDouble())
            lines << tr("Home volume over same scans · %1").arg(difference(data.value("homeUsedChangeBytes")));
        if (data.value("baselineAt").isDouble()) lines << tr("Previous scan · %1").arg(displayDates.stamp(data.value("baselineAt")));
        savedSchedule(lines,data);
        recentScans(lines,data);
        lines << QString();
        for (const auto &v : data.value("rows").toArray()) {
            const auto row = v.toObject();
            lines << tr("%1 · %2").arg(row.value("label").toString(),bytes(row.value("allocatedBytes")))
                  << tr("%1 · %2 · %3").arg(row.value("category").toString(),difference(row.value("growthBytes")),
                                             row.value("state").toString()) << QString();
        }
        lines << QString() << data.value("note").toString(tr("Scan supported AI data and caches on this computer. Development folders are tracked separately."));
        auto *footer = details(tr("AI tool folders on the home volume"),lines);
        if (readOnly) return;
        scheduleEditor(footer,data.value("schedule").toObject(),{"footprint","schedule"},"Footprint",
            tr("While AgentMeter runs, scheduled scans measure known AI folders without reading file contents."));
    }
    void deviceInfo() {
        using namespace DiskWidgets;
        const auto disk = report.value("devices").toObject();
        QStringList lines;
        if (!nativeState(disk).isEmpty()) lines << nativeState(disk);
        savedSchedule(lines,disk);
        for (const auto &v : disk.value("volumes").toArray()) {
            const auto item = v.toObject();
            lines << tr("%1 volume · %2 available").arg(item.value("role").toString(),bytes(item.value("availableBytes")));
        }
        const auto devices = disk.value("devices").toArray();
        bool imported = false;
        for (int i=0; i<devices.size(); ++i) {
            const auto item = devices[i].toObject();
            imported |= item.value("origin") == "imported";
            const auto prefix = drivePrefix(item,i,devices.size());
            lines << QString() << prefix + item.value("scope").toString() + " · " + condition(item)
                  << tr("Source · %1").arg(item.value("source").toString())
                  << tr("Last reading · %1").arg(displayDates.stamp(item.value("sampledAt")))
                  << tr("Lifetime host writes · %1").arg(deviceWrites(item))
                  << tr("Endurance used · %1").arg(endurance(item))
                  << tr("Available spare · %1").arg(percent(item.value("availableSparePct")))
                  << tr("Media errors · %1").arg(counter(item,"mediaErrors"));
            if (item.value("temperatureC").isDouble())
                lines << tr("Temperature · %1 °C").arg(number(item.value("temperatureC").toDouble()));
            const auto delta = item.value("change").toObject();
            if (delta.value("state") == "measured" || delta.value("state") == "historical") {
                if (delta.value("state") == "historical") {
                    lines << tr("Historical interval · current health unknown")
                          << tr("From %1 to %2").arg(displayDates.stamp(delta.value("previousAt")),displayDates.stamp(item.value("sampledAt")));
                } else lines << tr("Since %1 · %2").arg(displayDates.stamp(delta.value("previousAt")),duration(delta.value("seconds")));
                if (deviceWrites(delta) != "—") lines << tr("Drive writes · %1").arg(deviceWrites(delta));
                if (delta.value("percentUsedPoints").isDouble())
                    lines << (delta.value("percentUsedPoints").toInt() == 1 ? tr("Endurance change · 1 percentage point") :
                              tr("Endurance change · %1 percentage points").arg(number(delta.value("percentUsedPoints").toDouble())));
                const auto observed = delta.value("observed").toObject();
                if (!observed.isEmpty()) {
                    const bool transfers = observed.value("ioKind") == "transfer";
                    lines << QString() << tr("Whole machine during this interval")
                          << tr("Host writes · %1 · %2 coverage").arg(bytes(observed.value("hostWriteBytes")),
                                                                         percent(observed.value("coveragePct")))
                          << (transfers ? tr("AI transfers · %1 · %2 coverage") : tr("AI process writes · %1 · %2 coverage"))
                                  .arg(bytes(observed.value("aiWriteBytes")),percent(observed.value("observerCoveragePct")))
                          << tr("Direct · %1     Child · %2").arg(bytes(observed.value("directWriteBytes")),
                                                               bytes(observed.value("childWriteBytes")))
                          << tr("Whole-machine counters can span several drives. Wear cannot be assigned to AI.");
                    if (transfers) lines << tr("Transfers can include network activity.");
                    if (observed.value("partial").toBool()) lines << tr("Partial interval. Missing time is excluded.");
                }
            } else if (delta.value("state") == "baseline") lines << tr("Check this drive again to measure change.");
            else if (delta.value("state") == "unverified") lines << tr("The source could not identify this drive across checks.");
            else if (delta.value("state") == "counter-reset") lines << tr("A lifetime counter decreased. A new baseline is needed.");
            else if (delta.value("state") == "different-device") lines << tr("No earlier reading matches this device.");
            else if (delta.value("state") == "stale") lines << tr("Check again for a current reading.");
        }
        lines << QString() << disk.value("note").toString(tr("Device counters cannot attribute SSD wear to an application."));
        if (!readOnly) lines << QString() << tr("Import up to 16 local smartctl JSON files. The new set replaces the previous imported readings.");
        auto *footer = details(tr("Drive health"), lines);
        if (readOnly) return;
        scheduleEditor(footer,disk.value("schedule").toObject(),{"health","schedule"},"Health",
            tr("While AgentMeter runs, scheduled SMART checks read device counters and may wake a sleeping drive."));
        if (imported) {
            auto *clear = footer->addButton(tr("Forget imports…"),QDialogButtonBox::ActionRole);
            clear->setObjectName("storageClearHealth");
            connect(clear,&QPushButton::clicked,this,[this,footer]{
                footer->window()->close();
                auto *confirm = new QMessageBox(QMessageBox::Question,tr("Forget imported readings?"),
                    tr("This removes AgentMeter’s imported readings and their history. Original files and local device checks stay in place."),
                    QMessageBox::Cancel,this);
                confirm->setAttribute(Qt::WA_DeleteOnClose);
                auto *forget = confirm->addButton(tr("Forget imports"),QMessageBox::DestructiveRole);
                connect(confirm,&QMessageBox::buttonClicked,this,[this,forget](QAbstractButton *clicked){
                    if (clicked == forget) load({"health","--clear"},tr("Removing imported readings…"));
                });
                confirm->open();
            });
        }
        auto *choose = footer->addButton(tr("Import JSON…"),QDialogButtonBox::ActionRole);
        choose->setObjectName("storageImportHealth");
        connect(choose,&QPushButton::clicked,this,[this,footer] {
            footer->window()->close();
            auto *dialog = new QFileDialog(this,tr("Import smartctl reports"));
            dialog->setAttribute(Qt::WA_DeleteOnClose);
            dialog->setFileMode(QFileDialog::ExistingFiles);
            dialog->setNameFilter(tr("JSON reports (*.json)"));
            dialog->setLabelText(QFileDialog::Accept,tr("Replace imported readings"));
            connect(dialog,&QFileDialog::filesSelected,this,[this](const QStringList &paths) {
                if (paths.isEmpty()) return;
                if (paths.size() > 16) { status(tr("Select up to 16 smartctl JSON files."),true); return; }
                QStringList action{"health"};
                for (const auto &path : paths) action << "--import" << path;
                load(action,tr("Importing device readings…"));
            });
            dialog->open();
        });
    }
    void workingDirectoryEditor(QDialogButtonBox *footer, const QJsonObject &current) {
        auto *layout = qobject_cast<QVBoxLayout *>(footer->window()->layout());
        auto *settings = new QVBoxLayout;
        layout->insertLayout(layout->count()-1,settings);
        const auto id = current.value("id").toString();
        if (!current.value("workingDirectorySupported").toBool() ||
            !current.value("workingDirectoryEnabled").isBool() || QUuid(id).isNull()) {
            label(settings,tr("Working directory unavailable"),"muted","storageWorkFolderUnavailable");
            return;
        }
        const bool enabled = current.value("workingDirectoryEnabled").toBool();
        auto *controls = line(settings);
        label(controls, enabled ? tr("Working directory linked") : tr("Working directory matching off"), "title", "");
        controls->addStretch();
        auto *toggle = button(controls,enabled ? tr("Stop linking") : tr("Link working directory"),"storageWorkFolder");
        toggle->setAccessibleName(enabled ? tr("Stop linking this working directory") : tr("Link working directory"));
        label(settings,tr("Match the working directory of AI tools to this folder during sampling. Files can be written elsewhere."),"muted","");
        connect(toggle,&QPushButton::clicked,this,[this,footer,id,enabled] {
            footer->window()->close();
            load({"folders","context","--id",id,"--working-directory",enabled ? "off" : "on","--apply"},
                 tr("Updating working directory matching…"));
        });
    }
    void folderInfo() {
        using namespace DiskWidgets;
        const auto current = currentFolder();
        const auto id = current.value("id").toString();
        if (id.isEmpty()) return;
        QStringList lines{tr("Last scan · %1").arg(displayDates.stamp(current.value("lastScan"))),
            tr("Logical size · %1").arg(bytes(current.value("logicalBytes"))),
            tr("On disk · %1").arg(bytes(current.value("allocatedBytes"))),
            tr("On-disk change since prior scan · %1").arg(difference(current.value("allocatedGrowthBytes"))),
            tr("Logical change · %1").arg(difference(current.value("growthBytes"))),
            tr("On-disk change across period · %1").arg(difference(current.value("windowAllocatedGrowthBytes")))};
        if (current.value("partial").toBool() && current.value("observedAllocatedBytes").isDouble())
            lines << tr("Observed on disk · %1").arg(bytes(current.value("observedAllocatedBytes")));
        if (current.value("partial").toBool() && current.value("observedLogicalBytes").isDouble())
            lines << tr("Observed logical size · %1").arg(bytes(current.value("observedLogicalBytes")));
        if (current.value("files").isDouble()) lines << tr("Files · %1").arg(QLocale().toString(current.value("files").toInteger()));
        recentScans(lines,current);
        for (const auto &issue : current.value("issues").toArray()) lines << issue.toString();
        for (const auto &key : {QString("categories"),QString("largest")}) {
            const auto rows = current.value(key).toArray();
            if (!rows.isEmpty()) lines << QString() << (key == "categories" ? tr("Categories") : tr("Largest entries"));
            for (const auto &v : rows) {
                const auto row = v.toObject();
                const auto name = row.value("name").toString(tr("Other"));
                if (row.value("allocatedBytes").isDouble())
                    lines << tr("%1 · %2 on disk · %3").arg(name,bytes(row.value("allocatedBytes")),difference(row.value("allocatedGrowthBytes")));
                else if (row.value("observedAllocatedBytes").isDouble())
                    lines << tr("%1 · %2 observed · Partial scan").arg(name,bytes(row.value("observedAllocatedBytes")));
                else
                    lines << tr("%1 · %2 logical · %3").arg(name,bytes(row.value("logicalBytes")),difference(row.value("growthBytes")));
            }
        }
        lines << QString() << tr("Folder sizes change between scans, independently of application write activity.");
        if (current.value("nextScan").isDouble())
            lines << tr("Next scheduled scan · %1").arg(displayDates.stamp(current.value("nextScan")));
        auto *footer = details(current.value("alias").toString(tr("Folder details")),lines);
        if (readOnly) return;
        scheduleEditor(footer,current,{"folders","schedule","--id",id},{},
                       tr("Scheduled scans need the desktop collector or a watcher running fleet watch --history."));
        workingDirectoryEditor(footer,current);
        auto *stop = footer->addButton(tr("Stop tracking…"),QDialogButtonBox::ActionRole);
        connect(stop,&QPushButton::clicked,this,[this,id,footer]{
            footer->window()->close();
            auto *confirm = new QMessageBox(QMessageBox::Question,tr("Stop tracking this folder?"),
                tr("Only AgentMeter’s saved measurements will be removed. Your files stay in place."),
                QMessageBox::Cancel,this);
            confirm->setAttribute(Qt::WA_DeleteOnClose);
            auto *forget = confirm->addButton(tr("Stop tracking"),QMessageBox::AcceptRole);
            connect(confirm,&QMessageBox::buttonClicked,this,[this,id,forget](QAbstractButton *clicked) {
                if (clicked == forget) load({"folders","remove","--id",id,"--apply"},tr("Updating tracked folders…"));
            });
            confirm->open();
        });
    }
    void measurementInfo() {
        using namespace DiskWidgets;
        const auto summary = report.value("summary").toObject();
        QStringList lines{tr("Host reads · %1").arg(bytes(summary.value("hostReadBytes"))),
            tr("AI app reads · %1").arg(bytes(summary.value("aiReadBytes"))),
            tr("App coverage · %1").arg(duration(summary.value("observerSeconds")))};
        if (report.value("ioKind") == "storage") {
            lines << tr("Matched host writes · %1").arg(bytes(summary.value("matchedHostWriteBytes")))
                  << tr("Matched AI writes · %1").arg(bytes(summary.value("matchedAIWriteBytes")))
                  << tr("Unattributed difference · %1").arg(bytes(summary.value("otherWriteBytes")));
        }
        lines << QString() << report.value("diskSource").toString() << report.value("ioSource").toString();
        for (const auto &note : report.value("notes").toArray()) lines << note.toString();
        lines << tr("App counters do not measure physical SSD wear. Missing readings appear as a dash.");
        details(tr("Measurement details"), lines);
    }
    void budgetEditor() {
        using namespace DiskWidgets;
        const auto budget = report.value("budget").toObject();
        auto *dialog = new QDialog(this);
        dialog->setWindowTitle(tr("Weekly write alert"));
        dialog->setAttribute(Qt::WA_DeleteOnClose);
        auto *layout = new QVBoxLayout(dialog);
        label(layout,tr("The alert appears at 80% of the limit over the last seven days, independent of the selected period."),"muted","");
        label(layout,tr("Host writes · %1 over %2").arg(bytes(budget.value("hostBytes")),duration(budget.value("measuredSeconds"))),"title","");
        if (report.value("ioKind") == "storage")
            label(layout,tr("AI app writes · %1 over %2").arg(bytes(budget.value("aiBytes")),duration(budget.value("observerSeconds"))),"title","");
        if (budget.value("partial").toBool())
            label(layout,tr("Partial coverage. Missing time is excluded."),"muted","");
        auto *amount = new QDoubleSpinBox(dialog);
        amount->setObjectName("storageBudgetAmount");
        amount->setAccessibleName(tr("Weekly limit in terabytes"));
        amount->setDecimals(3);
        amount->setRange(0.001,100000);
        amount->setSuffix(tr(" TB per week"));
        amount->setValue(budget.value("weeklyBytes").toDouble(1e12) / 1e12);
        layout->addWidget(amount);
        auto *buttons = new QDialogButtonBox(QDialogButtonBox::Save | QDialogButtonBox::Cancel,dialog);
        auto *off = buttons->addButton(tr("Turn off"),QDialogButtonBox::ActionRole);
        off->setEnabled(budget.value("weeklyBytes").isDouble());
        connect(buttons,&QDialogButtonBox::rejected,dialog,&QDialog::reject);
        const auto set = [this,dialog](const QString &value) {
            dialog->accept();
            load({"budget","--weekly-tb",value,"--apply"},tr("Saving weekly alert…"));
        };
        connect(off,&QPushButton::clicked,this,[set]{ set("off"); });
        connect(buttons,&QDialogButtonBox::accepted,this,[set,amount]{ set(QString::number(amount->value(),'f',3)); });
        layout->addWidget(buttons);
        dialog->resize(405,155);
        dialog->open();
    }
};
