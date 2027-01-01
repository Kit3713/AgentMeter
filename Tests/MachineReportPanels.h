#pragma once
#include "../Desktop/fleettools.h"
#include "../Desktop/meter.h"
#include "../Desktop/insights.h"
#include "PowerPresentationPanels.h"
#include "ChartAuditPanels.h"
#include <atomic>

namespace MachineReportPanels {

inline QJsonObject powerExample(qint64 now,bool archive=false) {
    QJsonArray points;
    for (int i=16;i>=0;--i) {
        const double value=41+(i*11)%13;
        points.append(QJsonObject{{"time",now-i*60},{"value",value},{"text",QString::number(value)+" W"}});
    }
    const QJsonArray rows{
        QJsonObject{{"title","Local AI"},{"value",archive ? "1.2 Wh":"8 W"},{"note","Local model workers"}},
        QJsonObject{{"title","AI clients"},{"value",archive ? "0.3 Wh":"2 W"},{"note","Direct clients"}},
        QJsonObject{{"title","Child tools"},{"value",archive ? "0.5 Wh":"3 W"},{"note","Linked builds"}},
        QJsonObject{{"title","Other activity"},{"value",archive ? "5.4 Wh":"28 W"},{"note","Unassigned system use"}}};
    return {{"title","System power estimate"},{"watts",archive ? "41 W mean":"41 W"},{"energy","7.4 Wh"},
        {"source","Synthetic Linux host · Modeled estimate · 12 s old at refresh"},
        {"scope","Whole host · Direct and linked activity"},{"coverage","11 minutes observed"},
        {"local","9 W"},{"localNote","Runtime and linked children only"},{"rows",rows},
        {"chart",QJsonObject{{"title","System power"},{"style","W"},{"points",points}}}};
}

template<class Preview> bool resourcePanels(Preview preview) {
    const auto now=QDateTime::currentSecsSinceEpoch();
    if (!ChartAuditPanels::run() || !PowerPresentationPanels::run(now,preview)) return false;
    {
        // Use the controller's projection with a synthetic hour. The chart
        // has a real gap between the two bursts and a host-only reading.
        QJsonArray history;
        QJsonObject latest;
        for (int i=59;i>=0;--i) {
            if (i==30 || i==31) continue;
            const int load=(i<21 || (i>32 && i<48)) ? 12+(i*7)%13 : (i*3)%7;
            latest={{"systemW",34+load+(i*11)%8},{"source","modeled"},
                    {"serviceOnly",false},{"gpuActive",false},{"gpuLinked",false},
                    {"partial",i==10},{"coverage",1.0}};
            if (i!=10) {
                latest["localW"]=load;
                latest["clientW"]=3;
                latest["localChildW"]=1;
                latest["clientChildW"]=2;
            }
            if (i) history.append(QJsonObject{{"timestamp",now-i*60},{"sampleSeconds",60},{"power",latest}});
        }
        const QJsonObject impact{{"systemCPUPercent",42.0},{"physicalBytes",qint64(32000000000)},
            {"availableBytes",qint64(11540000000)},{"diskReadBps",36500000},{"diskWriteBps",2100000},
            {"cpuPct",16.7},{"memoryBytes",qint64(2510000000)},{"readBps",4830000},{"writeBps",420000},
            {"sampleSeconds",60},{"linkedProcesses",3},{"cpuSamples",3},{"visibleProcesses",61},
            {"power",latest},{"processScopeComplete",true}};
        auto panel=Engine::query({"manage"},{{"fleetAction","localPresentation"},{"timestamp",now},
            {"cores",8},{"platform","Linux"},{"disk",false},{"impact",impact},{"powerSamples",history}});
        // A reporter supplies the host history separately from its power
        // history. Use the same capture timestamps, including the missing pair.
        auto charts=panel["charts"].toArray();
        for (int i=0;i<charts.size();++i) {
            auto chart=charts[i].toObject();
            const auto index=Dashboard::Performance::metricIndex(chart["title"].toString());
            const auto original=chart["points"].toArray();
            if (original.isEmpty()) continue;
            const auto finalPoint=original.last().toObject();
            const auto last=finalPoint["value"].toDouble();
            if (index<0 || last<=0) continue;
            QJsonArray trend;
            for (int m=59;m>=0;--m) {
                if (m==30 || m==31) continue;
                const double intensity=m<21 || (m>32 && m<48) ? 1.0 : 0.46;
                const auto n=index==1 ? last*(1+(m%8)/100.) : last*intensity*(1+((m*7+index*3)%13)/20.);
                const auto label=index==0 ? QString::number(n,'f',1)+"%" : byteLabel(n,index>=2);
                trend.append(m ? QJsonObject{{"time",now-m*60},{"value",n},{"text",label}} : finalPoint);
            }
            chart["points"]=trend;
            charts[i]=chart;
        }
        panel["charts"]=charts;
        const auto powerChart=panel.value("power")["chart"].toObject();
        if (powerChart["bucketOrigin"]!=0 || powerChart["bucketSeconds"]!=60) return false;
        const auto points=powerChart["points"].toArray();
        if (points.size()!=58 || points.last()["value"]!=46 || points.last()["linked"]!=18 ||
            !points[points.size()-11]["linked"].isUndefined()) return false;
        QScrollArea window;
        window.setWidgetResizable(true);
        auto *view=new Dashboard::MachineActivityPanel(&window,{{"sharedReport",true}},panel,{},{},{});
        window.setWidget(view);
        window.show();
        auto *plot=view->findChild<QWidget *>("machinePowerPlot");
        if (!plot || !view->findChild<QWidget *>("performanceShare") || !preview(window,"performance-comparison"))
            return false;
        if (!PowerPresentationPanels::caption(view,"watts","System estimate","46 W") ||
            !PowerPresentationPanels::caption(view,"ai","AI estimate","18 W") ||
            !plot->accessibleName().contains("AI estimate")) return false;
        if (view->findChildren<QWidget *>("resourceAI").size()!=4) return false;
        QKeyEvent end(QEvent::KeyPress,Qt::Key_End,Qt::NoModifier);
        QApplication::sendEvent(plot,&end);
        if (!plot->accessibleDescription().contains("18 W") || !plot->accessibleDescription().contains("46 W")) return false;
        QJsonObject gap{{"power",QJsonObject{{"title","System power"},{"source","Waiting for a paired reading"}}}};
        Dashboard::MachinePowerPanel unavailable(nullptr,gap);
        if (unavailable.findChild<QWidget *>("machinePowerPlot") || unavailable.findChild<QWidget *>("performanceShare"))
            return false;
        for (auto *label:unavailable.findChildren<QLabel *>())
            if (label->property("powerReading").isValid()) return false;
    }
    for (const bool historic:{false,true}) {
        QScrollArea window;
        window.setWidgetResizable(true);
        const QJsonObject panel{{"power",powerExample(now,historic)},{"historical",historic}};
        auto *power=new Dashboard::MachinePowerPanel(&window,panel);
        window.setWidget(power);
        window.show();
        auto *graph=power->findChild<QWidget *>("machinePowerPlot");
        if (!graph || !preview(window,historic ? "power-history":"power-live")) return false;
        if (!PowerPresentationPanels::caption(power,"watts","System",historic ? "41 W mean":"41 W") ||
            !PowerPresentationPanels::caption(power,"energy","Energy","7.4 Wh")) return false;
        QKeyEvent next(QEvent::KeyPress,Qt::Key_End,Qt::NoModifier);
        QApplication::sendEvent(graph,&next);
        if (!graph->accessibleDescription().contains("41 W")) return false;
        bool labeled=false,historical=false,other=false;
        for (const auto *label:power->findChildren<QLabel *>()) {
            if (label->property("powerReading")=="energy" && label->text()=="7.4 Wh") labeled=true;
            if (label->property("powerReading")=="ai") return false;
            if (label->text().contains("Historical observation")) historical=true;
            if (label->text()=="Other activity") other=true;
        }
        if (!labeled || historical!=historic || !other) return false;
    }
    for (const bool disk:{false,true}) for (const bool complete:{false,true}) {
        const QJsonObject service{{"id","ollama.service"},{"cpu",36.0},{"memory",qint64(2600000000)},
                                  {"read",210000},{"written",0}};
        QJsonObject impact{{"systemCPUPercent",42.0},{"physicalBytes",qint64(16000000000)},
            {"availableBytes",qint64(6340000000)},{"diskReadBps",41500000},{"diskWriteBps",2300000},
            {"linkedProcesses",0},{"cpuSamples",0},{"sampleSeconds",5},{"visibleProcesses",21},
            {"processes",QJsonArray{}},{"processScopeComplete",complete}};
        const bool services=disk && !complete;
        if (services) impact["serviceMetrics"]=QJsonArray{service};
        const QJsonObject power{{"systemW",41},{"source","modeled"},{"localW",0},{"clientW",0},
            {"localChildW",0},{"clientChildW",0},{"serviceOnly",false},{"gpuActive",false},
            {"gpuLinked",false},{"partial",false},{"coverage",1.0}};
        if (!disk && complete) impact["power"]=power;
        const QJsonArray readings{QJsonObject{{"timestamp",now-60},{"sampleSeconds",5},{"power",power}},
                                  QJsonObject{{"timestamp",now-55},{"sampleSeconds",5},{"power",power}}};
        const auto panel=Engine::query({"manage"},{{"fleetAction","localPresentation"},{"timestamp",now},
            {"cores",8},{"platform","Linux"},{"disk",disk},{"impact",impact},{"powerSamples",readings}});
        if (!disk && complete) {
            const auto energy=panel.value("power").toObject();
            if (energy["watts"]!="41 W" || energy["local"]!="0 W" || !energy["coverage"].toString().contains("15 s") ||
                !energy["energy"].toString().endsWith(" Wh") || energy["chart"]["points"].toArray().size()!=2)
                return false;
        }
        const auto metrics=panel.value("metrics").toArray();
        if (metrics.size()!=8 || panel.value("attribution").toString().startsWith("No AI detected")!=complete) return false;
        if (panel.value("services").toArray().isEmpty()==services) return false;
        auto shared=panel;
        QJsonArray series;
        for (int field=0;field<4;field++) {
            const auto host=metrics[field].toObject(), ai=metrics[field+4].toObject();
            if (host.value("scope")!="host" || host.value("value")=="—" || ai.value("scope")!="ai" ||
                (ai.value("value")=="—")==complete) return false;
            QJsonArray points;
            const int metric=disk ? (field+2)%4:field;
            for (int i=19;i>=0;--i) {
                const double v=metric==0 ? 42+(i*7)%23 : metric==1 ? 6340000000.+(i%5)*41000000 :
                               metric==2 ? 41500000.+(i%4)*2200000 : 2300000.+(i%7)*770000;
                const auto text=metric==0 ? QString::number(v)+"%":byteLabel(v,metric>=2);
                points.append(QJsonObject{{"time",now-i*60},{"value",v},{"text",text}});
            }
            series.append(QJsonObject{{"title",host.value("title")},{"scope","host"},
                {"style",metric==0 ? "%":metric==1 ? "B":"B/s"},{"points",points}});
        }
        shared["charts"]=series;
        shared["chartSource"]="Synthetic host · Latest measurement each minute";
        if (!disk && complete) {
            auto hour=shared.value("power").toObject();
            hour["energyLabel"]="Last hour · mixed";
            shared["power"]=hour;
        }
        for (bool readOnly:{true,false}) {
            auto managed=panel;
            managed["charts"]=QJsonArray{};
            if (!disk && complete) {
                auto spot=managed.value("power").toObject();
                spot.remove("energy");
                spot.remove("chart");
                managed["power"]=spot;
            }
            const QJsonObject page{{"activity",shared}};
            const QString identity(32,'a');
            const QJsonObject info{{"host","demo"},{"machineID",identity},{"expiresAt",now+90}};
            const QJsonObject payload{{"machinePage",page},{"sharedReport",readOnly},{"fleet",info},
                {"summaryHost","demo"},{"summaryMachineID",identity},
                {"display",QJsonObject{{"activity",readOnly ? shared:managed}}}};
            QScrollArea screen;
            screen.setWidgetResizable(true);
            auto *activity=Dashboard::machineActivity(&screen,disk ? "Storage":"Performance",
                disk ? "Live I/O":"Performance",payload,{});
            if (!activity) return false;
            screen.setWidget(activity);
            screen.show();
            if (activity->findChildren<QWidget *>("machineHostPlot").size()!=4) return false;
            if (readOnly && (complete || services) && !preview(screen,
                QString("host-")+(disk ? "io":"performance")+(complete ? "-empty":"-service"))) return false;
            if (!readOnly) {
                const auto hasSharedEnergy=[&] {
                    for (auto *label:activity->findChildren<QLabel *>())
                        if (label->property("sharedEnergy").toBool() && label->isVisible() &&
                            label->text().contains("Shared energy") && label->text().contains("Last hour · mixed")) return true;
                    return false;
                };
                if (hasSharedEnergy()!=(!disk && complete)) return false;
                auto replaced=payload;
                replaced["summaryMachineID"]=QString(32,'b');
                const std::unique_ptr<Dashboard::MachineActivityPanel> wrong(Dashboard::machineActivity(
                    nullptr,disk ? "Storage":"Performance",disk ? "Live I/O":"Performance",replaced,{}));
                if (!wrong || !wrong->findChildren<QWidget *>("machineHostPlot").isEmpty()) return false;
                auto expired=shared;
                expired["sample"]=QJsonObject{{"at",now-300},{"freshUntil",now-1}};
                activity->updateHistory({{"activity",expired}});
                if (!activity->findChildren<QWidget *>("machineHostPlot").isEmpty() || hasSharedEnergy()) return false;
                activity->updateHistory(page);
                if (activity->findChildren<QWidget *>("machineHostPlot").size()!=4) return false;
            }
        }
    }
    return true;
}

// Verify the actual Swift projection and every Qt tab with isolated input.
// The managed path uses the controller's catalog and an in-memory reporter.
template<class Wait,class Preview> bool run(Wait wait, Preview preview) {
    if (qEnvironmentVariableIsEmpty("AGENTMETER_TEST_HOME")) return false;
    if (!resourcePanels(preview)) { qWarning()<<"Host resource panels failed"; return false; }
    {
        // Two real rows in the disposable archive. This exercises the same
        // worker, Swift aggregation and chart data used by a desktop click.
        const auto t=QDateTime::currentSecsSinceEpoch();
        for (const int offset:{70,5}) {
            const QJsonObject watts{{"systemW",offset==70 ? 35:41},{"source","modeled"},
                {"localW",8},{"clientW",2},{"localChildW",1},{"clientChildW",2},
                {"serviceOnly",false},{"gpuActive",false},{"gpuLinked",false},{"partial",false},{"coverage",1.0}};
            const QJsonObject load{{"t",t-offset},{"seconds",5},{"cores",8},{"physical",qint64(16000000000)},
                {"systemCPU",offset==70 ? 31:42},{"thermal","Nominal"},{"visible",25},{"sampled",14},
                {"cpu",64},{"memory",qint64(2600000000)},{"power",watts}};
            const auto response=Engine::query({"manage"},{{"fleetAction","watchHistory"},
                {"indexedPartial",false},{"load",load}});
            if (!response.value("recorded").toBool()) {
                qWarning()<<"Power fixture unavailable"<<response.value("state").toString(); return false;
            }
        }
        Insights ui;
        ui.showPage(1);
        ui.show();
        auto *period=ui.findChild<QComboBox *>("powerPeriod");
        if (!period || !period->isVisible() || period->count()!=4) return false;
        const auto requests=std::make_shared<std::atomic<int>>(0);
        const auto verified=std::make_shared<std::atomic<bool>>(false);
        ui.powerQuery=[requests,verified,t](const QStringList &args) {
            const int n=++*requests;
            const auto expected=QStringList{"impact","--since",n==1 ? "1h":"24h","--details","--json"};
            if (args!=expected) return QJsonObject{{"error","Wrong power history period"}};
            const auto reply=Engine::query(args);
            if (n==1) {
                const auto series=reply.value("series").toArray();
                bool earlier=false,latest=false;
                for (const QJsonValue row:series) {
                    const auto end=row["sampleEnd"].toInteger();
                    if (end==t-70 && row["systemW"]==35 && row["systemCPUPercent"]==31) earlier=true;
                    if (end==t-5 && row["systemW"]==41 && row["aiW"]==13 && row["systemCPUPercent"]==42) latest=true;
                }
                const auto chart=reply.value("powerPanel")["chart"].toObject();
                const auto plot=chart["points"].toArray();
                verified->store(earlier && latest && plot.size()>=2 && plot.last()["value"]==41 &&
                                chart["bucketOrigin"]==0 && chart["bucketSeconds"]==60);
            }
            return reply;
        };
        period->setCurrentIndex(1);
        if (!wait([&] {return period->isEnabled() && ui.findChild<QWidget *>("machinePowerPlot");}) ||
            requests->load()!=1 || !verified->load()) {
            qWarning()<<"Archived host power was not displayed"; return false;
        }
        period->setCurrentIndex(2);
        ui.showPage(2);
        if (!wait([&] { return requests->load()==2 && ui.findChildren<QFutureWatcherBase *>().isEmpty(); })) return false;
        if (period->isVisible() || !period->currentData().toString().isEmpty()) return false;
        for (auto *plot:ui.findChildren<QWidget *>("machinePowerPlot")) if (plot->isVisible()) return false;
    }
    const auto roster=Engine::query({"manage","list","--dashboard","--json"}).value("dashboard").toArray();
    if (roster.size()!=2 || roster.last().toObject().contains("pages") ||
        roster.last().toObject().contains("sharedReport")) return false;
    const auto projection=Engine::query({"manage","list","--dashboard","--selected","demo","--json"});
    const auto inventory=projection.value("dashboard").toArray();
    if (inventory.size()!=2 || !inventory.first().toObject().value("local").toBool()) return false;
    const auto demo=inventory.last().toObject();
    if (!Dashboard::sameMachine(demo,roster.last().toObject())) return false;
    if (demo.value("host")!="demo" || demo.value("mode")!="report" || demo.value("platform")!="Linux" ||
        demo.value("enrolled").toBool() || demo.value("sharedReport").toObject().value("aiCPUPercent")!=83.5) return false;
    const auto pages=demo.value("pages").toObject();
    if (pages.size()!=15) return false;
    auto catalog=Engine::query({"manage","tools","--json"});
    const auto now=QDateTime::currentSecsSinceEpoch();
    const auto id=demo.value("machineID").toString();
    if (id.isEmpty()) return false;
    catalog["host"]="demo";
    catalog["machineID"]=id;
    catalog["enrolled"]=true;
    catalog["controlRoute"]=true;
    auto choices=catalog.value("tools").toArray();
    for (qsizetype i=0;i<choices.size();++i) {
        auto tool=choices.at(i).toObject();
        tool["access"]="authorized";
        tool["expiresAt"]=now+600;
        choices[i]=tool;
    }
    catalog["tools"]=choices;
    auto cases=pages.keys();
    cases.append("Activity/Waiting");
    for (const auto &route : std::as_const(cases)) {
        const bool waiting=route=="Activity/Waiting";
        const auto key=waiting ? QStringLiteral("Activity/Agents"):route;
        const auto original=pages.value(key).toObject();
        if (original.value("automatic").toBool()) return false;
        if (key=="Security & Privacy/Security & Privacy") {
            // This page is displayed through the separately scoped doctor
            // controller (see MachineSwitch), never by the automatic reader.
            if (original.value("automatic")!=false || original.value("tool")!="doctor" ||
                original.value("arguments").toArray()!=QJsonArray{"doctor"} ||
                !original.value("privacyPermissions").isArray()) return false;
            continue;
        }
        for (bool managed : {false,true}) {
            auto target=demo;
            auto page=original;
            const bool runtime=key=="Local AI/Overview";
            if (!managed && key=="Performance/Performance") {
                auto readings=page.value("activity").toObject();
                readings["power"]=powerExample(now);
                // This fixture adds a legacy power payload after projection.
                // Keep its synthetic sample label consistent with that payload.
                auto sample=readings.value("sample").toObject();
                sample["label"]=sample.value("label").toString().remove(" · Power unavailable in this report");
                readings["sample"]=sample;
                page["activity"]=readings;
                target["pages"]=QJsonObject{{key,page}};
            }
            if (waiting) {
                const QJsonObject pending{{"state","current"},{"count",2},{"observed",now-4},
                    {"validUntil",now+87},{"summary","Claude · 2 waiting · oldest 1m 42s"}};
                target["waiting"]=pending;
                page["waiting"]=pending;
                target["pages"]=QJsonObject{{key,page}};
            }
            if (managed) {
                target["mode"]="managed";
                target["controlRoute"]=true;
                target["readRoute"]=true;
                target["enrolled"]=true;
                target["role"]="observer";
                target["freshUntil"]=now+150;
                target["detail"]="Linux · Direct SSH · 10 s ago · Current report";
                page["automatic"]=true;
                page["access"]="authorized";
                page["expiresAt"]=now+600;
                target["pages"]=QJsonObject{{key,page}};
            }
            if (runtime) {
                auto dashboardPages=target.value("pages").toObject();
                dashboardPages["Performance/Performance"]=QJsonObject{{"activity",
                    QJsonObject{{"power",powerExample(now)},{"historical",false}}}};
                target["pages"]=dashboardPages;
            }
            const auto reads=std::make_shared<std::atomic<int>>(0);
            const auto prefix=QStringList{"manage","inspect","demo"};
            const auto suffix=QStringList{"--expected-id",id,"--source","live","--json"};
            const auto primary=waiting ? QStringList{"agents","--by","waiting","--details"} :
                               page.value("arguments").toVariant().toStringList();
            QList<QStringList> expected{prefix+primary+suffix};
            const auto token=QString(32,'b');
            const bool drill=managed && key=="Performance/Performance";
            const bool writers=managed && key=="Storage/Overview";
            const auto start=now-7*86400;
            const auto job=QString(16,'c');
            if (drill) {
                expected.append(prefix+primary+QStringList{"--pid",token}+suffix);
                expected.append(prefix+QStringList{"impact","--since","7d","--details"}+suffix);
                expected.append(prefix+QStringList{"impact","--at",QString::number(now-60),"--details"}+suffix);
                auto cached=expected.last();
                cached[cached.size()-2]="cached";
                expected.append(cached);
            }
            if (writers) {
                auto request=prefix+QStringList{"storage","writers","--since",QString::number(start),
                    "--until",QString::number(now),"--by","chain","--limit","100","--filter-by","job","--filter",job};
                expected.append(request+suffix);
                request<<"--whole-samples";
                expected.append(request+suffix);
                auto cached=suffix;
                cached[cached.size()-2]="cached";
                expected.append(request+cached);
            }
            const auto query=[managed,catalog,page,expected,reads,now,id,drill,token,writers,start,job](const QStringList &args) -> QJsonObject {
                if (managed && args==QStringList{"manage","tools","demo","--json"}) return catalog;
                if (!managed || args!=expected.value(reads->load())) {
                    reads->store(-1);
                    return {{"error","Unexpected request"}};
                }
                const int step=++*reads;
                auto display=page;
                QJsonArray series;
                if (drill) {
                    const auto tool=step<3 ? "impact live" : "impact";
                    const QJsonObject row{{"selector",token},{"cells",QJsonArray{"Compiler","21%"}}};
                    const QJsonObject point{{"time",now-60},{"value",21},{"text","21%"}};
                    const QJsonObject chart{{"title","Fixture history"},{"points",QJsonArray{point}}};
                    display["tool"]=tool;
                    display["activity"]=QJsonObject{{"tool",tool},{"title","Fixture process"},
                        {"columns",QJsonArray{"Tool","CPU"}},{"rows",QJsonArray{row}},{"charts",QJsonArray{chart}}};
                    series.append(QJsonObject{{"sampleEnd",now-60}});
                }
                QJsonObject report{{"tool",display.value("tool")},{"display",display},{"series",series},
                    {"fleet",QJsonObject{{"host","demo"},{"machineID",id},{"permission",page.value("permission")},
                         {"sampledAt",now},{"expiresAt",now+590},{"platform","Linux"},{"source",args.at(args.size()-2)}}}};
                if (writers) {
                    report["from"]=start;
                    report["until"]=now;
                    if (step==1) report["writerFinding"]=QJsonObject{{"title","Build"},{"by","job"},{"key",job}};
                    else {
                        report["tool"]="storage writers";
                        report["wholeSamples"]=args.contains("--whole-samples");
                        report["by"]="chain";
                    }
                }
                return report;
            };
            Dashboard::MachineVisit visit;
            FleetToolsPanel panel(nullptr,"demo",key.section('/',0,0),key.section('/',1),[](bool) {},query);
            QString diagnosticTarget;
            if (key=="Diagnostics/Overview") {
                panel.openDiagnosticTarget=[&](const QString &value){diagnosticTarget=value;};
                panel.diagnosticQuery=[id](const QStringList &args) {
                    if (qEnvironmentVariableIsEmpty("AGENTMETER_TEST_HOME") ||
                        args!=QStringList{"doctor","--json","--machine",id})
                        return QJsonObject{{"error","Unexpected fixture inspection"}};
                    return Engine::query(args);
                };
            }
            bool openedPower=false;
            panel.openPerformance=[&] { openedPower=true; };
            panel.pinDashboard(target,&visit,[] {},waiting);
            panel.resize(825,700);
            panel.show();
            const auto body=panel.findChild<QScrollArea *>("fleetToolBody");
            if (!body || !wait([&] {return body->isVisible() && body->widget();}) ||
                reads->load()!=(managed ? 1 : 0) || body->widget()->property("machineSharedReport").toBool()==managed) {
                qWarning()<<"Machine panel route failed"<<key<<"managed"<<managed<<"reads"<<reads->load();
                return false;
            }
            if (key=="Performance/Performance" && body->widget()->objectName()!="machineActivity") return false;
            if (key=="Performance/Performance" && !managed) {
                panel.focusDiagnosticMetric(1);
                auto *reading=panel.focusWidget();
                if (!reading || !reading->property("performance").toBool() ||
                    reading->property("scope").toString()!="ai" || reading->property("metricIndex").toInt()!=1 ||
                    reads->load()!=0) {
                    qWarning()<<"Diagnostic shortcut expected AI memory at index 1 with no additional reads"
                              <<"scope"<<(reading ? reading->property("scope").toString() : "missing")
                              <<"metric"<<(reading ? reading->property("metricIndex").toInt() : -1)<<"reads"<<reads->load();
                    return false;
                }
            }
            if (runtime) {
                auto *drill=body->widget()->findChild<QPushButton *>("machinePowerDetails");
                if (!drill || !drill->isVisible()) return false;
                drill->click();
                if (!openedPower || reads->load()!=(managed ? 1 : 0)) return false;
            }
            if (waiting) {
                bool found=false;
                for (const auto *label:body->widget()->findChildren<QLabel *>()) {
                    if (!label->property("machineWaiting").toBool()) continue;
                    if (!label->isVisible() || !label->text().contains("2 waiting") ||
                        label->text().contains("insights access")==managed) return false;
                    found=true;
                }
                if (!found) return false;
            }
            if (key=="Storage/Overview" && managed && body->widget()->objectName()!="storageOverview") return false;
            if (key=="Diagnostics/Overview" && !page.value("system").toObject().isEmpty() &&
                body->widget()->objectName()!="machineSystem") return false;
            if (key=="Diagnostics/Overview") {
                if (!wait([&]{return body->widget()->findChild<QPushButton *>("copyCheckSummary")!=nullptr;}))
                    return false;
                auto *updates=body->widget()->findChild<QPushButton *>("openUpdateCenter");
                if (!updates || !updates->isVisible()) return false;
                updates->click();
                if (diagnosticTarget!="updates" || reads->load()!=(managed ? 1 : 0) ||
                    body->widget()->findChild<QPushButton *>("checkUpdate")) return false;
                if (!managed) {
                    auto *cpu=body->widget()->findChild<QPushButton *>("inspect-cpu");
                    if (!cpu || !cpu->isVisible()) return false;
                    cpu->click();
                    if (diagnosticTarget!="cpu" || reads->load()!=0) return false;
                }
            }
            if (key.startsWith("Usage/") && !page.value("usage").toObject().isEmpty() &&
                body->widget()->objectName()!="machineUsage") return false;
            if (!managed && (key=="Performance/Performance" || key=="Diagnostics/Overview" || key=="Activity/Agents") &&
                !preview(panel,waiting ? "machine-waiting":"machine-"+key.section('/',0,0).toLower())) return false;
            if (writers) {
                const auto loaded=[&](int n) {
                    return wait([&] {return reads->load()==n && body->isVisible() && body->widget() &&
                        body->widget()->objectName()=="storageWriterDialog";});
                };
                auto *inspect=body->widget()->findChild<QPushButton *>("storageWriterFinding");
                if (!inspect || !inspect->isVisible()) return false;
                inspect->click();
                if (!loaded(2)) return false;
                panel.findChild<QPushButton *>("machineOptions")->click();
                panel.findChild<QPushButton *>("fleetToolFilters")->click();
                auto *flag=panel.findChild<QCheckBox *>("fleetFilter--whole-samples");
                auto *apply=panel.findChild<QPushButton *>("fleetFiltersUse");
                if (!flag || !flag->isEnabled() || flag->isChecked() || !apply) return false;
                flag->click();
                apply->click();
                if (!loaded(3)) return false;
                auto offline=target;
                offline["state"]="stale";
                offline["controlRoute"]=false;
                offline["readRoute"]=false;
                panel.updateDashboard(offline);
                if (!loaded(4) || panel.findChild<QComboBox *>("fleetToolLimit")->currentData()!=100)
                    return false;
            }
            if (drill) {
                const auto loaded=[&](int n) {
                    return wait([&] {return reads->load()==n && body->isVisible() && body->widget();});
                };
                auto *focus=body->widget()->findChild<QPushButton *>("machineActivityFocus");
                if (!focus || !focus->isEnabled()) return false;
                focus->click();
                if (!loaded(2)) return false;
                auto *tools=panel.findChild<QComboBox *>("fleetToolSelector");
                if (!tools || tools->findData("impact")<0) return false;
                tools->setCurrentIndex(tools->findData("impact"));
                if (!loaded(3)) return false;
                auto *inspect=body->widget()->findChild<QPushButton *>("machineActivityInspect");
                if (!inspect || inspect->isEnabled()) return false;
                QKeyEvent last(QEvent::KeyPress,Qt::Key_End,Qt::NoModifier);
                for (auto *widget : body->widget()->findChildren<QWidget *>())
                    if (widget->accessibleName()=="Fixture history") QApplication::sendEvent(widget,&last);
                if (!inspect->isEnabled()) return false;
                inspect->click();
                if (!loaded(4)) return false;
                panel.findChild<QPushButton *>("machineOptions")->click();
                auto *pause=panel.findChild<QCheckBox *>("machineCachedOnly");
                if (!pause || !pause->isVisible()) return false;
                pause->click();
                if (!loaded(5) || !visit.cachedOnly || visit.active()) return false;
            }
            panel.hide();
        }
    }
    return true;
}
}
