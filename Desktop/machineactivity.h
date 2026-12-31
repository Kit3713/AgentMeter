#pragma once
#include <QtWidgets>
#include "dashboardtheme.h"
#include "performance.h"
#include "navigation.h"
#include "machineview.h"
#include <functional>
#include <utility>

namespace Dashboard {

// Runtime service counters can overlap the process table. Keep the two
// sources independent even when their display names are identical.
inline QWidget *machineServices(QWidget *parent,const QJsonObject &panel)
{
    const auto rows=panel.value("services").toArray();
    if (rows.isEmpty()) return nullptr;
    auto *frame=new QFrame(parent);
    frame->setObjectName("metrics");
    frame->setAccessibleName(QObject::tr("Runtime services"));
    auto *grid=new QGridLayout(frame);
    auto add=[&](int row,int column,const QString &text,int span=1) {
        auto *label=new QLabel(frame);
        label->setTextFormat(Qt::PlainText);
        label->setText(text);
        label->setObjectName(row==0 ? "chartTitle":row==1 || span>1 ? "subtle":"");
        label->setWordWrap(true);
        label->setMinimumWidth(0);
        label->setSizePolicy(QSizePolicy::Ignored,QSizePolicy::Preferred);
        label->setAlignment(Qt::AlignVCenter|(column>0 ? Qt::AlignRight:Qt::AlignLeft));
        grid->addWidget(label,row,column,1,span);
    };
    add(0,0,QObject::tr("Runtime services"),5);
    const QStringList header{QObject::tr("Service"),QObject::tr("CPU"),QObject::tr("Memory"),
                             QObject::tr("Reads"),QObject::tr("Writes")};
    for (int i=0;i<5;++i) {
        add(1,i,header[i]);
        grid->setColumnStretch(i,i==0 ? 2:1);
    }
    int line=2;
    for (const auto &item:rows) {
        const auto cells=item.toObject().value("cells").toArray();
        if (cells.size()!=5) continue;
        for (int i=0;i<5;++i) add(line,i,cells[i].toString());
        ++line;
    }
    if (!panel.value("serviceNote").toString().isEmpty())
        add(line,0,panel.value("serviceNote").toString(),5);
    return frame;
}

// Display-only timeline. The Swift engine chooses the period, measurements,
// units and scope. Keep the timestamps so missing minutes stay visible.
class MachineActivityChart final : public QWidget {
    Q_DISABLE_COPY_MOVE(MachineActivityChart)
    Q_DECLARE_TR_FUNCTIONS(MachineActivityChart)
    using Point=Performance::Point;
    QList<Point> points;
    Performance::TimeBuckets buckets;
    Performance::Scope presentation=Performance::Scope::Standard;
    QString title,aiLabel;
    QColor color;
    bool bars=false,percent=false;
    int current=-1, pinned=-1, peak=0;
    double high=0;

