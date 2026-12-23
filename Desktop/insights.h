#pragma once
#include "limits.h"
#include <QSqlDatabase>
#include <QtWidgets>

class ResourceTrend : public QWidget {
    QList<QPair<qint64,double>> samples;
    QString unit, caption;
public:
    ResourceTrend() { setMinimumHeight(130); setMouseTracking(true); }
    void set(QList<QPair<qint64,double>> points,QString suffix,QString title="Latest 60 samples") {
        caption=title;
        samples = points;
        unit = suffix;
        update();
    }
    void mouseMoveEvent(QMouseEvent *e) override {
        if (samples.isEmpty()) return;
        const auto i = qBound(0,int(e->position().x()*samples.size()/width()),int(samples.size())-1);
        const auto point = samples[i];
        QToolTip::showText(e->globalPosition().toPoint(),QDateTime::fromSecsSinceEpoch(point.first).toString("hh:mm:ss")+
            "   "+(point.second<0 ? "—" : QString::number(point.second,'f',2)+unit),this);
    }
    void paintEvent(QPaintEvent *) override {
        QPainter p(this);
        p.setRenderHint(QPainter::Antialiasing);
        double top = -1;
        for (auto item : samples) top = qMax(top,item.second);
        p.setPen(QColor("#9fbace"));
        if (top<0) { p.drawText(0,14,"No measured samples"); return; }
        p.drawText(0,14,"Peak   "+QString::number(top,'f',2)+unit+"     ·     "+caption);
        if (samples.isEmpty()) return;
        double dx = double(width())/samples.size();
        for (int i=0;i<samples.size();++i) {
            const auto v = samples[i].second;
            if (v<0) continue;
            const auto h = 2+(height()-30)*v/qMax(0.001,top);
            p.fillRect(QRectF(i*dx,height()-h,qMin(36.,dx*0.85),h),QColor("#54d5bf"));
        }
    }
};

