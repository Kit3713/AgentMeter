#include "live.h"
#include "insights.h"
int runQuery(int argc, char **argv);
#include <QtWidgets>
#include <QtConcurrent/QtConcurrentRun>
#include <QSqlDatabase>
#include <QSqlQuery>

namespace {
QString compact(qint64 n)
{
    const QStringList suffix{"","K","M","B","T"};
    double v = n;
    int i = 0;
    while (v >= 1000 && i < 4) { v /= 1000; ++i; }
    return QString::number(v,'f',!i ? 0 : v >= 100 ? 1 : 2) + suffix[i];
}

QIcon icon(int percent = -1)
{
    QPixmap px(64,64);
    px.fill(Qt::transparent);
    QPainter p(&px);
    p.setRenderHint(QPainter::Antialiasing);
    p.setBrush(QColor("#112934"));
    p.setPen(Qt::NoPen);
    p.drawRoundedRect(px.rect(),18,18);
    p.setPen(QPen(QColor("#59e3c5"),5,Qt::SolidLine,Qt::RoundCap,Qt::RoundJoin));
    if (percent < 0) {
        p.drawPolyline(QPolygon{{6,33},{16,33},{21,20},{30,48},{39,13},{46,33},{58,33}});
    } else {
        p.drawArc(QRect(5,5,54,54),90*16,-percent*360*16/100);
        p.setPen(Qt::white);
        QFont font;
        font.setBold(true);
        font.setPixelSize(percent < 100 ? 26 : 20);
        p.setFont(font);
        p.drawText(px.rect(),Qt::AlignCenter,QString::number(percent));
    }
    return QIcon(px);
}

const QStringList fields{"Tokens today","Excl. reads","Cache hit","Tokens / min","AI CPU","AI memory",
                         "AI reads / s","AI writes / s","AI processes","Output","Active minutes",
                         "Peak minute","Cache writes","Thinking","Records","Long input","Codex left","Claude left","AG Gemini left","AG Claude/GPT left","Busy agents","Recent agents"};
QString reading(int id, const Snapshot &s)
{
    const auto &m = s.all;
    auto value = [&](QString key, QString unit) {
        const auto n = s.impact[key];
        if (!n.isDouble()) return QString("—");
        if (unit == "%") return QString::number(n.toDouble(),'f',1) + unit;
        return compact(qRound64(n.toDouble())) + unit;
    };
    switch (id) {
    case 0: return compact(m.total());
    case 1: return compact(m.fresh+m.output);
    case 2: return m.fresh + m.cached ?
        QString::number(100.0*m.cached/(m.fresh+m.cached),'f',1)+"%" : "—";
    case 3: {
        qint64 tokens = 0;
        for (int i = 1; i <= 15; ++i) tokens += m.minutes.value(s.now/60-i).total();
        return s.now-QDateTime::fromSecsSinceEpoch(s.now).date().startOfDay().toSecsSinceEpoch() < 900 ?
               QString("—") : compact(tokens/15);
    }
    case 4: return value("cpuPct","%");
    case 5: return value("memoryBytes","B");
    case 6: return value("readBps","B");
    case 7: return value("writeBps","B");
    case 8: return value("directProcesses","");
    case 9: return compact(m.output);
    case 10: return QString::number(m.minutes.size());
    case 11: return compact(m.json()["peakMinute"].toInteger());
    case 12: return m.writesKnown ? compact(m.write)+(m.writesKnown<m.records ? "*" : "") : "—";
    case 13: return m.thinkingKnown ? compact(m.thinking)+(m.thinkingKnown<m.records ? "*" : "") : "—";
    case 14: return compact(m.records);
    case 15: return compact(m.longInput);
    case 20: return QString::number(s.busy.size());
    case 21: return QString::number(s.agents().size()-s.busy.size());
    default: {
        const auto limits = Limits::fresh(s.quotas,QDateTime::currentSecsSinceEpoch());
        double left = 101;
        int window = 0;
        for (int minutes : {300,10080}) {
            const auto v = limits.value(Limits::key(id-16,minutes))["remainingPct"].toDouble(101);
            if (v<left) { left = v; window = minutes; }
        }
        return !window ? QString("—") : QString::number(left,'f',1)+(window==300 ? "% 5h" : "% 7d");
    }
    }
}

class Bars : public QWidget {
    QList<qint64> values;
    qint64 start = 0;
    int step = 0, selected = -1;
    QString unit;
    QList<Bucket> buckets;
public:
    std::function<void(qint64,qint64)> inspect;
    void clear() { selected=-1; update(); }
    void mousePressEvent(QMouseEvent *e) override {
        if (!inspect || values.isEmpty()) return;
        const int i = qBound(0,int(e->position().x()*60/width()),59);
        selected = selected==i ? -1 : i;
        const auto t = start+i*step;
        inspect(selected<0 ? -1 : t,t+step);
        update();
    }
public:
    Bars() { setMinimumHeight(115); setMouseTracking(true); setAccessibleName("Usage timeline"); }
    void set(const Metrics &m, qint64 now, int interval, int metric, QString label, qint64 pinned, qint64 anchor)
    {
        step = interval;
        start = anchor>=0 ? anchor : (now/60/step - 59)*step;
        unit = label;
        selected = pinned>=start && pinned<start+60*step ? int((pinned-start)/step) : -1;
        buckets.fill(Bucket{},60);
        values.fill(0,60);
        for (auto [minute,n] : m.minutes.asKeyValueRange())
            if (minute >= start && minute < start+60*step && minute <= now/60) buckets[(minute-start)/step].combine(n);
        for (int i=0;i<60;++i) values[i] = buckets[i].metric(metric);
        update();
    }
    void mouseMoveEvent(QMouseEvent *event) override
    {
        if (values.isEmpty()) return;
        const int i = qBound(0,int(event->position().x()*60/width()),59);
        const auto time = QDateTime::fromSecsSinceEpoch((start+i*step)*60);
        QToolTip::showText(event->globalPosition().toPoint(),time.toString(step>30 ? "dd MMM hh:mm" : "hh:mm") + "   " +
                           unit + "   " + (values[i]<0 ? QString("—") : QLocale().toString(values[i])) +
                           QString("\nFresh %1 · Read %2 · Out %3\nRecords %4 · Writes reported %5 · Thinking reported %6")
                           .arg(buckets[i].fresh).arg(buckets[i].cached).arg(buckets[i].output)
                           .arg(buckets[i].records).arg(buckets[i].writesKnown).arg(buckets[i].thinkingKnown),this);
    }
    void paintEvent(QPaintEvent *) override
    {
        if (values.isEmpty()) return;
        QPainter p(this);
        const double w = width()/60.;
        const double peak = qMax<qint64>(1,*std::max_element(values.cbegin(),values.cend()));
        for (int j = 0; j < 4; ++j)
            p.fillRect(0,5+j*(height()-28)/3,width(),1,QColor("#2c3948"));
        for (int i = 0; i < 60; ++i) {
            if (i==selected) p.fillRect(QRectF(w*i,0,w,height()-23),QColor("#344e64"));
            const double h = (height()-28)*qMax<qint64>(0,values[i])/peak;
            if (unit=="Total" && values[i]>0) {
                double bottom = height()-23;
                auto segment = [&](qint64 n,QColor color) {
                    const double size = h*n/values[i];
                    bottom -= size;
                    p.fillRect(QRectF(w*i,bottom,w-2,size),color);
                };
                segment(buckets[i].fresh,QColor("#50cdb8"));
                segment(buckets[i].cached,QColor("#9e92fa"));
                segment(buckets[i].output,QColor("#f0b579"));
            } else {
                p.fillRect(QRectF(w*i,height()-23-h,w-2,h),i==59 ? QColor("#eab776") : QColor("#50cdb8"));
                if (values[i]<0 && buckets[i].records) p.fillRect(QRectF(w*i,height()-26,w-2,3),QColor("#eab776"));
            }
            if (i%15==0 || i==59) {
                p.setPen(QColor("#acbdcd"));
                p.drawText(i==59 ? width()-42 : int(i*w),height()-3,
                           QDateTime::fromSecsSinceEpoch((start+i*step)*60).toString(step>30 ? "dd MMM" : "hh:mm"));
            }
        }
    }
};

class Window : public QWidget {
    QSettings prefs;
    QTabBar *tabs = new QTabBar;
    Insights *insights = new Insights;
    QWidget *traffic = new QWidget;
    QComboBox *period = new QComboBox;
    QDateEdit *from = new QDateEdit(QDate::currentDate().addDays(-6));
    QDateEdit *through = new QDateEdit(QDate::currentDate());
    QPushButton *load = new QPushButton("Load range");
    QFutureWatcher<Snapshot> history;
    QFutureWatcher<QJsonObject> planWatcher;
    QJsonObject cliLimits;
    qint64 lastCheck = 0;
    Snapshot data, past;
    bool historic() const { return period->currentIndex()>0 && past.now!=0; }
    Snapshot &scopeData() { return historic() ? past : data; }
    void checkLimits() {
        const bool ag = prefs.value("checkAgy",false).toBool();
        const bool cx = prefs.value("checkCodex",false).toBool();
        if (testing || (!ag && !cx) || planWatcher.isRunning() || data.now-lastCheck<180) return;
        lastCheck = data.now;
        planWatcher.setFuture(QtConcurrent::run([ag,cx]{
            QJsonObject windows;
            if (cx) Limits::check(windows,false);
            if (ag) Limits::check(windows,true);
            return windows;
        }));
    }
    QLocalServer server;
    qint64 lastSummary = 0;
    QSystemTrayIcon tray{icon()};
    QMenu popup;
    QWidget panel;
    QVBoxLayout *tiles = new QVBoxLayout(&panel);
    QList<QLabel*> cards, widgets;
    QList<QAction*> lines;
    QLabel *status = new QLabel, *summary = new QLabel, *panelState = new QLabel;
    QTableWidget *table = new QTableWidget;
    QComboBox *group = new QComboBox, *range = new QComboBox;
    Bars *bars = new Bars;
    QComboBox *metric = new QComboBox;
    qint64 first = -1, end = -1;
    QLabel *selection = new QLabel, *legend = new QLabel;
    void resetSlice() { first = end = -1; bars->clear(); fill(); }
    QTimer timer;
    std::shared_ptr<Reader> reader = std::make_shared<Reader>();
    QFutureWatcher<Snapshot> watcher;
    bool testing;
    QString chosen;
    QMap<QString, Metrics> agents;
    QMap<QString, Metrics> &rows() {
        switch (group->currentIndex()) {
        case 1: return scopeData().models;
        case 2: return scopeData().sessions;
        case 3: return agents;
        default: return scopeData().providers;
        }
    }
    int slotId(QString key, int i) const {
        const QList<int> defaults{0,3,4,5};
        return qBound(-1,prefs.value(key+QString::number(i),defaults[i]).toInt(),int(fields.size())-1);
    }
    void reveal() { showNormal(); raise(); activateWindow(); }
    void scan() {
        if (watcher.isRunning()) return;
        const auto path = prefs.value("local").toString();
        watcher.setFuture(QtConcurrent::run([ptr=reader,path]{ return ptr->scan(QDir::homePath(),path); }));
    }
    void schedule() {
        const int seconds = data.partial ? 2 : !isVisible() && !panel.isVisible() ? 30 :
                            qBound(5,prefs.value("interval",15).toInt(),60);
        timer.start(seconds*1000);
    }
    void customize() {
        QDialog dialog(this);
        dialog.setWindowTitle("Customize AgentMeter");
        auto form = new QFormLayout(&dialog);
        QList<QComboBox*> picks;
        const QStringList areas{"widget","tray"};
        for (const auto &key : areas) {
            form->addRow(new QLabel(key=="tray" ? "TRAY  ·  menu and tooltip" : "WIDGET  ·  floating panel"));
            auto row = new QGridLayout;
            for (int i = 0; i < 4; ++i) {
                auto combo = new QComboBox;
                combo->addItem("Off");
                combo->addItems(fields);
                combo->setCurrentIndex(slotId(key,i)+1);
                row->addWidget(combo,i/2,i%2);
                picks.append(combo);
            }
            form->addRow(row);
        }
        auto checkCodex = new QCheckBox("Check Codex account limits");
        auto checkAgy = new QCheckBox("Check Antigravity limits");
        checkCodex->setChecked(prefs.value("checkCodex").toBool());
        checkAgy->setChecked(prefs.value("checkAgy").toBool());
        form->addRow(checkCodex,checkAgy);
        form->addRow(new QLabel("Optional checks contact signed-in CLIs every 3 minutes.\nFor Claude Code, use the --statusline command in the setup guide."));
        auto badge = new QComboBox;
        badge->addItems({"Pulse icon","AI CPU %","Cache hit %","Codex left","Claude left","AG Gemini left","AG Claude/GPT left"});
        badge->setCurrentIndex(prefs.value("badge",0).toInt());
        form->addRow("Tray icon",badge);
        auto interval = new QComboBox;
        for (int n : {5,15,30,60}) interval->addItem(QString::number(n)+" seconds",n);
        interval->setCurrentIndex(interval->findData(prefs.value("interval",15).toInt()));
        form->addRow("Refresh",interval);
        auto top = new QCheckBox("Keep widget above windows");
        top->setChecked(prefs.value("top",true).toBool());
        form->addRow(top);
        auto path = new QLineEdit(prefs.value("local").toString());
        path->setPlaceholderText("Optional local model JSONL folder");
        auto browse = new QPushButton("Browse…");
        connect(browse,&QPushButton::clicked,&dialog,[&]{
            QString p = QFileDialog::getExistingDirectory(&dialog,"Dedicated usage folder");
            if (!p.isEmpty()) path->setText(p);
        });
        form->addRow(path,browse);
        auto feeds = new QPushButton("Open API usage folders…");
        connect(feeds,&QPushButton::clicked,&dialog,[]{
            const auto path = QDir::homePath()+"/.agentmeter/feeds";
            if (QDir().mkpath(path)) QDesktopServices::openUrl(QUrl::fromLocalFile(path));
        });
        form->addRow(feeds);
        form->addRow(new QLabel("One folder per provider, with JSONL usage logs. Examples: DeepSeek and Qwen."));
        form->addRow(new QLabel("Default logs  ·  Claude Code, Codex, Grok and Antigravity\nChoose a dedicated folder for local AI usage logs only."));
        auto buttons = new QDialogButtonBox(QDialogButtonBox::Save|QDialogButtonBox::Cancel);
        form->addRow(buttons);
        connect(buttons,&QDialogButtonBox::accepted,&dialog,[&]{
            if (!path->text().isEmpty() && (!QFileInfo(path->text()).isAbsolute() || !QFileInfo(path->text()).isDir())) {
                QMessageBox::warning(&dialog,"Folder unavailable","Choose a local directory or clear the path.");
                return;
            }
            dialog.accept();
        });
        connect(buttons,&QDialogButtonBox::rejected,&dialog,&QDialog::reject);
        if (dialog.exec()!=QDialog::Accepted) return;
        for (int i = 0; i < picks.size(); ++i)
            prefs.setValue(areas[i/4]+QString::number(i%4),picks[i]->currentIndex()-1);
        prefs.setValue("checkCodex",checkCodex->isChecked());
        prefs.setValue("checkAgy",checkAgy->isChecked());
        lastCheck = 0;
        cliLimits = {};
        checkLimits();
        prefs.setValue("badge",badge->currentIndex());
        prefs.setValue("interval",interval->currentData());
        prefs.setValue("top",top->isChecked());
        bool visible = panel.isVisible();
        panel.setWindowFlag(Qt::WindowStaysOnTopHint,top->isChecked());
        if (visible) panel.show();
        if (path->text()!=prefs.value("local").toString()) {
            prefs.setValue("local",path->text());
            watcher.waitForFinished();
            reader = std::make_shared<Reader>();
            data = {};
            scan();
        }
        display(data);
    }
    void plot() {
        auto &groups = rows();
        auto it = groups.constFind(chosen);
        const auto &m = it==groups.cend() ? scopeData().all : it.value();
        const auto endAt = historic() ? qMin(past.now,through->date().addDays(1).startOfDay().toSecsSinceEpoch()-1) : data.now;
        const auto rangeStart = period->currentIndex()==4 && !past.all.minutes.isEmpty() ?
             past.all.minutes.firstKey()*60 : from->date().startOfDay().toSecsSinceEpoch();
        const auto step = historic() ? qMax(1,int((endAt-rangeStart)/3600)+1) :
                          range->currentIndex()==0 ? 1 : range->currentIndex()==1 ? 5 : 30;
        legend->setText(metric->currentIndex()==0
            ? "<span style='color:#50cdb8'>● Fresh input</span>　<span style='color:#9e92fa'>● Cache reads</span>　<span style='color:#f0b579'>● Output</span>　 ·　Hover for precise values"
            : "Clock intervals today    ·    Amber marks the current interval or missing data    ·    Hover for details");
        bars->set(m,endAt,step,metric->currentIndex(),metric->currentText(),first,historic() ? rangeStart/60 : -1);
        summary->setText((it==groups.cend() ? "All sources" : chosen) + "    ·    " +
            QLocale().toString(m.total()) + (historic() ? " in range    ·    " : " today    ·    ") + QString::number(m.minutes.size()) +
            " active min    ·    " + compact(m.json()["peakMinute"].toInteger()) + " peak/min");
    }
    void fill() {
        auto &groups = rows();
        QSignalBlocker block(table);
        table->setSortingEnabled(false);
        table->clearSelection();
        const auto scope = first<0 ? scopeData().all : scopeData().all.slice(first,end);
        selection->setText(first<0 ? (historic() ? QString("Range  ·  %1 records  ·  %2 read errors").arg(scope.records).arg(past.unreadable) : QString("Today  ·  select a bar or row")) :
                           QDateTime::fromSecsSinceEpoch(first*60).toString(historic() ? "dd MMM hh:mm" : "hh:mm")+"   ·   "+
                           QLocale().toString(scope.total())+" tokens   ·   "+QString::number(scope.records)+" records");
        table->setRowCount(int(groups.size()));
        const bool liveSession = !historic() && group->currentIndex()>=2;
        for (int j=table->columnCount()-4;j<table->columnCount();++j) table->setColumnHidden(j,!liveSession);
        int r = 0;
        for (auto [name,source] : groups.asKeyValueRange()) {
            const auto m = first < 0 ? source : source.slice(first,end);
            if (first>=0 && !m.records) continue;
            auto title = new QTableWidgetItem(name);
            title->setData(Qt::UserRole,name);
            if (!historic() && group->currentIndex()>=2) {
                const auto busy = data.busy.contains(name);
                const auto t = busy ? data.busy.value(name) : data.lastSeen.value(name);
                auto state = busy ? "Busy" : t>=data.now-120 ? "Recent" : "Quiet";
                auto detail = QString("%1 · %2s · %3 · %4").arg(state).arg(qMax<qint64>(0,data.now-t))
                    .arg(data.sessionModels.value(name,"—"),name);
                title->setText(detail);
                title->setForeground(QColor(busy ? "#62ddbd" : "#abc5dd"));
            }
            title->setToolTip(title->text());
            table->setItem(r,0,title);
            int c = 1;
            auto cell = [&](qint64 n, qint64 known = -1) {
                auto item = new QTableWidgetItem;
                item->setTextAlignment(Qt::AlignRight|Qt::AlignVCenter);
                if (known==0 || n<0) item->setText("—");
                else item->setData(Qt::DisplayRole,n);
                if (known>=0) {
                    item->setToolTip(QString("%1 of %2 records report this field").arg(known).arg(m.records));
                    if (known<m.records) item->setForeground(QColor("#f4be76"));
                }
                table->setItem(r,c++,item);
            };
            cell(m.total()); cell(m.fresh); cell(m.cached); cell(m.output); cell(m.fresh+m.output);
            cell(m.records); cell(m.write,m.writesKnown); cell(m.thinking,m.thinkingKnown);
            cell(m.minutes.size()); cell(m.json()["peakMinute"].toInteger()); cell(m.peak); cell(m.longInput);
            cell(m.metric(11)); cell(m.metric(10));
            for (int k=0;k<detailNames().size();++k) cell(m.metric(k+12),m.samples.value(detailNames()[k]));
            if (liveSession) {
                const auto stop = data.now/60+1;
                const auto recent = source.slice(stop-15,stop), prior = source.slice(stop-30,stop-15);
                cell(recent.fresh+recent.output); cell(recent.output); cell(recent.records);
                auto delta = new QTableWidgetItem;
                delta->setData(Qt::DisplayRole,recent.fresh+recent.output-prior.fresh-prior.output);
                delta->setTextAlignment(Qt::AlignRight|Qt::AlignVCenter);
                table->setItem(r,c,delta);
            }
            ++r;
        }
        table->setRowCount(r);
        table->setSortingEnabled(true);
        if (period->currentIndex() && !historic())
            selection->setText(history.isRunning() ? "Reading history…   ·   Today shown" : "Today shown   ·   Load range to apply dates");
        if (!groups.contains(chosen)) chosen.clear();
        for (int i=0;i<table->rowCount();++i)
            if (table->item(i,0)->data(Qt::UserRole).toString()==chosen) table->selectRow(i);
        plot();
    }
    void toggleWidget() {
        panel.setVisible(!panel.isVisible());
        prefs.setValue("shown",panel.isVisible());
    }
    void closeEvent(QCloseEvent *e) override {
        if (!testing && tray.isVisible() && QSystemTrayIcon::isSystemTrayAvailable()) {
            e->ignore();
            hide();
        } else {
            e->accept();
            qApp->quit();
        }
    }
public:
    explicit Window(bool test=false) : testing(test) {
        setWindowTitle("AgentMeter  ·  Task Manager for AI");
        setWindowIcon(icon());
        auto layout = new QVBoxLayout(this);
        layout->setContentsMargins(24,22,24,20);
        layout->setSpacing(14);
        auto head = new QHBoxLayout;
        auto logo = new QLabel;
        logo->setPixmap(icon().pixmap(36,36));
        head->addWidget(logo);
        head->addWidget(new QLabel("<span style='font-size:21px'><b>AgentMeter</b></span>"));
        head->addSpacing(10);
        head->addWidget(status,1);
        auto settings = new QPushButton("Customize…"), widget = new QPushButton("Desktop widget");
        head->addWidget(widget); head->addWidget(settings);
        connect(widget,&QPushButton::clicked,this,&Window::toggleWidget);
        connect(settings,&QPushButton::clicked,this,&Window::customize);
        layout->addLayout(head);
        auto strip = new QHBoxLayout;
        for (int i=0;i<4;++i) {
            auto label = new QLabel;
            label->setObjectName("tile");
            strip->addWidget(label,1);
            cards.append(label);
        }
        layout->addLayout(strip);
        for (QString page : {"Agents","Performance","Disk I/O","Local AI","Diagnostics","History","Quotas"}) tabs->addTab(page);
        tabs->setExpanding(true);
        layout->addWidget(tabs);
        layout->addWidget(insights,1);
        layout->addWidget(traffic,1);
        auto body = new QVBoxLayout(traffic);
        body->setContentsMargins(0,0,0,0);
        auto dates = new QHBoxLayout;
        period->addItems({"Today","7 days","Month","30 days","All time","Custom"});
        dates->addWidget(period);
        for (auto *date : {from,through}) {
            date->setCalendarPopup(true);
            date->setDisplayFormat("yyyy-MM-dd");
            date->setMaximumDate(QDate::currentDate());
            dates->addWidget(date);
        }
        dates->addWidget(load);
        dates->addStretch();
        body->addLayout(dates);
        auto chartHead = new QHBoxLayout;
        summary->setTextFormat(Qt::PlainText);
        summary->setMinimumWidth(120);
        summary->setSizePolicy(QSizePolicy::Ignored,QSizePolicy::Preferred);
        chartHead->addWidget(summary,1);
        metric->addItems({"Total","Fresh input","Cache reads","Output","Excl. reads","Records","Writes","Thinking","Max excl.","Long input","Cache hit %","Avg output"});
        metric->addItems({"5m cache writes","1h cache writes","Web searches","Web fetches","Mean turn (ms)","Mean first token (ms)",
                          "Mean load (ms)","Mean decode (ms)","Mean prefill (ms)","Mean total (ms)"});
        chartHead->addWidget(metric);
        range->addItems({"Last hour  ·  1 min","Last 5 hours  ·  5 min","Today  ·  30 min"});
        chartHead->addWidget(range);
        body->addLayout(chartHead);
        body->addWidget(legend);
        body->addWidget(bars);
        auto controls = new QHBoxLayout;
        group->addItems({"Providers","Models","Sessions","Busy / recent"});
        controls->addWidget(group);
        controls->addWidget(selection);
        bars->inspect = [this](qint64 lo,qint64 hi){first=lo; end=hi; chosen.clear(); fill();};
        controls->addStretch();
        auto clear = new QPushButton("Clear filters");
        controls->addWidget(clear);
        body->addLayout(controls);
        body->addWidget(table,1);
        table->verticalHeader()->hide();
        table->verticalHeader()->setDefaultSectionSize(37);
        table->setEditTriggers(QAbstractItemView::NoEditTriggers);
        table->setSelectionMode(QAbstractItemView::SingleSelection);
        table->setSelectionBehavior(QAbstractItemView::SelectRows);
        table->setShowGrid(false);
        table->setAlternatingRowColors(true);
        table->setColumnCount(19+int(detailNames().size()));
        table->setHorizontalHeaderLabels(QStringList{"Source","Total","Fresh input","Cache reads","Output","Excl. reads",
            "Records","Writes","Thinking","Active min","Peak / min","Max excl.","Long input","Avg output","Cache hit %"}+detailNames()+QStringList{"15m excl.","15m output","15m records","Δ 15m excl."});
        table->setColumnWidth(0,205);
        table->setHorizontalScrollMode(QAbstractItemView::ScrollPerPixel);
        table->horizontalHeader()->setDefaultSectionSize(112);
        table->horizontalHeader()->setSectionsMovable(true);
        table->sortByColumn(1,Qt::DescendingOrder);
        for (int j=0;j<4;++j) table->horizontalHeader()->moveSection(table->columnCount()-1,1);
        auto note = new QLabel("Amber or * means partial reporting. Hover for coverage.  —  Unavailable.   "
                               "CPU and I/O include direct AI processes only. I/O is not SSD wear.");
        note->setWordWrap(true);
        note->setStyleSheet("color:#a6b9ca");
        body->addWidget(note);
        connect(table,&QTableWidget::itemSelectionChanged,this,[this]{
            int i = table->currentRow();
            if (i >= 0 && table->item(i,0)) chosen = table->item(i,0)->data(Qt::UserRole).toString();
            plot();
        });
        connect(clear,&QPushButton::clicked,this,[this]{ table->clearSelection(); chosen.clear(); resetSlice(); });
        connect(group,&QComboBox::currentIndexChanged,this,[this]{
            chosen.clear();
            table->clearSelection();
            table->setColumnWidth(0,group->currentIndex()>=2 ? 365 : 215);
            fill();
        });
        connect(range,&QComboBox::currentIndexChanged,this,[this]{ resetSlice(); });
        connect(metric,&QComboBox::currentIndexChanged,this,[this]{ plot(); });
        connect(tabs,&QTabBar::currentChanged,this,[this](int page) {
            const bool usage = page==0 || page==5;
            traffic->setVisible(usage);
            insights->setVisible(!usage);
            insights->showPage(QList<int>{0,1,2,3,5,0,4}[page]);
            if (usage) {
                period->setCurrentIndex(0);
                period->setVisible(page==5);
                group->setCurrentIndex(page==0 ? 3 : 0);
                resetSlice();
            }
        });
        connect(period,&QComboBox::currentIndexChanged,this,[this](int index){
            const auto today = QDate::currentDate();
            const auto start = index==1 ? today.addDays(-6) : index==2 ? QDate(today.year(),today.month(),1) :
                index==3 ? today.addDays(-29) : index==4 ? QDate(1970,1,1) : today;
            for (auto *date : {from,through}) {
                date->setVisible(index>0);
                date->setEnabled(index==5);
            }
            from->setDate(start);
            through->setDate(today);
            load->setVisible(index>0);
            range->setVisible(!index);
            past = {};
            if (index>0 && group->currentIndex()==3) group->setCurrentIndex(0);
            if (index>0) {
                group->removeItem(3);
                selection->setText("Choose Load range to read historical logs");
            } else if (group->count()==3) group->addItem("Busy / recent");
            resetSlice();
        });
        for (auto *date : {from,through}) connect(date,&QDateEdit::dateChanged,this,[this]{
            past = {};
            resetSlice();
        });
        connect(load,&QPushButton::clicked,this,[this]{
            if (history.isRunning() || through->date()<from->date()) {
                selection->setText("Check dates or wait for the current scan.");
                return;
            }
            chosen.clear();
            const auto start = from->date(), stop = through->date();
            auto path = prefs.value("local").toString();
            load->setEnabled(false);
            load->setText("Reading…");
            period->setEnabled(false);
            from->setEnabled(false);
            through->setEnabled(false);
            history.setFuture(QtConcurrent::run([start,stop,path]{
                return Reader(start,stop).scan(QDir::homePath(),path,true);
            }));
        });
        connect(&history,&QFutureWatcher<Snapshot>::finished,this,[this]{
            if (period->currentIndex()) past = history.result();
            load->setText("Load range");
            load->setEnabled(true);
            period->setEnabled(true);
            from->setEnabled(period->currentIndex()==5);
            through->setEnabled(period->currentIndex()==5);
            resetSlice();
        });
        connect(&planWatcher,&QFutureWatcher<QJsonObject>::finished,this,[this]{
            const auto incoming = planWatcher.result();
            for (const auto &key : incoming.keys()) cliLimits[key] = incoming[key];
            display(data);
        });
        tabs->setCurrentIndex(5);
        from->hide(); through->hide(); load->hide();
        resize(1170,820);
        panel.setWindowTitle("AgentMeter  ·  Today");
        panel.setWindowIcon(icon());
        panel.setWindowFlag(Qt::WindowStaysOnTopHint,prefs.value("top",true).toBool());
        panel.setMinimumWidth(250);
        tiles->addWidget(panelState);
        tiles->setSizeConstraint(QLayout::SetFixedSize);
        popup.addAction("Open AgentMeter",this,&Window::reveal);
        popup.addSeparator();
        for (int i=0;i<4;++i) {
            auto label = new QLabel;
            label->setMinimumWidth(238);
            label->setObjectName("tile");
            tiles->addWidget(label);
            widgets.append(label);
            auto line = popup.addAction("…");
            line->setEnabled(false);
            lines.append(line);
        }
        auto open = new QPushButton("Open dashboard");
        connect(open,&QPushButton::clicked,this,&Window::reveal);
        tiles->addWidget(open);
        popup.addSeparator();
        popup.addAction("Show / hide widget",this,&Window::toggleWidget);
        popup.addAction("Customize…",this,&Window::customize);
        popup.addAction("Quit",qApp,&QApplication::quit);
        connect(&tray,&QSystemTrayIcon::activated,this,[this](auto reason){
            if (reason==QSystemTrayIcon::Trigger || reason==QSystemTrayIcon::DoubleClick) reveal();
        });
        if (testing) return;
        if (!serve(server,data)) status->setToolTip("Another dashboard owns the CLI connection or local IPC is unavailable.");
        tray.setContextMenu(&popup);
        tray.show();
        connect(qApp,&QCoreApplication::aboutToQuit,this,[this]{
            prefs.setValue("geometry",saveGeometry());
            prefs.setValue("widgetGeometry",panel.saveGeometry());
            prefs.setValue("shown",panel.isVisible());
            prefs.setValue("columns",table->horizontalHeader()->saveState());
            watcher.waitForFinished();
        });
        restoreGeometry(prefs.value("geometry").toByteArray());
        panel.restoreGeometry(prefs.value("widgetGeometry").toByteArray());
        table->horizontalHeader()->restoreState(prefs.value("columns").toByteArray());
        if (prefs.value("shown",false).toBool()) panel.show();
        timer.setSingleShot(true);
        connect(&timer,&QTimer::timeout,this,&Window::scan);
        connect(&watcher,&QFutureWatcher<Snapshot>::finished,this,[this]{display(watcher.result()); schedule();});
        status->setText("Reading local logs…");
        scan();
    }
    void display(const Snapshot &snapshot) {
        data = snapshot;
        const auto windows = Limits::fresh(cliLimits,data.now);
        for (const auto &k : windows.keys()) {
            const auto w = windows[k];
            if ((w["provider"]=="Codex" ? prefs.value("checkCodex") : prefs.value("checkAgy")).toBool() &&
                w["observed"].toInteger()>data.quotas.value(k)["observed"].toInteger()) data.quotas[k] = w;
        }
        data.quotas = Limits::fresh(data.quotas,data.now);
        checkLimits();
        insights->reading(data);
        agents = data.agents();
        if (!testing && !server.isListening() && data.now && !data.partial &&
            (data.now-lastSummary>=30 || data.now<lastSummary)) {
            lastSummary = data.now;
            if (!saveSummary(data)) status->setToolTip("Local CLI snapshot unavailable. Use --scan.");
        }
        auto state = !data.now ? QString("Starting…") : data.partial ? QString("Indexing…") :
                     data.unreadable ? QString("Partial · %1 read errors").arg(data.unreadable) :
                     QDateTime::fromSecsSinceEpoch(data.now).toString("hh:mm:ss");
        const auto description = data.files ? QString("%1 local files").arg(data.files) : QString("No logs today · see Customize");
        status->setText(state + "    " + description);
        panelState->setText("AgentMeter   /   " + state);
        QStringList tooltip{"AgentMeter  ·  "+state};
        for (int i=0;i<4;++i) {
            int k = slotId("widget",i);
            const QString html = k<0 ? "" : fields[k] +
                "<br><span style='color:#5fe1ca;font-size:22px'><b>"+reading(k,data)+"</b></span>";
            widgets[i]->setText(html);
            widgets[i]->setVisible(k>=0);
            cards[i]->setText(html);
            cards[i]->setVisible(k>=0);
            k = slotId("tray",i);
            lines[i]->setVisible(k>=0);
            if (k>=0) {
                const auto text = fields[k]+"    "+reading(k,data);
                lines[i]->setText(text);
                tooltip << text;
            }
        }
        tray.setToolTip(tooltip.join("\n"));
        const auto badge = prefs.value("badge",0).toInt();
        const auto percent = badge==1 ? data.impact["cpuPct"].toDouble(-1) :
                             badge==2 ? data.all.json()["cachePct"].toDouble(-1) : -1;
        int value = qRound(percent);
        if (badge>=3 && badge<=6) {
            const auto left = reading(badge+13,data);
            value = left.contains('%') ? qRound(left.section('%',0,0).toDouble()) : -1;
        }
        tray.setIcon(icon(value));

        const auto impact = data.impact;
        noteCoverage(impact);
        fill();
    }
    void noteCoverage(const QJsonObject &v) {
        const auto info = QString("Direct processes: %1. Measured CPU %2, memory %3, reads %4, writes %5.")
            .arg(v["directProcesses"].toInt()).arg(v["cpuSamples"].toInt()).arg(v["memorySamples"].toInt())
            .arg(v["readSamples"].toInt()).arg(v["writeSamples"].toInt());
        for (int i=0;i<4;++i) {
            const auto k = slotId("widget",i);
            const auto tip = k==3 ? "Previous 15 complete minutes of today" : k>=4 && k<=8 ? info : "";
            widgets[i]->setToolTip(tip);
            cards[i]->setToolTip(tip);
        }
    }
    bool exercise(const Snapshot &s) {
        display(s);
        show();
        for (const int index : {0,1,2,3,4,6,5}) {
            tabs->setCurrentIndex(index);
            qApp->processEvents();
        }
        panel.show();
        qApp->processEvents();
        if (table->rowCount()!=s.providers.size()) return false;
        table->selectRow(0);
        if (chosen.isEmpty()) return false;
        group->setCurrentIndex(1);
        range->setCurrentIndex(1);
        if (table->rowCount()!=s.models.size()) return false;
        group->setCurrentIndex(3);
        if (table->rowCount()!=s.agents().size()) return false;
        group->setCurrentIndex(0);
        metric->setCurrentIndex(3);
        bars->inspect(s.now/60,s.now/60+1);
        if (table->rowCount()!=s.providers.size()) return false;
        resetSlice();
        metric->setCurrentIndex(0);
        prefs.setValue("tray0",9);
        prefs.setValue("widget3",-1);
        display(s);
        if (qEnvironmentVariableIsSet("AGENTMETER_TEST_RENDER"))
            grab().save(qEnvironmentVariable("AGENTMETER_TEST_RENDER"));
        return lines[0]->text().startsWith("Output") && widgets[3]->isHidden() && !grab().isNull();
    }
};

int selfTest()
{
    QTemporaryDir dir;
    if (!dir.isValid()) return 1;
    QSettings::setDefaultFormat(QSettings::IniFormat);
    QSettings::setPath(QSettings::IniFormat,QSettings::UserScope,dir.path());
    auto write = [&](QString name,QByteArray data) {
        QFile f(dir.filePath(name));
        return QDir().mkpath(QFileInfo(f).absolutePath()) && f.open(QIODevice::Append) && f.write(data)==data.size();
    };
    const auto ts = QDateTime::currentDateTimeUtc().toString(Qt::ISODate).toUtf8();
    QByteArray head = "{\"timestamp\":\""+ts+"\",";
    auto cc = head + R"("type":"assistant","message":{"id":"m","model":"opus","usage":{"input_tokens":1,"cache_creation_input_tokens":2,"cache_read_input_tokens":100,"output_tokens":5}}})" + "\n";
    auto cx = head + R"("type":"token_usage_record","payload":{"model":"gpt","turn_id":"t","response_id":"r","usage":{"input_tokens":20,"cached_input_tokens":10,"output_tokens":4,"reasoning_output_tokens":2}}})";
    if (!write(".claude/projects/a.jsonl",cc+cc) || !write(".codex/sessions/a.jsonl",cx)
        || !write("local/a.jsonl",head+R"("id":"l","model":"small","done":true,"prompt_eval_count":6,"eval_count":7})"+"\n")) return 2;
    Reader r;
    auto scan = [&]{return r.scan(dir.path(),dir.filePath("local"));};
    if (scan().all.total()!=121 || !write(".codex/sessions/a.jsonl","\n")) return 3;
    auto s = scan();
    if (s.all.total()!=145 || scan().all.records!=3 || s.all.cached!=110 || s.all.thinking!=2
        || s.all.thinkingKnown!=1 || s.all.write!=2 || s.all.minutes.size()!=1) return 4;
    const auto extra = head + R"("id":"deep","model":"deepseek","usage":{"prompt_tokens":20,"prompt_cache_hit_tokens":15,"completion_tokens":5}})" + "\n";
    if (!write(".agentmeter/feeds/DeepSeek/usage.jsonl",extra+extra)) return 8;
    const auto grok = QByteArray("{\"timestamp\":")+QByteArray::number(s.now)+R"(,"params":{"update":{"sessionUpdate":"turn_completed","usage":{"inputTokens":5,"outputTokens":4}}}})"+"\n";
    if (!write(".grok/sessions/test/updates.jsonl",grok)) return 9;
    if (!write(".codex/sessions/a.jsonl",head+R"("type":"event_msg","payload":{"type":"task_started"}})"+"\n")) return 10;
    s = scan();
    if (s.all.total()!=179 || s.busy.size()!=1 || s.models.size()!=5 || s.all.cached!=125) return 11;
    if (!write(".codex/sessions/a.jsonl",head+R"("type":"event_msg","payload":{"type":"task_complete","turn_id":"t","duration_ms":550}})"+"\n")) return 12;
    s = scan();
    if (!s.busy.isEmpty() || s.all.metric(16)!=550) return 13;
    Processes a{{1,{"codex",11,0,120,90,3}}}, b{{1,{"codex",11,14,135,100,15}}};
    auto impact = rates(a,b,2,16);
    if (impact["cpuPct"].toDouble()!=43.75 || impact["writeBps"].toDouble()!=6) return 5;
    b[1].born = 12;
    if (!rates(a,b,2,16)["cpuPct"].isNull()) return 6;
    s.impact = impact;
    const auto now = s.now;
    QJsonObject limits;
    Limits::observe(limits,1,10080,20,now+9000,now,"test","Ultra");
    Limits::observe(limits,2,10080,25,now+9000,now,"test","Ultra");
    const auto feed = QJsonObject{{"primary",QJsonObject{{"windowDurationMins",10080},{"usedPercent",23},{"resetsAt",now+9000}}},
        {"secondary",QJsonValue::Null},{"planType","promax"}};
    Limits::codex(limits,feed,now,true);
    const auto valid = Limits::fresh(limits,now);
    if (!valid["1/300"]["uncapped"].toBool() || valid["0/300"]["plan"]!="Pro Max" || valid.contains("2/300")) return 18;
    if (!Limits::fresh(limits,now+1800).isEmpty()) return 19;
    Limits::observe(limits,1,300,82,now+3600,now,"test");
    s.quotas = Limits::fresh(limits,now);
    if (reading(17,s)!="18.0% 5h") return 20;
    const auto prev = QDate::currentDate().addDays(-1);
    const auto prior = prev.startOfDay().toUTC().toString(Qt::ISODate).toUtf8();
    auto old = cc;
    old.replace(ts,prior).replace("\"m\"","\"older\"");
    if (!write(".claude/projects/a.jsonl",old)) return 21;
    const auto archive = Reader(prev,prev).scan(dir.path(),dir.filePath("local"),true);
    if (archive.all.total()!=108 || archive.models.size()!=1) return 22;
    const auto fallback = dir.filePath("test-summary.json");
    if (!saveSummary(s,fallback)) return 16;
    const auto cache = readSummary("models","deepseek",fallback);
    if (cache.contains("sessions") || cache["models"].toObject().size()!=1 ||
        cache["models"]["API / DeepSeek · deepseek"]["total"].toInt()!=25) return 17;
    Window w(true);
    if (!w.exercise(s)) return 7;
    qInfo("PASS: snapshot query, model selection, provider details, incremental reads, deduplication, partial lines, CPU normalization, PID reuse, widgets and filters");
    return 0;
}

int ipcTest()
{
    Snapshot s;
    s.now = QDateTime::currentSecsSinceEpoch();
    s.models["API / DeepSeek · deepseek"].add({s.now,"DeepSeek","deepseek","test",5,15,5});
    QLocalServer server;
    const auto socketName = "am-test-"+QUuid::createUuid().toString(QUuid::WithoutBraces).left(12);
    if (!serve(server,s,socketName)) {
        qWarning() << "Local socket unavailable" << server.errorString();
        return 14;
    }
    auto request = QtConcurrent::run([socketName]{ return liveQuery("models","deepseek",15,socketName); });
    while (!request.isFinished()) {
        QCoreApplication::processEvents(QEventLoop::AllEvents,20);
        QThread::msleep(1);
    }
    const auto report = request.result();
    if (!report["liveDashboard"].toBool() || report["models"].toObject().size()!=1 ||
        report["models"]["API / DeepSeek · deepseek"]["total"].toInt()!=25) return 15;
    qInfo("PASS: live dashboard query");
    return 0;
}
} // namespace

