#pragma once

#include "accessibility.h"
#include <QtWidgets>
#include <algorithm>

namespace Dashboard {
inline const QString accent = QStringLiteral("#55d7bf");
inline const QColor text("#edf2f8"), muted("#a6b2c2"), warning("#ffbf74"), grid("#2b3744");
inline const QColor fresh("#55d7bf"), cached("#918cdc"), output("#f1b16c");

inline QColor plotGrid()
{
    return accessibility.increaseContrast ? QColor("#788da0") : grid;
}

inline int typeSize(int size)
{
    // Qt handles screen scaling. Retain a larger desktop font preference too.
    static const int base = (std::max)(16, QFontInfo(QApplication::font()).pixelSize());
    return (size * base * accessibility.textScale + 800) / 1600;
}

inline QColor activeColor()
{
    const auto chosen = qApp->property("dashboardAccent").value<QColor>();
    return chosen.isValid() ? chosen : QColor(accent);
}

// Keep custom-painted controls in step with the dashboard's stylesheet.
inline QColor panelColor() { return accessibility.increaseContrast ? QColor(Qt::black) : QColor("#181e26"); }
inline QColor edgeColor() { return accessibility.increaseContrast ? QColor("#b5c9dc") : QColor("#2b3541"); }
inline QColor focusColor() { return accessibility.increaseContrast ? QColor("#fff073") : activeColor(); }
inline QColor aiColor() { return activeColor(); }
inline QColor systemColor()
{
    // A blue accent is available in Settings. Keep the two series distinct.
    if (activeColor() == QColor("#73baff"))
        return accessibility.increaseContrast ? QColor("#ffdda0") : QColor("#ffbf74");
    return accessibility.increaseContrast ? QColor("#a6d6ff") : QColor("#78bbff");
}
inline QColor performanceColor(int index)
{
    static const QColor tones[] = {QColor("#61b5ff"),QColor("#bd99ff"),QColor("#55d7bf"),QColor("#ff9e68")};
    const auto &tone = tones[qBound(0,index,3)];
    return accessibility.increaseContrast ? tone.lighter(120) : tone;
}
inline QColor hoverColor() { return accessibility.increaseContrast ? QColor("#263b50") : QColor("#202833"); }
inline QColor labelColor() { return accessibility.increaseContrast ? QColor(Qt::white) : text; }
inline QColor detailColor() { return accessibility.increaseContrast ? QColor("#dce5ef") : muted; }
inline QColor tinted(const QColor &base, const QColor &ink, int percent)
{
    const auto channel = [percent](int fg, int bg) { return (fg * percent + bg * (100 - percent)) / 100; };
    return QColor(channel(ink.red(),base.red()),channel(ink.green(),base.green()),channel(ink.blue(),base.blue()));
}
}