    QString time(int index) const {
        return QLocale().toString(QDateTime::fromSecsSinceEpoch(points[index].at),QLocale::ShortFormat);
    }
    QString reading(int index) const {
        return time(index) + " · " + points[index].label;
    }
    QString description() const {
        if (points.isEmpty()) return tr("No measured samples yet");
        if (current>=0) return reading(current);
        return tr("Latest %1 · Peak %2. Use the arrow keys to inspect the samples and Escape to clear.")
            .arg(reading(int(points.size())-1),points[peak].label);
    }
    void select(int index) {
        if (index==current) return;
        current=index;
        setAccessibleDescription(description());
        update();
    }
    void inspect(double x) {
        if (points.isEmpty()) return;
        if (presentation!=Performance::Scope::Standard) {
            select(Performance::nearest(points,x,width(),presentation,percent,buckets,bars));
            return;
        }
        const auto desired=qBound(0.,(x-12.)/qMax(1.,width()-24.),1.);
        select(buckets.nearest(int(points.size()),desired,[this](int i){return points[i].at;},bars));
    }
    void mousePressEvent(QMouseEvent *e) override {
        if (e->button()==Qt::LeftButton) {
            inspect(e->position().x());
            if (selected && current>=0) selected(points[current].at);
        }
        else QWidget::mousePressEvent(e);
    }
    void mouseMoveEvent(QMouseEvent *e) override {
        if (accessibility.quietLiveUpdates) return;
        inspect(e->position().x());
        if (presentation!=Performance::Scope::Standard && current>=0)
            QToolTip::showText(e->globalPosition().toPoint(),
                Qt::convertFromPlainText(title+"\n"+reading(current)),this);
        else if (current<0) QToolTip::hideText();
    }
    void leaveEvent(QEvent *event) override {
        if (!accessibility.quietLiveUpdates &&
            (selected || (presentation!=Performance::Scope::Standard && !hasFocus()))) select(pinned);
        QWidget::leaveEvent(event);
    }
    void keyPressEvent(QKeyEvent *e) override {
        const int last=int(points.size())-1;
        if (last<0) return QWidget::keyPressEvent(e);
        switch (e->key()) {
        case Qt::Key_Left: select(current<0 ? last : qMax(0,current-1)); break;
        case Qt::Key_Right: select(qMin(last,current+1)); break;
        case Qt::Key_Home: select(0); break;
        case Qt::Key_End: select(last); break;
        case Qt::Key_Escape: select(-1); break;
        default: QWidget::keyPressEvent(e); return;
        }
        if (selected) selected(current<0 ? 0 : points[current].at);
        e->accept();
    }
    void paintEvent(QPaintEvent *) override {
        if (points.isEmpty()) return;
        if (presentation!=Performance::Scope::Standard) {
            Performance::drawPlot(this,points,title,presentation,percent,bars,current,
                                  objectName()!="machinePowerPlot",aiLabel,buckets);
            return;
        }
        QPainter p(this);
        p.setRenderHint(QPainter::Antialiasing);
        auto small=font();
        small.setPixelSize(typeSize(13));
        p.setFont(small);
        const auto fm=p.fontMetrics();
        const int h=fm.height(), w=qMax(1,width()-24), bottom=height()-h-8;
        p.setPen(hasFocus()? activeColor():plotGrid());
        p.drawRoundedRect(rect().adjusted(1,1,-1,-1),8,8);
        p.setPen(text);
        p.drawText(12,5+fm.ascent(),fm.elidedText(title,Qt::ElideRight,w));
        p.setPen(current<0? muted:color);
        QStringList details;
        if (current>=0) {
            details << time(current) << points[current].label;
        } else {
            if (accessibility.showChartValues) details << tr("Latest %1").arg(points.constLast().label);
            details << tr("Peak %1").arg(points[peak].label);
        }
        // Preserve both readings at large text sizes. Eliding the middle
        // of a combined label could omit the peak or part of a number.
        const auto combined=details.join(" · ");
        if (fm.horizontalAdvance(combined)<=w) details=QStringList{combined};
        int labelY=7+h;
        for (const auto &detail:details) {
            p.drawText(12,labelY+fm.ascent(),fm.elidedText(detail,Qt::ElideRight,w));
            labelY+=h;
        }
        const int top=labelY+4;
        if (bottom<=top) return;
        p.setPen(plotGrid());
        for (int i=0;i<=3;++i) {
            const int y=top+(bottom-top)*i/3;
            p.drawLine(12,y,12+w,y);
        }
        QPointF previous;
        for (int i=0;i<points.size();++i) {
            const auto &point=points.at(i);
            const QPointF pos(12.+Performance::position(points,i)*w,bottom-qMin(1.,point.value/high)*(bottom-top));
            p.setPen(QPen(color,1.75));
            if (bars) {
                const auto barWidth=Performance::barWidth(points,i,w,12.,.66,buckets);
                p.fillRect(QRectF(pos.x()-barWidth/2,pos.y(),barWidth,qMax(1.,bottom-pos.y())),color);
            } else {
                if (i>0 && !point.breakBefore && buckets.adjacent(points.at(i-1).at,point.at))
                    p.drawLine(previous,pos);
                p.drawEllipse(pos,1.,1.);
            }
            previous=pos;
            if (i==current) {
                p.setPen(QPen(text,1,Qt::DashLine));
                p.drawLine(QPointF(pos.x(),top),QPointF(pos.x(),bottom));
                p.setBrush(color);
                p.drawEllipse(pos,3.,3.);
                p.setBrush(Qt::NoBrush);
            }
        }
        p.setPen(muted);
        const auto first=time(0), last=time(int(points.size())-1);
        p.drawText(12,height()-5,fm.elidedText(first,Qt::ElideRight,w));
        if (points.size()>1 && fm.horizontalAdvance(first+last)+12<w)
            p.drawText(width()-12-fm.horizontalAdvance(last),height()-5,last);
    }
public:
    std::function<void(qint64)> selected;
    void pin(qint64 time) {
        pinned=-1;
        for (int i=0;i<points.size();++i) {
            if (points[i].at==time) { pinned=i; break; }
        }
        select(pinned);
    }
    MachineActivityChart(const QJsonObject &chart,const QColor &tint,QWidget *parent,
                         Performance::Scope scope=Performance::Scope::Standard)
        : QWidget(parent),presentation(scope),title(chart.value("title").toString()),color(tint),bars(chart.value("bars").toBool()) {
        const auto data=chart.value("points").toArray();
        buckets=Performance::TimeBuckets::fromChart(chart);
        bool gap=false;
        for (const auto &raw:data) {
            const auto item=raw.toObject();
            const auto t=item.value("time").toInteger(), last=points.isEmpty()?qint64(0):points.constLast().at;
            const auto v=item.value("value").toDouble(-1);
            if (t<=last || v<0 || !qIsFinite(v)) { gap=true; continue; }
            if (!points.isEmpty() && v>points[peak].value) peak=int(points.size());
            const auto linked=item.value("linked").toDouble(-1);
            points.append(Point{t,v,item.value("text").toString(),
                                scope==Performance::Scope::Power && linked>=0 && linked<=v ? linked : -1,gap});
            gap=false;
            high=qMax(high,v);
        }
        buckets.observe(int(points.size()),[this](int i){return points[i].at;});
        percent=chart.value("style")=="%";
        if (percent) high=qMax(100.,high);
        else if (high<=0) high=1;
        setMinimumHeight(typeSize(scope==Performance::Scope::Power ? 154 :
                                  scope==Performance::Scope::Standard ? 146 : 134));
        setSizePolicy(QSizePolicy::Expanding,QSizePolicy::Preferred);
        setMouseTracking(true);
        setFocusPolicy(Qt::StrongFocus);
        // A timeline can span different system sources. Only its AI trace
        // inherits the estimate caption, never the latest sensor's origin.
        if (scope==Performance::Scope::Power && std::any_of(points.cbegin(),points.cend(),
                [](const Point &point){return point.linked>=0;}))
            aiLabel=chart.value("aiLabel").toString();
        setAccessibleName(aiLabel.isEmpty() ? title : title+" · "+aiLabel);
        setAccessibleDescription(description());
    }
};

// Every value and evidence label comes from the same Swift presentation.
// No prices, wattage assumptions or scope arithmetic are applied here.
class MachinePowerPanel final : public QFrame {
    Q_DISABLE_COPY_MOVE(MachinePowerPanel)
    Q_DECLARE_TR_FUNCTIONS(MachinePowerPanel)
    QBoxLayout *details=nullptr;
    QBoxLayout *powerHeader=nullptr;
    QBoxLayout *localHeader=nullptr;
    QBoxLayout *totals=nullptr;
    struct Reading { QBoxLayout *layout; QLabel *name,*number; };
    QList<Reading> values;
    QLabel *source=nullptr;
    QString evidence;
    QTimer expiry;
    static QLabel *line(const QString &text,const char *style="subtle") {
        auto *label=new QLabel;
        label->setObjectName(style);
        label->setTextFormat(Qt::PlainText);
        label->setText(text);
        label->setWordWrap(true);
        label->setMinimumWidth(0);
        label->setSizePolicy(QSizePolicy::Ignored,QSizePolicy::Preferred);
        label->setTextInteractionFlags(Qt::TextSelectableByMouse|Qt::TextSelectableByKeyboard);
        return label;
    }
    // Preserve the source next to each quantity even when the estimate
    // caption or a large font no longer fits in a third of the card.
    void arrange() {
        const auto orient=[](QBoxLayout *row,bool stack) {
            const auto direction=stack ? QBoxLayout::TopToBottom:QBoxLayout::LeftToRight;
            if (row->direction()!=direction) row->setDirection(direction);
        };
        if (localHeader) orient(localHeader,width()<typeSize(430));
        if (totals && !values.isEmpty()) {
            int widest=0;
            for (const auto &value:std::as_const(values)) {
                for (const auto *field:{value.name,value.number})
                    widest=qMax(widest,field->fontMetrics().horizontalAdvance(field->text())+4);
            }
            const auto room=contentsRect().marginsRemoved(layout()->contentsMargins()).width();
            const int count=int(values.size()), needed=widest*count+(count-1)*10;
            const bool compact=room<needed;
            const bool below=width()<typeSize(720) || (room-details->spacing())*6/11<needed;
            orient(details,below);
            if (compact!=(totals->direction()==QBoxLayout::TopToBottom)) {
                totals->setDirection(compact ? QBoxLayout::TopToBottom:QBoxLayout::LeftToRight);
                totals->setSpacing(compact ? 3:10);
                for (const auto &value:std::as_const(values)) {
                    value.layout->setDirection(compact ? QBoxLayout::LeftToRight:QBoxLayout::TopToBottom);
                    value.layout->setSpacing(compact ? 8:1);
                    value.layout->setStretch(0,compact ? 1:0);
                    value.number->setAlignment((compact ? Qt::AlignTrailing:Qt::AlignLeading)|Qt::AlignVCenter);
                }
            }
        }
        if (powerHeader) {
            const bool stacked=width()<typeSize(690);
            orient(powerHeader,stacked);
            if (powerHeader->stretch(1)!=(stacked ? 0:1)) powerHeader->setStretch(1,stacked ? 0:1);
            const auto align=(stacked ? Qt::AlignLeft:Qt::AlignRight)|Qt::AlignVCenter;
            if (source->alignment()!=align) source->setAlignment(align);
        }
    }
    bool event(QEvent *event) override {
        const bool result=QFrame::event(event);
        if (event->type()==QEvent::Resize || event->type()==QEvent::LayoutRequest) arrange();
        return result;
    }
    void historical() {
        source->setText(tr("Historical observation · %1").arg(evidence));
        setAccessibleDescription(source->text());
    }
    void addPower(QVBoxLayout *layout,const QJsonObject &power) {
        const auto watts=power.value("watts").toString(), energy=power.value("energy").toString();
        // A baseline or acquisition gap has evidence but no numeric readings.
        if (watts.isEmpty() && energy.isEmpty()) return;
        details=new QBoxLayout(QBoxLayout::LeftToRight);
        details->setSpacing(14);
        layout->addLayout(details);
        auto *readings=new QVBoxLayout;
        readings->setSpacing(7);
        details->addLayout(readings,6);
        totals=new QBoxLayout(QBoxLayout::LeftToRight);
        totals->setSpacing(10);
        readings->addLayout(totals);
        auto rows=power.value("rows").toArray();
        const QJsonObject ai=!rows.isEmpty() && rows.first()["title"]=="AI share" ?
                             rows.takeAt(0).toObject() : QJsonObject{};
        const auto add=[&](const QString &key,const QString &caption,const QString &value,const QString &note) {
            if (value.isEmpty()) return;
            auto *stat=new QBoxLayout(QBoxLayout::TopToBottom);
            stat->setSpacing(1);
            auto *name=line(caption);
            name->setProperty("powerCaption",key);
            const bool primary=power["title"]=="System energy" ? key=="energy" : key=="watts";
            auto *number=line(value,key=="ai" ? "powerAI" : primary ? "powerSystem" : "heading");
            number->setWordWrap(false);
            number->setSizePolicy(QSizePolicy::Preferred,QSizePolicy::Preferred);
            number->setProperty("powerReading",key);
            number->setAccessibleName(caption+" · "+value);
            number->setAccessibleDescription(note);
            number->setToolTip(Qt::convertFromPlainText(number->accessibleName()+"\n"+note));
            stat->addWidget(name);
            stat->addWidget(number);
            totals->addLayout(stat,1);
            values.append(Reading{stat,name,number});
        };
        const bool archive=power["title"]=="System energy";
        const auto system=power.value("systemLabel").toString(tr("System"));
        if (archive) add("energy",system,energy,power["coverage"].toString());
        else add("watts",system,watts,power["source"].toString());
        const double share=power.value("aiShare").toDouble(-1);
        auto aiLabel=power.value("aiLabel").toString(ai.value("title").toString());
        if (share>=0 && share<=1) aiLabel+=" · "+Performance::shareText(share);
        if (!ai.isEmpty()) add("ai",aiLabel,ai["value"].toString("—"),ai["note"].toString());
        if (archive) add("watts",tr("Average power"),watts,power["source"].toString());
        else {
            const auto coverage=power["coverage"].toString();
            const auto legacy=coverage.startsWith("Last hour") ? tr("Last hour") : tr("Energy");
            add("energy",power.value("energyLabel").toString(legacy),energy,coverage);
        }
        if (share>=0 && share<=1 && !ai.isEmpty()) {
            auto *bar=new Performance::ShareBar(share,
                tr("Estimated AI share %1 of %2").arg(ai["value"].toString(),archive ? energy:watts),this);
            readings->addWidget(bar);
        }
        if (!rows.isEmpty()) {
            auto *grid=new QGridLayout;
            grid->setVerticalSpacing(4);
            grid->setHorizontalSpacing(12);
            grid->setColumnStretch(0,5);
            grid->setColumnStretch(2,8);
            for (int i=0;i<rows.size();++i) {
                const auto item=rows.at(i).toObject();
                const auto name=item["title"].toString(), note=item["note"].toString();
                grid->addWidget(line(name,""),i,0);
                auto *value=line(item["value"].toString("—"),"chartTitle");
                value->setSizePolicy(QSizePolicy::Preferred,QSizePolicy::Preferred);
                value->setAlignment(Qt::AlignRight|Qt::AlignVCenter);
                value->setAccessibleName(name+" · "+value->text());
                value->setAccessibleDescription(note);
                grid->addWidget(value,i,1);
                grid->addWidget(line(note),i,2);
            }
            readings->addLayout(grid);
        }
        auto chart=power.value("chart").toObject();
        if (!chart.value("points").toArray().isEmpty()) {
            chart["aiLabel"]=power.value("aiLabel");
            auto *plot=new MachineActivityChart(chart,systemColor(),this,Performance::Scope::Power);
            plot->setObjectName("machinePowerPlot");
            details->addWidget(plot,5);
        }
    }
public:
    explicit MachinePowerPanel(QWidget *parent,const QJsonObject &panel,std::function<void()> open={})
        : QFrame(parent) {
        setObjectName("chartBox");
        setProperty("machinePower",true);
        const auto power=panel.value("power").toObject();
        const bool local=bool(open);
        const auto title=local ? tr("Local AI power"):power.value("title").toString(tr("Power"));
        setAccessibleName(title);
        auto *layout=new QVBoxLayout(this);
        layout->setSpacing(7);
        layout->setAlignment(Qt::AlignTop);
        setSizePolicy(QSizePolicy::Expanding,QSizePolicy::Maximum);
        evidence=power.value("source").toString();
        setAccessibleDescription(evidence);
        source=line(evidence);
        if (local) {
            localHeader=new QBoxLayout(QBoxLayout::LeftToRight);
            auto *header=new QHBoxLayout;
            header->setSpacing(12);
            header->addWidget(line(title,"chartTitle"),1);
            const auto value=power.value("local").toString();
            if (!value.isEmpty()) {
                const auto estimate=power.value("aiLabel").toString();
                auto *reading=new QVBoxLayout;
                reading->setSpacing(1);
                if (!estimate.isEmpty()) {
                    auto *caption=line(estimate);
                    caption->setSizePolicy(QSizePolicy::Preferred,QSizePolicy::Preferred);
                    caption->setProperty("powerCaption","local");
                    reading->addWidget(caption);
                }
                auto *number=line(value,"brand");
                number->setProperty("powerReading","local");
                number->setSizePolicy(QSizePolicy::Preferred,QSizePolicy::Preferred);
                number->setAccessibleName(estimate.isEmpty() ? tr("Power ")+value : title+" · "+estimate+" · "+value);
                number->setAccessibleDescription(power.value("localNote").toString());
                reading->addWidget(number);
                header->addLayout(reading);
            }
            localHeader->addLayout(header);
            auto *button=new QPushButton(tr("Performance"),this);
            button->setObjectName("machinePowerDetails");
            button->setAccessibleName(tr("Open power details in Performance"));
            connect(button,&QPushButton::clicked,this,[open] { open(); });
            localHeader->addWidget(button,0,Qt::AlignLeading);
            layout->addLayout(localHeader);
            layout->addWidget(source);
        } else {
            layout->setContentsMargins(15,13,15,12);
            powerHeader=new QBoxLayout(QBoxLayout::LeftToRight);
            auto *name=new QHBoxLayout;
            name->setSpacing(7);
            auto *heading=line(title,"chartTitle");
            heading->setWordWrap(false);
            heading->setSizePolicy(QSizePolicy::Preferred,QSizePolicy::Preferred);
            source->setSizePolicy(QSizePolicy::Ignored,QSizePolicy::Maximum);
            name->addWidget(new Performance::PowerMark(this));
            name->addWidget(heading);
            name->addStretch();
            powerHeader->addLayout(name);
            powerHeader->addWidget(source,1);
            layout->addLayout(powerHeader);
            addPower(layout,power);
        }
        const auto until=panel.value("sample").toObject().value("freshUntil").toInteger();
        const auto now=QDateTime::currentSecsSinceEpoch();
        if (panel.value("historical").toBool() || (until>0 && until<=now)) historical();
        else if (until>now) {
            expiry.setSingleShot(true);
            expiry.setTimerType(Qt::PreciseTimer);
            connect(&expiry,&QTimer::timeout,this,[this] { historical(); });
            expiry.start(int(qMin<qint64>(86400,until-now)*1000));
        }
        QStringList scope;
        for (const auto &key:{"scope","coverage"}) {
            const auto detail=power.value(key).toString();
            if (!detail.isEmpty()) scope.append(detail);
        }
        if (!scope.isEmpty()) layout->addWidget(line(scope.join(" · ")));
        if (local) {
            const auto note=power.value("localNote").toString();
            if (!note.isEmpty()) layout->addWidget(line(note));
            return;
        }
        for (const auto &note:power.value("notes").toArray()) layout->addWidget(line(note.toString()));
        layout->addStretch(1);
    }
};

class MachineActivityPanel final : public QWidget {
    Q_DISABLE_COPY_MOVE(MachineActivityPanel)
    Q_DECLARE_TR_FUNCTIONS(MachineActivityPanel)
    QTableWidget *table=nullptr;
    QCheckBox *direct=nullptr;
    QLineEdit *search=nullptr;
    QLabel *detail=nullptr,*shown=nullptr;
    QPushButton *focusButton=nullptr;
    QGridLayout *tiles=nullptr,*plots=nullptr;
    QList<QWidget *> cards;
    QList<SummaryReading *> systemCards;
    QList<MachineActivityChart *> charts;
    QLabel *chartSource=nullptr;
    QLabel *sharedEnergy=nullptr;
    qint64 reportUntil=0;
    bool wantsEnergy=false,wantsPowerChart=false;
    QTimer historyExpiry;
    QTimer waitExpiry;
    QLabel *waitStatus=nullptr,*waitScope=nullptr;
    bool sharedStatus=false;
    QString supplementaryTool;
    int hostCards=0;
    qint64 selectedEnd=0;
    QJsonArray rows;
    bool narrow=false;
    bool performance=false, pairedReadings=false;
    int plotColumns=0, cardColumns=0;
    int performanceColumns() const {
        return width()>=typeSize(780) ? 4 : width()>=typeSize(420) ? 2 : 1;
    }
    int historyColumns() const {
        return width()>=typeSize(1160) ? 4 : width()>=typeSize(460) ? 2 : 1;
    }
    static QLabel *label(const QString &value,const QString &style=QStringLiteral("subtle")) {
        auto *out=new QLabel;
        out->setTextFormat(Qt::PlainText);
        out->setText(value);
        out->setObjectName(style);
        out->setWordWrap(true);
        out->setMinimumWidth(0);
        out->setSizePolicy(QSizePolicy::Ignored,QSizePolicy::Preferred);
        out->setTextInteractionFlags(Qt::TextSelectableByMouse|Qt::TextSelectableByKeyboard);
        return out;
    }
    void arrange(bool compact) {
        narrow=compact;
        const int columns=performance ? performanceColumns() : compact ? 2:4;
        cardColumns=columns;
        for (int i=0;i<cards.size();++i) {
            tiles->removeWidget(cards[i]);
            if (pairedReadings) {
                const int item=i%hostCards;
                tiles->addWidget(cards[i],(item/columns)*2+(i>=hostCards ? 1:0),item%columns);
                continue;
            }
            const int index=i<hostCards ? i : i-hostCards+((hostCards+columns-1)/columns)*columns;
            tiles->addWidget(cards[i],index/columns,index%columns);
        }
        plotColumns=performance ? historyColumns() : compact ? 1:2;
        for (int i=0;i<charts.size();++i) {
            plots->removeWidget(charts[i]);
            if (!performance) {
                plots->addWidget(charts[i],i/plotColumns,i%plotColumns);
                continue;
            }
            const int column=i%plotColumns;
            const int count=qMin(plotColumns,int(charts.size())-i+column);
            const int left=column*plotColumns/count, right=(column+1)*plotColumns/count;
            plots->addWidget(charts[i],i/plotColumns,left,1,right-left);
        }
        if (performance) {
            for (int i=0;i<4;++i) {
                tiles->setColumnStretch(i,i<columns ? 1:0);
                plots->setColumnStretch(i,i<plotColumns ? 1:0);
            }
        }
    }
    void resizeEvent(QResizeEvent *event) override {
        QWidget::resizeEvent(event);
        const bool compact=event->size().width()<typeSize(660);
        if (compact!=narrow || (performance && (plotColumns!=historyColumns() ||
                                               cardColumns!=performanceColumns()))) arrange(compact);
    }
    void setCharts(const QJsonObject &source) {
        qDeleteAll(charts);
        charts.clear();
        for (auto *card:std::as_const(systemCards)) {
            card->setTrend({});
            card->setToolTip(Qt::convertFromPlainText(card->text()));
        }
        sharedEnergy->setText(source.value("sharedEnergy").toString());
        sharedEnergy->setVisible(!sharedEnergy->text().isEmpty());
        const auto groups=source.value("charts").toArray();
        chartSource->setText(source.value("chartSource").toString());
        chartSource->setVisible(!groups.isEmpty() && !chartSource->text().isEmpty());
        for (const auto &raw:groups) {
            const auto item=raw.toObject();
            const auto style=!performance ? Performance::Scope::Standard :
                item["style"]=="W" ? Performance::Scope::Power :
                item["scope"]=="host" ? Performance::Scope::System : Performance::Scope::AI;
            auto *chart=new MachineActivityChart(item,charts.size()%2?cached:activeColor(),this,style);
            chart->setObjectName(item.value("scope")=="host" ? "machineHostPlot":"machineActivityPlot");
            charts.append(chart);
            if (style==Performance::Scope::System) {
                const auto index=Performance::metricIndex(item["title"].toString());
                QList<QPair<qint64,double>> samples;
                for (const auto &rawPoint:item["points"].toArray()) {
                    const auto point=rawPoint.toObject();
                    const auto at=point["time"].toInteger();
                    const auto value=point["value"].toDouble(-1);
                    if (at>0 && value>=0 && qIsFinite(value) && (samples.isEmpty() || at>samples.last().first))
                        samples.append({at,value});
                }
                for (auto *card:std::as_const(systemCards)) {
                    if (index<0 || card->property("metricIndex").toInt()!=index) continue;
                    card->setTrend(samples,Performance::TimeBuckets::fromChart(item));
                    card->setToolTip(Qt::convertFromPlainText(card->text()+"\n"+chartSource->text()));
                }
            }
        }
        arrange(narrow);
    }
    QJsonObject current() const {
        const int i=table->currentRow();
        if (i<0 || i>=rows.size() || table->isRowHidden(i)) return {};
        return rows.at(i).toObject();
    }
    void inspect() {
        const auto row=current();
        const auto note=row.value(direct->isChecked()?"directNote":"note").toString();
        detail->setText(note);
        detail->setVisible(!note.isEmpty());
        focusButton->setEnabled(!row.value("selector").toString().isEmpty());
    }
    void filter() {
        const auto find=search->text().trimmed();
        int first=-1,visible=0;
        for (int i=0;i<table->rowCount();++i) {
            bool match=find.isEmpty();
            for (int col=0;!match && col<table->columnCount();++col)
                match=table->item(i,col)->text().contains(find,Qt::CaseInsensitive);
            table->setRowHidden(i,!match);
            if (match) { ++visible; if (first<0) first=i; }
        }
        shown->setText(tr("%1 of %2").arg(visible).arg(rows.size()));
        if (first>=0 && current().isEmpty()) table->setCurrentCell(first,0);
        inspect();
    }
    void fill() {
        const QSignalBlocker guard(table);
        for (int i=0;i<rows.size();++i) {
            const auto row=rows.at(i).toObject();
            const auto cells=row.value(direct->isChecked()?"direct":"cells").toArray();
            for (int col=0;col<table->columnCount();++col) {
                const int level=col==0?qBound(0,row.value("depth").toInt(),8):0;
                const auto value=col<cells.size()?cells.at(col).toString():QStringLiteral("—");
                auto *item=new QTableWidgetItem(QString(2*level,' ')+value);
                item->setData(Qt::AccessibleTextRole,level>0?tr("%1, level %2").arg(value).arg(level+1):value);
                if (col>=2) item->setTextAlignment(Qt::AlignVCenter|Qt::AlignRight);
                table->setItem(i,col,item);
            }
        }
        table->resizeColumnsToContents();
        table->setColumnWidth(0,qMax(table->columnWidth(0),typeSize(152)));
        filter();
    }

public:
    // Only the pinned dashboard supplies a same-installation shared page.
    // Its chart timestamps have a separate lifetime from the scoped reading.
    void updateHistory(const QJsonObject &page) {
        if (waitStatus) {
            waitExpiry.stop();
            const auto wait=page.value("waiting").toObject();
            const auto now=QDateTime::currentSecsSinceEpoch();
            const bool visible=activeWait(wait,now);
            waitScope->setText(sharedStatus ? page.value("waitingScope").toString():QString{});
            waitScope->setVisible(!waitScope->text().isEmpty());
            waitStatus->setVisible(visible || (sharedStatus && !wait.isEmpty()));
            if (visible) {
                auto text=tr("Shared report · %1").arg(wait.value("summary").toString());
                if (sharedStatus) text+="   ·   "+tr("Session details require a managed report with insights access.");
                waitStatus->setText(text);
                waitExpiry.start(int(wait.value("validUntil").toInteger()-now)*1000);
            } else {
                const bool expired=wait.value("state")=="current" && wait.value("validUntil").toInteger()<=now;
                waitStatus->setText(expired ? tr("Wait report expired") : wait.value("summary").toString());
            }
        }
        if (supplementaryTool.isEmpty()) return;
        historyExpiry.stop();
        const auto shared=page.value("activity").toObject();
        const auto sample=shared.value("sample").toObject();
        const auto now=QDateTime::currentSecsSinceEpoch();
        const auto stamp=sample.value("at").toInteger(), expires=qMin(reportUntil,sample.value("freshUntil").toInteger());
        if (shared.value("tool")!=supplementaryTool || shared.value("historical").toBool(true) ||
            stamp<=0 || stamp>now+10 || expires<=now) {
            setCharts({});
            return;
        }
        auto supplemental=shared;
        const auto power=shared.value("power").toObject();
        if (wantsEnergy && !power.value("energy").toString().isEmpty() &&
            !power.value("coverage").toString().isEmpty() && !power.value("source").toString().isEmpty()) {
            auto energy=power.value("energy").toString();
            const auto label=power.value("energyLabel").toString();
            if (!label.isEmpty()) energy=label+" · "+energy;
            supplemental["sharedEnergy"]=tr("Shared energy %1 · %2 · %3")
                .arg(energy,power.value("source").toString(),power.value("coverage").toString());
            auto plot=power.value("chart").toObject();
            if (wantsPowerChart && !plot.value("points").toArray().isEmpty()) {
                auto groups=shared.value("charts").toArray();
                plot["title"]=tr("Shared system power");
                plot["aiLabel"]=power.value("aiLabel");
                groups.append(plot);
                supplemental["charts"]=groups;
            }
        }
        setCharts(supplemental);
        historyExpiry.start(int(qMin<qint64>(expires-now,86400)*1000));
    }

