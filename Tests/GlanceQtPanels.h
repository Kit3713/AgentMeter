#pragma once

#include "../Desktop/glanceoptions.h"
#include "../Desktop/glancelayouts.h"
#include <atomic>

namespace GlanceQtPanels {
namespace G=Dashboard::Glance;

// Fixtures bypass the engine and the notification daemon entirely. In
// particular a slow Fleet response must never appear on a different target.
inline QJsonObject saved(const G::Selection &target,qint64 now) {
    QJsonArray quotas,metrics;
    const QStringList labels{"Codex","Claude","AG Gemini","AG Claude/GPT"};
    for (int i=0;i<4;++i) {
        const double left[]={68.2,17.5,42,78};
        QJsonObject plan{{"label",labels.at(i)},{"minutes",i%2 ? 10080 : 300},{"provider",i},
                         {"leftPct",left[i]},{"reset",now+(i%2 ? 175000:9600)}};
        if (i<2) {
            plan["forecast"]=i==0 ? "Likely to reset first" : "≈2h 10m left";
            plan["forecastUntil"]=i==0 ? now+120 : now+90;
        }
        quotas.append(plan);
    }
    metrics.append(QJsonObject{{"id","agents.waiting"},{"label","Waiting"},{"value",1},{"text","1"}});
    metrics.append(QJsonObject{{"id","agents.busy"},{"label","Busy"},{"value",3},{"text","3"}});
    metrics.append(QJsonObject{{"id","ai.cpu"},{"label","AI CPU"},{"value",23.1},{"text","23.1%"}});
    metrics.append(QJsonObject{{"id","ai.writes"},{"label","AI writes"},{"text","26 MB/s"}});
    return {{"schema",1},{"scope",target.scope},{"host",target.host},{"source","cached"},{"preset",target.preset},
            {"state","fresh"},{"observedAt",now-12},{"validUntil",now+120},{"waiting",1},
            {"title","1 waiting"},{"compact","1 waiting · 3 busy"},{"metrics",metrics},{"quotas",quotas}};
}

inline bool run() {
    const auto fail=[](int line){qWarning()<<"Glance assertion"<<line;return false;};
    const auto time=G::now();
    G::Settings s;
    if (s.notify || s.repeat || s.copies || s.marks.percent || s.scope!="local") return fail(__LINE__);
    auto local=G::Selection::forView(s,{},false,false);
    if (local.arguments()!=QStringList{"glance","--preset","attention","--json"}) return fail(__LINE__);
    s.chooseScope("dashboard");
    const auto id=QString(32,'a');
    const QJsonObject headless{{"host","test-builder"},{"machineID",id},{"selectionKey","managed:"+id}};
    auto remote=G::Selection::forView(s,headless,false,false);
    const auto fleet=G::Selection::forView(s,headless,false,true);
    if (!remote.valid || remote.arguments().last()!="id:"+id || remote.title().contains(id) ||
        fleet.arguments().last()!="--fleet" || fleet.host!="@fleet") return fail(__LINE__);
    auto shared=headless;
    shared["machineID"]=QJsonValue::Null;
    shared["selectionKey"]="legacy:test-builder";
    if (G::Selection::forView(s,shared,false,false).arguments().last()!="test-builder") return fail(__LINE__);
    shared["host"]="../../test";
    if (!G::Selection::forView(s,shared,false,false).arguments().isEmpty() ||
        !G::Selection::forView(s,headless,true,false).arguments().isEmpty() ||
        !G::Selection::forView(s,{},true,false).arguments().isEmpty()) return fail(__LINE__);
    const auto current=G::Report::parse(remote,saved(remote,time),time);
    if (!current.waitingComplete || current.metrics.size()!=4 || current.quotas.size()!=4 || current.tightest(-1,time).provider!=1 ||
        current.tightest(0,time).left!=68.2 || current.current(time+90) || !current.current(time+89) ||
        current.tightest(0,time).forecast!="Likely to reset first" || !current.tightest(2,time).forecast.isEmpty() ||
        current.tightest(-1,time+120).left!=-2 || current.evidence(time).contains(id)) return fail(__LINE__);
    auto pastForecast=saved(remote,time);
    auto rows=pastForecast["quotas"].toArray();
    auto older=rows.first().toObject();
    older["forecastUntil"]=time;
    pastForecast["quotas"]=QJsonArray{older};
    if (!G::Report::parse(remote,pastForecast,time).tightest(0,time).forecast.isEmpty()) return fail(__LINE__);
    for (const auto &state:{"stale","unavailable","denied","other"}) {
        auto raw=saved(remote,time);
        raw["state"]=state;
        const auto retired=G::Report::parse(remote,raw,time);
        if (retired.current(time) || !retired.metrics.isEmpty() || !retired.quotas.isEmpty() ||
            retired.waiting!=-1 || retired.headline(time).contains("3 busy")) return fail(__LINE__);
    }
    auto unknown=saved(remote,time);
    unknown["state"]="partial";
    unknown["quotas"]=QJsonArray{QJsonObject{{"provider",0},{"minutes",300},{"leftPct",QJsonValue::Null}},
                                     QJsonObject{{"provider",1},{"minutes",10080},{"leftPct",42},{"reset",time}},
                                     QJsonObject{{"provider",2},{"minutes",300},{"leftPct",0},{"reset",time+10}}};
    if (G::Report::parse(remote,unknown,time).waitingComplete) return fail(__LINE__);
    unknown["waitingComplete"]=true;
    const auto partial=G::Report::parse(remote,unknown,time);
    if (!partial.waitingComplete || !partial.current(time) || partial.quotas.size()!=1 || partial.tightest(0,time).left!=-1 ||
        partial.tightest(2,time).left!=0 || partial.current(time+10) ||
        G::Report::parse(fleet,unknown,time).current(time)) return fail(__LINE__);
    s.chooseView("custom");
    if (s.scope!="local") return fail(__LINE__);
    s.chooseScope("dashboard");
    if (s.legacy()) return fail(__LINE__);
    s.chooseView("fleet");
    if (s.scope!="fleet") return fail(__LINE__);
    s.chooseScope("dashboard");
    QTemporaryDir directory;
    if (!directory.isValid()) return fail(__LINE__);
    const QJsonObject profile{{"home",directory.path()},{"accounts",QJsonArray{}},
                              {"storage",directory.filePath("data")},{"quotaStorage",directory.filePath("qt")}};
    for (const auto &target:{local,remote,fleet}) {
        const auto raw=Engine::query(target.arguments(),{},profile);
        if (raw["schema"]!=1 || raw["scope"]!=target.scope || raw["preset"]!=target.preset ||
            raw["state"]!=(target.scope=="machine" ? "denied" : "unavailable") ||
            G::Report::parse(target,raw,time).state!=raw["state"].toString()) return fail(__LINE__);
    }
    QSettings prefs(directory.filePath("settings.ini"),QSettings::IniFormat);
    prefs.setValue("widget0",17);
    prefs.setValue("ringOnly",true);
    if (!G::Settings::read(prefs).legacy() || G::Settings::read(prefs).marks.view!=G::Style::Gauge) return fail(__LINE__);
    s.marks={1,0,1,true};
    s.badge=6;
    s.save(prefs);
    const auto restored=G::Settings::read(prefs);
    if (restored.badge!=6 || !restored.marks.percent || restored.marks.palette!=1 ||
        restored.scope!="dashboard" || prefs.value("widget0").toInt()!=17) return fail(__LINE__);
    G::Layouts layouts;
    G::Layout item;
    item.name="Primary";
    item.display=s;
    item.display.notify=true;
    item.display.repeat=true;
    if (item.pin(G::Selection::forView(s,shared,false,false)) || !item.pin(remote) ||
        !layouts.put(item) || layouts.active.isEmpty() || layouts.put(item)) return fail(__LINE__);
    const auto fixed=layouts.active;
    item.display.badge=2;
    if (!layouts.put(item,true) || layouts.active!=fixed || !item.pin(fleet)) return fail(__LINE__);
    for (int i=1;i<G::Layouts::limit;++i) {
        item.name="Test "+QString::number(i);
        if (!layouts.put(item)) return fail(__LINE__);
    }
    item.name="Extra";
    if (layouts.put(item)) return fail(__LINE__);
    layouts.save(prefs);
    auto decoded=G::Layouts::read(prefs);
    if (decoded.entries.size()!=8 || decoded.active!=layouts.active || decoded.position(fixed)!=0)
        return fail(__LINE__);
    const auto pinned=decoded.entries.first().applyTo({});
    const auto pinnedSelection=G::Selection::forView(pinned,{},false,true);
    if (pinned.scope!="pinned" || pinned.pin!=id || pinned.notify || pinned.repeat || pinned.badge!=2 ||
        pinnedSelection.arguments().last()!="id:"+id || !pinnedSelection.host.isEmpty() ||
        decoded.entries.at(1).display.scope!="fleet" || decoded.entries.at(1).fields!=item.fields) return fail(__LINE__);
    auto renamed=saved(remote,time);
    renamed["host"]="renamed-test";
    const auto resolved=G::Report::parse(pinnedSelection,renamed,time);
    if (!resolved.current(time) || resolved.target.title()!="renamed-test") return fail(__LINE__);
    renamed["host"]=id;
    if (G::Report::parse(pinnedSelection,renamed,time).current(time)) return fail(__LINE__);
    auto bad=decoded.entries.first().encode();
    bad["pin"]="";
    if (G::Layout::decode(bad).valid()) return fail(__LINE__);
    const auto savedJSON=prefs.value("glanceLayoutsV1").toByteArray();
    if (savedJSON.contains("test-builder") || savedJSON.contains("notify") || savedJSON.contains("recording"))
        return fail(__LINE__);
    G::LayoutEditor hidden(decoded,true);
    auto *savedPicker=hidden.findChild<QComboBox *>("savedGlanceLayouts");
    if (!savedPicker || savedPicker->itemText(1).contains("Primary")) return fail(__LINE__);
    decoded.erase();
    if (decoded.entries.size()!=7 || !decoded.active.isEmpty()) return fail(__LINE__);
    G::Routine routine;
    auto routineOptions=s;
    routineOptions.quiet=true;
    routineOptions.hideActive=true;
    auto sample=[&](int seconds,int busy,bool active=false,bool presenting=false,int waiting=0) {
        auto raw=saved(remote,time+seconds);
        raw["busy"]=busy;raw["waiting"]=waiting;raw["waitingComplete"]=true;
        raw["activityAt"]=time+seconds;
        auto result=G::Report::parse(remote,raw,time+seconds);
        return routine.observe(routineOptions,result,time+seconds,active,presenting);
    };
    for (int at:{0,30,60}) if (sample(at,1)!=G::Routine::NoNotice) return fail(__LINE__);
    if (sample(70,0) || sample(70,0) || sample(80,0) || sample(85,0)!=G::Routine::Quiet ||
        sample(110,0)) return fail(__LINE__);
    if (sample(130,1) || sample(190,1) || sample(200,0,true) || sample(230,0) || sample(260,0))
        return fail(__LINE__);
    routineOptions.notify=true;
    routineOptions.snoozeUntil=time+400;
    if (sample(320,0) || sample(365,0,false,false,1) || sample(420,0,false,false,1) ||
        sample(450,0) || sample(480,0,false,true,1) || sample(510,0,false,false,1) ||
        sample(540,0) || sample(570,0,false,false,1)!=G::Routine::Waiting) return fail(__LINE__);
    const auto preserving=decoded.entries.first().applyTo(routineOptions);
    if (!preserving.notify || !preserving.quiet || !preserving.hideActive || preserving.snoozeUntil!=time+400)
        return fail(__LINE__);
    Dashboard::Watchdogs::WaitingReminder notice;
    if (!notice.update(1,time,false).isEmpty() || !notice.update(0,time+1,true).isEmpty() ||
        notice.update(1,time+2,true).isEmpty() || !notice.update(0,time+3,true).isEmpty() ||
        !notice.update(1,time+4,true).isEmpty() || !notice.update(-1,time+5,true).isEmpty() ||
        !notice.update(1,time+6,true).isEmpty()) return fail(__LINE__);
    Dashboard::Watchdogs::WaitingReminder unresolved;
    if (!unresolved.update(0,time,true).isEmpty() || unresolved.update(1,time+1,true).isEmpty()) return fail(__LINE__);
    for (int i=1;i<=60;++i)
        if (unresolved.update(1,time+1+30*i,true).isEmpty()!=(i<60)) return fail(__LINE__);
    if (!unresolved.update(1,time+3800,true).isEmpty()) return fail(__LINE__);
    for (int provider=0;provider<5;++provider) {
        for (int color=0;color<6;++color) {
            G::Style style{color};
            const auto full=G::mark(provider,100,64,style);
            const auto empty=G::mark(provider,0,64,style);
            if (full.isNull() || empty.isNull() || full==empty ||
                G::mark(provider,-2,64,style)==G::mark(provider,-1,64,style)) return fail(__LINE__);
        }
        if (G::trayLogo(provider,64,s.marks).pixmap(32,32).isNull()) return fail(__LINE__);
    }
    const auto draw=[](double pct,int kind,bool rtl=false) {
        QImage output(500,10,QImage::Format_ARGB32);
        output.fill(Qt::transparent);
        QPainter painter(&output);
        G::bar(painter,output.rect(),kind,pct,rtl);
        painter.end();
        return output;
    };
    const auto empty=draw(0,2),low=draw(10,2),reverse=draw(10,3,true);
    if (low.pixel(25,5)==empty.pixel(25,5) || low.pixel(56,5)!=empty.pixel(56,5) ||
        low.pixel(6,5)==low.pixel(44,5) || low.pixel(44,5)!=reverse.pixel(455,5) ||
        empty.pixel(25,5)!=empty.pixel(92,5) || draw(10,0)==draw(10,1) ||
        G::stops(0,0).size()!=5 || G::stops(2,0)!=G::stops(3,0)) return fail(__LINE__);
    std::atomic<int> queries{0};
    G::Reader reader;
    reader.query=[&,local,remote](const QStringList &args) {
        ++queries;
        return saved(args.contains("--machine") ? remote : local,time);
    };
    bool showedLocal=false;
    reader.changed=[&](const G::Report &report) {
        if (report.current(time) && report.target.host=="@local") showedLocal=true;
    };
    reader.select(local,false);
    reader.refresh();
    reader.select(local,true);
    reader.select(remote,true);
    for (int i=0;i<10;++i) reader.select(remote,true);
    QDeadlineTimer deadline(5000);
    while (!reader.report.current(time) && !deadline.hasExpired()) {
        QCoreApplication::processEvents(QEventLoop::AllEvents,10);
        QThread::msleep(2);
    }
    const bool correct=!showedLocal && queries==2 && reader.report.current(time) && reader.report.target==remote;
    reader.stop();
    if (!correct || !reader.report.quotas.isEmpty()) return fail(__LINE__);

    G::Panel widget;
    widget.setAttribute(Qt::WA_DontShowOnScreen);
    widget.setContentsMargins(12,10,12,10);
    auto *readout=widget.findChild<QWidget *>("glanceReadout");
    auto *source=widget.findChild<QComboBox *>("glanceScope");
    if (!readout || !source || source->accessibleName().isEmpty()) return fail(__LINE__);
    const auto prefix=qEnvironmentVariable("AGENTMETER_TEST_VIEW");
    const auto snapshot=[&](const QString &name,const G::Report &report) {
        widget.set(report,s);
        widget.show();
        widget.adjustSize();
        QCoreApplication::processEvents();
        return prefix.isEmpty() || widget.grab().save(prefix+"-glance-"+name+".png");
    };
    if (!snapshot("selected",current) || !readout->accessibleName().contains("test-builder") ||
        !readout->accessibleDescription().contains("3 busy") || readout->accessibleName().contains(id)) return fail(__LINE__);
    s.chooseView("quota");
    auto quota=G::Selection::forView(s,headless,false,false);
    auto plans=G::Report::parse(quota,saved(quota,time),time);
    if (!snapshot("quota",plans) || !readout->accessibleDescription().contains("AG Claude/GPT")) return fail(__LINE__);
    plans.quotas.append(plans.quotas);
    widget.set(plans,s);
    auto *next=widget.findChild<QPushButton *>();
    if (!next || next->isHidden()) return fail(__LINE__);
    next->click();
    if (!next->text().contains("2 of 2")) return fail(__LINE__);
    plans.until=time-10;
    if (!snapshot("stale",plans) || readout->accessibleDescription().contains("AG Gemini") ||
        readout->toolTip().contains("AG Gemini") || !next->isHidden()) return fail(__LINE__);
    G::Menu menu;
    menu.set(s,plans);
    if (!menu.status->text().contains("test-builder") || !menu.status->text().contains("Stale")) return fail(__LINE__);
    G::Options options(s);
    if (options.value().scope!=s.scope || !options.value().marks.percent) return fail(__LINE__);
    if (!prefix.isEmpty()) {
        options.setAttribute(Qt::WA_DontShowOnScreen);
        options.show();
        options.adjustSize();
        options.resize(535,options.layout()->totalHeightForWidth(535));
        QCoreApplication::processEvents();
        if (!options.grab().save(prefix+"-glance-options.png")) return fail(__LINE__);
        G::LayoutEditor editor(layouts,false);
        editor.setAttribute(Qt::WA_DontShowOnScreen);
        editor.show();
        editor.adjustSize();
        QCoreApplication::processEvents();
        if (!editor.grab().save(prefix+"-glance-layouts.png")) return fail(__LINE__);
    }
    return true;
}
} // namespace GlanceQtPanels
