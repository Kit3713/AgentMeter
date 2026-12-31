#pragma once
#include "../Desktop/planexplanation.h"
#include "../Desktop/limits.h"
#include <AgentMeterCore.h>

// Synthetic, independently timed windows. The UI must display the Swift
// presentation verbatim and retire each estimate at its own deadline.
namespace QuotaPacePanels {
inline QJsonObject window(qint64 now, bool week) {
    const int minutes = week ? 10080 : 300;
    const auto reset = now+(week ? 24*3600 : 3*3600);
    const auto used = week ? 36 : 74;
    const QJsonObject pace{{"state",week ? "reset-first" : "projected"},{"minutes",minutes},
        {"asOf",now},{"from",now-(week ? 3600 : 1800)},{"reset",reset},{"validUntil",now+(week ? 600 : 120)},
        {"samples",3},{"startUsedPct",week ? 34 : 68},{"usedPct",used},{"pointsPerHour",week ? 2 : 12},
        {"remainingSeconds",week ? 115200 : 7800}};
    const QJsonObject display{{"title",week ? "Lasts to reset" : "About 2h 10m left"},
        {"detail",week ? "2 points/h over 1h · About 32h of use at this pace" :
                         "12 points/h over 30m · 3 readings · If this pace continues"}};
    return {{"minutes",minutes},{"reset",reset},{"observed",now},{"usedPct",used},{"remainingPct",week ? 64 : 26},
        {"source","Claude status line"},{"validUntil",now+900},{"pace",pace},{"paceDisplay",display}};
}

// Exact, unformatted input to the Swift quota bridge for the dashboard test.
// The bridge must regenerate the headline and evidence on fresh and merge.
inline QJsonObject observations(qint64 now) {
    QJsonObject result;
    for (bool week : {false,true}) {
        auto row = window(now,week);
        row.remove("paceDisplay");
        auto pace = row["pace"].toObject();
        pace["validUntil"] = now+am_quota_lifetime(1);
        row["validUntil"] = pace["validUntil"];
        row["pace"] = pace;
        result.insert(week ? "1/10080" : "1/300",row);
    }
    return result;
}

inline bool quotaTable(QWidget *panel) {
    auto *table = panel->findChild<QTableWidget *>("quotaWindows");
    if (!table || table->columnCount()!=8) return false;
    bool shortWindow = false, longWindow = false;
    for (int row=0; row<table->rowCount(); ++row) {
        if (table->item(row,0)->text()!="Claude Code") continue;
        const auto *pace = table->item(row,3);
        const auto evidence = pace->data(Qt::AccessibleDescriptionRole).toString();
        if (table->item(row,4)->text()=="—" || !evidence.contains("points/h") ||
            !pace->toolTip().contains("points/h")) return false;
        if (pace->text().startsWith("About ") && table->item(row,2)->text()==PlanAllowance::percentage(26))
            shortWindow = true;
        if (pace->text()=="Lasts to reset" && table->item(row,2)->text()==PlanAllowance::percentage(64))
            longWindow = true;
    }
    return shortWindow && longWindow;
}

inline bool current(PlanAllowance::Strip *strip) {
    const auto *five = strip->findChild<QLabel *>("planFivePace");
    const auto *week = strip->findChild<QLabel *>("planWeekPace");
    return strip->isVisible() && strip->accessibleName().contains("Claude Code") &&
        five && five->text().startsWith("About ") && week && week->text()=="Lasts to reset";
}

inline bool run() {
    const auto fail = [](int line){ qWarning()<<"Quota pace panel assertion at line"<<line; return false; };
    constexpr qint64 now = 1798416000;
    auto five = window(now,false);
    const auto week = window(now,true);
    {
        auto fractional=week;
        fractional["remainingPct"]=15.46;
        const auto choice=Limits::tightest({{"1/300",five},{"1/10080",fractional}},1);
        if (choice.minutes!=10080 || choice.left!=15.46 ||
            Limits::gaugeNumber(choice.left)!=QLocale().toString(15) ||
            Limits::gaugeNumber(0.49)!="<1" || Limits::gaugeNumber(99.91)!=">99" ||
            Limits::tightest({},1).minutes!=0) return fail(__LINE__);
    }
    five["planGuidance"] = QJsonObject{{"title","About 2h 45m left · 5h limit"},
                                      {"detail","At recent pace, 5h could run out in 2h 10m · 5h resets in 3h"},
                                      {"recentWarning","At recent pace, 5h could run out in 2h 10m"},
                                      {"basis","pattern"},{"asOf",now},{"validUntil",now+60}};
    auto paceText=five.value("paceDisplay").toObject();
    paceText["budget"]="8.67 points/h to reach reset";
    paceText["pattern"]=QJsonObject{{"title","Usual pattern · About 2h 45m left"},
        {"detail","If your usual activity continues"},{"evidence","28 observed days · 4 matching weekdays"},
        {"state","projected"},{"asOf",now},{"validUntil",now+60}};
    five["paceDisplay"]=paceText;
    if (QuotaPace::headline(five,now+119)!="About 2h 10m left" || !QuotaPace::evidence(five,now+120).isEmpty() ||
        QuotaPace::headline(week,now+120)!="Lasts to reset") return fail(__LINE__);
    for (const auto *boundary : {"paceValidUntil","validUntil","reset"}) {
        auto limited = week;
        limited[boundary] = now+30;
        if (QuotaPace::validUntil(limited)!=now+30 || !QuotaPace::headline(limited,now+30).isEmpty()) return fail(__LINE__);
    }
    auto restricted = week;
    auto view = restricted.value("paceDisplay").toObject();
    view["validUntil"] = now+25;
    restricted["paceDisplay"] = view;
    if (!QuotaPace::evidence(restricted,now+25).isEmpty()) return fail(__LINE__);
    for (const auto *state : {"stale","unavailable","expired","clock mismatch","reset passed"}) {
        restricted["state"] = state;
        const PlanAllowance::Reading unavailable(restricted,now);
        if (!QuotaPace::evidence(restricted,now).isEmpty() || unavailable.measured ||
            unavailable.uncapped || !unavailable.left.isEmpty()) return fail(__LINE__);
    }
    QScrollArea area;
    area.setWidgetResizable(true);
    area.setFrameShape(QFrame::NoFrame);
    area.resize(870,380);
    auto *root = new QWidget;
    auto *layout = new QVBoxLayout(root);
    layout->setContentsMargins(0,0,0,0);
    auto *strip = new PlanAllowance::Strip;
    bool requested=false;
    strip->onExplain([&]{requested=true;});
    layout->addWidget(strip);
    layout->addStretch();
    strip->set("Claude Code / Editorial",five,week,now);
    area.setWidget(root);
    area.show();
    const auto text = [strip](const char *name){
        const auto *label = strip->findChild<QLabel *>(name);
        return label && label->isVisible() ? label->text() : QString();
    };
    const auto prefix = qEnvironmentVariable("AGENTMETER_TEST_VIEW");
    for (const int width : {870,430,640,1020}) {
        area.resize(width,380);
        QCoreApplication::processEvents();
        QCoreApplication::sendPostedEvents(nullptr,QEvent::LayoutRequest);
        if (area.horizontalScrollBar()->maximum()!=0 || strip->width()>width ||
            !strip->accessibleName().contains("Editorial") || text("planFivePace")!="Usual pattern · About 2h 45m left" ||
            !text("planFiveEvidence").contains("Recent pace · About 2h 10m left") ||
            !text("planFiveEvidence").contains("4 matching weekdays") ||
            !text("planGuidance").contains("5h limit") || !text("planGuidance").contains("could run out in 2h 10m") ||
            !text("planFiveEvidence").contains("8.67 points/h to reach reset") ||
            text("planWeekPace")!="Lasts to reset" || !text("planFiveEvidence").contains("12 points/h") ||
            !text("planWeekReset").startsWith("Resets ") || !text("planFiveSource").contains("Claude status line") ||
            !text("planFiveAllowance").contains(PlanAllowance::percentage(26))) return fail(__LINE__);
        for (auto *label : strip->findChildren<QLabel *>()) {
            if (!label->isVisible()) continue;
            if (label->heightForWidth(label->width())>label->height()+1 ||
                !label->parentWidget()->rect().contains(label->geometry())) {
                qWarning()<<"Allowance layout"<<width<<label->objectName()<<label->geometry()
                          <<"required height"<<label->heightForWidth(label->width())<<"parent"<<label->parentWidget()->size();
                return fail(__LINE__);
            }
        }
        if (!prefix.isEmpty() && (width==430 || width==870) &&
            !strip->grab().save(prefix+"-plan-allowance-"+QString::number(width)+".png")) return fail(__LINE__);
    }
    auto *explain=strip->findChild<QPushButton *>("planExplain");
    if (!explain || !explain->isEnabled() || requested) return fail(__LINE__);
    explain->click();
    if (!requested) return fail(__LINE__);
    strip->set("Claude Code / Editorial",five,week,now+60);
    if (text("planFivePace")!="About 2h 10m left" || text("planFiveEvidence").contains("4 matching weekdays") ||
        !text("planFiveEvidence").contains("needs more history")) return fail(__LINE__);
    strip->set("Claude Code / Editorial",five,week,now+120);
    if (text("planFivePace")!="Pace unavailable" || text("planFiveEvidence").contains("12 points/h") ||
        text("planWeekPace")!="Lasts to reset" || text("planGuidance").contains("5h limit") ||
        text("planGuidance").contains("could run out")) return fail(__LINE__);
    strip->set("Codex",{{"plan","Pro Max"},{"uncapped",true}},week,now);
    if (text("planFivePace")!="No five-hour cap" || !text("planFiveReset").isEmpty() ||
        text("planWeekPace")!="Lasts to reset" ||
        strip->accessibleName().contains("Editorial")) return fail(__LINE__);
    strip->set("Codex",{},week,now+900);
    if (!text("planWeekReset").isEmpty() || text("planWeekPace")!="No current reading" ||
        !text("planWeekSource").isEmpty() || !explain->isEnabled()) return fail(__LINE__);
    auto idle = week, learning = five;
    learning["pace"] = QJsonObject{{"state","insufficient"},{"validUntil",now+60}};
    learning["paceDisplay"] = QJsonObject{{"title","Learning pace"},{"detail","Needs 15m of comparable readings · 1 reading"}};
    idle["pace"] = QJsonObject{{"state","idle"},{"validUntil",now+60}};
    idle["paceDisplay"] = QJsonObject{{"title","No recent use"},{"detail","No change in 3h · 3 readings"}};
    strip->set("Claude Code",learning,idle,now);
    if (text("planFivePace")!="Learning pace" || !text("planFiveEvidence").contains("Needs 15m") ||
        text("planWeekPace")!="No recent use" || !text("planWeekEvidence").contains("No change")) return fail(__LINE__);
    auto spent = five;
    spent["remainingPct"] = 0;
    spent["paceDisplay"] = QJsonObject{{"title","Allowance used"},{"detail","No allowance left in this window."}};
    spent["pace"] = QJsonObject{{"state","exhausted"},{"validUntil",now+60}};
    strip->set("Codex",spent,{},now);
    if (text("planFivePace")!="Allowance used" || !text("planFiveAllowance").contains(PlanAllowance::percentage(0)) ||
        text("planWeekPace")!="No current reading" || text("planWeekAllowance").contains(PlanAllowance::percentage(0)))
        return fail(__LINE__);
    const auto clock=QDateTime::currentSecsSinceEpoch();
    const auto selected=window(clock,false), weekly=window(clock,true);
    auto changed=selected;
    changed["account"]="CC";
    changed["state"]="fresh";
    changed["explanationDisplay"]=QJsonObject{{"asOf",clock},{"validUntil",clock+120},
        {"title","6 points used in 30m"},{"detail","Activity in the same period"},
        {"rows",QJsonArray{"4 responses","Model 1 · 900 tokens"}}};
    PlanAllowance::Explanation evidence(nullptr,"CC","Claude Code",selected,weekly);
    evidence.show();
    auto *shortText=evidence.findChild<QLabel *>("changeFive");
    auto *weekText=evidence.findChild<QLabel *>("changeWeek");
    if (!shortText || !weekText) return fail(__LINE__);
    QJsonObject days{{"title","5h allowance · Daily history in the reporting computer’s time zone"},
        {"asOf",clock},{"minutes",300},{"validUntil",clock+120},{"reset",changed.value("reset")},
        {"detail","Two dates with measured changes. Weekday averages use observed dates only."},
        {"dates",QJsonArray{
            QJsonObject{{"label","Tue 2026-12-29"},{"value","4 pp"},{"detail","48% time covered · 43 intervals · 8,041 indexed tokens"}},
            QJsonObject{{"label","Mon 2026-12-28"},{"value","0 pp"},{"detail","12% time covered · 9 intervals"}},
            QJsonObject{{"label","Sun 2026-12-27"},{"value","Unobserved"},{"detail","No comparable quota readings"}}}},
        {"weekdays",QJsonArray{QJsonObject{{"label","Monday"},{"value","0 pp / day"},{"detail","1/1 days observed"}}}}};
    evidence.display({{"windows",QJsonArray{changed}},{"days",days}});
    QCoreApplication::processEvents();
    auto *dates=evidence.findChild<QTableWidget *>("planDayRows");
    auto *mode=evidence.findChild<QTabBar *>("planDayMode");
    if (!dates || !mode || dates->rowCount()!=3 || !dates->item(1,1)->text().startsWith("0 pp") ||
        !dates->item(2,1)->text().startsWith("Unobserved")) return fail(__LINE__);
    if (!prefix.isEmpty() && !evidence.grab().save(prefix+"-plan-days.png")) return fail(__LINE__);
    mode->setCurrentIndex(1);
    if (dates->rowCount()!=1 || dates->item(0,0)->text()!="Monday") return fail(__LINE__);
    auto historical=days;
    historical.remove("validUntil");
    historical.remove("reset");
    historical["historical"]=true;
    QJsonObject missing{{"minutes",300},{"account","CC"},{"state","not reported"}};
    evidence.display({{"windows",QJsonArray{missing}},{"days",historical}});
    if (dates->rowCount()!=1 || shortText->text().contains("900 tokens")) return fail(__LINE__);
    missing["account"]="other";
    evidence.display({{"windows",QJsonArray{missing}},{"days",historical}});
    if (dates->rowCount()) return fail(__LINE__);
    evidence.display({{"windows",QJsonArray{changed}}});
    if (!shortText->text().contains("900 tokens") || weekText->text().contains("900 tokens")) return fail(__LINE__);
    for (const auto *field : {"account","observed","reset","source","usedPct","minutes"}) {
        auto mismatch=changed;
        mismatch.remove(field);
        evidence.display({{"windows",QJsonArray{mismatch}}});
        if (shortText->text().contains("900 tokens")) return fail(__LINE__);
    }
    evidence.display({{"windows",QJsonArray{changed,changed}}});
    if (shortText->text().contains("900 tokens")) return fail(__LINE__);
    evidence.display({{"windows",QJsonArray{changed}}});
    auto renewed=selected;
    renewed["usedPct"]=0;
    renewed["remainingPct"]=100;
    renewed["pace"]=QJsonObject{{"state","insufficient"},{"validUntil",clock+120}};
    renewed["paceDisplay"]=learning.value("paceDisplay");
    const auto previous=evidence.revision();
    if (!evidence.observe("CC",renewed,weekly) || evidence.revision()==previous ||
        shortText->text().contains("900 tokens") || !shortText->text().contains("Reading recorded usage")) return fail(__LINE__);
    evidence.display({{"windows",QJsonArray{changed}}},previous);
    if (!shortText->text().contains("Reading recorded usage")) return fail(__LINE__);
    auto renewedReply=renewed;
    renewedReply["account"]="CC";
    renewedReply["state"]="fresh";
    renewedReply["explanationDisplay"]=QJsonObject{{"asOf",clock},{"validUntil",clock+120},{"title","Need a second reading"}};
    evidence.display({{"windows",QJsonArray{renewedReply}}},evidence.revision());
    if (shortText->text()!="Need a second reading\n"+PlanAllowance::Reading(renewed,clock).observation() ||
        evidence.observe("CC",renewed,weekly)) return fail(__LINE__);
    renewed["reset"]=clock+14000;
    if (!evidence.observe("CC",renewed,weekly) || shortText->text().contains("Need a second reading")) return fail(__LINE__);
    evidence.observe("CC",{},weekly);
    if (shortText->text()!="No current reading") return fail(__LINE__);
    evidence.observe("CX",selected,weekly);
    if (evidence.isVisible()) return fail(__LINE__);
    return true;
}
} // namespace QuotaPacePanels
