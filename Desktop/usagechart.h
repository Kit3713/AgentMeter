#pragma once
#include "dashboardtheme.h"
#include "meter.h"
#include <QtWidgets>
#include <algorithm>
#include <functional>

// Both input methods select half-open intervals in epoch minutes. Local date
// labels may repeat on a clock change, so keep all selection arithmetic in UTC.
class UsageChart final : public QWidget {
    Q_DECLARE_TR_FUNCTIONS(UsageChart)
    Q_DISABLE_COPY_MOVE(UsageChart)
    QList<qint64> values;
    qint64 start = 0, until = 0;
    int step = 1, selected = -1, current = -1;
    QString unit;
    QList<Bucket> buckets;
    bool overview = false;

    int leftEdge() const { return overview && width() >= 305 ? Dashboard::typeSize(50) : 0; }
    static QString tick(double amount)
    {
        static const QStringList units = {"","K","M","B","T"};
        int i = 0;
        while (i < 4 && amount >= 1000.) { ++i; amount /= 1000.; }
        return QLocale().toString(amount,'f', i && amount < 100. ? 1 : 0) + units.at(i);
    }

    int hit(qreal x) const {
        if (values.isEmpty() || width()<=leftEdge() || x<leftEdge() || x>=width()) return -1;
        return int((x-leftEdge()) * values.size() / (width()-leftEdge()));
    }
    QString detail(int i) const {
        if (i<0 || i>=values.size()) return {};
        const auto time = QDateTime::fromSecsSinceEpoch((start+i*step)*60);
        const auto stamp = time.toString("dd MMM hh:mm t");
        if (i>current) return tr("%1 · Future interval").arg(stamp);
        const auto &bucket = buckets[i];
        if (!bucket.records) return tr("%1 · No recorded responses").arg(stamp);
        const auto value = unit=="API cost" ? bucket.money() :
                           values[i]<0 ? QString("—") : QLocale().toString(values[i]);
        return tr("%1 · %2 %3").arg(stamp,unit,value) +
               tr("\nFresh %1 · Read %2 · Out %3").arg(bucket.fresh).arg(bucket.cacheReadsLabel()).arg(bucket.output) +
               tr("\nRecords %1 · Writes reported %2 · Thinking reported %3")
                   .arg(bucket.records).arg(bucket.writesKnown).arg(bucket.thinkingKnown) +
               "\n" + bucket.cacheCoverage();
    }
    void describe() {
        const auto instructions=tr("Use Left and Right to inspect intervals, Home and End to jump, Escape to clear.");
        setAccessibleDescription(selected>=0 ? detail(selected) :
            (current>=0 ? detail(current)+"\n" : QString()) + instructions);
    }
    void selectInterval(int i) {
        if (!inspect || i>current || i>=values.size() || i==selected) return;
        selected = i;
        describe();
        update();
        const auto t = start+qint64(i)*step;
        if (i<0) inspect(-1,-1);
        else inspect(t,(std::min)(t+step,until));
    }

public:
    std::function<void(qint64,qint64)> inspect;
    UsageChart() {
        setMinimumHeight(100);
        setMouseTracking(true);
        setFocusPolicy(Qt::StrongFocus);
        setAccessibleName(tr("Usage timeline"));
        describe();
    }
    void setOverview(bool enabled) { overview = enabled; }
    qint64 peakValue() const
    {
        return values.isEmpty() ? 0 : (std::max<qint64>)(0,*std::max_element(values.cbegin(),values.cend()));
    }
    void clear() { selected=-1; describe(); update(); }
    void set(const Metrics &m, qint64 now, int interval, int metric, const QString &label, qint64 pinned, qint64 anchor)
    {
        step = (std::max)(1,interval);
        until = now/60+1;
        start = anchor>=0 ? anchor : (now/60/step - 59)*step;
        int count = 60;
        if (anchor>=0) {
            count = int(std::clamp<qint64>((until-start+step-1)/step,1,60));
        } else if (interval==30) {
            const auto day=QDateTime::fromSecsSinceEpoch(now).date();
            start=day.startOfDay().toSecsSinceEpoch()/60;
            count=(std::max)(1,int((day.addDays(1).startOfDay().toSecsSinceEpoch()/60-start+step-1)/step));
        }
        current = until>start ? (std::min)(count-1,int((until-1-start)/step)) : -1;
        unit = label;
        selected = pinned>=start && pinned<until && pinned<start+count*step ? int((pinned-start)/step) : -1;
        buckets.fill(Bucket{},count);
        values.fill(0,count);
        const auto finish = (std::min)(start + qint64(count)*step,until);
        for (auto point = m.minutes.lowerBound(start); point != m.minutes.cend() && point.key() < finish; ++point)
            buckets[(point.key() - start)/step].combine(point.value());
        for (int i=0;i<count;++i) values[i] = buckets[i].metric(metric);
        describe();
        update();
    }

protected:
    void mousePressEvent(QMouseEvent *event) override {
        if (event->button()!=Qt::LeftButton) { QWidget::mousePressEvent(event); return; }
        const int i = hit(event->position().x());
        if (i>=0) selectInterval(selected==i ? -1 : i);
    }
    void mouseMoveEvent(QMouseEvent *event) override {
        if (Dashboard::accessibility.quietLiveUpdates) return;
        QToolTip::showText(event->globalPosition().toPoint(),detail(hit(event->position().x())),this);
    }
    void keyPressEvent(QKeyEvent *event) override {
        if (!inspect || current<0) { QWidget::keyPressEvent(event); return; }
        switch (event->key()) {
        case Qt::Key_Left: selectInterval(selected<0 ? current : (std::max)(0,selected-1)); return;
        case Qt::Key_Right: selectInterval(selected<0 ? 0 : (std::min)(current,selected+1)); return;
        case Qt::Key_Home: selectInterval(0); return;
        case Qt::Key_End: selectInterval(current); return;
        case Qt::Key_Escape:
            if (selected>=0) { selectInterval(-1); return; }
            break;
        default: break;
        }
        QWidget::keyPressEvent(event);
    }
    void paintEvent(QPaintEvent *) override
    {
        if (values.isEmpty()) return;
        QPainter p(this);
        auto type = font();
        type.setPixelSize(Dashboard::typeSize(12));
        p.setFont(type);
        const int labelWidth = p.fontMetrics().horizontalAdvance(step>30 ? "30 MMM" : "00:00") + 12;
        const int edge = leftEdge();
        const int plotWidth = width() - edge;
        const double w = plotWidth/double(values.size());
        const double barWidth = (std::max)(1., w - (w > 6 ? 2.5 : 1.));
        const double peak = (std::max<qint64>)(1, peakValue());
        const int baseline = height() - p.fontMetrics().height() - 9;
        p.setPen(Dashboard::muted);
        int top=5;
        if (current>=0 && (Dashboard::accessibility.showChartValues || selected>=0)) {
            const auto value=detail(selected<0 ? current : selected).section('\n',0,0);
            p.setPen(Dashboard::text);
            p.drawText(0,top+p.fontMetrics().ascent(),p.fontMetrics().elidedText(value,Qt::ElideMiddle,width()));
            top+=p.fontMetrics().height()+3;
        }
        if (top>=baseline) return;
        for (int j = 0; j <= 4; ++j) {
            const int y = top + j*(baseline-top)/4;
            p.fillRect(edge,y,plotWidth,1,Dashboard::plotGrid());
            if (edge && j % 2 == 0 && peakValue())
                p.drawText(QRect(0,y-7,edge-8,16),Qt::AlignVCenter|Qt::AlignRight,tick(peak * (4-j)/4.));
        }
        const auto accent = Dashboard::activeColor();
        auto dim = accent;
        dim.setAlpha(125);
        QLinearGradient fill(0,top,0,baseline);
        fill.setColorAt(0,accent);
        fill.setColorAt(1,dim);
        for (int i = 0; i < values.size(); ++i) {
            if (i==selected) p.fillRect(QRectF(edge+w*i,top,w,baseline-top+2),QColor("#405266"));
            const auto x = edge + w * i + (w - barWidth) / 2;
            const double h = (baseline-top)*(std::max<qint64>)(0,values.at(i))/peak;
            const auto &bucket = buckets.at(i);
            if (overview && h > 0) {
                p.fillRect(QRectF(x, baseline-h, barWidth, h),fill);
            } else if (unit=="Total" && values.at(i)>0) {
                double bottom = baseline;
                const auto segment = [&](qint64 n, const QColor &color) {
                    const double size = h*n/values.at(i);
                    bottom -= size;
                    if (size > 0.) p.fillRect(QRectF(x,bottom,barWidth,size),color);
                };
                segment(bucket.fresh,Dashboard::fresh);
                segment(bucket.cached,Dashboard::cached);
                segment(bucket.output,Dashboard::output);
            } else {
                if (h>0) p.fillRect(QRectF(x,baseline-h,barWidth,h),i==current ? Dashboard::warning : Dashboard::fresh);
                if (values.at(i)<0 && bucket.records)
                    p.fillRect(QRectF(x,baseline-3,barWidth,3),Dashboard::warning);
            }
            if (i == selected) p.fillRect(QRectF(x,top,barWidth,2),Dashboard::text);
        }
        const int labels = (std::min)(int(values.size()),std::clamp(plotWidth / (labelWidth + 20), 2, overview ? 3 : 5));
        p.setPen(Dashboard::muted);
        for (int i=0; i<labels; ++i) {
            const int bin = labels == 1 ? 0 : int((values.size()-1)*i/(labels-1));
            if (i && !bin) continue;
            const auto local = QDateTime::fromSecsSinceEpoch((start + qint64(bin)*step)*60);
            const auto text = QLocale().toString(local, step > 30 ? "dd MMM" : "HH:mm");
            const int length = p.fontMetrics().horizontalAdvance(text);
            const int offset = std::clamp(edge + int((bin+.5)*w)-length/2, 0, (std::max)(0,width()-length));
            p.drawText(offset, height()-3, text);
        }
        if (hasFocus()) {
            p.setPen(QPen(Dashboard::activeColor(),2));
            p.drawRoundedRect(rect().adjusted(1,1,-1,-1),3,3);
        }
    }
};
