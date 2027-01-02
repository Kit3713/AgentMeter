#pragma once
#include "../Desktop/planexplanation.h"
#include "../Desktop/machineusage.h"

namespace GlanceQtForecast {
inline QJsonObject fixture() {
    QJsonArray days,hours,replay;
    const QStringList labels{"Mon, Jan 4","Tue, Jan 5","Wed, Jan 6","Thu, Jan 7","Fri, Jan 8","Sat, Jan 9","Sun, Jan 10"};
    const double outlook[]={55,12.5,0,83,127,43,21};
    for (int i=0;i<7;++i) {
        const auto point=outlook[i];
        const auto low=qMax(0.,point-9);
        days.append(QJsonObject{{"label",labels.at(i)},{"value",QString("%1 pp").arg(point)},
            {"points",point},{"low",low},{"high",point+9},
            {"detail",QString("3 matching weekdays · %1 pp to %2 pp with past misses").arg(low).arg(point+9)}});
    }
    for (int i=0;i<24;++i) {
        const int point=i%7;
        QJsonObject row{{"label",QString("%1:00").arg(i,2,10,QChar('0'))},
                        {"value",i==1 ? QString("—") : QString("%1 pp/h").arg(point)},
                        {"detail",i==1 ? "No comparable observations" : "9 observed days · 5 h covered"}};
        if (i!=1) row["points"]=point;
        hours.append(row);
    }
    replay.append(QJsonObject{{"label","Dec 29"},{"value","50 pp"},{"detail","Observed 40 pp · miss 10 pp"},
                              {"points",50},{"actual",40}});
    replay.append(QJsonObject{{"label","Dec 28"},{"value","38 pp"},{"detail","Observed 42 pp · miss 4 pp"},
                              {"points",38},{"actual",42}});
    return {{"schema",1},{"title","Next seven days · 5h allowance"},
            {"detail","Observed allowance use per day if coverage stays similar. One percentage point is 1 pp. Totals can cross resets."},
            {"trend","Last seven days averaged 38 pp across 5 observed days. The preceding week averaged 36 pp across 4."},
            {"accuracy","Mean absolute miss 7 pp over 2 replayed days. The earlier daily average missed by 11 pp."},
            {"method","Newer days carry more weight. Ranges show past misses. Missing hours stay unknown."},
            {"days",days},{"hours",hours},{"checks",replay},{"metrics",QJsonObject{{"observedDays",18},{"checkCount",2}}}};
}
inline bool run() {
    const auto fail=[](int line){qWarning()<<"Forecast fixture failed at line"<<line;return false;};
    const auto now=QDateTime::currentSecsSinceEpoch();
    const auto prefix=qEnvironmentVariable("AGENTMETER_TEST_VIEW");
    const QString account(32,'a');
    QJsonObject reading{{"minutes",300},{"account",account},{"observed",now},{"reset",now+6800},
                        {"validUntil",now+100},{"state","fresh"},{"source","Test"},{"usedPct",53},{"remainingPct",47}};
    QJsonObject days{{"title","5h allowance · Daily history in the reporting computer’s time zone"},
                     {"minutes",300},{"asOf",now},{"reset",now+6800},{"validUntil",now+100},
                     {"forecast",fixture()},{"dates",QJsonArray{}},{"weekdays",QJsonArray{}}};
    QJsonObject report{{"windows",QJsonArray{reading}},{"days",days}};
    PlanAllowance::Explanation local(nullptr,account,"Test plan",reading,{});
    local.setAttribute(Qt::WA_DontShowOnScreen);
    local.display(report);
    local.show();
    auto *tab=local.findChild<QTabBar *>("planDayMode");
    auto *panel=local.findChild<QScrollArea *>("planForecast");
    if (!tab || tab->count()!=3 || tab->tabText(2)!="Forecast" || !panel || !panel->isHidden()) return fail(__LINE__);
    tab->setCurrentIndex(2);
    QCoreApplication::processEvents();
    const auto capture=[&](QWidget &widget,const QString &name) {
        QCoreApplication::processEvents();
        return prefix.isEmpty() || widget.grab().save(prefix+"-forecast-"+name+".png");
    };
    auto *chart=panel->findChild<QWidget *>("forecast-days");
    auto *hours=panel->findChild<QWidget *>("forecast-hours");
    if (!chart || !hours || !hours->isHidden() || !panel->isVisible() || !capture(local,"local")) return fail(__LINE__);
    auto buttons=chart->findChildren<QAbstractButton *>("forecastRow");
    if (buttons.size()!=7 || !buttons.at(2)->accessibleName().contains("0 pp") ||
        !buttons.at(4)->accessibleName().contains("127 pp")) return fail(__LINE__);
    auto *detail=buttons.first()->findChild<QLabel *>("forecastEvidence");
    if (!detail || !detail->isHidden()) return fail(__LINE__);
    QKeyEvent enter(QEvent::KeyPress,Qt::Key_Return,Qt::NoModifier);
    QApplication::sendEvent(buttons.first(),&enter);
    if (!detail->isVisible() || !detail->text().contains("matching weekdays")) return fail(__LINE__);
    auto *toggle=panel->findChild<QToolButton *>("forecastToggle-hours");
    if (!toggle) return fail(__LINE__);
    toggle->click();
    auto *hourChart=hours->findChild<QWidget *>("forecastClock");
    auto *hourNote=hours->findChild<QLabel *>("forecastHourEvidence");
    if (!hourChart || !hourNote || !hourNote->text().contains("0 pp/h")) return fail(__LINE__);
    QKeyEvent right(QEvent::KeyPress,Qt::Key_Right,Qt::NoModifier);
    QApplication::sendEvent(hourChart,&right);
    if (!hourNote->text().contains("No comparable observations") ||
        !hourChart->accessibleName().contains("01:00")) return fail(__LINE__);
    QApplication::sendEvent(hourChart,&right);
    if (!hourNote->text().contains("2 pp/h")) return fail(__LINE__);
    hourChart->setFocus();
    QCoreApplication::processEvents();
    panel->verticalScrollBar()->setValue(panel->verticalScrollBar()->maximum());
    if (!capture(local,"hours")) return fail(__LINE__);
    local.resize(375,520);
    if (!capture(local,"narrow") || panel->horizontalScrollBar()->maximum()>0 ||
        panel->verticalScrollBar()->maximum()<=0) return fail(__LINE__);
    toggle->click();
    panel->findChild<QToolButton *>("forecastToggle-checks")->click();
    QCoreApplication::processEvents();
    panel->verticalScrollBar()->setValue(panel->verticalScrollBar()->maximum());
    if (!capture(local,"comparison")) return fail(__LINE__);
    auto *old=panel->widget();
    local.display(report);
    if (old!=panel->widget()) return fail(__LINE__);
    local.observe(account,{},reading);
    if (!panel->isHidden() || panel->widget()) return fail(__LINE__);

    report["tool"]="quotas";
    report["selections"]=QJsonObject{{"--account",account},{"--explain",""}};
    QJsonObject grant{{"permission","insights"},{"stale",false},{"freshUntil",now+90},{"expiresAt",now+120}};
    report["fleet"]=grant;
    const auto scoped=[](const QJsonObject &source) {
        return std::unique_ptr<QWidget>(Dashboard::machineUsage(nullptr,"Usage","Quotas",source,{}));
    };
    auto machine=scoped(report);
    if (!machine) return fail(__LINE__);
    machine->setAttribute(Qt::WA_DontShowOnScreen);
    machine->resize(520,600);
    machine->show();
    auto *group=machine->findChild<QTabBar *>("planDayMode");
    if (!group) return fail(__LINE__);
    group->setCurrentIndex(2);
    if (!machine->findChild<QWidget *>("forecast-days") || !capture(*machine,"managed")) return fail(__LINE__);
    for (const auto *field:{"stale","quotaSuperseded","expiresAt","permission"}) {
        auto denied=report;
        auto meta=grant;
        meta[field]=true;
        denied["fleet"]=meta;
        if (scoped(denied)) return fail(__LINE__);
    }
    auto shared=report;
    shared["sharedReport"]=true;
    if (scoped(shared)) return fail(__LINE__);
    PlanAllowance::DayHistory history;
    history.setAttribute(Qt::WA_DontShowOnScreen);
    history.show();
    history.display(days,now-1);
    if (!history.findChild<QTabBar *>()->isHidden()) return fail(__LINE__);
    days.remove("forecast");
    history.display(days);
    history.findChild<QTabBar *>()->setCurrentIndex(2);
    if (history.findChild<QWidget *>("forecast-days") || !history.findChild<QScrollArea *>("planForecast")->isVisible())
        return fail(__LINE__);
    auto broken=fixture();
    broken["schema"]=2;
    days["forecast"]=broken;
    history.display(days);
    if (history.findChild<QWidget *>("forecast-days")) return fail(__LINE__);
    const PlanAllowance::Forecast::Amount invalid(QJsonObject{{"low",9},{"high",350},{"points",-2}},"days");
    if (invalid.ceiling()>=0) return fail(__LINE__);
    return true;
}
} // namespace GlanceQtForecast