class Insights : public QWidget {
    QComboBox *metric = new QComboBox;
    QComboBox *reference = new QComboBox;
    QPushButton *compare = new QPushButton("Explore all usage");
    QTableWidget *shares = new QTableWidget;
    void comparison() {
        QStringList names = last.providers.keys();
        for (const auto &name : last.detected) if (!names.contains(name)) names << name;
        for (int i=0;i<4;++i) {
            const auto name = Limits::providers()[i];
            if (!names.contains(name) && (last.quotas.contains(Limits::key(i,300)) ||
                                          last.quotas.contains(Limits::key(i,10080)))) names << name;
        }
        const auto prior = reference->currentText();
        QSignalBlocker block(reference);
        reference->clear();
        reference->addItems(names);
        if (names.contains(prior)) reference->setCurrentText(prior);
        reference->setToolTip(reference->currentText());
        const auto baseline = last.providers.value(reference->currentText()).total();
        shares->setRowCount(names.size());
        for (int i=0;i<names.size();++i) {
            const auto m = last.providers.value(names[i]);
            const auto percent = am_cache_percent(m.fresh,m.cached);
            const auto share = last.all.total() ? 100.0*m.total()/last.all.total() : -1;
            const auto delta = m.total()-baseline;
            const QStringList cells{names[i],QLocale().toString(m.total()),QString(),
                QLocale().toString(m.fresh+m.output),QLocale().toString(m.output),
                percent>=0 ? QString::number(percent,'f',1)+"%" : "—",
                m.money(), names[i]==reference->currentText() ? "Reference" : (delta>0 ? "+" : "")+QLocale().toString(delta)};
            for (int k=0;k<cells.size();k++) shares->setItem(i,k,new QTableWidgetItem(cells[k]));
            auto bar = qobject_cast<QProgressBar*>(shares->cellWidget(i,2));
            if (!bar) {
                bar = new QProgressBar;
                bar->setRange(0,1000);
                bar->setAttribute(Qt::WA_TransparentForMouseEvents);
                bar->setStyleSheet("QProgressBar {border:none;background:#22384a;text-align:center;color:white;} QProgressBar::chunk {background:#267f76;}");
                shares->setCellWidget(i,2,bar);
            }
            bar->setValue(qMax(0,qRound(10*share)));
            bar->setFormat(share<0 ? "—" : QString::number(share,'f',1)+"%");
        }
    }
    QTableWidget *rows = new QTableWidget;
    QLabel *info = new QLabel;
    ResourceTrend *graph = new ResourceTrend;
    QCheckBox *freeze = new QCheckBox("Freeze display");
    QList<QPair<qint64,QJsonObject>> trend;
    Snapshot last;
    int page = 0;
    void columns(QStringList names) {
        rows->setSortingEnabled(false);
        rows->setRowCount(0);
        rows->setColumnCount(int(names.size()));
        rows->setHorizontalHeaderLabels(names);
        rows->horizontalHeader()->setSectionResizeMode(QHeaderView::Stretch);
    }
    void row(QVariantList cells) {
        int i = rows->rowCount(), j = 0;
        rows->insertRow(i);
        for (const auto &cell : cells) {
            auto item = new QTableWidgetItem;
            item->setData(Qt::DisplayRole,cell);
            item->setToolTip(cell.toString());
            rows->setItem(i,j++,item);
        }
    }
    void render() {
        if (freeze->isChecked() || !page) return;
        if (page==4) {
            comparison();
            QList<QPair<qint64,double>> points;
            const auto first = QDateTime::fromSecsSinceEpoch(last.now).date().startOfDay().toSecsSinceEpoch()/60;
            for (auto minute=qMax(first,last.now/60-59);minute<=last.now/60;++minute)
                points.append({minute*60,double(last.all.minutes.value(minute).total())});
            graph->set(points," tokens","All providers · tokens per minute today · last hour");
            info->setText(QString("%1 tokens today   ·   %2 excl. reads   ·   Compare totals against")
                .arg(QLocale().toString(last.all.total()),QLocale().toString(last.all.fresh+last.all.output)));
            columns({"Provider","Window","Left","Reset (local)","Source","Checked"});
            auto limits = Limits::fresh(last.quotas,QDateTime::currentSecsSinceEpoch());
            for (int p=0;p<4;++p) for (int m : {300,10080}) {
                if (!last.providers.contains(Limits::providers()[p]) && !limits.contains(Limits::key(p,300))
                    && !limits.contains(Limits::key(p,10080))) continue;
                const auto q = limits.value(Limits::key(p,m)).toObject();
                const auto reset = q["reset"].toInteger();
                auto left = q["uncapped"].toBool() ? q["plan"].toString()+" · Unlimited" :
                     reset ? QString::number(q["remainingPct"].toDouble(),'f',1)+"%" : "—";
                row({Limits::providers()[p],m==300 ? "5 hours" : "7 days",left,
                    reset ? QDateTime::fromSecsSinceEpoch(reset).toString("ddd hh:mm") : "—",
                    q["source"].toString("—"),reset ? QDateTime::fromSecsSinceEpoch(q["observed"].toInteger()).toString("hh:mm:ss") : "—"});
            }
            return;
        }
        if (page==5) {
            info->setText("Collection health   ·   No prompts, command arguments or response text in reports.");
            columns({"Check","Reading","Interpretation"});
            row({"Collection",last.partial?"Indexing":"Ready",QString::number(last.files)+" eligible files"});
            row({"Read errors",last.unreadable,"Check permissions if nonzero"});
            row({"Storage",QSqlDatabase::isDriverAvailable("QSQLITE")?"SQLite ready":"Missing SQLite","Required for Antigravity"});
            row({"Tray",QSystemTrayIcon::isSystemTrayAvailable()?"Available":"No host","No host means closing quits"});
            row({"CPU coverage",last.impact["cpuSamples"].toInt(),"Of "+QString::number(last.impact["directProcesses"].toInt())+" recognized processes"});
            row({"Busy turns",int(last.busy.size()),"Explicit turn or PID evidence"});
            row({"Cache writes",last.all.writesKnown,"Reporting records of "+QString::number(last.all.records)});
            row({"Reasoning",last.all.thinkingKnown,"Reporting records of "+QString::number(last.all.records)});
            for (auto [provider,m] : last.providers.asKeyValueRange())
                row({provider,m.records,"Latest "+QDateTime::fromSecsSinceEpoch(m.last).toString("hh:mm:ss")});
            return;
        }
        const QStringList keys{"cpuPct","memoryBytes","readBps","writeBps"};
        int field = metric->currentIndex();
        bool local = page==3;
        auto display = [](QJsonValue n,int f)->QVariant {
            if (!n.isDouble()) return QString("—");
            return qRound64(n.toDouble()*(f>0 && f<4 ? 0.0001 : 100.0))/100.0;
        };
        QList<QPair<qint64,double>> series;
        for (const auto &point : trend) {
            if (field==4) {
                const auto value = point.second[local ? "runtimeGPUMsPerSecond" : "aiGPUMsPerSecond"];
                series.append({point.first,value.toDouble(-1)});
                continue;
            }
            double total = 0;
            bool known = false;
            for (QJsonValue p : point.second["processes"].toArray()) {
                if (local && !p["local"].toBool()) continue;
                if (!p[keys[field]].isDouble()) continue;
                known = true;
                total += p[keys[field]].toDouble();
            }
            series.append({point.first,known ? total/(field ? 1e6 : 1.0) : -1});
        }
        graph->set(series,QStringList{"%"," MB"," MB/s"," MB/s"," ms/s"}[field]);
        const int sort = rows->horizontalHeader()->sortIndicatorSection();
        const auto order = rows->horizontalHeader()->sortIndicatorOrder();
        QStringList headers{"Process","PID","CPU %","RAM MB","Read MB/s","Write MB/s"};
#ifdef Q_OS_MACOS
        headers << (local ? "Worker ms/s" : "GPU ms/s");
#endif
        headers << "Role" << "Launched by";
        columns(headers);
        for (QJsonValue p : last.impact["processes"].toArray()) {
            if (local && !p["local"].toBool()) continue;
            QVariantList cells{p["name"].toString(),p["pid"].toInteger(),display(p["cpuPct"],0),
                display(p["memoryBytes"],1),display(p["readBps"],2),display(p["writeBps"],3)};
            const auto role = p["gpuScope"].toString("other");
#ifdef Q_OS_MACOS
            cells << (local && role!="worker" ? QVariant("—") : display(p["gpuMsPerSecond"],4));
#endif
            cells << role << p["launchedBy"].toString("—");
            row(cells);
        }
        rows->setSortingEnabled(true);
        rows->sortByColumn(sort>=2 && sort<headers.size()-1 ? sort : field+2,sort>=2 && sort<headers.size()-1 ? order : Qt::DescendingOrder);
        QString hint = local ? QString("Local logs today   ·   %1 tokens   ·   %2 records   ·   Runtime processes below")
            .arg(last.providers.value("Local AI").total()).arg(last.providers.value("Local AI").records)
            : page==2 ? "Per-process I/O counters. Windows includes non-disk transfers. These rates cannot measure SSD wear."
            : "Whole-machine CPU capacity. Direct AI executables only. Warm-up and inaccessible counters show a dash.";
        if (!rows->rowCount()) hint += "   ·   No matching processes";
#ifdef Q_OS_MACOS
        if (local) {
            const int workers = last.impact["workerProcesses"].toInt();
            hint += workers ? QString("   ·   GPU measured for %1/%2 workers").arg(last.impact["runtimeGPUProcesses"].toInt()).arg(workers)
                            : "   ·   No recognized local worker";
            hint += ". Worker GPU time excludes app graphics and cannot confirm inference.";
        } else if (field==4) {
            hint = "Linked GPU time includes app rendering. Overlapping queues may exceed 1,000 ms/s.";
            const auto busy = last.impact["systemGPUPercent"];
            if (busy.isDouble()) hint += QString("   ·   Whole Mac %1% busy").arg(busy.toDouble(),0,'f',1);
        }
#endif
        info->setText(hint);
    }
public:
    std::function<void(QString)> openProvider;
    std::function<void()> compareAll;
    Insights() {
        auto layout = new QVBoxLayout(this);
        auto header = new QHBoxLayout;
        metric->addItems({"AI CPU","AI memory","AI reads","AI writes"});
#ifdef Q_OS_MACOS
        metric->addItem("Linked GPU");
#endif
        info->setWordWrap(true);
        header->addWidget(info,1);
        reference->setMinimumWidth(198);
        reference->setAccessibleName("Reference provider for token differences");
        header->addWidget(reference);
        header->addWidget(compare);
        header->addWidget(metric);
        header->addWidget(freeze);
        layout->addLayout(header);
        shares->setColumnCount(8);
        shares->setHorizontalHeaderLabels({"Provider","Today","Share","Excl. reads","Output","Hit rate","API est.","Difference"});
        shares->horizontalHeader()->setSectionResizeMode(QHeaderView::Stretch);
        shares->verticalHeader()->hide();
        shares->verticalHeader()->setDefaultSectionSize(26);
        shares->setEditTriggers(QAbstractItemView::NoEditTriggers);
        shares->setSelectionBehavior(QAbstractItemView::SelectRows);
        shares->setAlternatingRowColors(true);
        shares->setToolTip("Click a provider to inspect its models, sessions, daily totals and live agents.");
        connect(shares,&QTableWidget::cellClicked,this,[this](int i,int) {
            if (openProvider && shares->item(i,0)) openProvider(shares->item(i,0)->text());
        });
        connect(reference,&QComboBox::currentTextChanged,this,[this]{comparison();});
        connect(compare,&QPushButton::clicked,this,[this]{if (compareAll) compareAll();});
        layout->addWidget(shares,1);
        layout->addWidget(graph);
        layout->addWidget(rows,1);
        connect(rows,&QTableWidget::cellClicked,this,[this](int i,int) {
            if (page==4 && openProvider && rows->item(i,0)) openProvider(rows->item(i,0)->text());
        });
        rows->verticalHeader()->hide();
        rows->verticalHeader()->setDefaultSectionSize(26);
        rows->setShowGrid(false);
        rows->setAlternatingRowColors(true);
        rows->setEditTriggers(QAbstractItemView::NoEditTriggers);
        connect(freeze,&QCheckBox::toggled,this,[this]{ render(); });
        connect(metric,&QComboBox::currentIndexChanged,this,[this]{ render(); });
    }
    void showPage(int id) {
        page = id;
        freeze->setChecked(false);
        shares->setVisible(id==4);
        reference->setVisible(id==4);
        compare->setVisible(id==4);
        graph->setVisible(id<=4);
        metric->setVisible(id<4);
        freeze->setVisible(id<4);
#ifdef Q_OS_MACOS
        metric->setItemText(4,id==3 ? "Worker GPU" : "Linked GPU");
#endif
        metric->setCurrentIndex(id==2 ? 3 : 0);
        render();
    }
    void reading(const Snapshot &value) {
        last = value;
        if (trend.isEmpty() || value.now>trend.last().first) trend.append({value.now,value.impact});
        if (trend.size()>60) trend.removeFirst();
        render();
    }
};
