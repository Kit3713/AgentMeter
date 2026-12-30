#pragma once

#include "../Desktop/fleettools.h"
#include "../Desktop/meter.h"
#include "../Desktop/timerpanel.h"
#include <atomic>
#include <memory>

namespace WatchdogPanels {
inline bool fail(int line) {
    qWarning()<<"Timer dashboard assertion at line"<<line;
    return false;
}
template<class Predicate> bool wait(Predicate ready) {
    const QDeadlineTimer limit(5000);
    while (!ready() && !limit.hasExpired()) {
        QCoreApplication::processEvents(QEventLoop::AllEvents,10);
        QThread::msleep(2);
    }
    return ready();
}
inline bool capture(QWidget &view,const QString &name) {
    const auto prefix=qEnvironmentVariable("AGENTMETER_TEST_VIEW");
    if (prefix.isEmpty()) return true;
    QCoreApplication::processEvents();
    return view.grab().save(prefix+"-timers-"+name+".png");
}

inline bool managed(const QJsonObject &heartbeat,const QJsonObject &condition,const QJsonArray &catalog) {
    const QString id(32,'e'), request(32,'b'), timer=heartbeat.value("id").toString();
    QJsonArray actions;
    for (const auto &op : {"timer-set","timer-check-in","timer-cancel","timer-acknowledge"}) {
        actions.append(QJsonObject{{"name",op},{"required","timer-control"},{"eligibleRole",true},{"requiresPreview",true},
                       {"requiresAll",QJsonArray{"timers","timer-control"}}});
    }
    auto invalid=std::make_shared<std::atomic<bool>>(false);
    auto count=std::make_shared<std::atomic<int>>(0);
    const auto query=[=](const QStringList &args)->QJsonObject {
        const auto now=QDateTime::currentSecsSinceEpoch();
        if (args==QStringList{"manage","tools","build-host","--json"}) {
            const QJsonObject item{{"name","timers"},{"area","Activity"},{"page","Agents"},{"title","Timers"},
                 {"arguments",QJsonArray{"timers"}},{"permission","timers"},{"switches",QJsonArray{"--details"}},
                 {"access","authorized"},{"expiresAt",now+300}};
            return {{"host","build-host"},{"machineID",id},{"enrolled",true},{"controlRoute",true},
                    {"actions",actions},{"tools",QJsonArray{item}}};
        }
        const bool detailed=++*count==2;
        QStringList expected{"manage","inspect","build-host","timers"};
        if (detailed) expected<<"--details";
        expected<<"--expected-id"<<id<<"--source"<<"live"<<"--json";
        if (args!=expected) { *invalid=true; return {{"error","Unexpected timer request"}}; }
        QJsonObject meta{{"host","build-host"},{"machineID",id},{"source","live"},{"permission","timers"},
            {"expiresAt",now+300},{"freshUntil",now+120},{"sampledAt",now},{"stale",false}};
        QJsonObject result{{"tool","timers"},{"includesConditions",detailed},{"metrics",catalog},
            {"scopeNote",detailed ? "Includes conditions." : "Countdown and heartbeat timers only."},
            {"rows",QJsonArray{heartbeat}},{"summary",QJsonObject{{"asOf",now},{"active",detailed ? 2:1},
                      {"expired",0},{"nextDeadline",heartbeat.value("deadline")}}}};
        if (detailed) {
            meta["permissions"]=QJsonArray{"timers","insights"};
            result["selections"]=QJsonObject{{"--details",""}};
            result["rows"]=QJsonArray{condition,heartbeat};
        }
        result["fleet"]=meta;
        return result;
    };
    const QJsonObject page{{"tool","agents"},{"permission","insights"},{"arguments",QJsonArray{"agents"}},{"automatic",true}};
    QJsonObject machine{{"host","build-host"},{"machineID",id},{"mode","managed"},{"enrolled",true},{"platform","Linux"},
        {"selectionKey","managed:test"},{"state","fresh"},{"controlRoute",true},{"readRoute",true},
        {"role","operator"},{"connection","ssh"},{"pages",QJsonObject{{"Activity/Agents",page}}}};
    Dashboard::MachineVisit visit;
    bool review=false;
    FleetToolsPanel panel(nullptr,"build-host","Activity","Agents",[&](bool manage){review=manage;},query);
    panel.pinDashboard(machine,&visit,[]{},false,true);
    panel.resize(860,535);
    panel.show();
    const auto table=[&]{return panel.findChild<QTableWidget *>("timerRows");};
    if (!wait([&]{return table() && table()->isVisible() && table()->rowCount()==1;}) || *invalid) return fail(__LINE__);
    auto *check=panel.findChild<QPushButton *>("timer-check-in");
    auto *details=panel.findChild<QPushButton *>("includeConditionTimers");
    if (!check || !check->isEnabled() || !details || *count!=1) return fail(__LINE__);
    check->click();
    const auto action=panel.selectedAction();
    if (!review || action.machineID!=id || action.operation!="timer-check-in" || action.record!=timer ||
        action.timerGeneration!=heartbeat.value("generation").toInteger() || *count!=1) return fail(__LINE__);
    QJsonObject form{{"arguments",QJsonArray{"preview","build-host","timer-check-in"}},
                     {"fields",QJsonArray{QJsonObject{{"label","Active timer ID"}}}}};
    QJsonObject row{{"id","build-host"},{"machineID",id},{"role","operator"},{"actions",QJsonArray{form}}};
    const auto prefilled=action.prefill(row);
    const auto field=prefilled.value("fields").toArray().first().toObject();
    if (prefilled.value("expectedTarget")!=id || field.value("value")!=timer || !field.value("locked").toBool()) return fail(__LINE__);
    row["role"]="observer";
    if (!action.prefill(row).isEmpty()) return fail(__LINE__);
    const QStringList args{"preview","build-host","timer-check-in",timer,"--expected-id",id};
    QJsonObject response{{"host","build-host"},{"target",id},{"request",request},{"operation","timer-check-in"},
        {"required","timer-control"},{"requiresAll",QJsonArray{"timer-control","timers"}},{"value",timer},
        {"timer",QJsonObject{{"id",timer},{"mode","heartbeat"},{"beforeState","active"},{"afterState","active"},
                             {"beforeGeneration",action.timerGeneration}}}};
    if (!FleetToolAction::matchesPreview(response,args,action.timerGeneration) ||
        FleetToolAction::matchesPreview(response,args,action.timerGeneration+1)) return fail(__LINE__);
    response["requiresAll"]=QJsonArray{"timer-control"};
    if (FleetToolAction::matchesPreview(response,args,action.timerGeneration)) return fail(__LINE__);
    details->click();
    auto *confirm=panel.findChild<QMessageBox *>();
    if (!confirm || !confirm->text().contains("timers and insights") || *count!=1) return fail(__LINE__);
    confirm->button(QMessageBox::Yes)->click();
    if (!wait([&]{return table() && table()->isVisible() && table()->rowCount()==2;}) ||
        *invalid || *count!=2 || !capture(panel,"managed")) return fail(__LINE__);
    QJsonObject denied=page;
    denied["access"]="denied";
    machine["pages"]=QJsonObject{{"Activity/Agents",denied}};
    panel.updateDashboard(machine);
    if (table() && table()->isVisible()) return fail(__LINE__);
    return !*invalid;
}

inline bool run() {
    using namespace Dashboard::Watchdogs;
    QTemporaryDir dir;
    if (!dir.isValid() || dir.path()==QDir::homePath()) return fail(__LINE__);
    const auto context=Engine::context(dir.path());
    const auto execute=[context](const QStringList &args) {return Engine::query(QStringList{"timer"}+args,{},context);};
    const auto list=execute({"list"});
    const auto catalog=list.value("metrics").toArray();
    if (catalog.isEmpty() || list.value("source")!="local" || !list.value("rows").toArray().isEmpty()) return fail(__LINE__);
    Editor local(nullptr,catalog,false), remote(nullptr,catalog,true);
    if (remote.findChild<QLineEdit *>("timerName") || local.arguments()!=QStringList{"15m"}) return fail(__LINE__);
    auto *name=local.findChild<QLineEdit *>("timerName");
    auto *mode=local.findChild<QComboBox *>("timerMode");
    if (!mode || !name) return fail(__LINE__);
    name->setText("Private");
    mode->setCurrentIndex(mode->findData("heartbeat"));
    if (local.arguments()!=QStringList{"15m","--heartbeat","--name","Private"}) return fail(__LINE__);
    auto heartbeat=execute(QStringList{"set"}+local.arguments());
    const auto id=heartbeat.value("id").toString();
    if (!validID(id) || heartbeat.value("mode")!="heartbeat" || heartbeat.value("name")!="Private") return fail(__LINE__);
    heartbeat=execute({"check-in",id});
    if (heartbeat.value("generation")!=2) return fail(__LINE__);
    auto *type=remote.findChild<QComboBox *>("timerMode");
    auto *metric=remote.findChild<QComboBox *>("timerMetric");
    auto *provider=remote.findChild<QComboBox *>("timerProvider");
    auto *threshold=remote.findChild<QLineEdit *>("timerThreshold");
    auto *comparison=remote.findChild<QComboBox *>("timerComparison");
    auto *sustained=remote.findChild<QCheckBox *>("timerSustained");
    if (!type || !metric || !provider || !threshold || !comparison || !sustained) return fail(__LINE__);
    type->setCurrentIndex(type->findData("condition"));
    const auto select=[&](const QString &key) {
        for (int i=0;i<metric->count();++i) if (metric->itemData(i).toJsonObject().value("metric")==key) {
            metric->setCurrentIndex(i);
            return true;
        }
        return false;
    };
    if (!select("quota-7d") || !remote.arguments().isEmpty()) return fail(__LINE__);
    auto *providerTitle=remote.findChild<QLabel *>("timerProviderLabel");
    if (!providerTitle || providerTitle->text()!="Default plan") return fail(__LINE__);
    provider->setCurrentIndex(provider->findData("CC"));
    threshold->setText("101");
    if (!remote.arguments().isEmpty()) return fail(__LINE__);
    threshold->setText("80");
    comparison->setCurrentIndex(comparison->findData("--at-least"));
    if (remote.arguments()!=QStringList{"--watch","quota-7d","--at-least","80","--provider","CC"}) return fail(__LINE__);
    if (!select("pace-5h") || provider->findData("LOCAL")>=0) return fail(__LINE__);
    threshold->setText("12");
    if (remote.arguments()!=QStringList{"--watch","pace-5h","--at-least","12","--provider","CC"}) return fail(__LINE__);
    if (!select("inactive") || !remote.arguments().startsWith("15m") || remote.arguments().contains("--at-least"))
        return fail(__LINE__);
    if (!select("tokens-today") || !select("tokens-minute") || providerTitle->text()!="Provider") return fail(__LINE__);
    provider->setCurrentIndex(provider->findData("LOCAL"));
    threshold->setText("20000");
    sustained->setChecked(true);
    if (remote.arguments()!=QStringList{"15m","--watch","tokens-minute","--at-least","20000","--provider","LOCAL"})
        return fail(__LINE__);
    remote.show();
    if (!capture(remote,"editor")) return fail(__LINE__);
    remote.reject();
    const auto condition=execute(QStringList{"set"}+remote.arguments());
    if (condition.value("mode")!="condition" || !validID(condition.value("id").toString())) return fail(__LINE__);
    const auto now=QDateTime::currentSecsSinceEpoch();
    const QJsonObject due{{"id",QString(32,'a')},{"mode","countdown"},{"name","Short task"},{"generation",1},
        {"state","expired"},{"alert",true},{"checkedAt",now-301},{"durationSeconds",300},{"deadline",now-1}};
    if (!notification({heartbeat,condition}).isEmpty() || notification({due,due}).contains("Short task") ||
        !notification({due,due}).contains("One timer")) return fail(__LINE__);
    auto synthetic=execute({"list"});
    synthetic["expired"]=1;
    synthetic["rows"]=QJsonArray{due,condition,heartbeat};
    if (!Summary(synthetic,false,now).due() || Summary(synthetic,true,now).due()) return fail(__LINE__);
    const auto owner=QThread::currentThread();
    auto reads=std::make_shared<std::atomic<int>>(0);
    auto changes=std::make_shared<std::atomic<int>>(0);
    LocalDialog dialog(nullptr,false,[=](const QStringList &args) {
        if (owner==QThread::currentThread()) return QJsonObject{};
        if (args==QStringList{"timer","list"}) { ++*reads; return synthetic; }
        if (args==QStringList{"timer","set","15m"} || args==QStringList{"timer","acknowledge",due.value("id").toString()}) {
            ++*changes;
            return QJsonObject{{"action",args.at(1)}};
        }
        return QJsonObject{{"error","Unexpected timer change"}};
    });
    bool updated=false;
    dialog.updated=[&](const QJsonObject &counts){updated=counts.value("expired")==1;};
    dialog.show();
    if (!wait([&]{return updated;})) return fail(__LINE__);
    auto *rows=dialog.findChild<QTableWidget *>("timerRows");
    auto *ack=dialog.findChild<QPushButton *>("timer-acknowledge");
    auto *notify=dialog.findChild<QCheckBox *>("notifyTimers");
    if (!rows || !ack || !notify || !ack->isVisible() || !ack->isEnabled() || notify->isChecked() ||
        rows->rowCount()!=3 || rows->item(2,0)->text()!="Private" || !capture(dialog,"local")) return fail(__LINE__);
    auto *make=dialog.findChild<QPushButton *>("timer-set");
    if (!make || !make->isEnabled() || *reads!=1) return fail(__LINE__);
    updated=false;
    make->click();
    auto *editor=dialog.findChild<QDialog *>("timerEditor");
    if (!editor || !editor->isVisible()) return fail(__LINE__);
    dialog.reading({{"asOf",now+60}});
    editor->accept();
    if (!wait([&]{return updated;}) || *reads!=2 || *changes!=1) return fail(__LINE__);
    updated=false;
    ack->click();
    auto *confirm=dialog.findChild<QMessageBox *>();
    if (!confirm || !confirm->isVisible()) return fail(__LINE__);
    dialog.reading({{"asOf",now+120}});
    confirm->button(QMessageBox::Yes)->click();
    if (!wait([&]{return updated;}) || *reads!=3 || *changes!=2) return fail(__LINE__);
    rows->setCurrentCell(1,0);
    if (ack->isVisible()) return fail(__LINE__);
    dialog.reject();
    heartbeat.remove("name");
    Panel retained(nullptr,true);
    retained.setAllowed({"timer-check-in"});
    QJsonObject meta{{"expiresAt",now+100},{"sampledAt",now},{"freshUntil",now+90}};
    retained.display({{"fleet",meta},{"rows",QJsonArray{heartbeat}}});
    auto *check=retained.findChild<QPushButton *>("timer-check-in");
    if (!check || !check->isEnabled()) return fail(__LINE__);
    auto *history=retained.findChild<QTableWidget *>("timerRows");
    if (!history || history->isColumnHidden(3)) return fail(__LINE__);
    {
        const QScopedValueRollback<bool> quiet(Dashboard::accessibility.quietLiveUpdates,true);
        retained.display({{"fleet",meta},{"rows",QJsonArray{heartbeat}}});
        if (!history->isColumnHidden(3) || history->item(0,4)->text().isEmpty() || !check->isEnabled())
            return fail(__LINE__);
        retained.setOnline(false);
    }
    if (check->isEnabled() || !history->item(0,2)->text().contains("at capture") ||
        history->item(0,3)->text()!="—") return fail(__LINE__);
    if (!managed(heartbeat,condition,catalog)) return false;
    if (execute({"cancel",id}).value("state")!="canceled") return fail(__LINE__);
    // Use the real isolated bridge to prove an ordinary scan leaves a
    // notification pending, a desktop claim happens exactly once, and
    // claiming never acknowledges the alert on the user's behalf.
    const auto shortTimer=execute({"set","1s","--name","Synthetic deadline"});
    const auto shortID=shortTimer.value("id").toString();
    const auto deadline=shortTimer.value("deadline").toInteger();
    if (!validID(shortID) || !deadline ||
        !wait([&]{return QDateTime::currentSecsSinceEpoch()>=deadline;})) return fail(__LINE__);
    auto reader=Reader::usageFixture();
    const auto scan=[&](bool notify){return reader.scan(dir.path(),{},false,false,false,true,notify);};
    const auto first=scan(false);
    if (!first.timerEvents.isEmpty() || first.timers.value("expired")!=1) return fail(__LINE__);
    const auto claimed=scan(true);
    if (claimed.timerEvents.size()!=1 || claimed.timerEvents.first().toObject().value("id")!=shortID ||
        claimed.timerEvents.first().toObject().contains("name") || notification(claimed.timerEvents).isEmpty())
        return fail(__LINE__);
    const auto again=scan(true);
    if (!again.timerEvents.isEmpty() || again.timers.value("expired")!=1 ||
        execute({"acknowledge",shortID}).value("state")!="acknowledged") return fail(__LINE__);
    return true;
}
} // namespace WatchdogPanels