    MachineActivityPanel(QWidget *parent,const QJsonObject &report,const QJsonObject &panel,
                         std::function<void(const QString &,const QString &)> choose,
                         std::function<void(const QString &)> focus,
                         std::function<void(qint64)> at) : QWidget(parent) {
        setObjectName("machineActivity");
        const auto name=panel.value("tool").toString();
        performance=name=="impact" || name=="impact live";
        auto *page=new QVBoxLayout(this);
        page->setContentsMargins(0,0,0,8);
        page->setSpacing(10);
        const auto sample=panel.value("sample").toObject().value("label").toString();
        if (!sample.isEmpty()) page->addWidget(label(sample));
        const auto attribution=panel.value("attribution").toString();
        if (!attribution.isEmpty()) page->addWidget(label(attribution,"chartTitle"));
        tiles=new QGridLayout;
        tiles->setSpacing(8);
        const auto metrics=panel.value("metrics").toArray();
        const bool comparisons=performance && name=="impact live" && !metrics.isEmpty() &&
            std::all_of(metrics.cbegin(),metrics.cend(),[](const auto &item) {
                const auto scope=item.toObject().value("scope");
                return scope=="ai" || scope=="host";
            });
        if (comparisons) {
            const auto hosts=std::count_if(metrics.cbegin(),metrics.cend(),
                [](const auto &item){ return item.toObject().value("scope")=="host"; });
            pairedReadings=hosts==4 && metrics.size()==8;
            tiles->setHorizontalSpacing(10);
            tiles->setVerticalSpacing(0);
            page->insertLayout(0,tiles);
        } else page->addLayout(tiles);
        for (const auto &raw:metrics) {
            const auto item=raw.toObject();
            if (comparisons) {
                const bool host=item["scope"]=="host";
                auto *metric=new SummaryReading(this);
                if (!host) metric->setObjectName("resourceAI");
                metric->setProperty("scope",item["scope"].toString());
                metric->setProperty("performance",true);
                metric->setProperty("standalone",!pairedReadings);
                const auto title=item["title"].toString();
                const int symbol=title.contains("CPU") ? 2 : title.contains("memory") ? 9 : 3;
                metric->setProperty("metricIndex",Performance::metricIndex(title));
                metric->display(symbol,title,item["value"].toString("—"),item["note"].toString(),false);
                if (host) { cards.insert(hostCards++,metric); systemCards.append(metric); }
                else cards.append(metric);
                continue;
            }
            auto *tile=new QFrame(this);
            tile->setObjectName("metrics");
            tile->setProperty("scope",item.value("scope").toString());
            tile->setAccessibleName(item.value("title").toString()+" · "+item.value("value").toString());
            auto *stack=new QVBoxLayout(tile);
            stack->setSpacing(3);
            stack->addWidget(label(item.value("title").toString()));
            stack->addWidget(label(item.value("value").toString(),"brand"));
            stack->addWidget(label(item.value("note").toString()));
            if (item.value("scope")=="host") cards.insert(hostCards++,tile);
            else cards.append(tile);
        }
        if (!panel.value("power").toObject().isEmpty()) page->addWidget(new MachinePowerPanel(this,panel));
        if (auto *services=machineServices(this,panel)) page->addWidget(services);
        const bool managed=report.value("sharedReport")!=true;
        sharedEnergy=label({});
        sharedEnergy->setProperty("sharedEnergy",true);
        page->addWidget(sharedEnergy);
        chartSource=label({});
        page->addWidget(chartSource);
        plots=new QGridLayout;
        page->addLayout(plots);
        narrow=true;
        const auto sharedPage=report.value("machinePage").toObject();
        if (name=="agents") {
            sharedStatus=!managed;
            waitStatus=label({},"chartTitle");
            waitScope=label({});
            waitStatus->setProperty("machineWaiting",true);
            page->insertWidget(0,waitStatus);
            page->insertWidget(1,waitScope);
            waitExpiry.setSingleShot(true);
            waitExpiry.setTimerType(Qt::PreciseTimer);
            connect(&waitExpiry,&QTimer::timeout,this,[this]{
                waitStatus->setText(tr("Wait report expired"));
                waitStatus->setVisible(sharedStatus);
            });
            updateHistory(sharedPage);
        }
        const auto receipt=report.value("fleet").toObject();
        const auto id=report.value("summaryMachineID").toString();
        const bool supplement=managed && !panel.value("historical").toBool(true) &&
            panel.value("charts").toArray().isEmpty() && id.size()==32 && receipt.value("machineID")==id &&
            !report.value("summaryHost").toString().isEmpty() && receipt.value("host")==report.value("summaryHost") &&
            receipt.value("expiresAt").toInteger()>QDateTime::currentSecsSinceEpoch();
        if (supplement && (name=="impact live" || name=="disk live")) {
            supplementaryTool=name;
            reportUntil=qMin(receipt.value("expiresAt").toInteger(),panel.value("sample")["freshUntil"].toInteger());
            wantsEnergy=name=="impact live" && panel.value("power")["energy"].toString().isEmpty();
            wantsPowerChart=panel.value("power")["chart"].toObject().isEmpty();
            historyExpiry.setSingleShot(true);
            historyExpiry.setTimerType(Qt::PreciseTimer);
            connect(&historyExpiry,&QTimer::timeout,this,[this] { setCharts({}); });
            updateHistory(sharedPage);
        } else {
            const auto shared=sharedPage.value("activity").toObject();
            const bool agents=supplement && name=="agents" && shared.value("tool")==name &&
                              !shared.value("historical").toBool(true);
            setCharts(agents ? shared : panel);
        }
        if (managed && at && (name=="impact" || name=="disk") && !charts.isEmpty()) {
            auto *action=new QHBoxLayout;
            const auto prompt=tr("Select a chart point to inspect its last sample.");
            auto *caption=label(prompt);
            auto *inspectSample=new QPushButton(tr("Inspect last sample"),this);
            inspectSample->setObjectName("machineActivityInspect");
            inspectSample->setEnabled(false);
            action->addWidget(caption,1);
            action->addWidget(inspectSample);
            page->addLayout(action);
            for (auto *chart:std::as_const(charts)) {
                chart->selected=[this,caption,inspectSample,prompt](qint64 time) {
                    selectedEnd=time;
                    for (auto *other:std::as_const(charts)) other->pin(time);
                    inspectSample->setEnabled(time>0);
                    caption->setText(time>0 ? tr("Sample ending %1").arg(QLocale().toString(
                        QDateTime::fromSecsSinceEpoch(time),QLocale::ShortFormat)) : prompt);
                };
            }
            connect(inspectSample,&QPushButton::clicked,this,[this,at] { if (selectedEnd>0) at(selectedEnd); });
        }
        auto *controls=new QHBoxLayout;
        auto *heading=label(panel.value("title").toString(),"chartTitle");
        controls->addWidget(heading,1);
        rows=panel.value("rows").toArray();
        direct=new QCheckBox(tr("Direct only"),this);
        direct->setVisible(!rows.isEmpty() && rows.first().toObject().value("direct").isArray());
        direct->setToolTip(tr("When cleared, each branch includes descendants."));
        controls->addWidget(direct);
        shown=new QLabel(this);
        shown->setObjectName("subtle");
        shown->setVisible(!rows.isEmpty());
        controls->addWidget(shown);
        search=new QLineEdit(this);
        search->setObjectName("machineActivitySearch");
        search->setPlaceholderText(tr("Find in report"));
        search->setAccessibleName(tr("Find in displayed rows"));
        search->setClearButtonEnabled(true);
        search->setVisible(!rows.isEmpty());
        search->setMaximumWidth(typeSize(190));
        controls->addWidget(search);
        page->addLayout(controls);
        const auto header=panel.value("columns").toArray();
        QStringList headings;
        for (const auto &entry:header) headings.append(entry.toString());
        table=new QTableWidget(int(rows.size()),int(headings.size()),this);
        table->setObjectName("machineActivityRows");
        table->setAccessibleName(panel.value("title").toString());
        table->setHorizontalHeaderLabels(headings);
        table->setSelectionBehavior(QAbstractItemView::SelectRows);
        table->setSelectionMode(QAbstractItemView::SingleSelection);
        table->setEditTriggers(QAbstractItemView::NoEditTriggers);
        table->setAlternatingRowColors(true);
        table->setHorizontalScrollMode(QAbstractItemView::ScrollPerPixel);
        table->setShowGrid(false);
        table->setWordWrap(false);
        table->verticalHeader()->hide();
        table->verticalHeader()->setDefaultSectionSize(typeSize(32));
        table->horizontalHeader()->setStretchLastSection(true);
        table->setMinimumWidth(0);
        table->setMinimumHeight(typeSize(qBound(158,54+int(rows.size())*32,248)));
        table->setVisible(!rows.isEmpty());
        page->addWidget(table,1);
        if (rows.isEmpty()) page->addWidget(label(panel.value("empty").toString()));
        detail=label({},"tile");
        detail->setAccessibleName(tr("Selected measurement"));
        page->addWidget(detail);
        auto *actions=new QHBoxLayout;
        focusButton=new QPushButton(name=="tree"?tr("Focus branch"):name=="agents"?tr("Focus session"):tr("Focus process"),this);
        focusButton->setObjectName("machineActivityFocus");
        const bool hasSelector=std::any_of(rows.constBegin(),rows.constEnd(),[](const auto &item) {
            return item.toObject().value("selector").isString();
        });
        focusButton->setVisible(managed && focus && hasSelector);
        connect(focusButton,&QPushButton::clicked,this,[this,focus] {
            const auto key=current().value("selector").toString();
            if (focus && !key.isEmpty()) focus(key);
        });
        actions->addWidget(focusButton);
        if (managed && choose && (name=="impact" || name=="impact live" || name=="disk" || name=="disk live")) {
            const bool live=name.endsWith(" live");
            const auto other=live?name.chopped(5):name+" live";
            auto *switcher=new QPushButton(live?tr("View history"):tr("View processes"),this);
            connect(switcher,&QPushButton::clicked,this,[choose,other] { choose(other,{}); });
            actions->addWidget(switcher);
        }
        actions->addStretch();
        page->addLayout(actions);
        const auto notes=panel.value("notes").toArray();
        for (const auto &note:notes) page->addWidget(label(note.toString()));
        if (rows.isEmpty()) page->addStretch(1);
        connect(table,&QTableWidget::currentCellChanged,this,[this] { inspect(); });
        connect(search,&QLineEdit::textChanged,this,[this] { filter(); });
        connect(direct,&QCheckBox::toggled,this,[this] { fill(); });
        fill();
    }
};

inline MachineActivityPanel *machineActivity(QWidget *parent,const QString &area,const QString &page,
                                const QJsonObject &report,
                                std::function<void(const QString &,const QString &)> choose,
                                std::function<void(const QString &)> focus={},
                                std::function<void(qint64)> at={})
{
    const auto panel=report.value("display").toObject().value("activity").toObject();
    const auto tool=panel.value("tool").toString();
    const bool use=(area=="Activity" && ((page=="Agents" && tool=="agents") ||
                                         (page=="Execution tree" && tool=="tree"))) ||
                   (area=="Performance" && page=="Performance" && (tool=="impact" || tool=="impact live")) ||
                   (area=="Storage" && page=="Live I/O" && (tool=="disk" || tool=="disk live"));
    if (!use || panel.value("columns").toArray().isEmpty()) return nullptr;
    return new MachineActivityPanel(parent,report,panel,choose,focus,at);
}

} // namespace Dashboard
