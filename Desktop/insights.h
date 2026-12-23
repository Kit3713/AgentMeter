#pragma once
#include "limits.h"
#include <QSqlDatabase>
#include <QtWidgets>

class ResourceTrend : public QWidget {
    QList<QPair<qint64,double>> samples;
    QString unit;
public:
    ResourceTrend() { setMinimumHeight(130); setMouseTracking(true); }
    void set(QList<QPair<qint64,double>> points,QString suffix) {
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
        double top = 0;
        for (auto item : samples) top = qMax(top,item.second);
        p.setPen(QColor("#9fbace"));
        p.drawText(0,14,"Peak   "+QString::number(top,'f',2)+unit+"     ·     Latest 60 samples");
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
            info->setText("Percentage left by subscription window. Missing and expired readings stay unknown. Enable CLI checks in Customize.");
            columns({"Provider","Window","Left","Reset (local)","Source","Checked"});
            auto limits = Limits::fresh(last.quotas,QDateTime::currentSecsSinceEpoch());
            for (int p=0;p<4;++p) for (int m : {300,10080}) {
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
            return qRound64(n.toDouble()*(f ? 0.0001 : 100.0))/100.0;
        };
        QList<QPair<qint64,double>> series;
        for (const auto &point : trend) {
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
        graph->set(series,QStringList{"%"," MB"," MB/s"," MB/s"}[field]);
        const int sort = rows->horizontalHeader()->sortIndicatorSection();
        const auto order = rows->horizontalHeader()->sortIndicatorOrder();
        columns({"Process","PID","CPU %","RAM MB","Read MB/s","Write MB/s","Local runtime"});
        for (QJsonValue p : last.impact["processes"].toArray()) {
            if (local && !p["local"].toBool()) continue;
            row({p["name"].toString(),p["pid"].toInteger(),display(p["cpuPct"],0),display(p["memoryBytes"],1),
                 display(p["readBps"],2),display(p["writeBps"],3),p["local"].toBool()?"Yes":"—"});
        }
        rows->setSortingEnabled(true);
        rows->sortByColumn(sort>=2 && sort<=5 ? sort : field+2,sort>=2 && sort<=5 ? order : Qt::DescendingOrder);
        QString hint = local ? QString("Local logs today   ·   %1 tokens   ·   %2 records   ·   Runtime processes below")
            .arg(last.providers.value("Local AI").total()).arg(last.providers.value("Local AI").records)
            : page==2 ? "Per-process I/O counters. Windows includes non-disk transfers. These rates cannot measure SSD wear."
            : "Whole-machine CPU capacity. Direct AI executables only. Warm-up and inaccessible counters show a dash.";
        if (!rows->rowCount()) hint += "   ·   No matching processes";
        info->setText(hint);
    }
public:
    Insights() {
        auto layout = new QVBoxLayout(this);
        auto header = new QHBoxLayout;
        metric->addItems({"AI CPU","AI memory","AI reads","AI writes"});
        info->setWordWrap(true);
        header->addWidget(info,1);
        header->addWidget(metric);
        header->addWidget(freeze);
        layout->addLayout(header);
        layout->addWidget(graph);
        layout->addWidget(rows,1);
        rows->verticalHeader()->hide();
        rows->setShowGrid(false);
        rows->setAlternatingRowColors(true);
        rows->setEditTriggers(QAbstractItemView::NoEditTriggers);
        connect(freeze,&QCheckBox::toggled,this,[this]{ render(); });
        connect(metric,&QComboBox::currentIndexChanged,this,[this]{ render(); });
    }
    void showPage(int id) {
        page = id;
        freeze->setChecked(false);
        graph->setVisible(id<4);
        metric->setVisible(id<4);
        freeze->setVisible(id<4);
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
