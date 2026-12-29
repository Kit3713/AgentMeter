#pragma once
#include <QtWidgets>
#include "dashboardtheme.h"
#include <functional>
#include <utility>

namespace Dashboard {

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
    void select(int index) {
        if (index==current) return;
        current=index;
        setAccessibleDescription(current>=0 ? reading(current) :
            tr("Use the arrow keys to inspect the samples and Escape to clear."));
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
    void mouseMoveEvent(QMouseEvent *e) override { inspect(e->position().x()); }
    void leaveEvent(QEvent *event) override {
        if (selected) select(pinned);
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
        const int h=fm.height(), w=qMax(1,width()-24), top=2*h+11, bottom=height()-h-8;
        p.setPen(hasFocus()? activeColor():grid);
        p.drawRoundedRect(rect().adjusted(1,1,-1,-1),8,8);
        p.setPen(text);
        p.drawText(12,5+fm.ascent(),fm.elidedText(title,Qt::ElideRight,w));
        p.setPen(current<0? muted:color);
        const auto detail=current<0 ? tr("Peak %1").arg(points[peak].label) : reading(current);
        p.drawText(12,7+h+fm.ascent(),fm.elidedText(detail,Qt::ElideMiddle,w));
        if (bottom<=top) return;
        p.setPen(grid);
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
        setAccessibleDescription(tr("Use the arrow keys to inspect the samples and Escape to clear."));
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
            tiles->addWidget(cards[i],i/columns,i%columns);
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
    MachineActivityPanel(QWidget *parent,const QJsonObject &report,const QJsonObject &panel,
                         std::function<void(const QString &,const QString &)> choose,
                         std::function<void(const QString &)> focus,
                         std::function<void(qint64)> at) : QWidget(parent) {
        setObjectName("machineActivity");
        auto *page=new QVBoxLayout(this);
        page->setContentsMargins(0,0,0,8);
        page->setSpacing(10);
        tiles=new QGridLayout;
        tiles->setSpacing(8);
        page->addLayout(tiles);
        const auto metrics=panel.value("metrics").toArray();
        for (const auto &raw:metrics) {
            const auto item=raw.toObject();
            auto *tile=new QFrame(this);
            tile->setObjectName("metrics");
            auto *stack=new QVBoxLayout(tile);
            stack->setSpacing(3);
            stack->addWidget(label(item.value("title").toString()));
            stack->addWidget(label(item.value("value").toString(),"brand"));
            stack->addWidget(label(item.value("note").toString()));
            cards.append(tile);
        }
        const auto name=panel.value("tool").toString();
        auto source=panel;
        if (source.value("charts").toArray().isEmpty() && (name=="agents" || name=="impact live" || name=="disk live")) {
            const auto shared=report.value("machinePage").toObject().value("activity").toObject();
            if (shared.value("tool")==name && !shared.value("historical").toBool(true)) source=shared;
        }
        const auto groups=source.value("charts").toArray();
        if (!groups.isEmpty()) page->addWidget(label(source.value("chartSource").toString()));
        plots=new QGridLayout;
        page->addLayout(plots);
        for (const auto &raw:groups) {
            auto *chart=new MachineActivityChart(raw.toObject(),charts.size()%2?cached:activeColor(),this);
            charts.append(chart);
        }
        arrange(true);
        const bool managed=report.value("sharedReport")!=true;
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

inline QWidget *machineActivity(QWidget *parent,const QString &area,const QString &page,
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
