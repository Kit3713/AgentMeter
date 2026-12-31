#pragma once
#include "../Desktop/machineactivity.h"

// No sensor or collector is consulted. The Swift presenter owns all units,
// source classifications and shares, including missing values.
namespace PowerPresentationPanels {
inline bool caption(QWidget *panel,const QString &key,const QString &expected,const QString &value) {
    QLabel *name=nullptr,*amount=nullptr;
    for (auto *label:panel->findChildren<QLabel *>()) {
        if (label->property("powerCaption")==key) name=label;
        if (label->property("powerReading")==key) amount=label;
    }
    if (!name || !amount || !name->isVisible() || !amount->isVisible() ||
        !name->text().startsWith(expected) || !amount->accessibleName().contains(name->text()) ||
        !amount->accessibleName().contains(value) || amount->text()!=value) return false;
    const bool fits=name->height()>=name->heightForWidth(name->width()) &&
        amount->width()>=amount->fontMetrics().horizontalAdvance(value) &&
        amount->height()>=amount->fontMetrics().height() &&
        !amount->geometry().intersects(name->geometry());
    if (!fits) qWarning()<<"Power caption geometry"<<key<<name->geometry()<<amount->geometry();
    return fits;
}

inline QJsonObject history(qint64 now,bool bars) {
    const QJsonArray samples{
        QJsonObject{{"time",now-7200},{"value",44},{"linked",10},{"text","44 W system · 10 W AI estimate"}},
        QJsonObject{{"time",now-5400},{"value",8},{"linked",3},{"text","8 W system · 3 W AI estimate"}},
        QJsonObject{{"time",now-1200},{"value",32},{"text","32 W system"}},
        QJsonObject{{"time",now},{"value",40},{"linked",10},{"text","40 W system · 10 W AI estimate"}}};
    return {{"title","System power"},{"style","W"},{"points",samples},{"bars",bars}};
}

inline bool cursor(qint64 now) {
    using namespace Dashboard;
    QWidget surface;
    surface.setAttribute(Qt::WA_DontShowOnScreen);
    surface.resize(940,380);
    surface.show();
    for (bool bars:{false,true}) {
        auto data=history(now,bars);
        data["aiLabel"]="AI estimate";
        MachineActivityChart plot(data,systemColor(),&surface,Performance::Scope::Power);
        plot.show();
        qint64 chosen=0;
        plot.selected=[&](qint64 at){chosen=at;};
        if (!plot.accessibleName().contains("AI estimate")) return false;
        for (int width:{244,377,862}) {
            plot.resize(width,typeSize(220));
            plot.pin(0);
            // The second sample is at 1/4 of the elapsed time, not 1/3.
            const int pad=typeSize(13),axis=width<typeSize(262) ? 0:typeSize(53);
            const double x=pad+axis+(width-2*pad-axis)/4.;
            const auto before=plot.grab().toImage();
            const QPointF point(x,plot.height()/2.);
            QMouseEvent select(QEvent::MouseButtonPress,point,plot.mapToGlobal(point),Qt::LeftButton,
                               Qt::LeftButton,Qt::NoModifier);
            QApplication::sendEvent(&plot,&select);
            if (chosen!=now-5400 || !plot.accessibleDescription().contains("8 W system · 3 W AI estimate")) return false;
            const auto after=plot.grab().toImage();
            if (before.isNull() || before.size()!=after.size()) return false;
            // Here the bar is short, so only the vertical cursor changes
            // pixels in this band. Compare images in physical pixels.
            const auto center=qRound(x*after.devicePixelRatio());
            int hits=0;
            for (int y=after.height()/2;y<after.height()*2/3;++y)
                for (int column=center-2;column<=center+2;++column)
                    if (before.pixel(column,y)!=after.pixel(column,y)) ++hits;
            if (hits<3) { qWarning()<<"Power cursor missed"<<width<<bars<<center<<hits; return false; }
        }
    }
    return true;
}

template<class Preview> bool run(qint64 now,Preview preview) {
    using namespace Dashboard;
    const auto fail=[](int line) { qWarning()<<"Power provenance check failed at line"<<line;return false; };
    if (!cursor(now)) return fail(__LINE__);
    const auto settle=[] {
        QCoreApplication::processEvents();
        for (int i=0;i<4;++i) QCoreApplication::sendPostedEvents(nullptr,QEvent::LayoutRequest);
    };
    for (const QString &label:QStringList{"System sensor","Battery draw","System estimate","System energy","Mixed sources"}) {
        const bool archive=label=="Mixed sources" || label=="System energy";
        const QString ai=archive ? "2.5 Wh":"10 W";
        const QJsonArray rows{
            QJsonObject{{"title","AI share"},{"value",ai},{"note","Estimated on this machine"}},
            QJsonObject{{"title","Local AI"},{"value",archive ? "2 Wh":"8 W"},{"note","Direct runtimes"}}};
        const auto source=label+" · Synthetic sample";
        QJsonObject power{{"title",archive ? "System energy":"System power"},{"watts",archive ? "40 W avg":"40 W"},
            {"energy","10 Wh"},{"source",source},{"local","8 W"},{"localNote","Runtime and linked children"},
            {"systemLabel",label},{"aiLabel","AI estimate"},{"aiShare",0.25},{"rows",rows},
            {"coverage","15 minutes covered"},{"notes",QJsonArray{"Wall power can differ."}},{"chart",history(now,archive)}};
        if (!archive) power["energyLabel"]="Last hour · mixed";
        const QJsonObject data{{"power",power},{"historical",archive}};
        QWidget surface;
        surface.setAttribute(Qt::WA_DontShowOnScreen);
        surface.resize(1050,720);
        QScrollArea viewport(&surface);
        viewport.setWidgetResizable(true);
        auto *panel=new MachinePowerPanel(nullptr,data);
        viewport.setWidget(panel);
        surface.show();
        if ((label=="System sensor" && !preview(viewport,"power-sensor")) ||
            (label=="Mixed sources" && !preview(viewport,"power-mixed"))) return fail(__LINE__);
        if (!panel->accessibleDescription().contains(source) ||
            panel->accessibleDescription().contains("Historical")!=archive) return fail(__LINE__);
        const auto *plot=panel->findChild<QWidget *>("machinePowerPlot");
        if (!plot || plot->accessibleName()!="System power · AI estimate") return fail(__LINE__);
        bool note=false;
        for (const auto *field:panel->findChildren<QLabel *>()) if (field->text()=="Wall power can differ.") note=true;
        if (!note) return fail(__LINE__);
        for (int scale:{100,130}) {
            QScopedValueRollback<int> restore(accessibility.textScale,scale);
            surface.setStyleSheet(dashboardTheme());
            for (int width:{1050,405,740}) {
                viewport.resize(width,650);
                settle();
                if (viewport.horizontalScrollBar()->maximum() ||
                    !caption(panel,"watts",archive ? "Average power":label,archive ? "40 W avg":"40 W") ||
                    !caption(panel,"energy",archive ? label:"Last hour · mixed","10 Wh") ||
                    !caption(panel,"ai","AI estimate",ai)) return fail(__LINE__);
            }
        }
        if (archive) continue;
        bool open=false;
        auto *compact=new MachinePowerPanel(nullptr,data,[&]{open=true;});
        viewport.setWidget(compact);
        viewport.resize(405,360);
        settle();
        if (!caption(compact,"local","AI estimate","8 W") || viewport.horizontalScrollBar()->maximum())
            return fail(__LINE__);
        auto *button=compact->findChild<QPushButton *>("machinePowerDetails");
        if (!button || !button->isVisible()) return fail(__LINE__);
        button->click();
        if (!open) return fail(__LINE__);
    }
    return true;
}
} // namespace PowerPresentationPanels
