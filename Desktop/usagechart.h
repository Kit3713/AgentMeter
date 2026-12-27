#pragma once
#include "meter.h"
#include <QtWidgets>
#include <algorithm>
#include <functional>

// Both input methods select half-open intervals in epoch minutes. Local date
// labels may repeat on a clock change, so keep all selection arithmetic in UTC.
class UsageChart final : public QWidget {
    Q_DECLARE_TR_FUNCTIONS(UsageChart)
    QList<qint64> values;
    qint64 start = 0, until = 0;
    int step = 1, selected = -1, current = -1;
    QString unit;
    QList<Bucket> buckets;

    int hit(qreal x) const {
        if (values.isEmpty() || width()<=0 || x<0 || x>=width()) return -1;
        return int(x*values.size()/width());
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
        setAccessibleDescription(selected<0
            ? tr("Use Left and Right to inspect intervals, Home and End to jump, Escape to clear.")
            : detail(selected));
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
        setMinimumHeight(115);
        setMouseTracking(true);
        setFocusPolicy(Qt::StrongFocus);
        setAccessibleName(tr("Usage timeline"));
        describe();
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
        for (auto [minute,n] : m.minutes.asKeyValueRange())
            if (minute >= start && minute < start+count*step && minute < until) buckets[(minute-start)/step].combine(n);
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
        const int labelWidth = fontMetrics().horizontalAdvance(step>30 ? "30 MMM" : "00:00") + 6;
        const double w = width()/double(values.size());
        const double peak = (std::max<qint64>)(1,*std::max_element(values.cbegin(),values.cend()));
        for (int j = 0; j < 4; ++j)
            p.fillRect(0,5+j*(height()-28)/3,width(),1,QColor("#2c3948"));
        for (int i = 0; i < values.size(); ++i) {
            if (i==selected) p.fillRect(QRectF(w*i,0,w,height()-23),QColor("#344e64"));
            const double h = (height()-28)*(std::max<qint64>)(0,values[i])/peak;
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
                p.fillRect(QRectF(w*i,height()-23-h,w-2,h),i==current ? QColor("#eab776") : QColor("#50cdb8"));
                if (values[i]<0 && buckets[i].records) p.fillRect(QRectF(w*i,height()-26,w-2,3),QColor("#eab776"));
            }
            if ((i%(std::max)(1,int(values.size()/(width()<450?3:4)))==0 && i*w<width()-labelWidth-50) || i==values.size()-1) {
                p.setPen(QColor("#acbdcd"));
                p.drawText(i==values.size()-1 ? width()-labelWidth : int(i*w),height()-3,
                           QDateTime::fromSecsSinceEpoch((start+i*step)*60).toString(step>30 ? "dd MMM" : "hh:mm"));
            }
        }
        if (hasFocus()) {
            p.setPen(QPen(palette().highlight().color(),2));
            p.drawRoundedRect(rect().adjusted(1,1,-1,-1),3,3);
        }
    }
};
