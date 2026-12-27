#pragma once
#include "limits.h"
#include "savings.h"
#include <QSqlDatabase>
#include <QtWidgets>

class ResourceTrend : public QWidget {
    QList<QPair<qint64,double>> samples;
    QString unit, caption;
public:
    qint64 selected=0;
    std::function<void(qint64)> inspect;
    ResourceTrend() {
        setMinimumHeight(130);
        setMouseTracking(true);
        setFocusPolicy(Qt::StrongFocus);
        setAccessibleName("Resource history. Select with arrow keys, Escape to resume.");
    }
    void mousePressEvent(QMouseEvent *e) override {
        if (!inspect || samples.isEmpty() || e->button()!=Qt::LeftButton) return;
        const auto i=qBound(0,int(e->position().x()*samples.size()/width()),int(samples.size())-1);
        inspect(samples[i].first==selected ? 0 : samples[i].first);
    }
    void keyPressEvent(QKeyEvent *e) override {
        if (!inspect || samples.isEmpty()) return;
        if (e->key()==Qt::Key_Escape) { inspect(0); return; }
        if (e->key()!=Qt::Key_Left && e->key()!=Qt::Key_Right) { QWidget::keyPressEvent(e); return; }
        int i=int(samples.size())-1;
        if (selected) for (int k=0;k<samples.size();++k) if (samples[k].first==selected)
            i=qBound(0,k+(e->key()==Qt::Key_Left ? -1 : 1),int(samples.size())-1);
        inspect(samples[i].first);
    }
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
        const QString peak="Peak   "+QString::number(top,'f',2)+unit;
        const auto full=peak+"     ·     "+caption;
        p.drawText(0,14,p.fontMetrics().horizontalAdvance(full)<=width() ? full : peak);
        if (samples.isEmpty()) return;
        if (unit=="%" && caption=="AI processes") {
            const double step=double(width())/samples.size();
            for (int i=0;i<4;++i) p.fillRect(0,24+i*(height()-29)/3,width(),1,QColor("#343843"));
            p.setPen(QPen(QColor("#58d6be"),2.2,Qt::SolidLine,Qt::RoundCap,Qt::RoundJoin));
            QPointF previous;
            bool connected=false;
            for (int i=0;i<samples.size();++i) {
                if (samples[i].second<0) { connected=false; continue; }
                const QPointF pt((i+.5)*step,height()-5-(height()-29)*qBound(0.,samples[i].second,100.)/100.);
                if (connected) p.drawLine(previous,pt);
                else p.drawEllipse(pt,2,2);
                connected=true;
                previous=pt;
            }
            return;
        }
        double dx = double(width())/samples.size();
        for (int i=0;i<samples.size();++i) {
            if (samples[i].first==selected)
                p.fillRect(QRectF(i*dx,19,dx,height()-19),QColor("#3d526e"));
            const auto v = samples[i].second;
            if (v<0) continue;
            const auto h = 2+(height()-30)*v/qMax(0.001,top);
            p.fillRect(QRectF(i*dx,height()-h,qMin(36.,dx*0.85),h),samples[i].first==selected ? QColor("#ffb76d") : QColor("#54d5bf"));
        }
    }
};

