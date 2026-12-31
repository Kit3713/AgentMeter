#pragma once
#include "../Desktop/insights.h"
#include "../Desktop/labpanel.h"
#include "../Desktop/machineusage.h"
#include "../Desktop/storagepanel.h"
#include "../Desktop/usagechart.h"

// Test plotting and hit tests through public events. All chart inputs are
// synthetic and have a deliberately unrelated row order or time spacing.
namespace ChartAuditPanels {
inline void click(QWidget &view,double x,double y) {
    const QPointF local(x,y);
    QMouseEvent event(QEvent::MouseButtonPress,local,view.mapToGlobal(local),Qt::LeftButton,
                      Qt::LeftButton,Qt::NoModifier);
    QApplication::sendEvent(&view,&event);
}
inline void key(QWidget &view,int code) {
    QKeyEvent event(QEvent::KeyPress,code,Qt::NoModifier);
    QApplication::sendEvent(&view,&event);
}

// Same timestamp fixtures as the native test, independent Qt geometry.
// Check positions before rounding to a physical screen column.
inline bool roundTrips() {
    using namespace Dashboard::Performance;
    int probes=0;
    double largest=0;
    for (int start:{0,17,1'800'000'017}) for (int step:{60,61,300,720,5040,10080}) {
        const TimeBuckets clock{start,step};
        QList<Point> points;
        for (int i=0;i<120;++i) if (i%7!=3)
            points.append({start+step*i+(19*i+5)%step,double(i),{}});
        for (bool bars:{false,true}) for (double width:{100.,219.,288.5,341.,578.,932.5,1256.,2880.}) {
            const auto span=width-10;
            for (int i=0;i<points.size();++i) {
                const auto x=5+span*position(points,i);
                const auto fraction=(x-5)/span;
                const auto time=points.first().at+fraction*(points.last().at-points.first().at);
                largest=qMax(largest,qAbs(time-points[i].at));
                if (sampleAt(points,fraction,span,clock,bars,11,.68)!=i) return false;
                if (bars && i) {
                    const auto radii=(barWidth(points,i,span,11,.68,clock)+
                                      barWidth(points,i-1,span,11,.68,clock))/2;
                    if (span*(position(points,i)-position(points,i-1))<radii) return false;
                }
                ++probes;
            }
        }
    }
    return probes==29'664 && largest<1e-6;
}

inline bool continuity() {
    using namespace Dashboard;
    using namespace Dashboard::Performance;
    QWidget surface;
    surface.setAttribute(Qt::WA_DontShowOnScreen);
    surface.resize(720,360);
    surface.show();
    constexpr qint64 origin=1'800'000'000; // UTC minute boundary
    if (!TimeBuckets{0,60}.adjacent(origin,origin+119) ||
         TimeBuckets{0,60}.adjacent(origin+59,origin+120) ||
        !TimeBuckets{origin+17,720}.adjacent(origin+17,origin+1456) ||
         TimeBuckets{origin+17,720}.adjacent(origin+736,origin+1457) ||
        !TimeBuckets{}.adjacent(origin,origin+100) || TimeBuckets{}.adjacent(origin,origin+101)) return false;
    const auto at=[](int i){return std::array<qint64,5>{59,120,125,130,150}[i];};
    TimeBuckets raw;
    raw.observe(5,at);
    if (raw.typical!=5 || !raw.adjacent(120,130) || raw.adjacent(130,150) ||
        raw.nearest(5,(140.-59)/91,at)!=-1 || raw.nearest(5,(122.5-59)/91,at)!=1 ||
        TimeBuckets{0,60}.nearest(2,0.5,at)!=-1 ||
        TimeBuckets{0,60}.nearest(2,1.,at)!=1) return false;
    const QList<Point> clustered{{100,0,{}},{820,0,{}},{826,0,{}}};
    if (barWidth(clustered,1,726,12.,.66,{0,720})>4. ||
        barWidth(clustered,2,726,12.,.66,{0,720})>4.) return false;
    const QList<Point> skipped{{59,30,{}},{120,50,{}}};
    if (sampleAt(skipped,.03,134,{0,60},true,11,.68)!=0 ||
        sampleAt(skipped,.97,134,{0,60},true,11,.68)!=1 ||
        sampleAt(skipped,.50,134,{0,60},true,11,.68)!=-1 ||
        sampleAt(skipped,.03,134,{0,60},false,11,.68)!=-1) return false;
    // The same two observations render either as a segment or as two
    // isolated points. Only bucket metadata differs between each image.
    for (const auto scope:{Scope::Standard,Scope::System,Scope::Power}) {
        MachineActivityChart sparse({{"points",QJsonArray{
                QJsonObject{{"time",origin+59},{"value",12},{"text","Earlier"}},
                QJsonObject{{"time",origin+120},{"value",40},{"text","Later"}}}},
            {"title","Sparse"},{"bucketOrigin",0},{"bucketSeconds",60},{"style","%"}},systemColor(),&surface,scope);
        sparse.resize(502,typeSize(210));
        qint64 chosen=0;
        sparse.selected=[&](qint64 stamp){chosen=stamp;};
        const int axis=scope==Scope::Standard ? 0 : typeSize(45);
        click(sparse,(502+axis)*.5,100);
        if (chosen) return false;
        key(sparse,Qt::Key_End);
        if (chosen!=origin+120 || !sparse.accessibleDescription().contains("Later")) return false;
        for (bool adjacent:{false,true}) {
            const auto first=origin+(adjacent ? 0:59),last=origin+(adjacent ? 119:120);
            auto render=[&](int seconds,bool forceGap=false) {
                QJsonArray points{QJsonObject{{"time",first},{"value",41},{"text","41"},{"linked",9}}};
                if (forceGap) points.append(QJsonObject{{"time",first+1},{"value",QJsonValue::Null}});
                points.append(QJsonObject{{"time",last},{"value",83},{"text","83"},{"linked",18}});
                MachineActivityChart chart({{"points",points},{"title","Test"},{"bucketOrigin",0},
                    {"bucketSeconds",seconds},{"style","%"}},systemColor(),&surface,scope);
                chart.resize(502,typeSize(210));
                chart.setFocusPolicy(Qt::NoFocus);
                chart.show();
                return chart.grab().toImage();
            };
            const auto actual=render(60),connected=render(3600),broken=render(1);
            if (actual.isNull() || broken==connected || actual!=(adjacent ? connected:broken) ||
                render(3600,true)!=broken) return false;
        }
    }
    return true;
}

inline bool run() {
    using namespace Dashboard;
    const auto fail=[](int line){qWarning()<<"Chart audit failed at line"<<line;return false;};
    if (!roundTrips() || !continuity()) return fail(__LINE__);
    QScopedValueRollback<bool> quiet(accessibility.quietLiveUpdates,true);
    QLabel caption;
    QJsonArray positions;
    for (int i=0;i<168;++i) positions.append(i==37 ? 0 : i==9 ? 1 : -1);
    Usage::Chart map({{"title","Week"},{"columns",QJsonArray{"Day","Tokens"}},
        {"slots",positions},{"days",QJsonArray{"Mon","Tue","Wed","Thu","Fri","Sat","Sun"}},
        {"rows",QJsonArray{QJsonArray{"Tue 13:00","9"},QJsonArray{"Mon 09:00","0"}}},
        {"series",QJsonArray{"Tokens"}},{"bars",QJsonArray{QJsonArray{9},QJsonArray{0}}}},&caption);
    map.resize(621,map.height());
    key(map,Qt::Key_Home);
    if (!caption.text().contains("Mon 09:00") || !caption.text().contains("Tokens 0")) return fail(__LINE__);
    key(map,Qt::Key_End);
    if (!caption.text().contains("Tue 13:00")) return fail(__LINE__);
    const auto left=typeSize(42),top=typeSize(22);
    click(map,left+(map.width()-left)*14.5/24.,top+(map.height()-top)*1.5/7.);
    if (!caption.text().contains("Tue 14:00") || !caption.text().contains("No reading") ||
        map.accessibleDescription()!=caption.text()) return fail(__LINE__);
    key(map,Qt::Key_Left);
    if (!caption.text().contains("Tue 13:00")) return fail(__LINE__);

    LabDisplay::Timeline lab(&caption,nullptr);
    lab.resize(480,116);
    const QJsonObject guide{{"from",600},{"until",775},{"binSeconds",60},
        {"guide",QJsonArray{QJsonObject{{"key","decode-tps"},{"unit","tok/s"}}}}};
    const QJsonObject readings{{"timeline",QJsonArray{
        QJsonObject{{"from",720},{"decode-tps",17},{"decode-tpsKnown",2}},
        QJsonObject{{"from",600},{"decode-tps",0},{"decode-tpsKnown",1}}}}};
    lab.display(guide,readings,"decode-tps");
    if (!caption.text().contains("17 tok/s") || !caption.text().contains("2 reporting")) return fail(__LINE__);
    click(lab,240,40);
    if (!caption.text().contains("No measurement")) return fail(__LINE__);
    key(lab,Qt::Key_Home);
    if (!caption.text().contains("0 tok/s")) return fail(__LINE__);
    lab.display({},readings,"decode-tps");
    if (caption.text()!=lab.accessibleDescription() || !caption.text().contains("No measured intervals"))
        return fail(__LINE__);

    ResourceTrend trend;
    trend.resize(600,175);
    trend.set({{100,0.00002},{101,17},{107,35},{120,62}},"%");
    const auto edge=typeSize(46);
    click(trend,edge+(600-edge)*(.125+.75/20.),85);
    if (!trend.accessibleDescription().contains("17")) return fail(__LINE__);
    key(trend,Qt::Key_Home);
    if (!trend.accessibleDescription().contains("<"+QLocale().toString(.01,'f',2)+"%")) return fail(__LINE__);
    trend.set({{240,-1}},"%");
    if (!trend.accessibleDescription().contains("No reading")) return fail(__LINE__);

    UsageChart usage;
    usage.setOverview(true);
    Metrics meters;
    constexpr qint64 anchor=28'000'000;
    auto &b=meters.minutes[anchor+12];
    b.fresh=2;
    b.output=3;
    b.cached=7;
    b.records=2;
    b.priced=1;
    b.inputUSD=0.15;
    qint64 start=0,end=0;
    usage.inspect=[&](qint64 l,qint64 r){ start=l;end=r; };
    DiskWidgets::History storage(nullptr);
    const QJsonArray rows{QJsonObject{{"from",600},{"until",660},{"hostWriteBytes",0}},
        QJsonObject{{"from",660},{"until",720}},
        QJsonObject{{"from",720},{"until",780},{"hostWriteBytes",27}}};
    int chosen=-1;
    storage.onChoose=[&](int i){chosen=i;};
    for (int width:{244,405,834}) {
        usage.resize(width,154);
        const int inset=width>=305 ? typeSize(50):0;
        usage.set(meters,(anchor+12)*60,5,0,"Total",-1,anchor);
        click(usage,inset+(width-inset)*2.5/3.,50);
        if (start!=anchor+10 || end!=anchor+13 || usage.peakValue()!=12 ||
            !usage.accessibleDescription().contains("Total 12")) return fail(__LINE__);
        click(usage,inset+(width-inset)*.5,50);
        if (start!=anchor+5 || end!=anchor+10 || !usage.accessibleDescription().contains("No recorded"))
            return fail(__LINE__);
        usage.set(meters,(anchor+12)*60,5,12+int(detailNames().size()),"API cost",-1,anchor);
        if (usage.peakValue()!=150000 || !usage.accessibleDescription().contains("$0.15*")) return fail(__LINE__);
        storage.resize(width,122);
        for (bool rtl:{false,true}) {
            storage.setLayoutDirection(rtl ? Qt::RightToLeft:Qt::LeftToRight);
            storage.set(rows,true,"AI");
            click(storage,width/6.,55);
            if (chosen!=(rtl ? 2:0)) return fail(__LINE__);
            key(storage,Qt::Key_Right);
            if (!storage.accessibleDescription().contains("Host —")) return fail(__LINE__);
            key(storage,Qt::Key_Return);
            if (chosen!=1) return fail(__LINE__);
        }
    }
    return true;
}
} // namespace ChartAuditPanels