// The Windows light palette can otherwise erase the outline on a dark surface.
class DashboardStyle final : public QProxyStyle {
    Q_DISABLE_COPY_MOVE(DashboardStyle)
public:
    DashboardStyle() : QProxyStyle("Fusion") {}
    using QProxyStyle::polish;
    void polish(QPalette &palette) override {
        QProxyStyle::polish(palette);
        // Native glyphs, menu checks and unstyled parts of controls should
        // remain legible when the desktop uses a light system palette.
        palette.setColor(QPalette::Window,QColor("#11151c"));
        palette.setColor(QPalette::WindowText,Dashboard::labelColor());
        palette.setColor(QPalette::Button,QColor("#1d2530"));
        palette.setColor(QPalette::Base,QColor("#151b23"));
        palette.setColor(QPalette::AlternateBase,QColor("#1a212b"));
        palette.setColor(QPalette::ToolTipBase,QColor("#242e3b"));
        palette.setColor(QPalette::ToolTipText,Dashboard::labelColor());
        palette.setColor(QPalette::PlaceholderText,Dashboard::detailColor());
        palette.setColor(QPalette::Highlight,QColor("#245268"));
        palette.setColor(QPalette::HighlightedText,Qt::white);
        palette.setColor(QPalette::Link,QColor("#86c7ff"));
        palette.setColor(QPalette::LinkVisited,QColor("#cfbaff"));
        for (auto role : {QPalette::Text, QPalette::ButtonText, QPalette::WindowText}) {
            palette.setColor(role,Dashboard::labelColor());
            palette.setColor(QPalette::Disabled,role,QColor("#97a6b8"));
        }
    }
    void polish(QWidget *widget) override {
        QProxyStyle::polish(widget);
        if (auto *table=qobject_cast<QTableView *>(widget)) {
            if (table->editTriggers()==QAbstractItemView::NoEditTriggers) table->setTabKeyNavigation(false);
            table->installEventFilter(this);
        }
    }
    bool eventFilter(QObject *watched,QEvent *event) override {
        if (event->type()==QEvent::KeyPress) {
            auto *key=static_cast<QKeyEvent *>(event);
            auto *table=qobject_cast<QTableView *>(watched);
            if (table && key->key()==Qt::Key_F2 && key->modifiers()==Qt::NoModifier &&
                table->editTriggers()==QAbstractItemView::NoEditTriggers) {
                const auto text=Dashboard::tableReading(table);
                if (!text.isEmpty()) {
                    const auto rect=table->visualRect(table->currentIndex());
                    auto *surface=table->viewport();
                    QToolTip::showText(surface->mapToGlobal(rect.bottomLeft()),Qt::convertFromPlainText(text),surface,rect);
                    return true;
                }
            }
        }
        return QProxyStyle::eventFilter(watched,event);
    }
    int styleHint(StyleHint hint,const QStyleOption *option=nullptr,const QWidget *widget=nullptr,
                  QStyleHintReturn *result=nullptr) const override {
        if (Dashboard::accessibility.reduceMotion &&
            (hint==SH_Widget_Animation_Duration || hint==SH_Widget_Animate || hint==SH_Menu_FadeOutOnHide))
            return 0;
        return QProxyStyle::styleHint(hint,option,widget,result);
    }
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
        QWidget#rail { background:#0e131a; border-right:1px solid @edge; }
        QWidget#rail QWidget { background:transparent; }
        QWidget#rail QFrame#sidebarDivider { background:@edge; border:0; }
        QLabel { background:transparent; }
        QLabel#brand { font-weight:600; font-size:@brandpx; }
        QLabel#caption { color:#a6b2c2; padding:5px 10px; font-weight:500; font-size:@metapx; letter-spacing:1px; }
        QLabel#heading { font-weight:600; font-size:@titlepx; }
        QLabel#fleetSummary { font-size:@summarypx; font-weight:600; color:#60e4c7; }
        QLabel#reportedMetric { font-size:@metricpx; font-weight:600; color:@accent; }
        QLabel#powerSystem { font-size:@powerpx; font-weight:600; color:@system; }
        QLabel#powerAI { font-size:@powerpx; font-weight:600; color:@accent; }
        QLabel[allowanceNote="true"] { font-size:@smallpx; color:#a6b2c2; }
        QLabel#subtle { color:#a6b2c2; font-size:@controlpx; }
        QLabel#status { background:#181e26; color:#c6d0dd; font-size:@smallpx; font-weight:500;
            border:1px solid @edge; border-radius:8px; padding:5px 9px; }
        QLabel#tile { background:#181e26; border:1px solid @edge; border-radius:10px; padding:@tile; color:#c6d0dd; font-size:@controlpx; }
        QFrame#metrics { background:#181e26; border:1px solid @edge; border-radius:10px; }
        QFrame#metrics[comparison=true] { background:transparent; border:0; }
        QFrame#metrics QWidget { background:transparent; }
        QPushButton, QComboBox, QLineEdit, QAbstractSpinBox, QToolButton {
            padding:7px 11px; background:#1d2530; border:1px solid #405064; border-radius:7px;
            color:#e4ebf3; font-size:@controlpx; selection-background-color:@selection; selection-color:white; }
        QPushButton:hover, QComboBox:hover, QToolButton:hover { background:#273240; border-color:#708298; }
        QPushButton:pressed, QToolButton:pressed { background:@active; border-color:@accent; }
        QComboBox { padding-right:24px; }
        QLineEdit { background:#171d26; }
        QLineEdit:focus, QComboBox:focus, QPushButton:focus, QToolButton:focus, QAbstractSpinBox:focus {
            border:2px solid @accent; padding:6px 10px; }
        QComboBox:focus { padding-right:23px; }
        QPushButton:disabled, QToolButton:disabled, QComboBox:disabled, QLineEdit:disabled, QCheckBox:disabled { color:#97a6b8; }
        QCheckBox:focus, QRadioButton:focus { color:@accent; text-decoration:underline; }
        QCheckBox { font-size:@controlpx; spacing:7px; }
        QFrame#chartBox { border:1px solid @edge; background:#181e26; border-radius:10px; }
        QFrame#chartBox QWidget { background:transparent; }
        QFrame#chartBox QComboBox { background:#1d2530; }
        QLabel#chartTitle { font-size:@bodypx; font-weight:500; }
        QProgressBar#incidentObserved, QProgressBar#incidentBaseline { border:0; border-radius:4px; background:#303b49; }
        QProgressBar#incidentObserved::chunk { border-radius:4px; background:@accent; }
        QProgressBar#incidentBaseline::chunk { border-radius:4px; background:#a6b2c2; }
        QTableView, QTreeView { alternate-background-color:#1a212b; background:#151b23; border:1px solid @edge;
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
        QTabBar[segmented=true]::tab:hover { color:white; background:#242f3d; }
        QTabBar[segmented=true]::tab:selected { background:#304156; border-color:#465b73; color:white; }
        QTabBar[segmented=true]:focus::tab:selected { border-color:@accent; }
        QTabBar#dashboardTabs::tab:selected { background:@active; border:1px solid @accentEdge; color:@accent; }
        QTabBar#dashboardTabs:focus::tab:selected { border-color:@accent; }
        QScrollBar:horizontal { height:9px; background:transparent; }
        QScrollBar:vertical { width:9px; background:transparent; }
        QScrollBar::handle { background:#5e7186; border-radius:4px; min-height:24px; min-width:24px; }
        QScrollBar::handle:hover { background:#869cb5; }
        QScrollBar::add-line, QScrollBar::sub-line { width:0; height:0; }
        QScrollBar::add-page, QScrollBar::sub-page { background:transparent; }
        QMenu { background:#1d2530; border:1px solid #384454; }
        QMenu::item { padding:7px 18px; font-size:@controlpx; }
        QMenu::item:selected { background:@selection; }
        QToolTip { background:#242e3b; border:1px solid #435165; color:white; font-size:@controlpx; }
    )");
    if (Dashboard::accessibility.increaseContrast) {
        for (const auto *color : {"#11151c","#0e131a","#151b23","#171d26","#181e26"})
            css.replace(color,"#000000");
        for (const auto *color : {"#edf2f8","#a6b2c2","#bfcbda","#b9c5d2","#afbbca","#e4ebf3","#c6d0dd"})
            css.replace(color,"#ffffff");
        for (const auto *color : {"#405064","#323e4c","#5e7186","#384454"})
            css.replace(color,"#b5c9dc");
        css.replace("#97a6b8","#c3cad3");
        css += QStringLiteral(R"(
            QPushButton:focus, QToolButton:focus, QComboBox:focus, QLineEdit:focus,
            QAbstractSpinBox:focus, QTableView:focus, QTreeView:focus {
                border:2px solid #fff073; }
            QCheckBox:focus, QRadioButton:focus { color:#fff073; text-decoration:underline; }
            QTableView::item:selected, QTreeView::item:selected, QMenu::item:selected {
                color:white; background:#134f80; }
            QTabBar::tab:selected, QTabBar[segmented=true]::tab:selected, QTabBar#dashboardTabs::tab:selected {
                color:white; background:#134f80; border-bottom:3px solid #b5c9dc; }
            QTabBar:focus::tab:selected, QTabBar[segmented=true]:focus::tab:selected,
            QTabBar#dashboardTabs:focus::tab:selected { border-color:#fff073; }
            QScrollBar:horizontal { height:15px; }
            QScrollBar:vertical { width:15px; }
        )");
    }
    const auto shade = [&](int mix) {
        return Dashboard::tinted(QColor("#141c25"),QColor(accent),mix).name();
    };
    const auto px = [](int size) { return QString::number(Dashboard::typeSize(size)); };
    css.replace("@edge",Dashboard::edgeColor().name()).replace("@accentEdge",shade(32))
       .replace("@system",Dashboard::systemColor().name()).replace("@power",px(23))
       .replace("@accent", accent).replace("@active", shade(15)).replace("@selection", shade(24))
       .replace("@body", px(16)).replace("@control", px(14)).replace("@meta", px(12))
       .replace("@brand", px(19)).replace("@title", px(25))
       .replace("@summary",px(18)).replace("@metric",px(20)).replace("@small",px(13))
       .replace("@tile", dense ? "8px" : "12px");
    return css;
}
