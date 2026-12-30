#pragma once

#include "../Desktop/financepanel.h"
#include "../Desktop/fleettools.h"
#include "../Desktop/machineusage.h"
#include <atomic>
#include <memory>

// The reporter supplies the titles and evidence. Exercise rendering, identity
// alignment and expiry with no local source lookup or remote connection.
namespace MachinePacePanels {
template<class Wait> bool managedEnergy(Wait wait) {
    const QString id(32,'a'), requestID(32,'b');
    const QStringList operations{"kwh-budget","electricity-budget","local-budget","power-rate","power-calibration"};
    QJsonArray actions, forms;
    for (const auto &op : operations) {
        actions.append(QJsonObject{{"name",op},{"required","costs-control"},{"eligibleRole",true},
            {"requiresPreview",true},{"requiresAll",QJsonArray{"costs","costs-control"}}});
        QJsonArray fields{QJsonObject{{"label","Value or off"}}};
        if (op=="power-calibration") fields.append(QJsonObject{{"label","Load W"},{"optional",true}});
        forms.append(QJsonObject{{"arguments",QJsonArray{"preview","test-desk",op}},{"fields",fields}});
    }
    auto invalid=std::make_shared<std::atomic<bool>>(false);
    const auto query=[=](const QStringList &args) -> QJsonObject {
        const auto now=QDateTime::currentSecsSinceEpoch();
        if (args==QStringList{"manage","tools","test-desk","--json"}) {
            const QJsonObject tool{{"name","finance"},{"area","Usage"},{"page","Costs"},{"title","Costs"},
                {"arguments",QJsonArray{"finance"}},{"permission","costs"},{"access","authorized"},{"expiresAt",now+300}};
            return {{"host","test-desk"},{"machineID",id},{"enrolled",true},{"controlRoute",true},
                    {"actions",actions},{"tools",QJsonArray{tool}}};
        }
        if (args!=QStringList{"manage","inspect","test-desk","finance","--expected-id",id,"--source","live","--json"}) {
            *invalid=true;
            return {{"error","Unexpected managed energy request"}};
        }
        const QJsonObject meta{{"host","test-desk"},{"machineID",id},{"source","live"},{"permission","costs"},
            {"expiresAt",now+300},{"freshUntil",now+120},{"sampledAt",now},{"stale",false}};
        const QJsonObject section{{"title","Local AI"},{"columns",QJsonArray{"Limit","Monthly kWh"}},
            {"rows",QJsonArray{QJsonArray{"Energy","120.5"}}}};
        const QJsonObject usage{{"sections",QJsonArray{section}}};
        return {{"tool","finance"},{"fleet",meta},{"display",QJsonObject{{"title","Costs"},{"usage",usage}}}};
    };
    const QJsonObject page{{"tool","finance"},{"permission","costs"},{"arguments",QJsonArray{"finance"}},{"automatic",true}};
    const QJsonObject machine{{"host","test-desk"},{"machineID",id},{"mode","managed"},{"enrolled",true},
        {"state","fresh"},{"controlRoute",true},{"readRoute",true},{"role","operator"},{"connection","ssh"},
        {"pages",QJsonObject{{"Usage/Costs",page}}}};
    Dashboard::MachineVisit visit;
    bool review=false;
    FleetToolsPanel panel(nullptr,"test-desk","Usage","Costs",[&](bool manage){review=manage;},query);
    panel.pinDashboard(machine,&visit,[]{});
    panel.show();
    const auto button=[&]{return panel.findChild<QPushButton *>("fleetEnergyBudgets");};
    if (!wait([&]{return button() && button()->isVisible();}) || !button()->menu() || *invalid) return false;
    QMenu *menu=button()->menu();
    QMetaObject::invokeMethod(menu,"aboutToShow",Qt::DirectConnection);
    for (const auto &op : operations) {
        auto *choice=menu->findChild<QAction *>("fleetShortcut-"+op);
        if (!choice || !choice->isEnabled()) return false;
        review=false;
        choice->trigger();
        const auto handoff=panel.selectedAction();
        if (!review || handoff.operation!=op || handoff.machineID!=id || *invalid) return false;
        QJsonObject row{{"id","test-desk"},{"role","operator"},{"machineID",id},{"actions",forms}};
        if (handoff.prefill(row).value("expectedTarget")!=id) return false;
        row["role"]="observer";
        if (!handoff.prefill(row).isEmpty()) return false;
        QStringList args{"preview","test-desk",op,"120","--expected-id",id};
        QJsonObject reply{{"required","costs-control"},{"host","test-desk"},{"operation",op},
            {"target",id},{"request",requestID}};
        if (op=="power-calibration") {
            if (FleetToolAction::matchesPreview(reply,args)) return false;
            args[3]="off";
            if (!FleetToolAction::matchesPreview(reply,args)) return false;
            args[3]="25";
            args.insert(4,"120");
        }
        if (!FleetToolAction::matchesPreview(reply,args)) return false;
        reply["required"]="costs";
        if (FleetToolAction::matchesPreview(reply,args)) return false;
    }
    return !*invalid;
}

template<class Wait,class Preview> bool requestChange(Wait wait,Preview preview,const QJsonObject &initial,const QJsonObject &response,
                                        const QString &account) {
    const QString identity(32,'b');
    auto count=std::make_shared<std::atomic<int>>(0);
    auto invalid=std::make_shared<std::atomic<bool>>(false);
    const auto request=[=](const QStringList &args) -> QJsonObject {
        const auto now=QDateTime::currentSecsSinceEpoch();
        if (args==QStringList{"manage","tools","test-desk","--json"}) {
            const QJsonObject item{{"name","quotas"},{"area","Usage"},{"page","Quotas"},{"title","Quotas"},
                {"arguments",QJsonArray{"quotas"}},{"permission","insights"},{"groups",QJsonArray{"all","5h","7d"}},
                {"filters",QJsonObject{{"--account",QJsonArray{}}}},{"switches",QJsonArray{"--latest","--explain"}},
                {"access","authorized"},{"expiresAt",now+300}};
            return {{"host","test-desk"},{"machineID",identity},{"enrolled",true},{"controlRoute",true},
                    {"tools",QJsonArray{item}}};
        }
        const auto attempt=++*count;
        const bool explain=attempt==2;
        QStringList expected{"manage","inspect","test-desk","quotas"};
        if (attempt>=2) expected<<"--by"<<"5h"<<"--account"<<account;
        if (explain) expected<<"--explain";
        expected<<"--expected-id"<<identity<<"--source"<<"live"<<"--json";
        if (args!=expected) { *invalid=true; return {{"error","Unexpected allowance request"}}; }
        const QJsonObject meta{{"host","test-desk"},{"machineID",identity},{"source","live"},{"permission","insights"},
            {"quotaRevision",attempt<=2 ? "before" : "refill"},
            {"expiresAt",now+300},{"freshUntil",now+120},{"sampledAt",now},{"stale",false}};
        auto section=explain ? response : initial;
        if (attempt==3) {
            auto windows=section.value("paceRows").toArray();
            auto refill=windows.at(0).toObject();
            refill.remove("planGuidance");
            refill.remove("explanationDisplay");
            refill["usedPct"]=0;
            refill["remainingPct"]=100;
            refill["pace"]=QJsonObject{{"validUntil",now+120},{"state","insufficient"}};
            refill["paceDisplay"]=QJsonObject{{"title","Learning pace"},{"detail","Needs 15m of comparable readings"}};
            windows[0]=refill;
            section["paceRows"]=windows;
            auto cells=section.value("rows").toArray();
            auto first=cells.at(0).toArray();
            first[1]="100%";
            first[2]="0%";
            cells[0]=first;
            section["rows"]=cells;
        }
        const QJsonObject usage{{"sections",QJsonArray{section}}};
        QJsonObject report{{"tool","quotas"},{"fleet",meta},{"display",QJsonObject{{"title","Quotas"},{"usage",usage}}}};
        if (explain) report["selections"]=QJsonObject{{"--account",account},{"--explain",""}};
        else if (attempt==3) report["selections"]=QJsonObject{{"--account",account}};
        return report;
    };
    const QJsonObject page{{"tool","quotas"},{"permission","insights"},{"arguments",QJsonArray{"quotas"}},{"automatic",true}};
    const QJsonObject machine{{"host","test-desk"},{"machineID",identity},{"mode","managed"},{"enrolled",true},
        {"selectionKey","managed:fixture"},{"quotaRevision","before"},
        {"state","fresh"},{"controlRoute",true},{"readRoute",true},{"role","observer"},{"connection","ssh"},
        {"pages",QJsonObject{{"Usage/Quotas",page}}}};
    Dashboard::MachineVisit visit;
    FleetToolsPanel panel(nullptr,"test-desk","Usage","Quotas",[](bool){},request);
    panel.pinDashboard(machine,&visit,[]{});
    panel.resize(840,640);
    panel.show();
    const auto button=[&]{return panel.findChild<QPushButton *>("machineQuotaExplain");};
    if (!wait([&]{return button() && button()->isVisible();}) || *count!=1 || *invalid) return false;
    button()->click();
    if (!wait([&] {
        const auto *evidence=panel.findChild<QLabel *>("planPaceEvidence");
        return evidence && evidence->isVisible() && evidence->text().contains("1200 tokens");
    }) || *count!=2 || *invalid) return false;
    // Exercise the actual scrollable Fleet panel. An explanation can take
    // several lines at desktop text sizes, even for a single allowance.
    auto *body=panel.findChild<QScrollArea *>("fleetToolBody");
    if (!body || !body->widget() || !preview(panel,"fleet-allowance-change")) return false;
    for (const int width : {640,1050}) {
        panel.resize(width,650);
        QCoreApplication::processEvents();
        auto *evidence=body->widget()->findChild<QLabel *>("planPaceEvidence");
        auto *table=body->widget()->findChild<QTableWidget *>("machineUsageTable");
        if (!evidence || !table || body->horizontalScrollBar()->maximum()>0) return false;
        const auto top=evidence->mapTo(body->viewport(),QPoint(0,0)).y();
        if (top<0 || top>=body->viewport()->height() ||
            evidence->height()<evidence->heightForWidth(evidence->width()) ||
            top>=table->mapTo(body->viewport(),QPoint(0,0)).y()) return false;
        body->verticalScrollBar()->setValue(body->verticalScrollBar()->maximum());
        if (table->mapTo(body->viewport(),QPoint(0,table->height())).y()>body->viewport()->height())
            return false;
        body->verticalScrollBar()->setValue(0);
    }
    panel.updateDashboard(machine);
    if (*count!=2) return false;
    auto refreshed=machine;
    refreshed["quotaRevision"]="refill";
    panel.updateDashboard(refreshed);
    return wait([&] {
        const auto *evidence=panel.findChild<QLabel *>("planPaceEvidence");
        const auto *table=panel.findChild<QTableWidget *>("machineUsageTable");
        return evidence && evidence->isVisible() && !evidence->text().contains("1200 tokens") &&
            table && table->item(0,1)->text()=="100%" && table->item(0,2)->text()=="Learning pace";
    }) && *count==3 && !*invalid;
}

template<class Wait,class Preview> bool run(Wait wait,Preview preview) {
    const auto fail=[](int line) { qWarning()<<"Plan pace check at line"<<line; return false; };
    if (!managedEnergy(wait)) return fail(__LINE__);
    const auto now=QDateTime::currentSecsSinceEpoch();
    const auto window=[now](int minutes,const QString &label,const QString &title) {
        const bool shortWindow=minutes==300;
        const auto reset=now+(shortWindow ? 14400 : 259200);
        const QJsonObject pace{{"minutes",minutes},{"state","projected"},{"from",now-(shortWindow ? 1800:8100)},{"asOf",now},
            {"startUsedPct",50},{"usedPct",60},{"validUntil",now+1800},{"remainingSeconds",shortWindow ? 7200 : 32400},
            {"samples",4},{"pointsPerHour",shortWindow ? 20 : 40.0/9},{"reset",reset}};
        const auto detail=shortWindow ? "20 points/h over 30m · 4 readings · If this pace continues"
                                      : "4.44 points/h over 2h 15m · 4 readings · If this pace continues";
        return QJsonObject{{"minutes",minutes},{"label",label},{"source","Codex account"},{"state","fresh"},
            {"usedPct",60},{"remainingPct",40},{"reset",reset},{"observed",now},{"validUntil",now+1800},
            {"pace",pace},{"paceDisplay",QJsonObject{{"title",title},{"detail",detail}}}};
    };
    const QString shortTitle="About 2h 0m left", longTitle="About 9h 0m left";
    const auto five=window(300,"Account A · 5h",shortTitle);
    const auto week=window(10080,"Account B · 7d",longTitle);
    const QJsonArray columns{"Account · Window","Remaining","Used","State","Observed","Resets"};
    const auto clock=[](qint64 tick) {return QLocale().toString(QDateTime::fromSecsSinceEpoch(tick),QLocale::ShortFormat);};
    const QJsonArray cells{QJsonArray{"Account A · 5h","40%","60%","Fresh at capture",clock(now),clock(now+14400)},
        QJsonArray{"Account A · 7d","—","—","Unknown","—","—"},
        QJsonArray{"Account B · 7d","40%","60%","Fresh at capture",clock(now),clock(now+259200)}};
    QJsonObject section{{"title","Recorded allowance"},{"columns",columns},{"rows",cells},
        {"series",QJsonArray{"Remaining at capture · %"}},{"mode","percent"},
        {"bars",QJsonArray{QJsonArray{40},QJsonArray{QJsonValue::Null},QJsonArray{40}}},
        {"paceRows",QJsonArray{five,QJsonObject{},week}}};
    const auto usage=[](const QJsonObject &part,const QString &page,const QJsonObject &source,bool shared=false,
                        Dashboard::Usage::Explain explain={}) {
        QJsonArray parts{part};
        if (page=="Costs") parts.prepend(QJsonObject{{"title","Subscriptions"},{"columns",QJsonArray{"Plan","Monthly fee"}},
            {"rows",QJsonArray{QJsonArray{"Plan a123","$20.00"}}}});
        const QJsonObject content{{"sections",parts}};
        const QJsonObject report{{"tool",page=="Costs" ? "finance":"quotas"},{"sharedReport",shared},
            {shared ? "hostReport":"fleet",source},{"display",QJsonObject{{"title",page},{"usage",content}}}};
        return std::unique_ptr<QWidget>(Dashboard::machineUsage(nullptr,"Usage",page,report,{},explain));
    };
    const QJsonObject current{{"freshUntil",now+120},{"fresh",true},{"stale",false}};
    std::unique_ptr<QWidget> quota=usage(section,"Quotas",current);
    if (!quota) return fail(__LINE__);
    quota->show();
    auto *rows=quota->findChild<QTableWidget *>("machineUsageTable");
    auto *evidence=quota->findChild<QLabel *>("planPaceEvidence");
    if (!rows || !evidence || rows->columnCount()!=7 || rows->item(0,2)->text()!=shortTitle ||
        rows->item(1,2)->text()!="—" || rows->item(2,2)->text()!=longTitle ||
        !evidence->text().contains("4 readings") || !evidence->text().contains("Codex account") ||
        !evidence->text().contains("Observed") || !evidence->text().contains("Resets")) return fail(__LINE__);
    rows->setCurrentCell(2,0);
    if (!evidence->text().contains("Account B") || evidence->text().contains("Account A") ||
        !preview(*quota,"fleet-quota-pace")) return fail(__LINE__);
    quota->hide();
    auto scoped=section, selected=five;
    const QString account(32,'c');
    selected["account"]=account;
    auto recent=selected.value("paceDisplay").toObject();
    recent["pattern"]=QJsonObject{{"state","projected"},{"title","Usual pattern · About 2h 40m left"},
        {"detail","If your usual activity continues"},{"evidence","28 observed days · 4 matching weekdays"},
        {"asOf",now},{"validUntil",now+120}};
    selected["paceDisplay"]=recent;
    selected["planGuidance"]=QJsonObject{{"title","About 2h 40m left · 5h limit"},
        {"detail","At recent pace, 5h could run out in 2h 0m · 7d balance unknown"},
        {"asOf",now},{"validUntil",now+100}};
    scoped["paceRows"]=QJsonArray{selected,QJsonObject{},week};
    auto grant=current;
    grant["permission"]="insights";
    QString focused;
    const auto explain=[&](const QString &key,int minutes){if (minutes==300) focused=key;};
    std::unique_ptr<QWidget> choice=usage(scoped,"Quotas",grant,false,explain);
    choice->show();
    auto *button=choice->findChild<QPushButton *>("machineQuotaExplain");
    auto *why=choice->findChild<QLabel *>("planPaceEvidence");
    if (!why || !why->text().contains("7d balance unknown") || !why->text().contains("could run out in 2h") ||
        !why->text().contains("28 observed days") ||
        !why->text().contains("Recent pace") || !button || !button->isVisible() ||
        !focused.isEmpty()) return fail(__LINE__);
    button->click();
    if (focused!=account) return fail(__LINE__);
    choice->findChild<QTableWidget *>("machineUsageTable")->setCurrentCell(1,0);
    if (button->isVisible() || why->text().contains("7d balance unknown")) return fail(__LINE__);
    choice->hide();
    std::unique_ptr<QWidget> sharedView=usage(scoped,"Quotas",grant,true,explain);
    if (sharedView->findChild<QPushButton *>("machineQuotaExplain")) return fail(__LINE__);
    const auto initial=scoped;
    selected["explanationDisplay"]=QJsonObject{{"title","10 points used in 30m"},{"detail","Related activity"},
        {"rows",QJsonArray{"Two responses","Session 1 · 1200 tokens"}},{"asOf",now},{"validUntil",now+80}};
    scoped["paceRows"]=QJsonArray{selected,QJsonObject{},week};
    if (!requestChange(wait,preview,initial,scoped,account)) return fail(__LINE__);
    const QJsonObject historic{{"title","Historical dates · 5h allowance"},{"historical",true},{"minutes",300},
        {"asOf",now},{"dates",QJsonArray{QJsonObject{{"label","Monday"},{"value","Unobserved"}}}}};
    QJsonObject historical{{"tool","quotas"},{"fleet",QJsonObject{{"stale",true},{"expiresAt",now+300},
                            {"permission","insights"}}},{"days",historic},{"windows",QJsonArray{selected}},
        {"selections",QJsonObject{{"--account",account},{"--explain",""}}}};
    std::unique_ptr<QWidget> history(Dashboard::machineUsage(nullptr,"Usage","Quotas",historical,{}));
    if (!history || !history->findChild<QTableWidget *>("planDayRows") ||
        history->findChild<QTableWidget *>("planDayRows")->rowCount()!=1) return fail(__LINE__);
    historical["selections"]=QJsonObject{{"--account",QString(32,'d')},{"--explain",""}};
    if (Dashboard::machineUsage(nullptr,"Usage","Quotas",historical,{})) return fail(__LINE__);
    for (const bool shared : {false,true}) {
        std::unique_ptr<QWidget> stale=usage(scoped,"Quotas",{{"stale",true},{"fresh",false}},shared,explain);
        const auto *cell=stale->findChild<QTableWidget *>("machineUsageTable")->item(0,2);
        if (cell->text().contains(shortTitle) || cell->toolTip().contains(shortTitle) ||
            cell->toolTip().contains("1200 tokens") || stale->findChild<QPushButton *>("machineQuotaExplain"))
            return fail(__LINE__);
    }
    auto legacy=section;
    legacy.remove("paceRows");
    std::unique_ptr<QWidget> older=usage(legacy,"Quotas",current);
    if (older->findChild<QTableWidget *>("machineUsageTable")->columnCount()!=6 ||
        older->findChild<QLabel *>("planPaceEvidence")) return fail(__LINE__);

    const QJsonObject ambiguous{{"minutes",300},{"label","Plan b234 · 5h"},{"paceIssue","multiple-accounts"},
        {"paceDisplay",QJsonObject{{"title","Separate accounts"},{"detail","Check each account separately."}}}};
    auto planFive=five;
    planFive["label"]="Plan a123 · 5h";
    planFive["source"]="Recorded quota percentages";
    QJsonObject planSection{{"title","Plan windows at capture"},
        {"columns",QJsonArray{"Plan","Window","Used","State","Observed","Resets"}},
        {"rows",QJsonArray{QJsonArray{"Plan a123","5h","60%","Fresh",clock(now),clock(now+14400)},
                            QJsonArray{"Plan b234","5h","—","Unknown","—","—"}}},
        {"paceRows",QJsonArray{planFive,ambiguous}}};
    std::unique_ptr<QWidget> costs=usage(planSection,"Costs",current);
    auto *fees=costs->findChild<QTableWidget *>("machineUsageTable");
    costs->show();
    if (costs->findChild<QComboBox *>("machineUsageSection")->currentIndex()!=1 ||
        fees->item(0,2)->text()!=shortTitle || fees->item(1,2)->text()!="Separate accounts" ||
        !preview(*costs,"fleet-plan-pace")) return fail(__LINE__);
    costs->hide();

    auto shortReading=planFive;
    auto longReading=week;
    longReading["source"]="Recorded quota percentages";
    shortReading["validUntil"]=QDateTime::currentSecsSinceEpoch()+2;
    const QJsonObject plan{{"title","Studio plan"},{"value","$20.00"},{"note","Usage recorded"},
        {"detail","1 enabled account"},{"windows",QJsonArray{shortReading,longReading}}};
    const QJsonArray tabs{QJsonObject{{"title","Breakdown"}},QJsonObject{{"title","Budgets"}},
        QJsonObject{{"title","Plans"},{"rows",QJsonArray{plan}}},QJsonObject{{"title","Local AI"}}};
    FinancePanel local([tabs](const QStringList &args) -> QJsonObject {
        if (args==QStringList{"finance","--refresh-plans"}) {
            auto changed=tabs;
            auto plans=changed.at(2).toObject();
            auto item=plans.value("rows").toArray().at(0).toObject();
            auto windows=item.value("windows").toArray();
            auto refill=windows.at(1).toObject();
            const auto now=QDateTime::currentSecsSinceEpoch();
            refill["usedPct"]=0;
            refill["remainingPct"]=100;
            refill["pace"]=QJsonObject{{"state","insufficient"},{"validUntil",now+120}};
            refill["paceDisplay"]=QJsonObject{{"title","Learning pace"},{"detail","New allowance"}};
            windows[1]=refill;
            item["windows"]=windows;
            plans["rows"]=QJsonArray{item};
            changed[2]=plans;
            return {{"sections",changed}};
        }
        if (args.value(0)!="finance" || !args.contains("--panel")) return {{"error","Unexpected operation"}};
        return {{"month",QDate::currentDate().toString("yyyy-MM")},{"sections",tabs}};
    });
    local.show();
    auto *selector=local.findChild<QTabBar *>("financeSections");
    if (!wait([&] { return selector && selector->count()==4; })) return fail(__LINE__);
    selector->setCurrentIndex(2);
    auto *plans=local.findChild<QTableWidget *>("financeRows");
    auto *detail=local.findChild<QLabel *>("planPaceEvidence");
    if (!plans || !detail || plans->isColumnHidden(2) || !plans->item(0,2)->text().contains(shortTitle) ||
        !plans->item(0,2)->text().contains(longTitle) || !preview(local,"finance-plan-pace")) return fail(__LINE__);
    if (!wait([&] {return !plans->item(0,2)->text().contains(shortTitle);}) ||
        !plans->item(0,2)->text().contains(longTitle) || !detail->text().contains("newer reading") ||
        plans->item(0,2)->toolTip().contains(shortTitle)) return fail(__LINE__);
    local.allowancesChanged();
    if (!detail->text().isEmpty() || plans->rowCount() ||
        !wait([&]{return plans->item(0,2) && plans->item(0,2)->text().contains("Learning pace");}) ||
        plans->item(0,2)->toolTip().contains(longTitle) || !detail->text().contains("New allowance")) return fail(__LINE__);
    local.findChild<QDateEdit *>()->setDate(QDate::currentDate().addMonths(-1));
    if (!plans->isColumnHidden(2) || !detail->isHidden()) return fail(__LINE__);
    selector->setCurrentIndex(0);
    return detail->isHidden() && detail->text().isEmpty();
}
}
