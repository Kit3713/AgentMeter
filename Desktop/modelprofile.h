#pragma once
#include "meter.h"
#include <QtWidgets>
#include <functional>

// In-window inspector for the model and exact interval selected in the table.
class ModelProfilePanel final : public QFrame {
    QComboBox *dimension=new QComboBox, *measure=new QComboBox;
    QLabel *stats=new QLabel, *coverage=new QLabel;
    QComboBox *compare=new QComboBox;
    QWidget *histogram=new QWidget, *pairView=new QWidget;
    QLabel *hint=new QLabel;
    QList<QLabel*> names, deltas;
    QList<QProgressBar*> values;
    QStringList alternatives;
    static AMModelTotals totals(const Bucket &m) {
        return {m.records,m.fresh,m.cached,m.output,m.priced,qRound64(m.usd()*1e9)/1e9,
            m.sums.value("ttft-ms"),m.samples.value("ttft-ms"),m.sums.value("turn-ms"),
            m.samples.value("turn-ms"),m.sums.value("limited"),m.samples.value("limited")};
    }
    static QString number(double value,int i) {
        if (i==4) return QString::number(value,'f',7);
        return QLocale().toString(value,'f',i==0 ? 0 : 2);
    }
    void renderPair(const Bucket &a,const Bucket &b) {
        auto left=totals(a),right=totals(b);
        for (int i=0;i<AM_COMPARISON_COUNT;i++) {
            const auto x=am_reading_with_cache(left,i,a.cacheKnown()), y=am_reading_with_cache(right,i,b.cacheKnown());
            const double maximum=qMax(x.value,y.value);
            const bool visible=x.value>=0 || y.value>=0;
            names[i]->setVisible(visible);
            deltas[i]->setVisible(visible);
            names[i]->setText(QString::fromLatin1(x.label));
            int col=0;
            for (auto r : {x,y}) {
                const auto records = col==0 ? left.records : right.records;
                auto bar=values[2*i+col++];
                bar->setVisible(visible);
                const QString coverage = i==3 ? QString("   ·   %1/%2").arg(r.samples).arg(records)
                                               : i ? QString("   ·   n %1").arg(r.samples) : QString();
                const QString text=r.value<0 ? QString("—") : number(r.value,i)+coverage;
                bar->setToolTip(QString("%1 of %2 records report this value").arg(r.samples).arg(records));
                bar->setValue(maximum>0 && r.value>0 ? qRound(1000.*r.value/maximum) : 0);
                bar->setFormat(text);
                bar->setAccessibleName(names[i]->text()+" "+(col==1?"selected ":"baseline ")+text);
            }
            const bool partialCache = i==3 && (x.samples<left.records || y.samples<right.records);
            deltas[i]->setToolTip(partialCache ? QString("Both models need complete cache readings to compare.") : QString());
            deltas[i]->setText(x.value<0 || y.value<0 || partialCache ? "—" :
                (x.value>y.value ? QString("+") : QString())+number(x.value-y.value,i));
        }
    }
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
        if (d < 0 || d >= AM_DIMENSIONS) return;
        const auto n=shape.samples[d];
        const auto unit=QString::fromLatin1(am_dimension_unit(d));
        measure->setVisible(d<3);
        const bool volume=d<3 && measure->currentIndex()==1;
        qint64 total=0;
        for (int i=0;i<am_bin_count(d);++i) total += volume ? shape.volume[d][i] : shape.bins[d][i];
        const auto p50=am_percentile_bin(&shape,d,50), p95=am_percentile_bin(&shape,d,95);
        coverage->setText(n ? QString("%1/%2 reporting   ·   Median %3   ·   P95 %4   ·   Min %5   ·   Max %6   %7")
            .arg(n).arg(records).arg(range(d,p50),range(d,p95)).arg(shape.minimum[d]).arg(shape.maximum[d])
            .arg(unit) + QString("   ·   P90 %1   ·   P99 %2")
                .arg(range(d,am_percentile_bin(&shape,d,90)),range(d,am_percentile_bin(&shape,d,99)))
            : "No samples reported for this measure");
        for (int i=0;i<am_bin_count(0);i++) {
            auto bar=bars[i];
            bar->setVisible(i<am_bin_count(d));
            labels[i]->setVisible(i<am_bin_count(d));
            if (i>=am_bin_count(d)) continue;
            const qint64 count=volume ? shape.volume[d][i] : shape.bins[d][i];
            bar->setValue(total ? qRound(1000.*count/total) : 0);
            bar->setFormat(n ? QLocale().toString(count) : "—");
            const auto interval=range(d,i)+" "+unit;
            const auto detail=total ? QString("%1% of %2 · %3 records").arg(100.*count/total,0,'f',1)
                .arg(volume ? "tokens" : "reporting records").arg(shape.bins[d][i]) : "No volume";
            bar->setToolTip(interval+" · "+detail);
            bar->setAccessibleName(dimension->currentText()+" · "+bar->toolTip());
            const QString style=QString("QProgressBar{background:#253344;border:0;border-radius:4px;color:white;text-align:center;font-weight:600;} QProgressBar::chunk{background:%1;border-radius:4px;}").arg(i==p95 ? "#a95332" : "#167364");
            if (bar->styleSheet()!=style) bar->setStyleSheet(style);
            labels[i]->setToolTip(interval);
            labels[i]->setText(d ? range(d,i) : (i==am_bin_count(d)-1 ? QString(">1M") :
                QString("≤%1k").arg(am_bound(d,i)/1000)));
        }
    }
