#pragma once

#include "dashboardtheme.h"
#include <QtWidgets>
#include <cmath>

// All calculations, calendar labels, forecast ranges and explanatory text
// come from the authorized Swift day-history result. This view only chooses
// pixel positions within a separate zero-based domain for each series.
namespace PlanAllowance::Forecast {
inline QLabel *label(const QString &text,const QString &name="subtle") {
    auto *view=new QLabel;
    view->setObjectName(name);
    view->setTextFormat(Qt::PlainText);
    view->setText(text);
    view->setWordWrap(true);
    view->setSizePolicy(QSizePolicy::Ignored,QSizePolicy::Preferred);
    return view;
}
struct Amount {
    double points=-1,low=-1,high=-1,actual=-1;
    static double value(const QJsonValue &raw) {
        const auto n=raw.toDouble(-1);
        return qIsFinite(n) && n>=0 ? n : -1;
    }
    Amount(const QJsonObject &row,const QString &kind) {
        points=value(row["points"]);
        if (points<0) return;
        if (kind=="checks") actual=value(row["actual"]);
        if (kind!="days") return;
        const auto a=value(row["low"]),b=value(row["high"]);
        if (a>=0 && a<=points && b>=points) {low=a;high=b;}
    }
    double ceiling() const {return qMax(points,qMax(high,actual));}
};

class Meter final : public QWidget {
    Amount amount;
    double maximum;
public:
    Meter(Amount n,double upper):amount(n),maximum(upper) {
        setObjectName("forecastMeter");
        setFixedHeight(Dashboard::typeSize(amount.actual>=0 ? 12 : amount.low>=0 ? 11 : 5));
        setSizePolicy(QSizePolicy::Expanding,QSizePolicy::Fixed);
        setVisible(amount.points>=0);
    }
protected:
    void paintEvent(QPaintEvent *) override {
        if (amount.points<0 || maximum<0 || !width()) return;
        QPainter p(this);
        if (isRightToLeft()) {p.translate(width(),0);p.scale(-1,1);}
        const auto track=Dashboard::accessibility.increaseContrast ? QColor("#515966") : QColor("#344153");
        const double h=Dashboard::typeSize(5);
        const auto draw=[&](double n,double y,const QColor &tone) {
            p.fillRect(QRectF(0,y,width(),h),track);
            if (n>0 && maximum>0) p.fillRect(QRectF(0,y,width()*(n/maximum),h),tone);
        };
        draw(amount.points,amount.low>=0 ? height()-h : 0,Dashboard::activeColor());
        if (amount.actual>=0) draw(amount.actual,height()-h,Dashboard::systemColor());
        if (amount.high>amount.low && maximum>0) {
            const auto x=width()*(amount.low/maximum),end=width()*(amount.high/maximum);
            p.fillRect(QRectF(x,1,end-x,Dashboard::typeSize(2)),Dashboard::detailColor());
        }
    }
};

// Keep the entire clock in view. A missing hour has no mark; a measured
// zero is a hollow dot on the baseline. The reporter supplies clock labels.
class Hours final : public QWidget {
    Q_DISABLE_COPY_MOVE(Hours)
    Q_DECLARE_TR_FUNCTIONS(Hours)
    QJsonArray rows;
    double maximum;
    QLabel *reading;
    int selected=0;
    void select(int next) {
        if (next<0 || next>=rows.size()) return;
        selected=next;
        const auto row=rows.at(next).toObject();
        const auto description=row["label"].toString()+" · "+row["value"].toString()+" · "+row["detail"].toString();
        reading->setText(description);
        setAccessibleName(tr("Usual hour %1 of %2. %3").arg(selected+1).arg(rows.size()).arg(description));
        if (hasFocus()) {
            QAccessibleEvent changed(this,QAccessible::NameChanged);
            QAccessible::updateAccessibility(&changed);
        }
        update();
    }
protected:
    void mousePressEvent(QMouseEvent *event) override {
        if (event->button()!=Qt::LeftButton || width()<=0) return;
        select(int(event->position().x()*rows.size()/width()));
        setFocus(Qt::MouseFocusReason);
    }
    void keyPressEvent(QKeyEvent *event) override {
        switch (event->key()) {
        case Qt::Key_Left: select(selected-1);break;
        case Qt::Key_Right: select(selected+1);break;
        case Qt::Key_Home: select(0);break;
        case Qt::Key_End: select(int(rows.size())-1);break;
        default: QWidget::keyPressEvent(event);
        }
    }
    void paintEvent(QPaintEvent *) override {
        if (rows.isEmpty() || !width()) return;
        QPainter p(this);
        p.setRenderHint(QPainter::Antialiasing);
        const int pad=Dashboard::typeSize(6),baseline=height()-fontMetrics().height()-pad*2;
        const double step=double(width())/rows.size();
        const int every=qMax(1,int(std::ceil((fontMetrics().horizontalAdvance("00:00")+pad)/step)));
        const auto color=Dashboard::activeColor();
        p.setPen(Dashboard::plotGrid());
        p.drawLine(0,baseline,width(),baseline);
        for (int i=0;i<rows.size();++i) {
            const auto row=rows.at(i);
            const auto n=Amount::value(row["points"]);
            if (i==selected) {
                p.setPen(QPen(hasFocus() ? Dashboard::focusColor() : color,hasFocus() ? 2 : 1));
                p.setBrush(Dashboard::hoverColor());
                p.drawRoundedRect(QRectF(i*step+1,2,qMax(0.,step-2),baseline+1),3,3);
            }
            const double x=step*(i+0.5);
            if (n>0 && maximum>0) {
                const auto h=(baseline-pad)*(n/maximum);
                p.fillRect(QRectF(x-step*.31,baseline-h,step*.62,h),color);
            } else if (n==0) {
                p.setPen(QPen(color,1.5));
                p.setBrush(Dashboard::panelColor());
                p.drawEllipse(QPointF(x,baseline),2.,2.);
            }
            if (i%every==0) {
                const auto text=row["label"].toString();
                const auto labelWidth=fontMetrics().horizontalAdvance(text)+2;
                const auto start=qMax(0.,x-labelWidth/2.);
                if (start+labelWidth<=width()) {
                    p.setPen(Dashboard::detailColor());
                    p.drawText(QRectF(start,baseline+pad,labelWidth,fontMetrics().height()),Qt::AlignCenter,text);
                }
            }
        }
    }
public:
    Hours(QJsonArray entries,double upper,QLabel *details)
        :rows(std::move(entries)),maximum(upper),reading(details) {
        setObjectName("forecastClock");
        setFocusPolicy(Qt::StrongFocus);
        setFixedHeight(Dashboard::typeSize(115));
        setAccessibleDescription(tr("Use Left, Right, Home or End to inspect a clock hour."));
        setCursor(Qt::PointingHandCursor);
        int first=0;
        while (first<rows.size() && Amount::value(rows.at(first)["points"])<0) ++first;
        select(first<rows.size() ? first : 0);
    }
};

class Row final : public QAbstractButton {
    Q_DISABLE_COPY_MOVE(Row)
    Q_DECLARE_TR_FUNCTIONS(Row)
    QLabel *extra=nullptr,*arrow=nullptr;
    QScrollArea *scroll;
    QVBoxLayout *stack=new QVBoxLayout(this);
    void sync() {
        extra->setVisible(isChecked());
        arrow->setText(isChecked() ? QStringLiteral("▾") : QStringLiteral("▸"));
        updateGeometry();
        update();
    }
    void focusInEvent(QFocusEvent *event) override {
        QAbstractButton::focusInEvent(event);
        scroll->ensureWidgetVisible(this,5,8);
        update();
    }
    void keyPressEvent(QKeyEvent *event) override {
        switch (event->key()) {
        case Qt::Key_Enter:
        case Qt::Key_Return: click();return;
        case Qt::Key_Down:
        case Qt::Key_Up: focusNextPrevChild(event->key()==Qt::Key_Down);return;
        default: QAbstractButton::keyPressEvent(event);
        }
    }
    void paintEvent(QPaintEvent *) override {
        QPainter p(this);
        p.setRenderHint(QPainter::Antialiasing);
        if (hasFocus()) p.setPen(QPen(Dashboard::focusColor(),2)); else p.setPen(Qt::NoPen);
        p.setBrush(underMouse() || isChecked() ? Dashboard::hoverColor() : Dashboard::panelColor());
        p.drawRoundedRect(rect().adjusted(1,1,-1,-1),6,6);
    }
public:
    Row(QScrollArea *parentArea,const QJsonObject &row,Amount amount,double maximum)
        :scroll(parentArea) {
        setObjectName("forecastRow");
        setCheckable(true);
        setCursor(Qt::PointingHandCursor);
        setFocusPolicy(Qt::StrongFocus);
        setSizePolicy(QSizePolicy::Ignored,QSizePolicy::Preferred);
        const QString name=row["label"].toString(),value=row["value"].toString(),detail=row["detail"].toString();
        setAccessibleName(name+" · "+value);
        setAccessibleDescription(detail);
        setToolTip(Qt::convertFromPlainText(detail));
        stack->setContentsMargins(10,5,10,6);
        stack->setSpacing(3);
        auto *line=new QHBoxLayout;
        line->setSpacing(6);
        auto *date=label(name,"forecastLabel"),*reading=label(value,"forecastValue");
        reading->setAlignment(Qt::AlignRight|Qt::AlignVCenter);
        arrow=label({});
        arrow->setFixedWidth(Dashboard::typeSize(12));
        arrow->setWordWrap(false);
        line->addWidget(arrow);
        line->addSpacing(Dashboard::typeSize(5));
        line->addWidget(date,2);
        line->addWidget(reading,3);
        stack->addLayout(line);
        stack->addWidget(new Meter(amount,maximum));
        extra=label(detail.isEmpty() ? tr("No additional evidence for this reading.") : detail,"forecastEvidence");
        extra->setStyleSheet("color:"+Dashboard::detailColor().name()+";");
        stack->addWidget(extra);
        for (auto *child:findChildren<QWidget *>()) child->setAttribute(Qt::WA_TransparentForMouseEvents);
        connect(this,&QAbstractButton::toggled,this,&Row::sync);
        sync();
    }
    QSize sizeHint() const override {return stack->sizeHint();}
    QSize minimumSizeHint() const override {return {0,stack->minimumSize().height()};}
};

class Panel final : public QScrollArea {
    Q_DISABLE_COPY_MOVE(Panel)
    Q_DECLARE_TR_FUNCTIONS(Panel)
    static bool valid(const QJsonObject &forecast) {
        if (forecast["schema"]!=1 || !forecast["metrics"].isObject()) return false;
        for (const auto *key:{"title","detail","trend","accuracy","method"})
            if (!forecast[key].isString() || forecast[key].toString().size()>2048) return false;
        for (const auto *key:{"days","hours","checks"}) {
            if (!forecast[key].isArray()) return false;
            const QString kind=key;
            const auto rows=forecast[key].toArray();
            if (rows.size()>(kind=="days" ? 7 : kind=="hours" ? 24 : 14)) return false;
            for (QJsonValue row:rows)
                for (const auto *name:{"label","value","detail"})
                    if (!row[name].isString() || row[name].toString().size()>1024) return false;
        }
        return true;
    }
    void section(QVBoxLayout *layout,const QJsonObject &forecast,const QString &kind,const QString &title) {
        const bool days=kind=="days",hours=kind=="hours";
        auto *section=new QWidget;
        section->setObjectName("forecast-"+kind);
        auto *stack=new QVBoxLayout(section);
        stack->setContentsMargins(0,0,0,0);
        stack->setSpacing(3);
        if (!days) {
            auto *toggle=new QToolButton;
            toggle->setText(title);
            toggle->setAccessibleName(title);
            toggle->setObjectName("forecastToggle-"+kind);
            toggle->setToolButtonStyle(Qt::ToolButtonTextBesideIcon);
            toggle->setCheckable(true);
            toggle->setFocusPolicy(Qt::StrongFocus);
            toggle->setSizePolicy(QSizePolicy::Expanding,QSizePolicy::Preferred);
            toggle->setArrowType(isRightToLeft() ? Qt::LeftArrow : Qt::RightArrow);
            layout->addWidget(toggle);
            section->hide();
            connect(toggle,&QToolButton::toggled,section,[this,toggle,section](bool show) {
                section->setVisible(show);
                toggle->setArrowType(show ? Qt::DownArrow : isRightToLeft() ? Qt::LeftArrow : Qt::RightArrow);
                if (show) QTimer::singleShot(0,toggle,[this,toggle]{ensureWidgetVisible(toggle,5,55);});
            });
        }
        layout->addWidget(section);
        const auto entries=forecast[kind].toArray();
        double maximum=-1;
        bool range=false,actual=false;
        for (QJsonValue raw:entries) {
            const Amount n(raw.toObject(),kind);
            maximum=qMax(maximum,n.ceiling());
            range|=n.high>n.low;
            actual|=n.actual>=0;
        }
        QString note=hours ? tr("Average points per observed hour in the reporter’s time zone.") :
            days ? QString() :
                   tr("Past forecasts replayed using only earlier data.");
        if (range) note+=" "+tr("The thin line shows the typical miss range.");
        if (actual) note+=" "+tr("Top bar shows the forecast. Bottom bar shows observed use.");
        if (maximum>0) note+=" "+(hours ? tr("Scale 0–%1 pp/h.") : tr("Scale 0–%1 pp.")).arg(QLocale().toString(maximum,'g',6));
        if (!note.isEmpty()) stack->addWidget(label(note.trimmed()));
        if (hours && !entries.isEmpty()) {
            auto *value=label({},"forecastHourEvidence");
            stack->addWidget(new Hours(entries,maximum,value));
            stack->addWidget(value);
            stack->addWidget(label(tr("Select an hour or use the arrow keys. A hollow dot means zero. Gaps have no comparable readings.")));
        } else for (QJsonValue raw:entries) {
            const auto row=raw.toObject();
            stack->addWidget(new Row(this,row,Amount(row,kind),maximum));
        }
        if (entries.isEmpty()) stack->addWidget(label(tr("Not enough observations yet.")));
    }
public:
    Panel() {
        setObjectName("planForecast");
        setAccessibleName(tr("Plan forecast and observed patterns"));
        setWidgetResizable(true);
        setFrameShape(QFrame::NoFrame);
        setHorizontalScrollBarPolicy(Qt::ScrollBarAlwaysOff);
        setMinimumHeight(Dashboard::typeSize(280));
        setSizePolicy(QSizePolicy::Ignored,QSizePolicy::Expanding);
    }
    void clear() {
        if (auto *old=takeWidget()) delete old;
    }
    void display(const QJsonObject &days) {
        clear();
        auto *page=new QWidget;
        page->setSizePolicy(QSizePolicy::Ignored,QSizePolicy::Preferred);
        auto *layout=new QVBoxLayout(page);
        layout->setContentsMargins(1,4,8,6);
        layout->setSpacing(8);
        const auto data=days["forecast"].toObject();
        if (!valid(data)) {
            layout->addWidget(label(tr("No forecast in this report"),"chartTitle"));
            layout->addWidget(label(tr("Recorded days are still available. A forecast needs a supporting reporter and enough comparable readings.")));
        } else {
            if (days["historical"].toBool() && !data["title"].toString().contains("Historical"))
                layout->addWidget(label(tr("Historical outlook · Based on the saved report"),"chartTitle"));
            layout->addWidget(label(data["title"].toString(),"chartTitle"));
            layout->addWidget(label(data["detail"].toString()));
            section(layout,data,"days",tr("Next seven days"));
            layout->addWidget(label(data["trend"].toString(),"forecastTrend"));
            layout->addWidget(label(data["accuracy"].toString(),"forecastAccuracy"));
            section(layout,data,"hours",tr("Usual hours"));
            section(layout,data,"checks",tr("Forecast check"));
            layout->addWidget(label(data["method"].toString()));
        }
        layout->addStretch();
        setWidget(page);
        verticalScrollBar()->setValue(0);
    }
};
} // namespace PlanAllowance::Forecast
