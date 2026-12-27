#pragma once

#include <QtWidgets>

// The Windows light palette can otherwise erase the outline on a dark surface.
class DashboardStyle final : public QProxyStyle {
    Q_DISABLE_COPY_MOVE(DashboardStyle)
public:
    DashboardStyle() : QProxyStyle("Fusion") {}
    void drawPrimitive(PrimitiveElement pe,const QStyleOption *opt,QPainter *p,const QWidget *widget) const override {
        if (pe!=PE_IndicatorCheckBox) { QProxyStyle::drawPrimitive(pe,opt,p,widget); return; }
        p->save();
        p->setRenderHint(QPainter::Antialiasing);
        if (!(opt->state & State_Enabled)) p->setOpacity(.5);
        const bool on=bool(opt->state & (State_On|State_NoChange));
        QRectF box=QRectF(opt->rect).adjusted(1,1,-1,-1);
        p->setBrush(QColor(on ? "#57ddc2" : "#171a20"));
        p->setPen(QPen(QColor(on || opt->state & (State_MouseOver|State_HasFocus) ? "#57ddc2" : "#b6bdca"),1.5));
        p->drawRoundedRect(box,3,3);
        if (on) {
            p->setPen(QPen(QColor("#10241f"),2,Qt::SolidLine,Qt::RoundCap,Qt::RoundJoin));
            const QPointF c=box.center();
            if (opt->state & State_NoChange) p->drawLine(c-QPointF(3,0),c+QPointF(3,0));
            else p->drawPolyline(QPolygonF{c+QPointF(-3,0),c+QPointF(-1,2),c+QPointF(3,-2)});
        }
        p->restore();
    }
};

inline QString dashboardTheme()
{
    return QString::fromUtf8(R"(
        QWidget { background:#111216; color:#e8e9ed; font-size:13px; }
        QWidget#rail { background:#1a1b1f; border-right:1px solid #2e3036; }
        QWidget#rail QWidget { background:transparent; }
        QWidget#rail QPushButton#nav { background:transparent; border:0; padding:9px 12px; text-align:left; font-weight:600; font-size:14px; }
        QWidget#rail QPushButton#nav:hover { background:#292c31; }
        QWidget#rail QPushButton#nav:checked { background:#1e3534; color:#5ce1ca; }
        QWidget#rail QPushButton#nav:focus { border:1px solid #52bba9; padding:8px 11px; }
        QLabel#caption { color:#a6a8b0; padding:6px 8px; font-weight:600; font-size:11px; letter-spacing:1px; }
        QLabel#heading { font-weight:700; font-size:26px; }
        QLabel#status { color:#67d6c2; font-size:12px; }
        QLabel { background:transparent; }
        QLabel#tile { background:#1e1f24; border:1px solid #303138; border-radius:10px; padding:13px; color:#babcc5; }
        QPushButton,QComboBox,QLineEdit { padding:7px 11px; background:#26282e; border:1px solid #383b42; border-radius:6px; }
        QPushButton:hover, QComboBox:hover { border-color:#5fe1ca; }
        QComboBox { padding-right:24px; }
        QFrame#chartBox { border:1px solid #303138; background:#1d1e23; border-radius:11px; }
        QFrame#chartBox QWidget { background:transparent; }
        QLabel#chartTitle { font-size:15px; font-weight:600; }
        QProgressBar#incidentObserved, QProgressBar#incidentBaseline { border:0; border-radius:4px; background:#303138; }
        QProgressBar#incidentObserved::chunk { border-radius:4px; background:#5fe1ca; }
        QProgressBar#incidentBaseline::chunk { border-radius:4px; background:#a6b9ca; }
        QTableWidget::item { padding:3px 7px; }
        QTableWidget::item:selected, QTableView::item:selected, QTreeWidget#executionTree::item:selected { color:white; background:#22504d; }
        QComboBox QAbstractItemView { background:#24262c; selection-background-color:#255049; }
        QLineEdit:focus,QComboBox:focus,QPushButton:focus { border-color:#55c6b3; }
        QHeaderView::section { background:#24262d; padding:8px; border:0; color:#c7d6e5; }
        QTableWidget, QTreeWidget#executionTree { alternate-background-color:#202126; background:#1a1b20; border:0; selection-background-color:#27554f; }
        QTabBar::tab { background:#202126; color:#b4c9d9; padding:11px 15px; border-bottom:2px solid #233140; }
        QTabBar::tab:selected { background:#203938; color:#60e4c7; border-bottom:2px solid #60e4c7; }
        QScrollBar:horizontal { height:10px; background:#16171b; }
        QScrollBar:vertical { width:10px; background:#16171b; }
        QScrollBar::handle { background:#486073; border-radius:4px; min-height:22px; min-width:22px; }
        QScrollBar::add-line,QScrollBar::sub-line { width:0; height:0; }
        QMenu::item { padding:6px 15px; }
        QMenu::item:selected { background:#27554f; }
        QToolTip { background:#24262d; color:white; }
    )");
}
