#pragma once

#include <QtWidgets>
#include <algorithm>

namespace Dashboard {
inline const QString accent = QStringLiteral("#55d7bf");
inline const QColor text("#edf2f8"), muted("#a6b2c2"), warning("#ffbf74"), grid("#2b3744");
inline const QColor fresh("#55d7bf"), cached("#918cdc"), output("#f1b16c");

inline int typeSize(int size)
{
    // Qt handles screen scaling. Retain a larger desktop font preference too.
    static const int base = (std::max)(16, QFontInfo(QApplication::font()).pixelSize());
    return (size * base + 8) / 16;
}

inline QColor activeColor()
{
    const auto chosen = qApp->property("dashboardAccent").value<QColor>();
    return chosen.isValid() ? chosen : QColor(accent);
}
}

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
        const auto active = Dashboard::activeColor();
        p->setBrush(on ? active : QColor("#171a20"));
        p->setPen(QPen(on || opt->state & (State_MouseOver|State_HasFocus) ? active : Dashboard::muted,1.5));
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

inline QString dashboardTheme(const QString &accent = Dashboard::accent, bool dense = false)
{
    auto css = QString::fromUtf8(R"(
        QWidget { background:#11151c; color:#edf2f8; font-size:@bodypx; }
        QWidget#rail { background:#0f1319; border-right:1px solid #29323f; }
        QWidget#rail QWidget { background:transparent; }
        QWidget#rail QPushButton#nav { color:#c6d0dd; border:1px solid transparent; border-radius:7px;
            padding:@nav; text-align:left; font-weight:500; font-size:@controlpx; }
        QWidget#rail QPushButton#nav:hover { background:#222b37; color:#edf2f8; }
        QWidget#rail QPushButton#nav:checked { background:@active; color:@accent; font-weight:600; border-left:3px solid @accent; }
        QWidget#rail QPushButton#nav:focus { border-color:@accent; }
        QWidget#rail QPushButton#dashboardSettings, QWidget#rail QPushButton#toggleWidget, QWidget#rail QPushButton#toggleSidebar {
            padding:6px 10px; font-size:@controlpx; border:1px solid transparent; text-align:left; }
        QWidget#rail QPushButton#dashboardSettings:hover, QWidget#rail QPushButton#toggleWidget:hover,
        QWidget#rail QPushButton#toggleSidebar:hover { background:#283240; }
        QWidget#rail QPushButton#dashboardSettings:focus, QWidget#rail QPushButton#toggleWidget:focus,
        QWidget#rail QPushButton#toggleSidebar:focus { border-color:@accent; }
        QLabel { background:transparent; }
        QLabel#brand { font-weight:600; font-size:@brandpx; }
        QLabel#caption { color:#a6b2c2; padding:5px 10px; font-weight:500; font-size:@metapx; letter-spacing:1px; }
        QLabel#heading { font-weight:600; font-size:@titlepx; }
        QLabel#status, QLabel#subtle { color:#a6b2c2; font-size:@controlpx; }
        QLabel#tile { background:#181e26; border:1px solid #2b3441; border-radius:9px; padding:@tile; color:#c6d0dd; font-size:@controlpx; }
        QFrame#metrics { background:#181e26; border:1px solid #2a3441; border-radius:9px; }
        QFrame#metrics QWidget { background:transparent; }
        QPushButton, QComboBox, QLineEdit, QAbstractSpinBox, QToolButton {
            padding:7px 11px; background:#1d2530; border:1px solid #364252; border-radius:6px;
            color:#e4ebf3; font-size:@controlpx; selection-background-color:@selection; selection-color:white; }
        QPushButton:hover, QComboBox:hover, QToolButton:hover { background:#273240; border-color:#708298; }
        QPushButton:pressed, QToolButton:pressed { background:@active; }
        QComboBox { padding-right:24px; }
        QLineEdit { background:#171d26; }
        QLineEdit:focus, QComboBox:focus, QPushButton:focus, QToolButton:focus, QAbstractSpinBox:focus {
            border-color:@accent; }
        QPushButton:disabled, QToolButton:disabled, QComboBox:disabled, QLineEdit:disabled, QCheckBox:disabled { color:#8895a6; }
        QCheckBox { font-size:@controlpx; spacing:7px; }
        QFrame#chartBox { border:1px solid #2a3441; background:#181e26; border-radius:9px; }
        QFrame#chartBox QWidget { background:transparent; }
        QFrame#chartBox QComboBox { background:#1d2530; }
        QLabel#chartTitle { font-size:@bodypx; font-weight:500; }
        QProgressBar#incidentObserved, QProgressBar#incidentBaseline { border:0; border-radius:4px; background:#303b49; }
        QProgressBar#incidentObserved::chunk { border-radius:4px; background:@accent; }
        QProgressBar#incidentBaseline::chunk { border-radius:4px; background:#a6b2c2; }
        QTableView, QTreeView { alternate-background-color:#1a212b; background:#151b23; border:1px solid #2a3441;
            border-radius:8px; selection-background-color:@selection; selection-color:white; gridline-color:#293440; }
        QTableView:focus, QTreeView:focus { border-color:@accent; }
        QTableWidget::item { padding:3px 7px; }
        QTableView::item:hover, QTreeView::item:hover { background:#222d3a; }
        QTableView::item:selected, QTreeView::item:selected { color:white; background:@selection; }
        QComboBox QAbstractItemView { background:#1e2631; selection-background-color:@selection; selection-color:white; }
        QHeaderView { background:#202935; }
        QHeaderView::section, QTableCornerButton::section {
            background:#202935; padding:8px 6px; border:0; border-bottom:1px solid #2e3a48; color:#bfcbda; font-size:@controlpx; font-weight:500; }
        QHeaderView::section:hover { color:white; background:#2a3645; }
        QTabBar::tab { background:#181e26; color:#b9c5d2; padding:9px 13px; border-bottom:2px solid #323e4c; font-size:@controlpx; }
        QTabBar::tab:hover { color:white; background:#242f3d; }
        QTabBar::tab:selected { background:@active; color:@accent; border-bottom:2px solid @accent; }
        QTabBar:focus::tab:selected { border-bottom-color:white; }
        QTabBar[segmented=true] { background:#181e26; border-radius:8px; }
        QTabBar[segmented=true]::tab { background:transparent; padding:6px 13px; margin:3px 1px;
            border:1px solid transparent; border-radius:6px; color:#afbbca; }
        QTabBar[segmented=true]::tab:first { margin-left:3px; }
        QTabBar[segmented=true]::tab:last { margin-right:3px; }
        QTabBar[segmented=true]::tab:hover { color:white; }
        QTabBar[segmented=true]::tab:selected { background:#303d4e; border-color:#3b4b60; color:white; }
        QTabBar[segmented=true]:focus::tab:selected { border-color:@accent; }
        QScrollBar:horizontal { height:9px; background:transparent; }
        QScrollBar:vertical { width:9px; background:transparent; }
        QScrollBar::handle { background:#4b596a; border-radius:4px; min-height:24px; min-width:24px; }
        QScrollBar::handle:hover { background:#708298; }
        QScrollBar::add-line, QScrollBar::sub-line { width:0; height:0; }
        QScrollBar::add-page, QScrollBar::sub-page { background:transparent; }
        QMenu { background:#1d2530; border:1px solid #384454; }
        QMenu::item { padding:7px 18px; font-size:@controlpx; }
        QMenu::item:selected { background:@selection; }
        QToolTip { background:#242e3b; border:1px solid #435165; color:white; font-size:@controlpx; }
    )");
    const auto shade = [&](int mix) {
        const QColor chosen(accent);
        const auto channel = [mix](int fg, int bg) { return (fg * mix + bg * (100 - mix)) / 100; };
        return QColor(channel(chosen.red(), 20), channel(chosen.green(), 28), channel(chosen.blue(), 37)).name();
    };
    const auto px = [](int size) { return QString::number(Dashboard::typeSize(size)); };
    css.replace("@accent", accent).replace("@active", shade(15)).replace("@selection", shade(24))
       .replace("@body", px(16)).replace("@control", px(14)).replace("@meta", px(12))
       .replace("@brand", px(19)).replace("@title", px(25))
       .replace("@tile", dense ? "8px" : "12px").replace("@nav", dense ? "6px 10px" : "9px 10px");
    return css;
}
