#pragma once
#include "../Desktop/fleettools.h"
#include <atomic>

namespace MachineReportPanels {

// Verify the actual Swift projection and every Qt tab with isolated input.
// The managed path uses the controller's catalog and an in-memory reporter.
template<class Wait,class Preview> bool run(Wait wait, Preview preview) {
    if (qEnvironmentVariableIsEmpty("AGENTMETER_TEST_HOME")) return false;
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
    if (pages.size()!=14) return false;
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
    for (const auto &key : pages.keys()) {
        const auto original=pages.value(key).toObject();
        if (original.value("automatic").toBool()) return false;
        for (bool managed : {false,true}) {
            auto target=demo;
            auto page=original;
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
            const auto reads=std::make_shared<std::atomic<int>>(0);
            const auto prefix=QStringList{"manage","inspect","demo"};
            const auto suffix=QStringList{"--expected-id",id,"--source","live","--json"};
            const auto primary=page.value("arguments").toVariant().toStringList();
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
            panel.pinDashboard(target,&visit,[] {});
            panel.resize(825,700);
            panel.show();
            const auto body=panel.findChild<QScrollArea *>("fleetToolBody");
            if (!body || !wait([&] {return body->isVisible() && body->widget();}) ||
                reads->load()!=(managed ? 1 : 0) || body->widget()->property("machineSharedReport").toBool()==managed) {
                qWarning()<<"Machine panel route failed"<<key<<"managed"<<managed<<"reads"<<reads->load();
                return false;
            }
            if (key=="Performance/Performance" && body->widget()->objectName()!="machineActivity") return false;
            if (key=="Storage/Overview" && managed && body->widget()->objectName()!="storageOverview") return false;
            if (key=="Diagnostics/Overview" && !page.value("system").toObject().isEmpty() &&
                body->widget()->objectName()!="machineSystem") return false;
            if (key.startsWith("Usage/") && !page.value("usage").toObject().isEmpty() &&
                body->widget()->objectName()!="machineUsage") return false;
            if (!managed && (key=="Performance/Performance" || key=="Diagnostics/Overview" || key=="Activity/Agents") &&
                !preview(panel,"machine-"+key.section('/',0,0).toLower())) return false;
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
