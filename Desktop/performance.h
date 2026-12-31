#pragma once

#include "dashboardtheme.h"
#include <QtWidgets>
#include <algorithm>
#include <cmath>

// Local and Fleet use the same renderer. Captions and units are supplied by
// the report. Numeric fields drive geometry only, never attribution or costs.
namespace Dashboard::Performance {

enum class Scope { Standard, System, AI, Power };
struct Point {
    qint64 at;
    double value;
    QString label;
    double linked=-1;
};

inline int metricIndex(const QString &title)
{
    if (title.contains("CPU")) return 0;
    if (title.contains("memory",Qt::CaseInsensitive)) return 1;
    if (title.contains("read",Qt::CaseInsensitive) || title.contains("incoming",Qt::CaseInsensitive)) return 2;
    if (title.contains("writ",Qt::CaseInsensitive) || title.contains("outgoing",Qt::CaseInsensitive)) return 3;
    return -1;
}

inline QString shareText(double value)
{
    if (value>0 && value<.001) return "<0.1%";
    if (value>.999 && value<1) return ">99.9%";
    return QLocale().toString(value*100,'f',value==0 || value==1 ? 0:1)+"%";
}

class PowerMark final : public QWidget {
    void paintEvent(QPaintEvent *) override {
        QPainter p(this);
        p.setRenderHint(QPainter::Antialiasing);
        p.scale(width()/20.,height()/20.);
        p.setPen(Qt::NoPen);
        p.setBrush(performanceColor(3));
        p.drawPolygon(QPolygonF{{11,1},{3,11},{9,11},{7,19},{17,7},{11,7},{14,1}});
    }
public:
    explicit PowerMark(QWidget *parent) : QWidget(parent) {
        setFixedSize(typeSize(18),typeSize(18));
        setAttribute(Qt::WA_TransparentForMouseEvents);
    }
};

inline QFont type(QFont font,int pixels,QFont::Weight weight=QFont::Normal)
{
    font.setPixelSize(typeSize(pixels));
    font.setWeight(weight);
    return font;
}

inline double position(const QList<Point> &points,int i)
{
    const auto span=points.last().at-points.first().at;
    return span>0 ? double(points[i].at-points.first().at)/double(span) : .5;
}

inline int axisWidth(int width,Scope scope,bool percent)
{
    if (width<typeSize(262)) return 0;
    return typeSize(percent ? 45 : scope==Scope::Power ? 53 : 73);
}

inline int nearest(const QList<Point> &points,double x,int width,Scope scope,bool percent)
{
    if (points.isEmpty()) return -1;
    const int inset=typeSize(13);
    const int axis=axisWidth(width,scope,percent);
    const auto wanted=qBound(0.,(x-inset-axis)/qMax(1,width-2*inset-axis),1.);
    int best=0;
    for (int i=1;i<points.size();++i)
        if (qAbs(position(points,i)-wanted)<qAbs(position(points,best)-wanted)) best=i;
    return best;
}

inline void drawPlot(QWidget *surface,const QList<Point> &points,const QString &title,Scope scope,
                     bool percent,bool bars,int inspected,bool framed=true)
{
    const bool contrast=accessibility.increaseContrast, power=scope==Scope::Power;
    const int index=metricIndex(title);
    const auto tone=power ? systemColor() : index>=0 ? performanceColor(index) :
                    scope==Scope::AI ? aiColor() : systemColor();
    const int pad=typeSize(13), w=surface->width()-2*pad;
    if (w<15) return;
    QPainter p(surface);
    p.setRenderHint(QPainter::Antialiasing);
    const auto base=surface->font();
    const bool focus=surface->hasFocus();
    if (framed || focus) {
        p.setPen(QPen(focus ? focusColor() : edgeColor(),focus ? 2 : 1));
        p.setBrush(panelColor());
        p.drawRoundedRect(surface->rect().adjusted(1,1,-1,-1),10,10);
        p.setBrush(Qt::NoBrush);
    }
    auto caption=[&](int x,int y,int width,const QString &s,const QFont &font,QColor color,
                     Qt::Alignment alignment=Qt::AlignLeft) {
        if (width<=0) return;
        p.setFont(font);
        p.setPen(color);
        const auto fm=p.fontMetrics();
        p.drawText(QRect(x,y,width,fm.height()+1),alignment|Qt::AlignVCenter,
                   fm.elidedText(s,Qt::ElideRight,width));
    };
    const auto heading=type(base,14,QFont::DemiBold), small=type(base,12);
    const int line=QFontMetrics(small).height(), top=typeSize(9);
    const int secondary=top+QFontMetrics(heading).height()+typeSize(2);
    const auto hasLinked=[](const Point &v) { return v.linked>=0 && std::isfinite(v.linked); };
    const bool overlay=power && std::any_of(points.cbegin(),points.cend(),hasLinked);
    const auto key=QObject::tr("Linked to AI");
    const int keyWidth=overlay ? typeSize(23)+QFontMetrics(small).horizontalAdvance(key) : 0;
    const int marker=typeSize(power ? 20:13);
    const auto headingText=power && title=="System power" ? QObject::tr("System") : title;
    if (power) {
        p.setPen(QPen(tone,2.4));
        p.drawLine(pad,top+line/2+2,pad+marker-5,top+line/2+2);
    } else {
        p.setPen(Qt::NoPen);
        p.setBrush(tone);
        p.drawEllipse(QPointF(pad+4,top+line/2+2),3.5,3.5);
        p.setBrush(Qt::NoBrush);
    }
    const int headingWidth=QFontMetrics(heading).horizontalAdvance(headingText);
    caption(pad+marker,top,w-keyWidth-marker,headingText,heading,labelColor());
    if (overlay) {
        const int x=pad+qMin(w-keyWidth,marker+headingWidth+typeSize(14)), y=top+line/2+2;
        p.setPen(QPen(aiColor(),2,Qt::DashLine));
        p.drawLine(x,y,x+typeSize(14),y);
        caption(x+typeSize(19),top+1,keyWidth-typeSize(19),key,small,aiColor());
    }
    const auto peak=std::max_element(points.cbegin(),points.cend(),[](const auto &a,const auto &b){
        return a.value<b.value;
    });
    if (peak==points.cend() || peak->value<0) {
        caption(pad,secondary+(surface->height()-secondary-line)/2,w,QObject::tr("No measured samples yet"),
                small,detailColor(),Qt::AlignHCenter);
        return;
    }
    const bool picking=inspected>=0 && inspected<points.size();
    const auto stamp=[&](qint64 at,bool precise) {
        const auto value=QDateTime::fromSecsSinceEpoch(at);
        const bool acrossDays=QDateTime::fromSecsSinceEpoch(points.first().at).date()!=
                              QDateTime::fromSecsSinceEpoch(points.last().at).date();
        return QLocale().toString(value,acrossDays ? "ddd d MMM HH:mm" : precise ? "HH:mm:ss":"HH:mm");
    };
    const auto latest=points.last().label;
    const auto watts=[](double n) {
        if (n>0 && n<.01) return QStringLiteral("<0.01 W");
        return QLocale().toString(n,'f',std::floor(n)==n ? 0:n<10 ? 2:1)+" W";
    };
    const auto maximum=QObject::tr("Peak %1").arg(power ? watts(peak->value) : peak->label);
    const QString selected=picking ? stamp(points[inspected].at,true)+"  ·  "+points[inspected].label : QString();
    const auto current=QObject::tr("Latest %1").arg(latest);
    const int labelWidth=headingWidth+marker+keyWidth+(overlay ? typeSize(14):0);
    const int peakWidth=QFontMetrics(small).horizontalAdvance(maximum);
    const bool peakInTitle=labelWidth+peakWidth+typeSize(20)<w;
    if (peakInTitle) caption(pad,top+1,w,maximum,small,detailColor(),Qt::AlignRight);
    const auto first=picking ? selected : accessibility.showChartValues ? current :
                     peakInTitle ? QString() : maximum;
    const auto second=!picking && accessibility.showChartValues && !peakInTitle ? maximum : QString();
    const auto full=second.isEmpty() ? first : first+"  ·  "+second;
    int y=secondary;
    if (!second.isEmpty() && QFontMetrics(small).horizontalAdvance(full)>w) {
        caption(pad,y,w,first,small,tone);
        y+=line;
        caption(pad,y,w,second,small,detailColor());
    } else caption(pad,y,w,full,small,picking ? tone : detailColor());
    const int foot=surface->height()-line-typeSize(7);
    const int bottom=foot-typeSize(7);
    const int graphTop=y+line+typeSize(8);
    if (bottom<=graphTop) return;
    const double scale=qMax(percent ? 100. : 0.000001,peak->value);
    const double graphHeight=bottom-graphTop;
    const int axis=axisWidth(surface->width(),scope,percent);
    const double barWidth=qBound(1.,double(w-axis)/points.size()*.68,double(typeSize(11)));
    const auto x=[&](int i) { return pad+axis+position(points,i)*(w-axis); };
    const auto loc=[&](int i,double n) { return QPointF(x(i),bottom-graphHeight*qMin(1.,n/scale)); };
    for (int i=0;i<=4;++i) {
        const int lineY=graphTop+(bottom-graphTop)*i/4;
        p.setPen(QPen(plotGrid(),1,i%2 ? Qt::DotLine : Qt::SolidLine));
        p.drawLine(pad+axis,lineY,pad+w,lineY);
        if (axis && !(i%2) && (i!=2 || graphHeight>=line*3)) {
            const double v=scale*(4-i)/4.;
            QString label=i==4 ? QStringLiteral("0") :
                percent ? QLocale().toString(v,'f',std::floor(v)==v ? 0:1)+"%" :
                power ? watts(v) : i==0 ? peak->label : QString();
            if (peak->value==0 && i!=4 && !percent) label.clear();
            if (QFontMetrics(small).horizontalAdvance(label)<=axis-8)
                caption(pad,lineY-line/2,axis-8,label,small,detailColor(),Qt::AlignRight);
        }
    }
    const auto draw=[&](bool linked) {
        const QColor color=linked ? aiColor() : tone;
        const auto stroke=QPen(color,contrast ? 2.8 : 2.,linked ? Qt::DashLine : Qt::SolidLine,
                               Qt::RoundCap,Qt::RoundJoin);
        auto faded=color;
        faded.setAlpha(0);
        auto fill=color;
        fill.setAlpha(bars ? 214 : 74);
        QLinearGradient wash(0,graphTop,0,bottom);
        wash.setColorAt(0,fill);
        faded.setAlpha(bars ? 93 : 5);
        wash.setColorAt(1,faded);
        QPolygonF path;
        const auto flush=[&] {
            if (path.isEmpty()) return;
            if (path.size()==1) {
                p.setPen(Qt::NoPen);
                p.setBrush(color);
                p.drawEllipse(path.constFirst(),2.4,2.4);
            } else {
                if (!contrast) {
                    auto area=path;
                    area<<QPointF(path.constLast().x(),bottom)<<QPointF(path.constFirst().x(),bottom);
                    p.setPen(Qt::NoPen);
                    p.setBrush(wash);
                    p.drawPolygon(area);
                }
                p.setPen(stroke);
                p.setBrush(Qt::NoBrush);
                p.drawPolyline(path);
            }
            path.clear();
        };
        for (int i=0;i<points.size();++i) {
            const auto &entry=points.at(i);
            const double amount=linked ? entry.linked : entry.value;
            if (!std::isfinite(amount) || amount<0) { flush(); continue; }
            const auto point=loc(i,amount);
            if (bars && !linked) {
                p.setBrush(contrast ? QBrush(color) : QBrush(wash));
                p.setPen(Qt::NoPen);
                p.drawRoundedRect(QRectF(point.x()-barWidth/2,point.y(),barWidth,
                    qMax(1.,bottom-point.y())),1.25,1.25);
            } else {
                if (i>0 && entry.at-points[i-1].at>100) flush();
                path<<point;
            }
        }
        flush();
        const auto index=picking ? inspected : int(points.size())-1;
        const auto amount=linked ? points[index].linked : points[index].value;
        if (amount>=0 && std::isfinite(amount) && (!bars || picking || linked)) {
            const auto point=loc(index,amount);
            p.setPen(QPen(panelColor(),1.5));
            p.setBrush(color);
            const double r=picking ? 4.5 : 3.6;
            if (linked) p.drawRect(QRectF(point.x()-r,point.y()-r,r*2,r*2));
            else p.drawEllipse(point,r,r);
        }
    };
    if (picking) {
        p.setPen(QPen(labelColor(),1,Qt::DashLine));
        p.drawLine(QPointF(x(inspected),graphTop-3),QPointF(x(inspected),bottom+2));
    }
    draw(false);
    if (overlay) draw(true);
    const auto left=stamp(points.first().at,false), right=stamp(points.last().at,false);
    if (left==right || QFontMetrics(small).horizontalAdvance(left+right)+8>w) {
        caption(pad,foot,w,right,small,detailColor(),Qt::AlignRight);
    } else {
        caption(pad,foot,w/2,left,small,detailColor());
        caption(pad+w/2,foot,w-w/2,right,small,detailColor(),Qt::AlignRight);
        const auto center=stamp(points.first().at+(points.last().at-points.first().at)/2,false);
        if (center!=left && center!=right && QFontMetrics(small).horizontalAdvance(left+center+right)+48<w)
            caption(pad,foot,w,center,small,detailColor(),Qt::AlignHCenter);
    }
}

// Only use the fraction supplied by the engine. No gauge is drawn for an
// unpaired observation or an unknown AI share.
class ShareBar final : public QWidget {
    Q_DISABLE_COPY_MOVE(ShareBar)
    double fraction;
    void paintEvent(QPaintEvent *) override {
        QPainter p(this);
        p.setRenderHint(QPainter::Antialiasing);
        const QRectF bar=QRectF(rect()).adjusted(0,2,0,-2);
        if (bar.isEmpty()) return;
        const double r=bar.height()/2.;
        p.setPen(Qt::NoPen);
        p.setBrush(accessibility.increaseContrast ? systemColor() : tinted(panelColor(),systemColor(),57));
        p.drawRoundedRect(bar,r,r);
        if (fraction>0) {
            const double split=bar.width()*fraction;
            p.setClipRect(QRectF(0,0,split,height()));
            p.setBrush(aiColor());
            p.drawRoundedRect(bar,r,r);
            p.setClipping(false);
            if (fraction<1) p.fillRect(QRectF(split-1,bar.top(),2,bar.height()),panelColor());
        }
    }
public:
    explicit ShareBar(double share,const QString &label,QWidget *parent)
        : QWidget(parent),fraction(share) {
        setObjectName("performanceShare");
        setAccessibleName(label);
        setToolTip(Qt::convertFromPlainText(label));
        setFixedHeight(typeSize(10));
    }
};

} // namespace Dashboard::Performance
