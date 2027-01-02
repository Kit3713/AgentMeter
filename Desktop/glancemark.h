#pragma once

#include "dashboardtheme.h"
#include "limits.h"
#include <QuotaMark.h>

// The shared renderer defines logo shape, sweep direction, unknown and stale
// marks. Qt supplies physical pixels and lays out the accompanying text.
namespace Dashboard::Glance {
struct Style {
    enum View { LogoBar, Logo, Gauge };
    int palette=0,view=LogoBar,background=0;
    bool percent=false;
    static Style read(const QSettings &settings) {
        return {qBound(0,settings.value("markPalette",0).toInt(),5),
                qBound(0,settings.value("markView",settings.value("ringOnly").toBool() ? 2:0).toInt(),2),
                qBound(0,settings.value("trayBackground",0).toInt(),2),
                settings.value("markPercent",false).toBool()};
    }
    void save(QSettings &settings) const {
        settings.setValue("markPalette",palette);
        settings.setValue("markView",view);
        settings.setValue("trayBackground",background);
        settings.setValue("markPercent",percent);
    }
    int scheme() const { return accessibility.increaseContrast ? 5 : palette; }
    bool dark() const {
        return background==1 || (background==0 && QGuiApplication::styleHints()->colorScheme()!=Qt::ColorScheme::Light);
    }
};

inline const QStringList palettes{"Color to black and white","Color to gray","Mint","Sky","Amber","High contrast"};
inline const QStringList views{"Draining logo + bar","Draining logo","Circular gauge"};
inline const QStringList trayChoices{"AgentMeter dial","AI CPU %","Cache hit %","Codex left","Claude left",
                                    "AG Gemini left","AG Claude/GPT left","Lowest allowance"};

inline QString percentage(double left) {
    if (left==-2) return QObject::tr("Stale");
    if (!qIsFinite(left) || left<0 || left>100) return QObject::tr("Unknown");
    return Limits::gaugeNumber(left)+QLocale().percent();
}
inline QString caution(double left) {
    if (left==0) return QObject::tr("Empty");
    if (left>0 && left<20) return QObject::tr("Low");
    return {};
}

inline QImage mark(int provider,double left,int side,const Style &style,bool dark=true) {
    if (side<12 || side>256 || provider<0 || provider>4) return {};
    QImage image(side,side,QImage::Format_RGBA8888);
    if (image.isNull() || !am_quota_mark(image.bits(),side,provider,left,style.scheme(),int(dark))) return {};
    return image;
}

// Each fill owns the entire gradient. Cropping a gradient spanning the
// track would leave a low balance indistinguishable from a solid colour.
inline QGradientStops stops(int provider,int palette) {
    if (palette==5 || accessibility.increaseContrast) return {{0,"#FFDF53"},{0.5,"#FFFFFF"},{1,"#72E6FF"}};
    switch (provider) {
    case 0: return {{0,"#407CF6"},{0.27,"#80BFFF"},{0.53,"#D5EEFF"},{0.76,"#91BAFF"},{1,"#6D78FB"}};
    case 1: return {{0,"#C95F42"},{0.51,"#D97757"},{1,"#FFB688"}};
    case 2:
    case 3: return {{0,"#3186FF"},{0.34,"#00B95C"},{0.68,"#FBBC04"},{1,"#FC413D"}};
    case 4: return {{0,"#8091A8"},{0.47,"#F8FBFF"},{1,"#B8C8DA"}};
    default: return {{0,"#4D85D8"},{0.54,"#8AE7F9"},{1,"#43C9B1"}};
    }
}
inline void bar(QPainter &p,QRectF bounds,int provider,double left,bool rtl=false,int palette=0) {
    if (!bounds.isValid()) return;
    p.save();
    p.setRenderHint(QPainter::Antialiasing);
    p.setPen(Qt::NoPen);
    p.setBrush(accessibility.increaseContrast ? QColor("#515966") : QColor("#344153"));
    const auto radius=bounds.height()/2;
    p.drawRoundedRect(bounds,radius,radius);
    if (qIsFinite(left) && left>0 && left<=100) {
        const auto width=bounds.width()*left/100.;
        if (rtl) bounds.setLeft(bounds.right()-width);
        else bounds.setWidth(width);
        QLinearGradient color(rtl ? bounds.topRight() : bounds.topLeft(),rtl ? bounds.topLeft() : bounds.topRight());
        color.setStops(stops(provider,palette));
        p.setBrush(color);
        const auto corner=qMin(radius,width/2);
        p.drawRoundedRect(bounds,corner,corner);
    }
    p.restore();
}

class Bar final : public QWidget {
    int provider=-1;
    double left=-1;
public:
    explicit Bar(QWidget *parent=nullptr) : QWidget(parent) {
        setObjectName("quotaBar");
        setSizePolicy(QSizePolicy::Expanding,QSizePolicy::Fixed);
        setFixedHeight(typeSize(6));
    }
    void set(int kind,double remaining) {
        provider=kind;
        left=remaining;
        setVisible(qIsFinite(left) && left>=0 && left<=100);
        setAccessibleName(QObject::tr("Remaining allowance · %1").arg(percentage(left)));
        update();
    }
protected:
    void paintEvent(QPaintEvent *) override {
        QPainter p(this);
        bar(p,rect(),provider,left,isRightToLeft());
    }
};

// Draw below the table's original value so copying, sorting and accessible
// text keep their native behaviour on the shared Insights table.
class AllowanceDelegate final : public QStyledItemDelegate {
public:
    using QStyledItemDelegate::QStyledItemDelegate;
    enum {PercentRole=Qt::UserRole+89, KindRole};
    void paint(QPainter *p,const QStyleOptionViewItem &option,const QModelIndex &index) const override {
        QStyledItemDelegate::paint(p,option,index);
        const auto pct=index.data(PercentRole);
        if (!pct.isValid()) return;
        auto fill=option.rect.adjusted(4,0,-4,-1);
        fill.setTop(fill.bottom()-typeSize(3));
        bar(*p,fill,index.data(KindRole).toInt(),pct.toDouble(),option.direction==Qt::RightToLeft);
    }
};

inline QIcon trayLogo(int provider,double left,const Style &style) {
    QIcon icon;
    for (int side:{16,20,22,24,32,40,48,64,96}) {
        const auto image=mark(provider,left,side,style,style.dark());
        if (image.isNull()) return {};
        QPixmap px=QPixmap::fromImage(image);
        if (style.percent && left>=0 && left<=100) {
            QPainter painter(&px);
            painter.setRenderHint(QPainter::Antialiasing);
            painter.setRenderHint(QPainter::TextAntialiasing);
            const auto label=percentage(left);
            const int height=qRound(side*.48);
            QFont font=painter.font();
            font.setWeight(QFont::Bold);
            font.setPixelSize(qRound(height*.88));
            while (font.pixelSize()>6 && QFontMetrics(font).horizontalAdvance(label)>side-1)
                font.setPixelSize(font.pixelSize()-1);
            const int width=qMin(side,QFontMetrics(font).horizontalAdvance(label)+2);
            const QRect tag((side-width)/2,side-height,width,height);
            painter.setPen(Qt::NoPen);
            painter.setBrush(QColor("#08111C"));
            painter.drawRoundedRect(tag,height*.2,height*.2);
            painter.setPen(caution(left).isEmpty() ? QColor(Qt::white) : warning);
            painter.setFont(font);
            painter.drawText(tag,Qt::AlignCenter,label);
        }
        icon.addPixmap(px);
    }
    return icon;
}
}