class CostComparison : public QTableWidget {
public:
    CostComparison() {
        setColumnCount(4);
        setHorizontalHeaderLabels(QStringList{"Claude API equivalent"}+Savings::periods);
        horizontalHeader()->setSectionResizeMode(QHeaderView::Stretch);
        horizontalHeader()->setSectionResizeMode(0,QHeaderView::ResizeToContents);
        horizontalHeader()->setMinimumSectionSize(95);
        verticalHeader()->hide();
        verticalHeader()->setDefaultSectionSize(26);
        setEditTriggers(QAbstractItemView::NoEditTriggers);
        setAlternatingRowColors(true);
        setMinimumHeight(160);
        setMaximumHeight(265);
        setAccessibleName("Local usage at Claude API prices in USD");
        hide();
    }
    void load(const QJsonArray &usage) {
        if (usage.isEmpty()) { hide(); return; }
        show();
        auto amounts=Savings::estimate(usage);
        const auto periods=amounts.value("periods").toArray();
        const QStringList names=Savings::models+QStringList{"Total tokens","Fresh input","Cache reads","Output","Requests","Long prompts",
            "Long · fresh input","Long · cache reads","Long · output"};
        setRowCount(int(names.size()));
        for (int i=0;i<names.size();++i) {
            auto label=new QTableWidgetItem(names[i]);
            setItem(i,0,label);
            if (i<3) {
                auto rate=Savings::rate(i);
                label->setToolTip(QString("USD per million   ·   Input %1   ·   Cache %2   ·   Output %3").arg(rate.input).arg(rate.read).arg(rate.output));
            }
            for (int j=0;j<periods.size();++j) {
                const auto r=periods.at(j);
                const QStringList keys{"total","input","cached","output","records","longPrompts","longInput","longCached","longOutput"};
                auto item=new QTableWidgetItem(i<3 ? Savings::dollars(r["cost"][names[i]].toDouble()) :
                    QLocale().toString(r[keys[i-3]].toInteger()));
                item->setTextAlignment(Qt::AlignRight|Qt::AlignVCenter);
                if (i<3) {
                    auto c=r["components"][names[i]];
                    item->setToolTip(QString("USD   ·   Input %1   ·   Cache %2   ·   Output %3").arg(c["input"].toDouble(),0,'f',6)
                        .arg(c["cached"].toDouble(),0,'f',6).arg(c["output"].toDouble(),0,'f',6));
                    item->setForeground(QColor("#62d7c3"));
                }
                setItem(i,j+1,item);
            }
        }
        setToolTip("Rates dated "+amounts.value("pricesChecked").toString()+" · "+amounts.value("assumptions").toString());
    }
};

class RateCell final : public QTableWidgetItem {
public:
    explicit RateCell(const QJsonValue &n) : QTableWidgetItem(byteLabel(n,true)) {
        setData(Qt::UserRole,n.toDouble(-1));
        setToolTip(n.isDouble() ? QLocale().toString(n.toDouble(),'f',2)+" B/s" : "No paired sample");
    }
    bool operator<(const QTableWidgetItem &other) const override {
        return data(Qt::UserRole).toDouble()<other.data(Qt::UserRole).toDouble();
    }
};