int main(int argc, char **argv)
{
    QCoreApplication::setOrganizationName("AgentMeter");
    QCoreApplication::setApplicationName("AgentMeterDesktop");
    if (argc>1 && QByteArray(argv[1])=="--ipc-test") {
        QCoreApplication app(argc,argv);
        return ipcTest();
    }
    if (argc>1 && QByteArray(argv[1])!="--self-test") {
        return runQuery(argc,argv);
    }
    QApplication app(argc,argv);
    app.setStyle("Fusion");
    app.setStyleSheet(R"(
        QWidget { background:#121923; color:#e1eaf2; font-size:13px; }
        QLabel { background:transparent; }
        QLabel#tile { background:#1e2937; border:1px solid #314054; border-radius:10px; padding:13px; color:#bccbdc; }
        QPushButton,QComboBox,QLineEdit { padding:7px 11px; background:#243344; border:1px solid #364961; border-radius:6px; }
        QPushButton:hover, QComboBox:hover { border-color:#5fe1ca; }
        QHeaderView::section { background:#223044; padding:8px; border:0; color:#c7d6e5; }
        QTableWidget { alternate-background-color:#1b2634; background:#18212e; border:0; selection-background-color:#27554f; }
        QTabBar::tab { background:#1b2634; color:#b4c9d9; padding:11px 15px; border-bottom:2px solid #233140; }
        QTabBar::tab:selected { background:#203938; color:#60e4c7; border-bottom:2px solid #60e4c7; }
        QScrollBar:horizontal { height:10px; background:#121923; }
        QScrollBar:vertical { width:10px; background:#121923; }
        QScrollBar::handle { background:#486073; border-radius:4px; min-height:22px; min-width:22px; }
        QScrollBar::add-line,QScrollBar::sub-line { width:0; height:0; }
        QMenu::item { padding:6px 15px; }
        QMenu::item:selected { background:#27554f; }
        QToolTip { background:#223044; color:white; }
    )");
    if (app.arguments().contains("--self-test")) return selfTest();
    Window window;
    window.show();
    return app.exec();
}
