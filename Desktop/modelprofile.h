#pragma once
#include "meter.h"
#include <QtWidgets>

// In-window inspector for the model and exact interval selected in the table.
class ModelProfilePanel final : public QFrame {
    QComboBox *dimension=new QComboBox, *measure=new QComboBox;
    QLabel *stats=new QLabel, *coverage=new QLabel;
    QList<QProgressBar*> bars;
    QList<QLabel*> labels;
    AMModelProfile shape{};
    qint64 records=0;
    QString range(int d,int i) const {
        if (i==am_bin_count(d)-1) return "> "+QLocale().toString(qint64(am_bound(d,i-1)));
        return QLocale().toString(qint64(i ? am_bound(d,i-1)+1 : 0))+"–"+QLocale().toString(qint64(am_bound(d,i)));
    }
    void render() {
        const int d=dimension->currentIndex();
        const auto n=shape.samples[d];
        measure->setVisible(d<3);
        const bool volume=d<3 && measure->currentIndex()==1;
        qint64 total=0;
        for (int i=0;i<am_bin_count(d);++i) total += volume ? shape.volume[d][i] : shape.bins[d][i];
        const auto p50=am_percentile_bin(&shape,d,50), p95=am_percentile_bin(&shape,d,95);
        coverage->setText(n ? QString("%1/%2 reporting   ·   Median %3   ·   P95 %4   ·   Min %5   ·   Max %6   %7")
            .arg(n).arg(records).arg(range(d,p50),range(d,p95)).arg(shape.minimum[d]).arg(shape.maximum[d])
            .arg(d<3 ? "tokens" : "ms") : "No samples reported for this measure");
        for (int i=0;i<am_bin_count(0);i++) {
            auto bar=bars[i];
            bar->setVisible(i<am_bin_count(d));
            labels[i]->setVisible(i<am_bin_count(d));
            if (i>=am_bin_count(d)) continue;
            const qint64 count=volume ? shape.volume[d][i] : shape.bins[d][i];
            bar->setValue(total ? qRound(1000.*count/total) : 0);
            bar->setFormat(n ? QLocale().toString(count) : "—");
            bar->setToolTip(total ? QString("%1% of %2 · %3 records").arg(100.*count/total,0,'f',1)
                .arg(volume ? "tokens" : "reporting records").arg(shape.bins[d][i]) : "No volume");
            const QString style=QString("QProgressBar{background:#253344;border:0;border-radius:4px;color:white;text-align:center;font-weight:600;} QProgressBar::chunk{background:%1;border-radius:4px;}").arg(i==p95 ? "#a95332" : "#167364");
            if (bar->styleSheet()!=style) bar->setStyleSheet(style);
            labels[i]->setToolTip(range(d,i));
            labels[i]->setText(d ? range(d,i) : (i==am_bin_count(d)-1 ? QString(">1M") :
                QString("≤%1k").arg(am_bound(d,i)/1000)));
        }
    }
public:
    ModelProfilePanel() {
        auto body=new QVBoxLayout(this);
        body->setContentsMargins(8,3,8,4);
        auto header=new QHBoxLayout;
        dimension->addItems({"Input incl. reads","Output","Excl. reads","First token","Turn time","Total time"});
        dimension->setAccessibleName("Model record distribution");
        header->addWidget(dimension);
        measure->addItems({"Records","Tokens"});
        measure->setAccessibleName("Distribution measure");
        header->addWidget(measure);
        connect(measure,&QComboBox::currentIndexChanged,this,[this]{ render(); });
        header->addWidget(coverage,1);
        coverage->setToolTip("Median and P95 are ranges containing the 50th and 95th percentile records.");
        body->addLayout(header);
        auto grid=new QGridLayout;
        for (int i=0;i<am_bin_count(0);i++) {
            auto bar=new QProgressBar;
            bar->setRange(0,1000);
            bar->setFixedHeight(21);
            auto label=new QLabel;
            label->setAlignment(Qt::AlignCenter);
            label->setStyleSheet("color:#a6b9ca");
            bars<<bar; labels<<label;
            grid->addWidget(bar,0,i);
            grid->addWidget(label,1,i);
        }
        body->addLayout(grid);
        stats->setTextFormat(Qt::PlainText);
        stats->setWordWrap(true);
        stats->setTextInteractionFlags(Qt::TextSelectableByMouse);
        body->addWidget(stats);
        connect(dimension,&QComboBox::currentIndexChanged,this,[this]{ render(); });
        hide();
    }
    void inspect(const Metrics &b,qint64 from,qint64 until) {
        if (b.shape.isEmpty()) { hide(); return; }
        records=b.records;
        shape=b.shape.front();
        QStringList text;
        const auto speed=b.observedOutput(from,until);
        if (!speed.isEmpty()) text << QString("Observed output tok/s   ·   Last full minute %1   ·   Peak %2   ·   Average %3")
            .arg(speed["lastMinuteTPS"].toDouble(),0,'f',2).arg(speed["peakMinuteTPS"].toDouble(),0,'f',2)
            .arg(speed["averageTPS"].toDouble(),0,'f',2);
        if (b.samples.value("decode-tps")) text << QString("Decode %1 tok/s (%2 timed)")
            .arg(b.metric(12+detailNames().indexOf("decode-tps"))).arg(b.samples.value("decode-tps"));
        stats->setToolTip("Observed output combines all logged responses, including parallel work. Decode speed requires reported evaluation time.");
        if (b.priced) text << QString("API est. %1  ·  %2/%3 priced  ·  $%4/record").arg(b.money()).arg(b.priced).arg(records).arg(b.usd()/b.priced,0,'f',5);
        if (b.thinkingKnown) text << QString("Thinking %1 (%2/%3)").arg(b.thinking).arg(b.thinkingKnown).arg(records);
        if (b.writesKnown) text << QString("Writes %1 (%2/%3)").arg(b.write).arg(b.writesKnown).arg(records);
        if (b.samples.contains("completed")) text << QString("Stops %1 reported  ·  %2 limited  ·  %3 tool  ·  %4 blocked  ·  %5 failed")
            .arg(b.samples.value("completed")).arg(b.sums.value("limited")).arg(b.sums.value("tool-stop"))
            .arg(b.sums.value("blocked")).arg(b.sums.value("failed"));
        stats->setText(text.join("    •    "));
        stats->setVisible(!text.isEmpty());
        render();
        show();
    }
};
