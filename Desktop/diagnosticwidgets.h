#pragma once

#include "dashboardtheme.h"
#include <functional>

namespace Dashboard::Diagnostics {
inline QLabel *label(const QString &text,const QString &role="subtle") {
    auto *value=new QLabel;
    value->setObjectName(role);
    value->setTextFormat(Qt::PlainText);
    value->setSizePolicy(QSizePolicy::Ignored,QSizePolicy::Preferred);
    value->setWordWrap(true);
    value->setText(text);
    return value;
}
inline QLabel *title(const QString &text,int size=17) {
    auto *value=label(text,"diagnosticTitle");
    value->setStyleSheet(QString("font-size:%1px;font-weight:600;").arg(typeSize(size)));
    return value;
}
inline QColor tint(const QString &state) {
    if (state=="failed" || state=="warning" || state=="available" || state=="update") return warning;
    if (state=="ok" || state=="current" || state=="verified") return activeColor();
    return accessibility.increaseContrast ? Dashboard::text : muted;
}
inline QString time(qint64 stamp) {
    if (stamp<=0) return {};
    const auto at=QDateTime::fromSecsSinceEpoch(stamp);
    return QLocale().toString(at,QLocale::ShortFormat);
}
inline QVBoxLayout *group(QVBoxLayout *parent,const QString &name={}) {
    if (!name.isEmpty()) parent->addWidget(title(name));
    auto *card=new QFrame;
    card->setObjectName("chartBox");
    // The natural height of a wrapping label depends on the final card
    // width. A vertical Minimum policy reserves its narrowest size hint.
    card->setSizePolicy(QSizePolicy::Expanding,QSizePolicy::Preferred);
    auto *rows=new QVBoxLayout(card);
    rows->setContentsMargins(8,6,8,6);
    rows->setSpacing(2);
    parent->addWidget(card);
    return rows;
}

// A disclosure is a single focus target even if its title, measurement
// and status wrap. The text remains native, selectable in the detail area.
class Disclosure final : public QAbstractButton {
    Q_DISABLE_COPY_MOVE(Disclosure)
    QBoxLayout *line=new QBoxLayout(QBoxLayout::LeftToRight,this);
    QLabel *badge;
    const bool expandable;
    bool hitButton(const QPoint &point) const override { return rect().contains(point); }
    void resizeEvent(QResizeEvent *e) override {
        QAbstractButton::resizeEvent(e);
        const bool stack=width()<typeSize(420) || badge->sizeHint().width()>width()/2;
        line->setDirection(stack ? QBoxLayout::TopToBottom : QBoxLayout::LeftToRight);
        badge->setAlignment((stack ? Qt::AlignLeading : Qt::AlignTrailing)|Qt::AlignVCenter);
    }
    void keyPressEvent(QKeyEvent *e) override {
        if (e->key()==Qt::Key_Return || e->key()==Qt::Key_Enter) { click(); return; }
        if (expandable && (e->key()==Qt::Key_Left || e->key()==Qt::Key_Right)) {
            setChecked((e->key()==Qt::Key_Right)!=isRightToLeft());
            return;
        }
        QAbstractButton::keyPressEvent(e);
    }
    void paintEvent(QPaintEvent *) override {
        QPainter p(this);
        p.setRenderHint(QPainter::Antialiasing);
        p.setPen(hasFocus() ? QPen(focusColor(),2) : QPen(Qt::NoPen));
        QColor fill=activeColor();
        fill.setAlpha(isChecked() || isDown() ? 28 : underMouse() ? 16 : 0);
        p.setBrush(fill);
        p.drawRoundedRect(QRectF(rect()).adjusted(1,1,-1,-1),7,7);
        const int inset=typeSize(20);
        p.translate(isRightToLeft() ? inset : width()-inset,height()/2);
        p.rotate(expandable && isChecked() ? 90 : isRightToLeft() ? 180 : 0);
        p.scale(typeSize(16)/16.,typeSize(16)/16.);
        p.setPen(QPen(hasFocus() || underMouse() ? activeColor() : detailColor(),
                      2.,Qt::SolidLine,Qt::RoundCap,Qt::RoundJoin));
        p.drawPolyline(QPolygonF{QPointF(-3,-6),QPointF(3,0),QPointF(-3,6)});
    }
public:
    Disclosure(const QString &id,const QString &name,const QString &value,const QString &status,
               const QString &state,bool expand=true) : badge(label(status,"diagnosticStatus")),expandable(expand) {
        setObjectName(id);
        setFocusPolicy(Qt::StrongFocus);
        setCursor(Qt::PointingHandCursor);
        setCheckable(expand);
        setAttribute(Qt::WA_Hover);
        setSizePolicy(QSizePolicy::Expanding,QSizePolicy::Preferred);
        QStringList summary{name,value,status};
        summary.removeAll(QString());
        setAccessibleName(summary.join(" · "));
        if (expand) setAccessibleDescription(tr("Press Enter or Space to show or hide details."));
        setToolTip(Qt::convertFromPlainText(accessibleName()));
        const int trailing=typeSize(40);
        line->setContentsMargins(isRightToLeft()?trailing:11,10,isRightToLeft()?11:trailing,10);
        line->setSpacing(5);
        auto *text=new QVBoxLayout;
        text->setSpacing(3);
        text->addWidget(title(name,16));
        if (!value.isEmpty()) text->addWidget(label(value));
        // A horizontal strut preserves the 44 px target in both orientations.
        // A fixed button minimum can override taller wrapped contents.
        auto *copy=new QHBoxLayout;
        copy->addStrut(typeSize(44)-20);
        copy->addLayout(text);
        line->addLayout(copy,1);
        badge->setSizePolicy(QSizePolicy::Preferred,QSizePolicy::Preferred);
        badge->setWordWrap(true);
        badge->setStyleSheet("color:"+tint(state).name()+";font-weight:500;");
        line->addWidget(badge);
        badge->setVisible(!status.isEmpty());
        for (auto *field : findChildren<QLabel *>()) field->setAttribute(Qt::WA_TransparentForMouseEvents);
    }
};

class AdaptiveRow final : public QWidget {
    Q_DISABLE_COPY_MOVE(AdaptiveRow)
    int threshold;
    void resizeEvent(QResizeEvent *e) override {
        QWidget::resizeEvent(e);
        row->setDirection(width()<typeSize(threshold) ? QBoxLayout::TopToBottom : QBoxLayout::LeftToRight);
    }
public:
    QBoxLayout *row=new QBoxLayout(QBoxLayout::LeftToRight,this);
    explicit AdaptiveRow(int limit=550) : threshold(limit) {
        row->setContentsMargins(0,0,0,0);
        row->setSpacing(10);
        setSizePolicy(QSizePolicy::Expanding,QSizePolicy::Preferred);
    }
};

inline QPushButton *action(const QString &id,const QString &text,bool primary=false) {
    auto *button=new QPushButton(text);
    button->setObjectName(id);
    button->setCursor(Qt::PointingHandCursor);
    button->setAutoDefault(false);
    if (primary) {
        button->setStyleSheet(QString(
            "QPushButton:enabled { color:#0b1622;background:%1;border:2px solid %1;padding:8px 14px;font-weight:600; }"
            "QPushButton:hover { background:%2; } QPushButton:focus { border-color:#ffffff; }")
            .arg(activeColor().name(),activeColor().lighter(112).name()));
    }
    return button;
}

inline QPixmap symbol(const QString &state,bool app=false) {
    const int size=typeSize(48);
    if (app) return QIcon(":/AgentMeter.png").pixmap(QSize(size,size),2.0);
    QPixmap icon(size*2,size*2);
    icon.setDevicePixelRatio(2);
    icon.fill(Qt::transparent);
    QPainter p(&icon);
    p.scale(size/48.,size/48.);
    p.setRenderHint(QPainter::Antialiasing);
    const auto color=tint(state);
    auto fill=color;
    fill.setAlpha(26);
    p.setPen(QPen(color,2,Qt::SolidLine,Qt::RoundCap,Qt::RoundJoin));
    p.setBrush(fill);
    QPainterPath shield;
    shield.moveTo(24,3);
    shield.lineTo(41,10); shield.lineTo(41,21);
    shield.cubicTo(41,33,33,40,24,45);
    shield.cubicTo(15,40,7,33,7,21);
    shield.lineTo(7,10); shield.closeSubpath();
    p.drawPath(shield);
    p.setBrush(Qt::NoBrush);
    if (state=="ok") p.drawPolyline(QPolygonF{{16,23},{22,29},{32,18}});
    else if (state=="warning") { p.drawLine(24,14,24,24); p.drawLine(24,29,24,30); }
    else { p.drawLine(24,21,24,31); p.drawLine(24,15,24,16); }
    return icon;
}

inline QVBoxLayout *hero(QVBoxLayout *layout,const QString &state,const QString &headline,const QString &detail,
                         QPushButton *button,bool app=false) {
    auto *box=group(layout);
    box->setContentsMargins(18,18,18,18);
    box->setSpacing(12);
    auto *bar=new AdaptiveRow(570);
    auto *heading=new QHBoxLayout;
    heading->setSpacing(14);
    auto *icon=new QLabel;
    icon->setPixmap(symbol(state,app));
    heading->addWidget(icon,0,Qt::AlignVCenter);
    auto *stack=new QVBoxLayout;
    stack->setSpacing(4);
    stack->addWidget(title(headline,21));
    if (!detail.isEmpty()) stack->addWidget(label(detail));
    heading->addLayout(stack,1);
    bar->row->addLayout(heading,1);
    if (button) bar->row->addWidget(button,0,Qt::AlignLeading|Qt::AlignVCenter);
    box->addWidget(bar);
    return box;
}

inline QVBoxLayout *disclosure(QVBoxLayout *layout,QSet<QString> &expanded,const QString &key,
                               const QString &name,const QString &value={},const QString &status={},const QString &state={},
                               QPushButton *action=nullptr) {
    auto *header=new Disclosure(key,name,value,status,state);
    auto *content=new QWidget;
    auto *body=new QVBoxLayout(content);
    body->setContentsMargins(12,3,12,13);
    body->setSpacing(8);
    header->setChecked(expanded.contains(key));
    QObject::connect(header,&QAbstractButton::toggled,content,[content,&expanded,key](bool open) {
        if (open) expanded.insert(key); else expanded.remove(key);
        content->setVisible(open);
    });
    if (action) {
        auto *row=new AdaptiveRow(520);
        row->row->addWidget(header,1);
        row->row->addWidget(action,0,Qt::AlignLeading|Qt::AlignVCenter);
        layout->addWidget(row);
    } else layout->addWidget(header);
    layout->addWidget(content);
    content->setVisible(header->isChecked());
    return body;
}

// Keep the original evidence fields in the model for keyboard and screen
// reader users, while presenting one compact item per incident.
class IncidentItem final : public QStyledItemDelegate {
    Q_DISABLE_COPY_MOVE(IncidentItem)
public:
    using QStyledItemDelegate::QStyledItemDelegate;
    void paint(QPainter *p,const QStyleOptionViewItem &option,const QModelIndex &index) const override {
        const auto fields=index.data().toString().split('\n');
        const auto badge=index.siblingAtColumn(0).data().toString();
        const auto amount=index.siblingAtColumn(2).data().toString();
        const auto prior=index.siblingAtColumn(3).data().toString();
        const bool selected=option.state & QStyle::State_Selected;
        const auto bounds=option.rect;
        const auto accent=activeColor();
        const auto severity=index.data(Qt::UserRole).toString();
        const auto color=severity=="warning" ? warning : detailColor();
        p->save();
        p->setClipRect(bounds);
        p->setRenderHint(QPainter::Antialiasing);
        auto background=selected ? accent : hoverColor();
        if (selected) background.setAlpha(32);
        if (selected || (option.state & QStyle::State_MouseOver)) p->fillRect(bounds,background);
        if (option.state & QStyle::State_HasFocus) {
            p->setPen(QPen(focusColor(),2));
            p->drawRoundedRect(bounds.adjusted(1,1,-1,-1),5,5);
        }
        const int gap=typeSize(12), space=qMax(0,bounds.width()-gap*2);
        const auto visual=[&](QRect logical){return QStyle::visualRect(option.direction,bounds,logical.translated(bounds.topLeft()));};
        if (selected) p->fillRect(visual({2,8,3,bounds.height()-16}),accent);
        auto font=option.font;
        const int line=bounds.height()/2;
        const auto draw=[&](const QString &text,QRect area,const QColor &ink,bool secondary,bool trailing=false) {
            font.setPixelSize(typeSize(secondary ? 14:16));
            font.setWeight(secondary ? QFont::Normal : QFont::DemiBold);
            p->setFont(font);
            p->setPen(ink);
            const auto position=QStyle::visualAlignment(option.direction,trailing ? Qt::AlignTrailing : Qt::AlignLeading);
            p->drawText(visual(area),position|Qt::AlignVCenter,p->fontMetrics().elidedText(text,Qt::ElideRight,area.width()));
        };
        const int numberWidth=space>typeSize(400) ? qMin(space/3,typeSize(180)) : 0;
        const int headingWidth=space-numberWidth-(numberWidth ? gap : 0);
        draw(fields.value(0),{gap,3,headingWidth,line},labelColor(),false);
        QStringList detail{badge,fields.value(1)};
        if (!numberWidth) detail<<amount;
        detail.removeAll(QString());
        draw(detail.join(" · "),{gap,line-3,headingWidth,line},color,true);
        if (numberWidth) {
            const int left=bounds.width()-gap-numberWidth;
            draw(amount,{left,3,numberWidth,line},selected ? accent : labelColor(),false,true);
            if (!prior.isEmpty() && prior!="—")
                draw(tr("Baseline %1").arg(prior),{left,line-3,numberWidth,line},detailColor(),true,true);
        }
        p->restore();
    }
    static void attach(QTableWidget *view) {
        view->setItemDelegate(new IncidentItem(view));
        view->horizontalHeader()->hide();
        view->setAlternatingRowColors(false);
        view->setMouseTracking(true);
        view->setVerticalScrollMode(QAbstractItemView::ScrollPerPixel);
        view->verticalHeader()->setDefaultSectionSize(typeSize(62));
        view->horizontalHeader()->setSectionResizeMode(1,QHeaderView::Stretch);
        for (const auto column : {0,2,3}) view->setColumnHidden(column,true);
    }
    static void describe(QTableWidget *view,int row,const QString &severity) {
        auto *item=view->item(row,1);
        item->setData(Qt::UserRole,severity);
        const auto summary=tr("%1 · %2 · Observed %3 · Baseline %4").arg(view->item(row,0)->text(),
            item->text().replace('\n'," · "),view->item(row,2)->text(),view->item(row,3)->text());
        item->setData(Qt::AccessibleTextRole,summary);
        item->setToolTip(Qt::convertFromPlainText(summary));
    }
};
} // namespace Dashboard::Diagnostics