class Insights : public QWidget {
    QComboBox *metric = new QComboBox;
    QComboBox *reference = new QComboBox;
    QPushButton *compare = new QPushButton("Explore all usage");
    QTableWidget *shares = new QTableWidget;
    QTableWidget *inference=new QTableWidget;
    void fillInference() {
        inference->setRowCount(0);
        // Clock-minute slices of today's model table drop part of the rolling
        // interval at every refresh and lose all prior-day data at midnight.
        for (auto it=last.localRates.constBegin(); it!=last.localRates.constEnd(); ++it) {
            const auto name=it.key();
            const auto m=it.value().toObject();
            const auto records=m.value("records").toInteger();
            if (records<=0) continue;
            const auto rate=[&m, records](const QString &key) {
                const auto v=m.value(key).toInteger(-1);
                const auto known=m.value(key+"Known").toInteger();
                if (v<0 || known<=0 || known>records) return QStringLiteral("—");
                const auto sample=key=="reported-tps" ? QStringLiteral("reported") : QStringLiteral("timed");
                return QString("%1 tok/s · %2 %3").arg(QLocale().toString(v),QLocale().toString(known),sample);
            };
            const int row=inference->rowCount();
            inference->insertRow(row);
            int j=0;
            const auto output=m.value("output");
            const auto model=name.startsWith("Local AI · ") ? name.section(" · ",1) : name;
            const QStringList cells{model,QLocale().toString(records),
                output.isDouble() ? QLocale().toString(output.toInteger()) : QStringLiteral("—"),
                rate("prefill-tps"),rate("decode-tps"),rate("reported-tps")};
            for (const auto &text : cells) {
                auto item=new QTableWidgetItem(text);
                item->setToolTip(text);
                inference->setItem(row,j++,item);
            }
        }
        inference->setVisible(inference->rowCount()>0);
    }
    void comparison() {
        QStringList names = last.providers.keys();
        for (const auto &name : last.detected) if (!names.contains(name)) names << name;
        for (int i=0;i<Accounts::all().size();++i) {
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
            const bool known=last.providers.contains(names[i]);
            const bool comparable=known && last.providers.contains(reference->currentText());
            const auto delta = m.total()-baseline;
            QStringList cells{names[i],QLocale().toString(m.total()),QString(),
                QLocale().toString(m.fresh+m.output),QLocale().toString(m.output),
                percent>=0 ? QString::number(percent,'f',1)+"%" : "—",
                m.money(), names[i]==reference->currentText() ? "Reference" : (delta>0 ? "+" : "")+QLocale().toString(delta)};
            if (!known) { cells[1]="No logs"; cells[3]=cells[4]="—"; }
            if (!comparable) cells[7]="—";
            cells << (known ? QLocale().toString(m.fresh) : "—") << (known ? QLocale().toString(m.cached) : "—")
                  << (m.writesKnown ? QLocale().toString(m.write) : "—") << (m.thinkingKnown ? QLocale().toString(m.thinking) : "—")
                  << (known ? QString("%1 / %2").arg(m.priced).arg(m.records) : "—");
            for (int k=0;k<cells.size();k++) {
                auto cell=new QTableWidgetItem(cells[k]);
                cell->setToolTip(cells[k]);
                if (k==10 || k==11) cell->setToolTip(QString("Reported in %1 / %2 records").arg(k==10 ? m.writesKnown : m.thinkingKnown).arg(m.records));
                shares->setItem(i,k,cell);
            }
            auto bar = qobject_cast<QProgressBar*>(shares->cellWidget(i,2));
            if (!bar) {
                bar = new QProgressBar;
                bar->setRange(0,1000);
                bar->setAttribute(Qt::WA_TransparentForMouseEvents);
                bar->setStyleSheet("QProgressBar {border:none;background:#22384a;text-align:center;color:white;} QProgressBar::chunk {background:#267f76;}");
                shares->setCellWidget(i,2,bar);
            }
            bar->setValue(qMax(0,qRound(10*share)));
            bar->setFormat(!known || share<0 ? "—" : QString::number(share,'f',1)+"%");
        }
    }
    QTableWidget *rows = new QTableWidget;
    QLabel *info = new QLabel;
    ResourceTrend *graph = new ResourceTrend;
    QCheckBox *freeze = new QCheckBox("Freeze display");
    QList<QPair<qint64,QJsonObject>> trend;
    QCheckBox *tree=new QCheckBox("Tree");
    QLineEdit *findProcess=new QLineEdit;
    QPushButton *resume=new QPushButton("Clear selection");
    QList<QPair<qint64,QJsonObject>> pinned;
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
    CostComparison *savings=new CostComparison;
    QLabel *context=new QLabel;
    QComboBox *scope=new QComboBox;
    void render() {
        if (!page) return;
        if (page==4) {
            comparison();
            QList<QPair<qint64,double>> points;
            const auto first = QDateTime::fromSecsSinceEpoch(last.now).date().startOfDay().toSecsSinceEpoch()/60;
            for (auto minute=qMax(first,last.now/60-59);minute<=last.now/60;++minute)
                points.append({minute*60,double(last.all.minutes.value(minute).total())});
            graph->set(points," tokens","All providers · tokens per minute today · last hour");
            info->setText(QString("%1 tokens today   ·   %2 excl. reads   ·   Compare totals against")
                .arg(QLocale().toString(last.all.total()),QLocale().toString(last.all.fresh+last.all.output)));
            columns({"Provider","Window","Used","Left","Reset (local)","Source","Checked"});
            rows->horizontalHeader()->setMinimumSectionSize(86);
            rows->horizontalHeader()->setSectionResizeMode(3,QHeaderView::ResizeToContents);
            rows->horizontalHeader()->setSectionResizeMode(4,QHeaderView::ResizeToContents);
            auto limits = Limits::fresh(last.quotas,QDateTime::currentSecsSinceEpoch());
            for (int p=0;p<Accounts::all().size();++p) for (int m : {300,10080}) {
                if (!last.detected.contains(Limits::providers()[p]) && !last.providers.contains(Limits::providers()[p]) && !limits.contains(Limits::key(p,300))
                    && !limits.contains(Limits::key(p,10080))) continue;
                const auto q = limits.value(Limits::key(p,m)).toObject();
                const auto reset = q["reset"].toInteger();
                auto left = q["uncapped"].toBool() ? q["plan"].toString()+" · Unlimited" :
                     reset ? QString::number(q["remainingPct"].toDouble(),'f',1)+"%" : "—";
                row({Limits::providers()[p],m==300 ? "5 hours" : "7 days",
                    q["remainingPct"].isDouble() ? QString::number(100-q["remainingPct"].toDouble(),'f',1)+"%" : "—",left,
                    reset ? QDateTime::fromSecsSinceEpoch(reset).toString("ddd hh:mm") : "—",
                    q["source"].toString(q["uncapped"].toBool() ? "Weekly plan" : "Connect usage…"),reset ? QDateTime::fromSecsSinceEpoch(q["observed"].toInteger()).toString("hh:mm:ss") : "—"});
            }
            return;
        }
        if (page==5) {
            const auto observations=last.diagnostics();
            int warnings=0;
            for (QJsonValue x : observations) if (x["severity"]=="warning") ++warnings;
            info->setText(warnings ? QString("%1 warnings   ·   Choose a finding to inspect it").arg(warnings) :
                "No active warnings in measured data   ·   Select a finding to inspect it");
            columns({"Check","Reading","Interpretation and next step"});
            rows->horizontalHeader()->setSectionResizeMode(0,QHeaderView::ResizeToContents);
            rows->horizontalHeader()->setSectionResizeMode(1,QHeaderView::ResizeToContents);
            rows->horizontalHeader()->setMinimumSectionSize(108);
            for (QJsonValue x : observations) {
                row({x["check"].toString(),x["reading"].toString(),x["hint"].toString()});
                const int i=rows->rowCount()-1;
                rows->item(i,0)->setData(Qt::UserRole,x["target"].toString());
                rows->item(i,0)->setForeground(x["severity"]=="warning" ? QColor("#ffb76d") : QColor("#7bcaff"));
            }
            const auto own=last.impact.value("monitor").toObject();
            auto pct=[](QJsonValue n) {return n.isDouble() ? QString::number(n.toDouble(),'f',2)+"%" : QString("—");};
            row({"AgentMeter",pct(own["cpuPct"]),byteLabel(own["memoryBytes"])+" memory   ·   "+byteLabel(own["writeBps"],true)+" writes"});
            row({"Installed RAM",byteLabel(last.impact["physicalBytes"]),"Available   "+byteLabel(last.impact["availableBytes"])});
            row({"Host disk",byteLabel(last.impact["diskWriteBps"],true),last.impact["diskSource"].toString()+"   ·   Writes across the host"});
            row({"AI transfers",byteLabel(last.impact["writeBps"],true),last.impact["ioSource"].toString()+"   ·   Writes"});
            row({"Version",AM_VERSION,"Use --version to compare the CLI"});
            row({"Collection",last.partial?"Indexing":"Ready",QString::number(last.files)+" eligible files"});

            row({"Storage",QSqlDatabase::isDriverAvailable("QSQLITE")?"SQLite ready":"Missing SQLite","Required for Antigravity"});
            row({"Tray",QSystemTrayIcon::isSystemTrayAvailable()?"Available":"No host","No host means closing quits"});
            if (last.impact["systemCPUPercent"].isDouble())
                row({"Host CPU",QString::number(last.impact["systemCPUPercent"].toDouble(),'f',1)+"%","All processes · compare with AI CPU on Performance"});
            row({"CPU coverage",last.impact["cpuSamples"].toInt(),"Of "+QString::number(last.impact["linkedProcesses"].toInt())+" recognized processes"});

            row({"Busy turns",int(last.busy.size()),"Explicit turn or PID evidence"});
            row({"Cache writes",last.all.writesKnown,"Reporting records of "+QString::number(last.all.records)});
            row({"Reasoning",last.all.thinkingKnown,"Reporting records of "+QString::number(last.all.records)});

            for (auto [provider,m] : last.providers.asKeyValueRange())
                row({provider,m.records,"Latest "+QDateTime::fromSecsSinceEpoch(m.last).toString("hh:mm:ss")});
            rows->resizeRowsToContents();
            return;
        }
        const auto &visibleTrend=pinned.isEmpty() ? trend : pinned;
        auto impact=visibleTrend.isEmpty() ? last.impact : visibleTrend.constLast().second;
        for (const auto &point : visibleTrend) if (point.first==graph->selected) impact=point.second;
        const QStringList keys{"cpuPct","memoryBytes","readBps","writeBps","gpuMsPerSecond","diskReadBps","diskWriteBps","directWriteBps","childWriteBps"};
        int field = metric->currentData().toInt();
        if (page==2 && diskSelection) diskSelection(impact);
        const auto filter=findProcess->text().trimmed();
        auto matches=[&](const QJsonValue &p) {
            if (page==3 && !p["local"].toBool()) return false;
            const bool child=p["child"].toBool();
            if ((scope->currentIndex()==1 && child) || (scope->currentIndex()==2 && !child)) return false;
            return filter.isEmpty() || p["name"].toString().contains(filter,Qt::CaseInsensitive)
                || p["provider"].toString().contains(filter,Qt::CaseInsensitive) || QString::number(p["pid"].toInteger())==filter;
        };
        bool local = page==3;
        if (local) {
            fillInference();
            savings->load(last.localUsage);
            context->setText(last.localUsage.isEmpty() ? "Connect a completed local usage log in Settings to compare Claude API costs." :
                (last.partial || last.unreadable ? QString("Partial coverage · ") : QString())+
                "Local usage since "+QDateTime::fromSecsSinceEpoch(last.firstLocal).date().toString(Qt::ISODate)+
                " · Hover for USD components. Estimates exclude power, hardware and subscriptions.");
        }
        auto display = [](QJsonValue n,int f)->QVariant {
            if (!n.isDouble()) return QString("—");
            return qRound64(n.toDouble()*(f>0 && f<4 ? 0.0001 : 100.0))/100.0;
        };
        QList<QPair<qint64,double>> series;
        for (const auto &point : visibleTrend) {
            if (field>=5) {
                series.append({point.first,point.second[keys[field]].toDouble(-1)});
                continue;
            }
            if (field==4) {
                const auto value = point.second[local ? "runtimeGPUMsPerSecond" : "aiGPUMsPerSecond"];
                series.append({point.first,value.toDouble(-1)});
                continue;
            }
            double total = 0;
            bool known = false;
            for (QJsonValue p : point.second["processes"].toArray()) {
                if (!matches(p)) continue;
                if (!p[keys[field]].isDouble()) continue;
                known = true;
                total += p[keys[field]].toDouble();
            }
            series.append({point.first,known ? total/(field==1 ? 1e6 : 1.0) : -1});
        }
        const auto caption=graph->selected ? "Selected  "+QDateTime::fromSecsSinceEpoch(graph->selected).toString("HH:mm:ss")+
            "   ·   Process readings below" : "Click a sample to inspect processes";
        QString unit=field==0 ? "%" : field==1 ? " MB" : field==4 ? " ms/s" : " B/s";
        if (unit==" B/s") {
            double peak=0;
            for (auto item:series) peak=qMax(peak,item.second);
            const double divisor=peak>=1e9 ? 1e9 : peak>=1e6 ? 1e6 : peak>=1e3 ? 1e3 : 1;
            unit=divisor==1e9 ? " GB/s" : divisor==1e6 ? " MB/s" : divisor==1e3 ? " KB/s" : " B/s";
            for (auto &item:series) if (item.second>=0) item.second/=divisor;
        }
        graph->set(series,unit,caption);
        const int sort = rows->horizontalHeader()->sortIndicatorSection();
        const auto order = rows->horizontalHeader()->sortIndicatorOrder();
        QStringList headers{"Process","PID","CPU %","RAM MB","Read / s","Write / s"};
#ifdef Q_OS_MACOS
        headers << (local ? "Worker ms/s" : "GPU ms/s");
#endif
        headers << "Provider" << "Role" << "AI parent";
        columns(headers);
        rows->horizontalHeader()->setMinimumSectionSize(90);
        rows->horizontalHeader()->setSectionResizeMode(0,QHeaderView::Interactive);
        rows->setColumnWidth(0,175);
        auto processes=impact["processes"].toArray();
        const int rank=field==5 ? 2 : field>5 ? 3 : field;
        if (tree->isChecked()) processes=processTree(processes,keys[rank]);
        for (QJsonValue p : processes) {
            if (!matches(p)) continue;
            const auto name=p["name"].toString();
            const auto depth=p["depth"].toInt();
            const auto prefix=depth ? QString(qMin(6,depth)*2,' ')+"↳ " : QString();
            QVariantList cells{prefix+name,p["pid"].toInteger(),display(p["cpuPct"],0),
                display(p["memoryBytes"],1),display(p["readBps"],2),display(p["writeBps"],3)};
            const auto role = p["gpuScope"].toString("other");
#ifdef Q_OS_MACOS
            cells << (local && role!="worker" ? QVariant("—") : display(p["gpuMsPerSecond"],4));
#endif
            const auto parent=p["parentAI"].toInteger();
            cells << p["provider"].toString() << role << (parent ? p["launchedBy"].toString()+" #"+QString::number(parent) : "—");
            row(cells);
            rows->setItem(rows->rowCount()-1,4,new RateCell(p["readBps"]));
            rows->setItem(rows->rowCount()-1,5,new RateCell(p["writeBps"]));
        }
        rows->setSortingEnabled(!tree->isChecked());
        if (!tree->isChecked()) rows->sortByColumn(sort>=2 && sort<headers.size()-1 ? sort : rank+2,sort>=2 && sort<headers.size()-1 ? order : Qt::DescendingOrder);
        QString hint = local ? QString("Local logs today   ·   %1 tokens   ·   %2 records   ·   Runtime processes below")
            .arg(last.providers.value("Local AI").total()).arg(last.providers.value("Local AI").records)
            : page==2 ? "Per-process I/O counters. Windows includes non-disk transfers. These rates cannot measure SSD wear."
            : "Share of machine capacity. Check Settings for child attribution. Warm-up and inaccessible counters show a dash.";
        if (page==2) {
            hint=impact["ioSource"].toString()+"   ·   "+impact["diskSource"].toString()+". Independent counters, not SSD wear.";
            context->setText(QString("Direct writes   %1     ·     Child writes   %2     ·     Read coverage   %3/%5     ·     Write coverage   %4/%5")
                .arg(byteLabel(impact["directWriteBps"],true),byteLabel(impact["childWriteBps"],true))
                .arg(impact["readSamples"].toInt()).arg(impact["writeSamples"].toInt()).arg(impact["linkedProcesses"].toInt()));
        }
        if (!rows->rowCount()) hint += "   ·   No matching processes";
#ifdef Q_OS_MACOS
        if (local) {
            const int workers = impact["workerProcesses"].toInt();
            hint += workers ? QString("   ·   GPU measured for %1/%2 workers").arg(impact["runtimeGPUProcesses"].toInt()).arg(workers)
                            : "   ·   No recognized local worker";
            hint += ". Worker GPU time excludes app graphics and cannot confirm inference.";
        } else if (field==4) {
            hint = "Linked GPU time includes app rendering. Overlapping queues may exceed 1,000 ms/s.";
            const auto busy = impact["systemGPUPercent"];
            if (busy.isDouble()) hint += QString("   ·   Whole Mac %1% busy").arg(busy.toDouble(),0,'f',1);
        }
#endif
        info->setText(hint);
    }
public:
    std::function<void(QString)> openProvider,inspectFinding;
    std::function<void(QJsonObject)> diskSelection;
    void focusMetric(int field) { metric->setCurrentIndex(metric->findData(field)); }
    std::function<void()> compareAll;
    Insights() {
        auto layout = new QVBoxLayout(this);
        auto header = new QHBoxLayout;
        scope->addItems({"All linked","Direct only","Children only"});
        scope->setAccessibleName("Process scope");
        connect(scope,&QComboBox::currentIndexChanged,this,[this]{render();});
        info->setTextFormat(Qt::PlainText);
        layout->addWidget(info);
        layout->addWidget(context);
        layout->addWidget(savings);
        context->setWordWrap(true);
        info->setWordWrap(true);
        header->addWidget(scope);
        reference->setMinimumWidth(198);
        reference->setAccessibleName("Reference provider for token differences");
        header->addWidget(reference);
        header->addWidget(compare);
        header->addWidget(metric);
        header->addWidget(tree);
        header->addStretch();
        header->addWidget(resume);
        resume->hide();
        findProcess->setPlaceholderText("Search process, provider or PID");
        findProcess->setClearButtonEnabled(true);
        tree->setToolTip("Nearest recognized AI ancestor. Intermediate shells may be omitted. Siblings ranked by the selected metric.");
        connect(tree,&QCheckBox::toggled,this,[this]{render();});
        connect(findProcess,&QLineEdit::textChanged,this,[this]{render();});
        graph->inspect=[this](qint64 t) {
            if (page<1 || page>3) return;
            graph->selected=t;
            if (t && pinned.isEmpty()) pinned=trend;
            if (!t && !freeze->isChecked()) pinned.clear();
            resume->setVisible(t!=0);
            render();
        };
        connect(resume,&QPushButton::clicked,this,[this]{graph->inspect(0);});
        header->addWidget(freeze);
        layout->addLayout(header);
        shares->setColumnCount(13);
        shares->setHorizontalHeaderLabels({"Provider","Today","Share","Excl. reads","Output","Hit rate","API est.","Difference","Fresh input","Cache reads","Cache writes","Thinking","Priced / total"});
        shares->horizontalHeader()->setSectionResizeMode(QHeaderView::Interactive);
        shares->horizontalHeader()->setDefaultSectionSize(112);
        shares->setColumnWidth(0,155);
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
        inference->setColumnCount(6);
        inference->setObjectName("localInference");
        inference->setAccessibleName("Local inference over the last 15 minutes");
        inference->setToolTip("The last 900 seconds can cross midnight. Prefill and decode use measured durations. "
                              "Reported speeds are averaged across requests.");
        inference->setHorizontalHeaderLabels({"Model · 15 min","Records","Output","Prefill","Decode","Mean reported"});
        inference->horizontalHeader()->setSectionResizeMode(QHeaderView::ResizeToContents);
        inference->horizontalHeader()->setStretchLastSection(true);
        inference->verticalHeader()->hide();
        inference->setEditTriggers(QAbstractItemView::NoEditTriggers);
        inference->setMinimumHeight(90);
        inference->setMaximumHeight(160);
        inference->hide();
        layout->addWidget(inference);
        layout->addWidget(findProcess);
        layout->addWidget(rows,1);
        connect(rows,&QTableWidget::cellClicked,this,[this](int i,int) {
            if (page==5 && inspectFinding && rows->item(i,0)) {
                auto target=rows->item(i,0)->data(Qt::UserRole).toString();
                if (!target.isEmpty()) inspectFinding(target);
                return;
            }
            if (page==4 && openProvider && rows->item(i,0)) openProvider(rows->item(i,0)->text());
        });
        rows->verticalHeader()->hide();
        rows->verticalHeader()->setDefaultSectionSize(26);
        rows->setShowGrid(false);
        rows->setAlternatingRowColors(true);
        rows->setEditTriggers(QAbstractItemView::NoEditTriggers);
        connect(freeze,&QCheckBox::toggled,this,[this](bool checked){
            if (checked && pinned.isEmpty()) pinned=trend;
            if (!checked) { pinned.clear(); graph->selected=0; resume->hide(); }
            render();
        });
        connect(metric,&QComboBox::currentIndexChanged,this,[this]{
            rows->horizontalHeader()->setSortIndicator(-1,Qt::DescendingOrder);
            render();
        });
    }
    bool checkSelection() {
        if (page!=1 || trend.isEmpty()) return false;
        auto prior=trend.constLast().first;
        tree->setChecked(true);
        graph->inspect(prior);
        if (graph->selected!=prior || pinned.isEmpty()) return false;
        auto next=last;
        next.now=prior+1;
        next.impact["processes"]=QJsonArray{};
        reading(next);
        if (pinned.constLast().first!=prior || graph->selected!=prior) return false;
        graph->inspect(0);
        tree->setChecked(false);
        return pinned.isEmpty() && rows->rowCount()==0;
    }
    void showPage(int id) {
        page = id;
        QSignalBlocker block(metric),scopeBlock(scope),filterBlock(findProcess),freezeBlock(freeze);
        metric->clear();
        metric->addItem("AI CPU",0); metric->addItem("AI memory",1);
        metric->addItem("AI reads",2); metric->addItem("AI writes",3);
#ifdef Q_OS_MACOS
        metric->addItem(id==3 ? "Worker GPU" : "Linked GPU",4);
#endif
        if (id==2) {
            metric->addItem("Host disk reads",5); metric->addItem("Host disk writes",6);
            metric->addItem("Direct writes",7); metric->addItem("Child writes",8);
        }
        scope->setCurrentIndex(0);
        scope->setVisible(id>=1 && id<=3);
        context->setVisible(id==2 || id==3);
        savings->hide();

        rows->horizontalHeader()->setSortIndicator(-1,Qt::DescendingOrder);
        graph->selected=0;
        resume->hide();
        pinned.clear();
        findProcess->clear();
        findProcess->setVisible(id>=1 && id<=3);
        tree->setVisible(id>=1 && id<=3);
        freeze->setChecked(false);
        shares->setVisible(id==4);
        inference->hide();
        reference->setVisible(id==4);
        compare->setVisible(id==4);
        graph->setVisible(id<=4);
        metric->setVisible(id<4);
        freeze->setVisible(id<4);

        metric->setCurrentIndex(id==2 ? 3 : 0);
        render();
    }
    void reading(const Snapshot &value) {
        last = value;
        if (trend.isEmpty() || value.now>trend.last().first) trend.append({value.now,value.impact});
        if (trend.size()>60) trend.removeFirst();
        if (!freeze->isChecked() && !graph->selected) render();
    }
};