public:
    ModelProfilePanel() {
        auto body=new QVBoxLayout(this);
        body->setContentsMargins(8,3,8,4);
        auto top=new QHBoxLayout;
        hint->setTextFormat(Qt::PlainText);
        hint->setSizePolicy(QSizePolicy::Ignored,QSizePolicy::Preferred);
        compare->setObjectName("modelCompare");
        compare->setAccessibleName("Compare selected model with");
        compare->setSizeAdjustPolicy(QComboBox::AdjustToMinimumContentsLengthWithIcon);
        compare->setMinimumContentsLength(14);
        top->addWidget(hint,1);
        top->addWidget(new QLabel("Compare with"));
        top->addWidget(compare,1);
        body->addLayout(top);
        auto rows=new QGridLayout(pairView);
        rows->setContentsMargins(0,0,0,0);
        rows->setVerticalSpacing(3);
        rows->setColumnStretch(1,1);
        rows->setColumnStretch(2,1);
        for (int i=0;i<AM_COMPARISON_COUNT;i++) {
            auto label=new QLabel;
            names<<label; rows->addWidget(label,i,0);
            for (int j=1;j<=2;j++) {
                auto bar=new QProgressBar;
                bar->setRange(0,1000);
                bar->setFixedHeight(18);
                bar->setStyleSheet(QString("QProgressBar{background:#253344;border:0;border-radius:3px;color:white;text-align:center;} QProgressBar::chunk{background:%1;border-radius:3px;}").arg(j==1?"#15695e":"#56419b"));
                values<<bar; rows->addWidget(bar,i,j);
            }
            auto delta=new QLabel;
            if (i==3) delta->setObjectName("cacheDelta");
            delta->setAlignment(Qt::AlignRight|Qt::AlignVCenter);
            deltas<<delta; rows->addWidget(delta,i,3);
        }
        auto footnote=new QLabel("Selected − baseline   ·   % in points   ·   n = reporting records   ·   API estimates   ·   Workloads may differ");
        footnote->setWordWrap(true);
        footnote->setToolTip("Difference = selected minus baseline. A dash indicates an unavailable measurement.");
        rows->addWidget(footnote,AM_COMPARISON_COUNT,0,1,4);
        pairView->setSizePolicy(QSizePolicy::Expanding,QSizePolicy::Fixed);
        setSizePolicy(QSizePolicy::Expanding,QSizePolicy::Maximum);
        body->addWidget(pairView);
        auto plots=new QVBoxLayout(histogram);
        plots->setContentsMargins(0,0,0,0);
        body->addWidget(histogram);
        auto header=new QHBoxLayout;
        for (int d=0; d<AM_DIMENSIONS; ++d)
            dimension->addItem(QString::fromLatin1(am_dimension_title(d)),QString::fromLatin1(am_dimension(d)));
        dimension->setObjectName("modelDistribution");
        dimension->setAccessibleName("Model record distribution");
        header->addWidget(dimension);
        measure->addItems({"Records","Tokens"});
        measure->setAccessibleName("Distribution measure");
        header->addWidget(measure);
        connect(measure,&QComboBox::currentIndexChanged,this,[this]{ render(); });
        header->addWidget(coverage,1);
        coverage->setObjectName("modelCoverage");
        coverage->setToolTip("Percentiles are ranges containing the ranked records. Speed bins use individual requests. "
                             "Weighted rates use total timed tokens divided by their measured durations.");
        coverage->setWordWrap(true);
        coverage->setSizePolicy(QSizePolicy::Ignored,QSizePolicy::Preferred);
        plots->addLayout(header);
        auto grid=new QGridLayout;
        for (int i=0;i<am_bin_count(0);i++) {
            auto bar=new QProgressBar;
            bar->setRange(0,1000);
            bar->setFixedHeight(21);
            bar->setSizePolicy(QSizePolicy::Ignored,QSizePolicy::Fixed);
            grid->setColumnStretch(i,1);
            auto label=new QLabel;
            label->setAlignment(Qt::AlignCenter);
            label->setStyleSheet("color:#a6b9ca");
            bars<<bar; labels<<label;
            grid->addWidget(bar,0,i);
            grid->addWidget(label,1,i);
        }
        plots->addLayout(grid);
        stats->setTextFormat(Qt::PlainText);
        stats->setWordWrap(true);
        stats->setTextInteractionFlags(Qt::TextSelectableByMouse);
        plots->addWidget(stats);
        connect(dimension,&QComboBox::currentIndexChanged,this,[this]{ render(); });
        hide();
    }
    bool comparing() const { return !isHidden() && !pairView->isHidden(); }
    void onComparison(std::function<void()> update) {
        connect(compare,&QComboBox::currentIndexChanged,this,[update]{ update(); });
    }
    void inspect(const Metrics &b,qint64 from,qint64 until,const QString &selected,
                 const QMap<QString,Metrics> &groups,qint64 first,qint64 end) {
        QStringList options;
        for (auto [key,m] : groups.asKeyValueRange()) {
            if (key==selected) continue;
            if (first>=0) {
                auto it=m.minutes.lowerBound(first);
                if (it==m.minutes.cend() || it.key()>=end) continue;
            }
            options<<key;
        }
        if (alternatives!=options || compare->count()==0) {
            const auto previous=compare->currentData().toString();
            QSignalBlocker quiet(compare);
            alternatives=options;
            compare->clear();
            compare->addItem("No comparison");
            for (const auto &key : options) compare->addItem(key,key);
            compare->setCurrentIndex(qMax(0,compare->findData(previous)));
        }
        compare->setEnabled(!options.isEmpty());
        hint->setText(selected);
        hint->setToolTip(selected);
        compare->setToolTip(compare->currentText());
        const auto peer=groups.constFind(compare->currentData().toString());
        const bool paired=compare->currentIndex()>0 && peer!=groups.cend();
        pairView->setVisible(paired);
        histogram->setVisible(!paired);
        if (paired && b.records) {
            renderPair(b,first<0 ? peer.value() : peer->slice(first,end));
            show();
            return;
        }
        if (b.shape.isEmpty()) { hide(); return; }
        records=b.records;
        shape=b.shape.front();
        QStringList text;
        const auto speed=b.observedOutput(from,until);
        if (!speed.isEmpty()) text << QString("Observed output tok/s   ·   Last full minute %1   ·   Peak %2   ·   Average %3")
            .arg(speed["lastMinuteTPS"].toDouble(),0,'f',2).arg(speed["peakMinuteTPS"].toDouble(),0,'f',2)
            .arg(speed["averageTPS"].toDouble(),0,'f',2);
        if (b.samples.value("prefill-tps")) text << QString("Prefill %1 tok/s (%2 timed)")
            .arg(b.metric(12+detailNames().indexOf("prefill-tps"))).arg(b.samples.value("prefill-tps"));
        if (b.samples.value("decode-tps")) text << QString("Decode %1 tok/s (%2 timed)")
            .arg(b.metric(12+detailNames().indexOf("decode-tps"))).arg(b.samples.value("decode-tps"));
        if (b.samples.value("reported-tps")) text << QString("Mean reported %1 tok/s (%2 requests)")
            .arg(b.metric(12+detailNames().indexOf("reported-tps"))).arg(b.samples.value("reported-tps"));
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
