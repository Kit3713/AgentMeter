#pragma once
#include <QtWidgets>
#include "dashboardtheme.h"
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
    struct Point { qint64 at; double value; QString label; };
    QList<Point> points;
    QString title;
    QColor color;
    bool bars=false;
    int current=-1, pinned=-1, peak=0;
    double high=1;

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
    double position(int index) const {
        if (points.size()<2) return .5;
        const auto range=points.constLast().at-points.constFirst().at;
        return double(points[index].at-points.constFirst().at)/double(range);
    }
    void inspect(double x) {
        if (points.isEmpty()) return;
        const auto desired=qBound(0.,(x-12.)/qMax(1.,width()-24.),1.);
        int selected=0;
        for (int i=1;i<points.size();++i)
            if (qAbs(position(i)-desired)<qAbs(position(selected)-desired)) selected=i;
        select(selected);
    }
    void mousePressEvent(QMouseEvent *e) override {
        if (e->button()==Qt::LeftButton) {
            inspect(e->position().x());
            if (selected && current>=0) selected(points[current].at);
        }
        else QWidget::mousePressEvent(e);
    }
    void mouseMoveEvent(QMouseEvent *e) override {
        if (!accessibility.quietLiveUpdates) inspect(e->position().x());
    }
    void leaveEvent(QEvent *event) override {
        if (selected && !accessibility.quietLiveUpdates) select(pinned);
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
        const auto span=points.constLast().at-points.constFirst().at;
        const auto step=points.size()>1 ? double(span)/(points.size()-1) : 60.;
        const auto barWidth=qBound(1.,w*step/qMax(1.,double(span))*.66,12.);
        for (int i=0;i<points.size();++i) {
            const auto &point=points.at(i);
            const QPointF pos(12.+position(i)*w,bottom-qMin(1.,point.value/high)*(bottom-top));
            p.setPen(QPen(color,1.75));
            if (bars) {
                p.fillRect(QRectF(pos.x()-barWidth/2,pos.y(),barWidth,qMax(1.,bottom-pos.y())),color);
            } else {
                if (i>0 && point.at-points.at(i-1).at<=100) p.drawLine(previous,pos);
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
    MachineActivityChart(const QJsonObject &chart,const QColor &tint,QWidget *parent)
        : QWidget(parent),title(chart.value("title").toString()),color(tint),bars(chart.value("bars").toBool()) {
        const auto data=chart.value("points").toArray();
        for (const auto &raw:data) {
            const auto item=raw.toObject();
            const auto t=item.value("time").toInteger(), last=points.isEmpty()?qint64(0):points.constLast().at;
            const auto v=item.value("value").toDouble(-1);
            if (t<=last || v<0 || !qIsFinite(v)) continue;
            if (!points.isEmpty() && v>points[peak].value) peak=int(points.size());
            points.append(Point{t,v,item.value("text").toString()});
            high=qMax(high,v);
        }
        if (chart.value("style")=="%") high=qMax(100.,high);
        setMinimumHeight(typeSize(146));
        setSizePolicy(QSizePolicy::Expanding,QSizePolicy::Preferred);
        setMouseTracking(true);
        setFocusPolicy(Qt::StrongFocus);
        setAccessibleName(title);
        setAccessibleDescription(description());
    }
};

// Every value and evidence label comes from the same Swift presentation.
// No prices, wattage assumptions or scope arithmetic are applied here.
class MachinePowerPanel final : public QFrame {
    Q_DISABLE_COPY_MOVE(MachinePowerPanel)
    Q_DECLARE_TR_FUNCTIONS(MachinePowerPanel)
    QBoxLayout *details=nullptr;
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
    void resizeEvent(QResizeEvent *event) override {
        QFrame::resizeEvent(event);
        if (details) details->setDirection(width()<typeSize(680) ? QBoxLayout::TopToBottom:QBoxLayout::LeftToRight);
    }
    void historical() {
        source->setText(tr("Historical observation · %1").arg(evidence));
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
        auto *header=new QHBoxLayout;
        header->setSpacing(18);
        header->addWidget(line(title,"chartTitle"),1);
        const QStringList fields=local ? QStringList{"local"}:QStringList{"watts","energy"};
        for (const auto &field:fields) {
            const auto value=power.value(field).toString();
            if (value.isEmpty()) continue;
            auto *number=line(value,"brand");
            number->setProperty("powerReading",field);
            number->setSizePolicy(QSizePolicy::Preferred,QSizePolicy::Preferred);
            number->setAccessibleName((field=="energy" ? tr("Energy "):tr("Power "))+value);
            header->addWidget(number);
        }
        if (local) {
            auto *button=new QPushButton(tr("Performance"),this);
            button->setObjectName("machinePowerDetails");
            button->setAccessibleName(tr("Open power details in Performance"));
            connect(button,&QPushButton::clicked,this,[open] { open(); });
            header->addWidget(button);
        }
        layout->addLayout(header);
        evidence=power.value("source").toString();
        source=line(evidence);
        layout->addWidget(source);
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
        details=new QBoxLayout(QBoxLayout::LeftToRight);
        details->setSpacing(16);
        layout->addLayout(details);
        const auto rows=power.value("rows").toArray();
        if (!rows.isEmpty()) {
            auto *grid=new QGridLayout;
            grid->setColumnStretch(0,2);
            grid->setColumnStretch(2,3);
            int i=0;
            for (const auto &raw:rows) {
                const auto item=raw.toObject();
                grid->addWidget(line(item.value("title").toString(),"chartTitle"),i,0);
                auto *value=line(item.value("value").toString("—"),"");
                value->setSizePolicy(QSizePolicy::Preferred,QSizePolicy::Preferred);
                value->setAlignment(Qt::AlignRight|Qt::AlignVCenter);
                grid->addWidget(value,i,1);
                grid->addWidget(line(item.value("note").toString()),i,2);
                ++i;
            }
            details->addLayout(grid,1);
        }
        const auto chart=power.value("chart").toObject();
        if (!chart.value("points").toArray().isEmpty()) {
            auto *plot=new MachineActivityChart(chart,cached,this);
            plot->setObjectName("machinePowerPlot");
            details->addWidget(plot,1);
        }
        for (const auto &note:power.value("notes").toArray()) layout->addWidget(line(note.toString()));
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
        const int columns=compact ? 2:4;
        for (int i=0;i<cards.size();++i) {
            tiles->removeWidget(cards[i]);
            const int index=i<hostCards ? i : i-hostCards+((hostCards+columns-1)/columns)*columns;
            tiles->addWidget(cards[i],index/columns,index%columns);
        }
        const int perRow=compact ? 1:2;
        for (int i=0;i<charts.size();++i) {
            plots->removeWidget(charts[i]);
            plots->addWidget(charts[i],i/perRow,i%perRow);
        }
    }
    void resizeEvent(QResizeEvent *event) override {
        QWidget::resizeEvent(event);
        const bool compact=event->size().width()<typeSize(660);
        if (compact!=narrow) arrange(compact);
    }
    void setCharts(const QJsonObject &source) {
        qDeleteAll(charts);
        charts.clear();
        sharedEnergy->setText(source.value("sharedEnergy").toString());
        sharedEnergy->setVisible(!sharedEnergy->text().isEmpty());
        const auto groups=source.value("charts").toArray();
        chartSource->setText(source.value("chartSource").toString());
        chartSource->setVisible(!groups.isEmpty() && !chartSource->text().isEmpty());
        for (const auto &raw:groups) {
            const auto item=raw.toObject();
            auto *chart=new MachineActivityChart(item,charts.size()%2?cached:activeColor(),this);
            chart->setObjectName(item.value("scope")=="host" ? "machineHostPlot":"machineActivityPlot");
            charts.append(chart);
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
            supplemental["sharedEnergy"]=tr("Shared energy %1 · %2 · %3")
                .arg(power.value("energy").toString(),power.value("source").toString(),power.value("coverage").toString());
            auto plot=power.value("chart").toObject();
            if (wantsPowerChart && !plot.value("points").toArray().isEmpty()) {
                auto groups=shared.value("charts").toArray();
                plot["title"]=tr("Shared system power");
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
        auto *page=new QVBoxLayout(this);
        page->setContentsMargins(0,0,0,8);
        page->setSpacing(10);
        const auto sample=panel.value("sample").toObject().value("label").toString();
        if (!sample.isEmpty()) page->addWidget(label(sample));
        const auto attribution=panel.value("attribution").toString();
        if (!attribution.isEmpty()) page->addWidget(label(attribution,"chartTitle"));
        tiles=new QGridLayout;
        tiles->setSpacing(8);
        page->addLayout(tiles);
        const auto metrics=panel.value("metrics").toArray();
        for (const auto &raw:metrics) {
            const auto item=raw.toObject();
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
        const auto name=panel.value("tool").toString();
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
