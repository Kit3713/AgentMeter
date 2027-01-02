#pragma once

#include <QtWidgets>
#include "dashboardtheme.h"
#include "glancemark.h"
#include "planpace.h"
#include "quotadays.h"
#include <functional>
#include <cmath>

// The controller builds all labels, figures, gaps and destinations in Swift.
// Qt owns layout and selection within that immutable report.
namespace Dashboard {
namespace Usage {
using Choose = std::function<void(const QString &,const QString &)>;
using Explain = std::function<void(QString,int)>;

inline int paceSection(const QJsonArray &parts) {
    for (int i=0;i<parts.size();++i) {
        const auto section=parts.at(i).toObject();
        const auto windows=section.value("paceRows").toArray();
        if (!windows.isEmpty() && windows.size()==section.value("rows").toArray().size()) return i;
    }
    return -1;
}

inline QLabel *label(const QString &value,const QString &style = {}) {
    auto *out = new QLabel;
    out->setTextFormat(Qt::PlainText);
    out->setText(value);
    if (!style.isEmpty()) out->setObjectName(style);
    out->setWordWrap(true);
    out->setSizePolicy(QSizePolicy::Ignored,QSizePolicy::Preferred);
    out->setTextInteractionFlags(Qt::TextSelectableByMouse);
    return out;
}

inline QColor shade(int i) {
    if (i == 0) return activeColor();
    if (i == 1) return cached;
    return i == 2 ? output : muted;
}

class Metrics final : public QWidget {
    QGridLayout *gridLayout = new QGridLayout(this);
    QList<QFrame *> cards;
    int columns = 0;
    void arrange(int available) {
        const int wide = qBound(1,available/typeSize(175),int(cards.size()));
        if (wide == columns) return;
        const int prior = columns;
        columns = wide;
        for (int c=0;c<qMax(columns,prior);++c) gridLayout->setColumnStretch(c,c<columns ? 1 : 0);
        for (int i=0;i<cards.size();++i) {
            gridLayout->removeWidget(cards[i]);
            gridLayout->addWidget(cards[i],i/columns,i%columns);
        }
    }
protected:
    void resizeEvent(QResizeEvent *event) override {
        QWidget::resizeEvent(event);
        arrange(event->size().width());
    }
public:
    explicit Metrics(const QJsonArray &entries) {
        gridLayout->setContentsMargins(0,0,0,0);
        gridLayout->setSpacing(8);
        for (const auto &raw : entries) {
            const auto item=raw.toObject();
            auto *frame=new QFrame;
            frame->setObjectName("metrics");
            auto *box=new QVBoxLayout(frame);
            box->setContentsMargins(12,9,12,9);
            box->setSpacing(3);
            const auto key=item["label"].toString();
            box->addWidget(label(key,"subtle"));
            auto *value=label(item["value"].toString("—"));
            value->setAccessibleName(key);
            value->setObjectName("reportedMetric");
            box->addWidget(value);
            if (!item["detail"].toString().isEmpty()) box->addWidget(label(item["detail"].toString(),"subtle"));
            cards.append(frame);
        }
        arrange(typeSize(720));
    }
};

class Chart final : public QWidget {
    QJsonArray points, cells, columns, series, providers;
    bool quota=false;
    QJsonArray hours, days;
    int selected = -1, selectedSlot = -1;
    double maximum = 1;
    QLabel *detail;
    QString caption(int row) const {
        const auto values=cells.at(row).toArray();
        QStringList texts{values.at(0).toString()};
        for (int i=1;i<qMin(5,int(columns.size()));++i)
            texts.append(columns.at(i).toString()+" "+values.at(i).toString("—"));
        return texts.join("  ·  ");
    }
    bool calendar() const { return days.size()==7 && hours.size()==168; }
    void focusSlot(int slot) {
        const int row=hours.at(slot).toInt(-1);
        if (row>=0 && row<cells.size()) { focusRow(row); return; }
        if (selectedSlot==slot) return;
        selected=-1;
        selectedSlot=slot;
        const auto caption=QObject::tr("%1 %2:00  ·  No reading on this page")
            .arg(days.at(slot/24).toString()).arg(slot%24,2,10,QChar('0'));
        detail->setText(caption);
        setAccessibleDescription(caption);
        update();
    }
    void drawHours(QPainter &painter) const {
        const int left=typeSize(42),top=typeSize(22);
        const double w=(width()-left)/24., h=(height()-top)/7.;
        if (w<=2 || h<=2) return;
        painter.setPen(muted);
        for (int hour : {0,6,12,18,23}) {
            const double x=left+(hour+.5)*w;
            painter.drawText(QRectF(x-11,0,22,top),Qt::AlignCenter,QString::number(hour).rightJustified(2,'0'));
        }
        for (int day=0;day<7;++day)
            painter.drawText(QRectF(0,top+h*day,left,h),Qt::AlignLeft|Qt::AlignVCenter,days.at(day).toString());
        for (int slot=0;slot<168;++slot) {
            const int index=hours.at(slot).toInt(-1);
            const auto figure=index>=0 && index<points.size() ? points.at(index).toArray().at(0) : QJsonValue();
            QColor tone=grid;
            if (figure.isDouble() && figure.toDouble()>=0) {
                tone=activeColor();
                tone.setAlphaF(float(0.18+0.82*std::sqrt(qMin(1.,figure.toDouble()/maximum))));
            }
            painter.setPen(slot==selectedSlot ? QPen(labelColor(),1.5) : QPen(Qt::NoPen));
            painter.setBrush(tone);
            painter.drawRoundedRect(QRectF(left+slot%24*w,top+slot/24*h,w-2,h-2),2,2);
            if (figure.isDouble() && figure.toDouble()==0) {
                painter.setBrush(activeColor());
                painter.setPen(Qt::NoPen);
                painter.drawEllipse(QPointF(left+(slot%24+.5)*w-1,top+(slot/24+.5)*h-1),2.,2.);
            }
        }
    }
protected:
    void mouseMoveEvent(QMouseEvent *event) override {
        if (accessibility.quietLiveUpdates) return;
        inspectPoint(event->position());
    }
    void mousePressEvent(QMouseEvent *event) override {
        if (event->button()==Qt::LeftButton) inspectPoint(event->position());
        else QWidget::mousePressEvent(event);
    }
    void keyPressEvent(QKeyEvent *event) override {
        if (cells.isEmpty()) return QWidget::keyPressEvent(event);
        const auto last=int(cells.size())-1;
        int position=calendar() ? selectedSlot : selected;
        int next=position;
        switch (event->key()) {
        case Qt::Key_Home: position=-1; next=0; break;
        case Qt::Key_End: position=calendar() ? int(hours.size()) : last+1; next=position-1; break;
        case Qt::Key_Left: --next; break;
        case Qt::Key_Right: ++next; break;
        case Qt::Key_Up: next-=calendar() ? 24 : 1; break;
        case Qt::Key_Down: next+=calendar() ? 24 : 1; break;
        default: return QWidget::keyPressEvent(event);
        }
        if (!calendar()) focusRow(qBound(0,next,last));
        else for (int i=next;i>=0 && i<hours.size();i+=next-position) {
            const int candidate=hours.at(i).toInt(-1);
            if (candidate>=0 && candidate<=last) { focusRow(candidate); break; }
        }
    }
    void inspectPoint(const QPointF &p) {
        if (calendar()) {
            const int left=typeSize(42),top=typeSize(22);
            if (width()<=left || height()<=top || p.x()<left || p.y()<top) return;
            const int hour=int((p.x()-left)*24/(width()-left));
            const int day=int((p.y()-top)*7/(height()-top));
            if (day<7 && hour<24) focusSlot(day*24+hour);
            return;
        }
        if (width()>0) focusRow(int(p.x()*cells.size()/width()));
    }
    void paintEvent(QPaintEvent *) override {
        if (points.isEmpty() || series.isEmpty() || width()<=0) return;
        QPainter painter(this);
        painter.setRenderHint(QPainter::Antialiasing);
        const auto focus=[&] {
            if (!hasFocus()) return;
            painter.setPen(QPen(text,2));
            painter.setBrush(Qt::NoBrush);
            painter.drawRect(rect().adjusted(1,1,-1,-1));
        };
        if (calendar()) { drawHours(painter); focus(); return; }
        const int bottom=height()-fontMetrics().height()-8;
        const double step=double(width())/points.size();
        const double bar=qMin(46.,step*0.78/series.size());
        painter.setPen(plotGrid());
        for (const int y : {1,bottom/2,bottom}) painter.drawLine(0,y,width(),y);
        painter.setPen(Qt::NoPen);
        for (int i=0;i<points.size();++i) {
            if (i==selected) painter.fillRect(QRectF(i*step,0,step,bottom),QColor(255,255,255,15));
            const auto row=points.at(i).toArray();
            const double start=(i+0.5)*step-series.size()*bar/2.;
            for (int j=0;j<series.size();++j) {
                const auto n=row.at(j);
                if (!n.isDouble() || n.toDouble()<0 || !std::isfinite(n.toDouble())) continue;
                if (quota && (n.toDouble()==0 || n.toDouble()>100)) continue;
                const double h=qMax(quota ? 0. : 1.5,bottom*qMin(1.,n.toDouble()/maximum));
                if (quota) {
                    QLinearGradient gradient(0,bottom,0,bottom-h);
                    gradient.setStops(Glance::stops(providers.at(i).toInt(-1),0));
                    painter.setBrush(gradient);
                } else {
                    auto color=shade(j);
                    color.setAlpha(i==selected ? 255:205);
                    painter.setBrush(color);
                }
                const double corner=qMin(2.,bar/4.);
                painter.drawRoundedRect(QRectF(start+j*bar,bottom-h,qMax(0.5,bar*0.9),h),corner,corner);
            }
        }
        painter.setPen(muted);
        const int extent=cells.size()>1 ? width()/2-6 : width();
        auto tick=[&](int i,int x,Qt::Alignment flag) {
            const auto name=cells.at(i).toArray().at(0).toString();
            painter.drawText(QRect(x,bottom+6,extent,fontMetrics().height()),flag,
                             fontMetrics().elidedText(name,Qt::ElideMiddle,extent));
        };
        tick(0,0,Qt::AlignLeft);
        if (cells.size()>1) tick(int(cells.size()-1),width()-extent,Qt::AlignRight);
        focus();
    }
public:
    Chart(const QJsonObject &section,QLabel *text)
        :points(section["bars"].toArray()),cells(section["rows"].toArray()),
         columns(section["columns"].toArray()),series(section["series"].toArray()),
         hours(section["slots"].toArray()),days(section["days"].toArray()),detail(text) {
        setObjectName("machineUsageChart");
        setAccessibleName(section["title"].toString());
        setFocusPolicy(Qt::StrongFocus);
        setMouseTracking(true);
        setFixedHeight(typeSize(calendar() ? 174 : 144));
        const auto mode=section["mode"].toString();
        double high = 0;
        for (const auto &row : points) for (const auto &n : row.toArray())
            if (n.isDouble() && std::isfinite(n.toDouble())) high=qMax(high,n.toDouble());
        quota=mode=="percent";
        providers=section["providers"].toArray();
        maximum = quota ? 100 : high>0 ? high : 1;
        focusRow(mode=="time" ? int(cells.size()-1) : 0);
    }
    void focusRow(int index) {
        if (index==selected || index<0 || index>=cells.size()) return;
        selected=index;
        if (calendar()) {
            selectedSlot=-1;
            for (int i=0;i<hours.size();++i)
                if (hours.at(i).toInt(-1)==selected) { selectedSlot=i; break; }
        }
        const auto reading=caption(index);
        detail->setText(reading);
        setAccessibleDescription(reading);
        update();
    }
};

inline QWidget *section(const QJsonObject &part,qint64 reportUntil=0,Explain explain={}) {
    auto *body = new QWidget;
    auto *box = new QVBoxLayout(body);
    box->setSpacing(8);
    box->setContentsMargins(0,0,0,0);
    const auto columns=part["columns"].toArray(), cells=part["rows"].toArray();
    const auto series=part["series"].toArray();
    Chart *graph=nullptr;
    if (!series.isEmpty() && !cells.isEmpty() && part["bars"].toArray().size()==cells.size()) {
        auto *keys=new QHBoxLayout;
        for (int i=0;i<series.size();++i) {
            auto *key=label("●  "+series.at(i).toString());
            key->setStyleSheet("color:"+shade(i).name()+";font-weight:500;");
            key->setSizePolicy(QSizePolicy::Preferred,QSizePolicy::Preferred);
            keys->addWidget(key);
        }
        if (series.size()>1) keys->addStretch();
        box->addLayout(keys);
        auto *detail=label({});
        graph=new Chart(part,detail);
        box->addWidget(graph);
        box->addWidget(detail);
    }
    auto *table=new QTableWidget(int(cells.size()),int(columns.size()));
    table->setObjectName("machineUsageTable");
    table->setAccessibleName(part["title"].toString());
    table->setEditTriggers(QAbstractItemView::NoEditTriggers);
    table->setSelectionBehavior(QAbstractItemView::SelectRows);
    table->setSelectionMode(QAbstractItemView::SingleSelection);
    table->setHorizontalScrollMode(QAbstractItemView::ScrollPerPixel);
    table->setShowGrid(false);
    table->setAlternatingRowColors(true);
    table->setWordWrap(false);
    table->verticalHeader()->hide();
    table->verticalHeader()->setDefaultSectionSize(typeSize(34));
    QStringList header;
    for (const auto &column : columns) header.append(column.toString());
    table->setHorizontalHeaderLabels(header);
    for (int i=0;i<cells.size();++i) {
        const auto row=cells.at(i).toArray();
        for (int j=0;j<columns.size();++j) {
            const QString value=row.at(j).toString("—");
            auto *cell=new QTableWidgetItem(value);
            if (j>0) cell->setTextAlignment(Qt::AlignVCenter|Qt::AlignRight);
            if (j==1) cell->setForeground(activeColor());
            cell->setToolTip(Qt::convertFromPlainText(value));
            table->setItem(i,j,cell);
        }
    }
    PlanPace *pace=nullptr;
    const auto readings=part.value("paceRows").toArray();
    if (!readings.isEmpty() && readings.size()==cells.size() && columns.size()>=2) {
        // Keep the original captured cells for the chart. The extra column
        // must age independently of the historical allowance and reset.
        constexpr int column=2;
        box->setAlignment(Qt::AlignTop);
        table->insertColumn(column);
        table->setCurrentCell(0,0);
        pace=new PlanPace(table,body);
        pace->display(readings,column,false,reportUntil);
    }
    table->horizontalHeader()->setResizeContentsPrecision(100);
    table->horizontalHeader()->setMinimumSectionSize(typeSize(86));
    table->resizeColumnsToContents();
    table->horizontalHeader()->setStretchLastSection(true);
    table->setFixedHeight(table->horizontalHeader()->sizeHint().height()+
                          qBound(1,int(cells.size()),8)*table->verticalHeader()->defaultSectionSize()+
                          table->horizontalScrollBar()->sizeHint().height()+6);
    if (graph) QObject::connect(table,&QTableWidget::currentCellChanged,graph,
                                [graph](int row,int,int,int){graph->focusRow(row);});
    box->addWidget(table);
    if (pace) {
        // A requested explanation can be taller than the visible report.
        // Lead with the answer and let the chart and table scroll below it.
        const auto now=QDateTime::currentSecsSinceEpoch();
        bool explaining=false;
        for (const auto &row : readings)
            if (!QuotaPace::explanation(row.toObject(),now).isEmpty()) { explaining=true; break; }
        if (explaining) box->insertWidget(0,pace);
        else box->addWidget(pace);
    }
    if (pace && explain) {
        auto *button=new QPushButton(QObject::tr("History && changes…"));
        button->setObjectName("machineQuotaExplain");
        button->setToolTip(QObject::tr("Review daily and weekday usage for the selected account and window."));
        box->addWidget(button,0,Qt::AlignLeft);
        pace->onExplain(button,explain);
    }
    return body;
}
} // namespace Usage

inline QWidget *machineUsageContent(QWidget *parent,const QJsonObject &display,Usage::Choose choose,qint64 reportUntil=0,
                                    Usage::Explain explain={},const QJsonObject &days={}) {
    const auto data=display["usage"].toObject();
    if (data.isEmpty() && days.isEmpty()) return nullptr;
    auto *body=new QWidget(parent);
    body->setObjectName("machineUsage");
    auto *layout=new QVBoxLayout(body);
    layout->setAlignment(Qt::AlignTop);
    layout->setContentsMargins(0,0,8,0);
    layout->setSpacing(12);
    auto *heading=new QHBoxLayout;
    auto *title=Usage::label(display["title"].toString("Report"),"chartTitle");
    title->setToolTip(Qt::convertFromPlainText(display["subtitle"].toString()));
    heading->addWidget(title,1);
    const auto links=data["links"].toArray();
    if (choose && !links.isEmpty()) {
        auto *explore=new QPushButton(QObject::tr("Explore"));
        explore->setObjectName("machineUsageExplore");
        auto *menu=new QMenu(explore);
        for (const auto &value : links) {
            const auto link=value.toObject();
            const auto name=link["tool"].toString(),group=link["group"].toString();
            auto *action=menu->addAction(link["title"].toString());
            QObject::connect(action,&QAction::triggered,body,[name,group,choose]{ choose(name,group); });
        }
        explore->setMenu(menu);
        heading->addWidget(explore);
    }
    layout->addLayout(heading);
    const auto cards=data["cards"].toArray();
    if (!cards.isEmpty()) layout->addWidget(new Usage::Metrics(cards));
    if (!days.isEmpty()) {
        auto *history=new PlanAllowance::DayHistory(body);
        history->display(days,days.value("historical").toBool() ? days.value("accessUntil").toInteger() : reportUntil);
        layout->addWidget(history);
    }
    const auto parts=data["sections"].toArray();
    if (!parts.isEmpty()) {
        // A reviewed plan-window read should open directly on its result.
        const int start=qMax(0,Usage::paceSection(parts));
        auto *panel=new QFrame;
        panel->setObjectName("chartBox");
        auto *box=new QVBoxLayout(panel);
        box->setSpacing(10);
        box->setContentsMargins(12,12,12,12);
        if (parts.size()>1) {
            auto *selector=new QComboBox;
            selector->setObjectName("machineUsageSection");
            selector->setAccessibleName(QObject::tr("Breakdown"));
            selector->setSizeAdjustPolicy(QComboBox::AdjustToMinimumContentsLengthWithIcon);
            selector->setMinimumContentsLength(14);
            selector->setMaximumWidth(typeSize(480));
            for (const auto &part : parts) selector->addItem(part.toObject()["title"].toString());
            selector->setCurrentIndex(start);
            box->addWidget(selector);
            QObject::connect(selector,&QComboBox::currentIndexChanged,panel,[box,parts,reportUntil,explain](int i) {
                if (i<0 || i>=parts.size()) return;
                if (auto *old=box->takeAt(1)) {
                    if (auto *widget=old->widget()) { widget->hide(); widget->deleteLater(); }
                    delete old;
                }
                box->addWidget(Usage::section(parts.at(i).toObject(),reportUntil,explain));
            });
        } else { box->addWidget(Usage::label(parts.at(0).toObject()["title"].toString(),"chartTitle")); }
        box->addWidget(Usage::section(parts.at(start).toObject(),reportUntil,explain));
        layout->addWidget(panel);
    }
    for (const auto &source : {display,data}) {
        for (const auto &note : source["notes"].toArray()) {
            const auto value=note.toString();
            if (value.isEmpty() || value.startsWith("--") || value.startsWith("agentmeter ")) continue;
            layout->addWidget(Usage::label(value,"subtle"));
        }
    }
    return body;
}

inline QWidget *machineUsage(QWidget *parent,const QString &area,const QString &page,
                             const QJsonObject &report,Usage::Choose choose,Usage::Explain explain={}) {
    if (area!="Usage" || (page!="History" && page!="Analytics" && page!="Quotas" && page!="Costs"))
        return nullptr;
    const bool shared=report["sharedReport"].toBool();
    if (shared) choose={};
    auto display=report["display"].toObject();
    const auto source=report[shared ? "hostReport":"fleet"].toObject();
    const bool stale=shared ? !source.value("fresh").toBool() : source.value("stale").toBool();
    auto until=source.value("freshUntil").toInteger();
    const auto expiry=source.value("expiresAt").toInteger();
    if (expiry>0 && (!until || expiry<until)) until=expiry;
    if (stale) until=1;
    if (shared || stale || report.value("tool")!="quotas" || source.value("permission")!="insights" ||
        until<=QDateTime::currentSecsSinceEpoch()) explain={};
    if (!shared && report.value("tool")=="finance" && !report.contains("view")) {
        const auto plans=report.value("subscriptions").toObject().value("plans").toArray();
        if (!plans.isEmpty() && !plans.first().toObject().contains("windows")) {
            auto notes=display.value("notes").toArray();
            notes.append(QObject::tr("For current plan estimates, open Report options → Filters → Plan windows and review a live read. Costs and insights access are required."));
            display["notes"]=notes;
        }
    }
    const auto catalog=report["machinePage"].toObject()["choices"].toArray();
    if (choose && !catalog.isEmpty() && display["usage"].isObject()) {
        auto usage=display["usage"].toObject();
        QSet<QString> tools;
        for (const auto &entry : catalog) tools.insert(entry.toObject()["tool"].toString());
        QJsonArray links;
        for (const auto &link : usage["links"].toArray())
            if (tools.contains(link.toObject()["tool"].toString())) links.append(link);
        usage["links"]=links;
        display["usage"]=usage;
    }
    QJsonObject days;
    const auto flags=report.value("selections").toObject();
    const auto account=flags.value("--account").toString();
    const auto now=QDateTime::currentSecsSinceEpoch();
    if (!shared && source.value("permission")=="insights" && !source.value("quotaSuperseded").toBool() &&
        expiry>now && report.value("tool")=="quotas" && flags.value("--explain")=="" && !account.isEmpty()) {
        const auto detail=display.value("usage").toObject();
        const auto history=detail.value("days").toObject(report.value("days").toObject());
        const bool historical=history.value("historical").toBool();
        auto candidates=report.value("windows").toArray();
        if (candidates.isEmpty())
            for (const QJsonValue section : detail.value("sections").toArray())
                for (const QJsonValue row : section["paceRows"].toArray()) candidates.append(row);
        for (const QJsonValue row : std::as_const(candidates)) {
            if (row["account"]!=account || row["superseded"].toBool() || (!historical && (stale || until<=now))) continue;
            if (!PlanAllowance::DayHistory::matches(history,row.toObject(),now)) continue;
            days=history;
            days["accessUntil"]=expiry;
            break;
        }
    }
    return machineUsageContent(parent,display,choose,until,explain,days);
}
} // namespace Dashboard
