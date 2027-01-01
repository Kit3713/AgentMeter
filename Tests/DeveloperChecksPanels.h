#pragma once

#include "../Desktop/developerchecks.h"
#include "PrivacyReportPanels.h"
#include <atomic>
#include <memory>

// All checks, version lookups and update results here are synthetic.
// No test opens an installer, probes the host or contacts a vendor.
namespace DeveloperChecksPanels {
inline bool failure(int line,const QString &stage,const QString &detail={}) {
    return DiagnosticTest::failure("DeveloperChecksPanels.h",line,stage,detail);
}
inline bool bridge(QJsonObject context,const QString &folder) {
    if (context.value("home")!=folder || folder.isEmpty() || folder==QDir::homePath())
        return failure(__LINE__,"isolated-profile");
    context["fleetFolder"]=folder;
    const auto lookup=[context](const QString &name) {
        return Engine::query({"doctor","--json","--machine",name},{},context);
    };
    const auto shared=lookup("test-node");
    const auto display=shared.value("display").toObject();
    if (shared.value("source")!="shared" || shared.value("host")!="test-node" || shared.contains("update") ||
        shared.contains("expiresAt") || display.value("notes").toArray().isEmpty() ||
        display.value("rows").toArray().isEmpty()) return failure(__LINE__,"shared-overview");
    for (const QJsonValue raw : display.value("rows").toArray())
        if (raw["section"]=="AI tools") return failure(__LINE__,"shared-inventory");
    if (shared.value("privacy").isObject()) {
        if (shared.value("privacy")["detailed"].toBool()) return failure(__LINE__,"shared-privacy-overview");
        const auto privacy=Engine::query({"doctor","--privacy","--json","--machine","test-node"},{},context);
        if (privacy.value("host")!="test-node" || privacy.value("source")!="shared" ||
            !privacy.value("privacy")["detailed"].toBool() || privacy.value("privacy")["support"].toString().isEmpty() ||
            privacy.contains("update") || privacy.contains("expiresAt")) return failure(__LINE__,"shared-privacy-detail");
        const auto id=QUuid::createUuid().toString(QUuid::WithoutBraces);
        const auto watched=Engine::query({"doctor","--privacy","--monitor",id,"--json","--machine","test-node"},{},context);
        const auto released=Engine::query({"privacy","--forget",id,"--json"},{},context);
        const auto monitor=watched.value("privacy")["monitor"].toObject();
        if (watched.value("source")!="shared" || watched.value("host")!="test-node" ||
            monitor.value("intervalSeconds")!=30 || monitor.value("summary").toString().isEmpty() ||
            !monitor.value("rows").toArray().isEmpty() || !released.value("ok").toBool())
            return failure(__LINE__,"shared-privacy-watch");
    }
    const auto absent=lookup("absent-host");
    if (!absent.contains("error") || absent.contains("display")) return failure(__LINE__,"unavailable-host");
    return true;
}

inline const QString downloadID="5D1677EE-A8F3-4287-B8EB-B676134CA609";
inline QJsonObject example(const QJsonObject &machine={}) {
    const auto now=QDateTime::currentSecsSinceEpoch();
    const bool local=machine.isEmpty();
    const auto host=machine.value("host").toString("This computer");
    const QJsonArray rows{
        QJsonObject{{"section","System"},{"title","Free space"},{"value","16 GB"},{"state","warning"},{"target","storage"},
                    {"id","capacity"},{"note","Below 10% of 512 GB"},{"next","Check build folders and caches."}},
        QJsonObject{{"section","System"},{"title","Available memory"},{"value","21 GB"},{"state","ok"},
                    {"id","memory"},{"note","32 GB installed"},{"target","performance"}},
        QJsonObject{{"section","Drivers"},{"title","Graphics driver"},{"value","Unverified"},{"state","unknown"},
                    {"id","gpu"},{"note","No driver information was included."}},
        QJsonObject{{"section","Collector"},{"title","Resource sample"},{"value","10 s old"},{"state","info"},
                    {"id","sample"},{"note","At the time of this check."}}};
    const QJsonObject health{{"title","Low disk space"},{"detail","Review free space before the next build."},
        {"state","warning"},{"warnings",1},{"unknown",1},{"checks",4}};
    const QJsonObject display{{"title","Developer checks"},{"health",health},
        {"source",host+" · "+machine.value("platform").toString("Linux")+" · "+Dashboard::Diagnostics::time(now)},{"rows",rows},
        {"notes",QJsonArray{"A missing version means the installation could not be verified."}}};
    QJsonObject payload=QJsonDocument::fromJson(R"data({
      "updateCenter":{"title":"Update Center","summary":"4 updates available · 4 AI tools detected",
        "checkHint":"Check public versions on GitHub and the approved publisher channels.",
        "support":"Synthetic health summary","canCheck":true,"canInspect":true,"available":4,"attention":1,
        "items":[
          {"id":"agentmeter","name":"AgentMeter","kind":"app","detected":true,"state":"available",
           "status":"Update available","installed":"0.9.1","latest":"0.9.2","canCheck":true,"canDefer":true,
           "detail":"A new release is available.","guideURL":"https://github.com/Kit3713/AgentMeter/releases/latest","guideLabel":"Release notes"},
          {"id":"codex","name":"Codex CLI","kind":"tool","detected":true,"state":"available",
           "status":"Update available","installed":"1.1.0","latest":"1.2.0","canCheck":true,"canDefer":true,
           "detail":"Review the update instructions for your installation.","updateReason":"Follow your CLI installation channel.",
           "checkHint":"Check the Codex CLI channel on GitHub.",
           "guideURL":"https://developers.openai.com/codex/cli/","guideLabel":"Official guide"},
          {"id":"claude","name":"Claude Code","kind":"tool","detected":true,"state":"available",
           "status":"Update available","installed":"3.1.0","latest":"3.2.0","canCheck":true,
           "canStart":true,"startHint":"Review the updater and the installed version before starting."},
          {"id":"ollama","name":"Ollama","kind":"tool","detected":true,"state":"failed",
           "status":"Check failed","installed":"0.15.1","detail":"The publisher did not respond.","canCheck":true},
          {"id":"codex-desktop","name":"Codex Desktop","kind":"tool","detected":true,"state":"available",
           "status":"Update available","installed":"2.0","latest":"2.1","canCheck":false,
           "updateReason":"Use the desktop installer.","guideLabel":"Get installer…",
           "guideURL":"https://developers.openai.com/codex/app/"},
          {"id":"gemini","name":"Gemini CLI","kind":"tool","detected":false,"state":"unknown",
           "status":"Unverified","detail":"No supported metadata."}]},
      "privacy":{"summary":"Review access for 3 AI tools","detailed":false,"canInspect":true},
      "update":{"title":"Review AgentMeter update","detail":"Download and verify the selected file.",
        "version":"0.9.2","asset":"AgentMeter-0.9.2.AppImage","action":"Download AppImage"}})data").object();
    auto offer=payload["update"].toObject();
    offer["sha256"]=QString(64,'a');
    payload["update"]=offer;
    payload["display"]=display;
    payload["host"]=host;
    payload["asOf"]=now;
    payload["source"]=local ? "local":"shared";
    if (!local && machine.value("machineID").isString()) {
        payload["machineID"]=machine.value("machineID");
        payload["source"]="cached";
        payload["expiresAt"]=now+300;
        payload["freshUntil"]=now+90;
    }
    auto center=payload["updateCenter"].toObject();
    auto items=center["items"].toArray();
    auto claude=items[2].toObject();
    claude["startLabel"]=local ? "Update…" : "Push update…";
    items[2]=claude;
    if (!local) {
        auto desktop=items[4].toObject();
        desktop["guideLabel"]="Publisher guide";
        desktop["updateReason"]="This computer needs an administrator grant for remote updates.";
        items[4]=desktop;
    }
    center["items"]=items;
    center["checkedAt"]=now-3600;
    auto record=offer;
    record["id"]=downloadID;
    record["title"]="Saved download";
    record["at"]=now-7200;
    record["canResume"]=true;
    record["canDiscard"]=true;
    center["history"]=QJsonArray{record};
    const auto event=[now](const QString &state,const QString &id,qint64 age=60) {
        return QJsonObject{{"schema",1},{"host","This computer"},{"tool","claude"},{"installed","3.0.1"},
            {"method","claude-update"},{"id",id},{"at",now-age},{"state",state},
            {"title","Claude Code · "+state},{"detail","Recheck the version on this computer."}};
    };
    center["toolHistory"]=QJsonArray{event("blocked",QString(32,'a'),200),event("preview",QString(32,'b')),
        event("uncertain",QString(32,'c')),event("started",QString(32,'d'),100),
        event("started","invalid"),event("started",QString(32,'d'),100),event("started",QString(32,'e'),604801)};
    payload["updateCenter"]=center;
    return payload;
}
inline QJsonObject privacyFixture() {
    return QJsonDocument::fromJson(R"fixture({
        "summary":"3 detected tools · Review Claude Code settings","support":"Synthetic permission summary",
        "observerCoverage":{"rows":[
            {"title":"Process sampling","value":"Partial snapshot · 18 s old","note":"Short runs can be missed.",
             "state":"review","control":"files","action":"Open Settings"},
            {"title":"Network sampling","value":"Unavailable","note":"No reading from this host."},
            {"sensor":"missing-display-text"}]},
        "detailed":true,"canInspect":true,"platform":"Linux","apps":[
            {"id":"claude","name":"Claude Code","version":"3.1.0","state":"review","status":"Review settings",
             "summary":"Saved preferences for this user","sections":[
                {"id":"settings","title":"Saved settings","rows":[
                    {"title":"File edits","value":"Ask first","state":"ask"},
                    {"title":"Commands","value":"Review allowed commands","state":"review",
                     "note":"Project settings can change how a tool behaves."}]},
                {"id":"activity","title":"Observed activity","rows":[
                    {"title":"Linked processes","value":"2 observed","state":"info"}]},
                {"id":"permissions","title":"System permissions","note":"Review the terminal or editor that runs this tool.",
                 "rows":[{"title":"Files","value":"Review on this computer","state":"unknown"}]}]},
            {"id":"codex","name":"Codex CLI","state":"info","status":"Observed"},
            {"id":"ollama","name":"Ollama","state":"unknown","status":"Unverified"}]})fixture").object();
}
inline Dashboard::DeveloperChecksPanel::Query windowQuery(const QJsonObject &machine) {
    return [machine](const QStringList &args){
        if (args.value(0)=="privacy" && args.value(1)=="--forget") return QJsonObject{{"ok",true}};
        if (args.value(0)!="doctor") return QJsonObject{{"error","Unexpected fixture request"}};
        auto result=example(machine);
        if (args.contains("--privacy")) {
            auto data=privacyFixture();
            data["platform"]=machine.value("platform").toString("Linux");
            if (result.value("source")=="shared") {
                // A shared report can include process totals, never private preferences.
                data=QJsonDocument::fromJson(R"shared({
                  "summary":"1 AI tool observed","note":"Saved permissions require Insights and AI privacy access.",
                  "detailed":true,"canInspect":false,"support":"Synthetic activity summary",
                  "observerCoverage":{"rows":[{"title":"Process tree","value":"Unknown"},
                     {"title":"TCP connections","value":"Unknown"},{"title":"Saved configuration","value":"Unknown"}]},
                  "apps":[{"id":"ollama","name":"Ollama","state":"info","status":"Observed",
                    "summary":"Runtime service observed","sections":[
                      {"id":"activity","title":"Observed activity","rows":[
                        {"title":"Linked processes","value":"2 observed","state":"info"},
                        {"title":"TCP connections","value":"Unknown","state":"unknown"}]}
                    ]}]
                })shared").object();
                result["fresh"]=machine.value("fresh");
                if (args.contains("--monitor")) data["monitor"]=QJsonObject{
                    {"title","Changes since watch started"},{"summary","No comparable readings"},
                    {"note","Shared summaries omit detailed privacy checks."}};
            } else if (!machine.isEmpty()) {
                result["privacyPermissions"]=QJsonArray{"insights","ai-privacy"};
            }
            result["privacy"]=data;
        }
        if (result.value("source")=="shared") {
            auto center=result.value("updateCenter").toObject();
            center["items"]=QJsonArray{center.value("items").toArray().first()};
            center["history"]=QJsonArray{};
            center["summary"]="Shared observations only";
            center["note"]="Tool details require Insights access.";
            result["updateCenter"]=center;
            result.remove("update");
        }
        return result;
    };
}

inline bool run() {
    if (!PrivacyReportPanels::run()) return false;
    using Panel=Dashboard::DeveloperChecksPanel;
    const auto wait=[](auto ready) {
        const QDeadlineTimer deadline(5000);
        while (!ready() && !deadline.hasExpired()) {
            QCoreApplication::processEvents(QEventLoop::AllEvents,10);
            QThread::msleep(2);
        }
        return ready();
    };
    const auto prefix=qEnvironmentVariable("AGENTMETER_TEST_VIEW");
    for (auto url : {"file:///tmp/fixture","https://example.invalid/","http://developers.openai.com/codex/cli/",
                     "https://developers.openai.com/codex/app/","https://fixture@developers.openai.com/codex/cli/"})
        if (Dashboard::Diagnostics::Actions::guide({{"id","codex"},{"guideURL",url}})) return failure(__LINE__,"guide-url");
    const QString pin(64,'a'), id(32,'b');
    const auto owner=QThread::currentThread();
    for (const QString &test : QStringList{"local","managed","legacy","replaced","expired","stale"}) {
        const bool local=test=="local", legacy=test=="legacy";
        QJsonObject machine;
        if (!local) machine={{"host","build-server"},{"label","Build server"}};
        if (!local && !legacy) machine["machineID"]=id;
        struct Log {
            QMutex lock;
            QList<QStringList> calls;
            bool invalid=false;
            QString mutation;
            qint64 deadline=0;
            qint64 retry=0;
            void alter(const QString &value) { QMutexLocker guard(&lock); mutation=value; }
            QStringList last() { QMutexLocker guard(&lock); return calls.isEmpty()?QStringList{}:calls.last(); }
            bool correct() { QMutexLocker guard(&lock); return !invalid; }
            int count() { QMutexLocker guard(&lock); return int(calls.size()); }
            int launches() {
                QMutexLocker guard(&lock);
                return int(std::count_if(calls.cbegin(),calls.cend(),[](const auto &args) {
                    return args.contains("--start") && args.contains("--apply");
                }));
            }
        };
        const auto log=std::make_shared<Log>();
        auto *panel=new Panel(nullptr,machine,[=](const QStringList &args)->QJsonObject {
            QMutexLocker guard(&log->lock);
            log->calls.append(args);
            if (args.value(0)=="privacy") {
                if (args.size()!=4 || args[1]!="--forget" || QUuid(args[2]).isNull() || args[3]!="--json")
                    log->invalid=true;
                return {};
            }
            if (QThread::currentThread()==owner) log->invalid=true;
            auto response=example(machine);
            if (args.first()=="update" && args.value(1)=="--start") {
                const bool apply=args.contains("--apply");
                const QString review(32,'e');
                auto expected=QStringList{"update","--start","claude","--json"};
                if (!local) expected<<"--machine"<<id;
                if (apply) expected<<"--review"<<review<<"--apply";
                if (args!=expected) log->invalid=true;
                if (!apply) log->deadline=QDateTime::currentSecsSinceEpoch()+90;
                if (!apply && log->mutation=="duplicate") {
                    log->retry=QDateTime::currentSecsSinceEpoch()+50;
                    return {{"error","Another updater was requested recently."}};
                }
                QJsonObject result{{"schema",1},{"host",response["host"]},{"tool","claude"},{"installed","3.1.0"},
                    {"method","claude-update"},{"id",review},{"expiresAt",log->deadline},
                    {"state",apply ? (local ? "started":"uncertain") : "preview"},
                    {"title",apply ? (local ? "Updater started":"Start unconfirmed") : "Review Claude Code"},
                    {"detail","Use the installed updater."},{"confirm","Start update"}};
                if (!local) result["machineID"]=id;
                if (log->mutation=="expired") result["expiresAt"]=1;
                if (log->mutation=="identity") result["machineID"]=QString(32,'d');
                if (log->mutation=="host") result["host"]="other";
                if (log->mutation=="id") result["id"]="invalid";
                if (log->mutation=="version") result["installed"]="0.3";
                if (log->mutation=="tool") result["tool"]="codex";
                if (log->mutation=="method") result["method"]="unsupported";
                if (log->mutation=="blocked" && apply) return {{"error","Launch unavailable"}};
                if (log->mutation=="recent" && apply) {
                    log->retry=QDateTime::currentSecsSinceEpoch()+120;
                    if (!local) result["retryAt"]=log->retry;
                }
                if (log->mutation=="changed-method" && apply) result["method"]="download";
                return result;
            }
            if (args.first()=="update") {
                if (!local) log->invalid=true;
                auto receipt=response["update"].toObject();
                const bool history=args.contains("--resume") || args.contains("--discard");
                if (history) {
                    receipt["operation"]=args.value(1).mid(2);
                    receipt["id"]=downloadID;
                    if (args.value(2)!=downloadID) log->invalid=true;
                } else if (args!=QStringList{"update","--version","0.9.2","--sha256",pin,"--json","--apply"}) log->invalid=true;
                receipt["state"]=!args.contains("--apply") ? "preview" : args.contains("--discard") ? "discarded":"verified";
                receipt["verified"]=true;
                receipt["path"]="AgentMeter-0.9.2.AppImage";
                return receipt;
            }
            if (args.first()!="doctor" || !args.contains("--json") || local==args.contains("--machine") ||
                (!local && args.value(args.indexOf("--machine")+1)!=(legacy?"build-server":id))) log->invalid=true;
            if (legacy) return {{"host","build-server"},{"source","shared"},{"requirement","Update the reporter for inventory."},
                {"display",QJsonObject{{"title","Developer checks"},{"notes",QJsonArray{"Older reporter."}}}}};
            if (test=="replaced") response["machineID"]=QString(32,'c');
            if (test=="expired") response["expiresAt"]=QDateTime::currentSecsSinceEpoch()-1;
            if (test=="stale") response["freshUntil"]=QDateTime::currentSecsSinceEpoch()-1;
            if (!local && args.contains("--inspect")) response["source"]="live";
            if (args.contains("--privacy")) {
                auto data=privacyFixture();
                if (!local) response["privacyPermissions"]=QJsonArray{"insights","ai-privacy"};
                if (args.contains("--monitor")) {
                    const auto session=args.value(args.indexOf("--monitor")+1);
                    if (session.size()!=36 || QUuid(session).isNull() || args.contains("--refresh")) log->invalid=true;
                    auto changes=QJsonObject{{"title","Observed changes"},{"summary","Baseline ready"}};
                    if (log->mutation=="new-snapshot") {
                        changes["summary"]="Review one change";
                        changes["rows"]=QJsonArray{QJsonObject{{"title","Synthetic model"},
                            {"value","Setting changed"},{"note","Snapshot only"},{"state","review"}}};
                    }
                    data["monitor"]=changes;
                }
                response["privacy"]=data;
            }
            if ((log->mutation=="recent" || log->mutation=="duplicate") && log->retry>0) {
                auto center=response["updateCenter"].toObject();
                auto items=center["items"].toArray();
                auto row=items[2].toObject();
                row["retryAt"]=log->retry;
                row["updateReason"]="A recent launch is still being checked.";
                items[2]=row;
                center["items"]=items;
                response["updateCenter"]=center;
            }
            if (log->mutation=="changed-version" && args.contains("--inspect")) {
                auto center=response["updateCenter"].toObject();
                auto items=center["items"].toArray();
                auto row=items[4].toObject();
                row["installed"]="2.1";
                row["state"]="current";
                row["status"]="Up to date";
                items[4]=row;
                center["items"]=items;
                response["updateCenter"]=center;
            }
            if (local && log->mutation=="blocked") {
                auto center=response["updateCenter"].toObject();
                auto records=center["toolHistory"].toArray();
                auto blocked=records.first().toObject();
                blocked["id"]=QString(32,'e');
                blocked["installed"]="3.1.0";
                records[0]=blocked;
                center["toolHistory"]=records;
                response["updateCenter"]=center;
            }
            if (args.contains("--defer")) {
                auto center=response["updateCenter"].toObject();
                auto items=center["items"].toArray();
                auto item=items.at(1).toObject();
                item["deferredUntil"]=QDateTime::currentSecsSinceEpoch()+86400;
                items[1]=item;
                center["items"]=items;
                response["updateCenter"]=center;
            }
            return response;
        });
        // Exercise the requested viewport, even on native displays whose
        // logical work area is narrower than our expanded tool fixture.
        QWidget surface;
        surface.setAttribute(Qt::WA_DontShowOnScreen);
        surface.resize(860,690);
        QScrollArea scroll(&surface);
        scroll.setWidgetResizable(true);
        scroll.setFrameShape(QFrame::NoFrame);
        scroll.setWidget(panel);
        scroll.resize(860,690);
        QString checkpoint="initial",detail;
        const auto fail=[&](int line) {
            const auto dimensions=QString("scroll=%1x%2 viewport=%3x%4 horizontal=%5 busy=%6 calls=%7")
                .arg(scroll.width()).arg(scroll.height()).arg(scroll.viewport()->width()).arg(scroll.viewport()->height())
                .arg(scroll.horizontalScrollBar()->maximum()).arg(panel->actions.busy).arg(log->count());
            return failure(line,test+"-"+checkpoint,dimensions+" "+detail);
        };
        Dashboard::Diagnostics::Readings sample;
        sample.at=QDateTime::currentSecsSinceEpoch();
        sample.measured=true;
        sample.findings={QJsonObject{{"check","High AI memory"},{"reading","11 GB"},{"severity","warning"},
            {"hint","Compare with installed memory and review the busiest tools."},{"target","ram"}},
            QJsonObject{{"check","Sampling"},{"reading","One process needs a second measurement."},{"severity","info"}}};
        panel->setReadings(sample);
        QString route,copy,url;
        panel->openTarget=[&](const auto &key){route=key;};
        panel->actions.copy=[&](const auto &value){copy=value;};
        panel->actions.openGuide=[&](const auto &value){url=value.toString();return true;};
        const auto control=[&](const QString &key){return panel->findChild<QAbstractButton *>(key);};
        const auto click=[&](const QString &key) {
            checkpoint="click-"+key;
            auto *item=control(key);
            if (!item || !item->isEnabled() || !item->isVisible()) {
                detail=QString("found=%1 enabled=%2 visible=%3").arg(bool(item))
                       .arg(item && item->isEnabled()).arg(item && item->isVisible());
                return false;
            }
            item->click();
            return true;
        };
        const auto confirm=[&](bool accept,const QString &required) {
            checkpoint+=accept ? "-approve":"-cancel";
            for (auto *box : panel->findChildren<QMessageBox *>("developerReview")) {
                if (!box->isVisible()) continue;
                if (!box->text().contains(required)) {detail="review text missing";return false;}
                box->button(accept ? QMessageBox::Yes : QMessageBox::Cancel)->click();
                return true;
            }
            detail="review unavailable";
            return false;
        };
        const auto ready=[&]{
            if (!wait([&]{return !panel->actions.busy;})) {detail="request timeout";return false;}
            if (!log->correct()) {detail="unexpected fixture request";return false;}
            return true;
        };
        const auto capture=[&](const QString &key) {
            checkpoint="preview-"+key;
            QCoreApplication::processEvents();
            QCoreApplication::processEvents();
            const auto expectedSize=key.endsWith("narrow") ? QSize(405,360):QSize(860,690);
            if (scroll.size()!=expectedSize) {
                detail=QString("expected=%1x%2").arg(expectedSize.width()).arg(expectedSize.height());
                return false;
            }
            if (key.endsWith("narrow") || key=="updates" || key=="system" || key=="tool" || key=="watch") {
                QString where;
                const auto fits=[&] {
                    if (scroll.horizontalScrollBar()->maximum()>0) {
                        where="expectedHorizontal=0";
                        return false;
                    }
                    for (auto *line : panel->findChildren<QLabel *>("diagnosticTitle")) {
                        if (!line->isVisible()) continue;
                        const int expected=line->fontMetrics().height();
                        if (line->height()>=expected && line->width()>0) continue;
                        where=QString("view=%1 viewport=%2×%3 actual=%4×%5 requiredHeight=%6")
                            .arg(key).arg(scroll.viewport()->width()).arg(scroll.viewport()->height())
                            .arg(line->width()).arg(line->height()).arg(expected);
                        return false;
                    }
                    return true;
                };
                if (!wait(fits)) {detail=where;return false;}
            }
            if (prefix.isEmpty()) return true;
            if (scroll.grab().save(prefix+"-diagnostics-"+test+"-"+key+".png")) return true;
            detail="preview write failed";
            return false;
        };
        surface.show();
        if (!ready() || log->count()!=1 || log->last().contains("--privacy") || log->last().contains("--refresh"))
            return fail(__LINE__);
        if (test=="expired" || test=="replaced") {
            if (panel->actions.readable() || control("copyCheckSummary") || control("checkUpdate")) return fail(__LINE__);
            panel->setView(Panel::Security);
            if (!ready() || panel->actions.readable() || control("privacyWatch") || control("copyCheckSummary") ||
                panel->findChild<QWidget *>("privacyReport")) return fail(__LINE__);
            continue;
        }
        if (legacy || test=="stale") {
            checkpoint="restricted-updates";
            panel->setView(1);
            if (control("checkReleases") || control("checkUpdate") || control("start-claude") ||
                control("guide-codex") || control("guide-codex-desktop") || !control("diagnosticRecheck"))
                return fail(__LINE__);
            if (legacy && !panel->findChild<QLabel *>("checkNote")) return fail(__LINE__);
            panel->setView(Panel::Security);
            if (!ready() || !log->last().contains("--privacy") || log->last().contains("--inspect") ||
                control("privacySettingAction") || control("privacyChanges")) return fail(__LINE__);
            if (legacy && (panel->findChild<QWidget *>("privacyReport") || !panel->findChild<QLabel *>("privacyNotice")))
                return fail(__LINE__);
            if (!legacy && !panel->actions.historical()) return fail(__LINE__);
            continue;
        }
        if (test=="managed") {
            // Two distinct quota windows can lose their identifying text
            // in a scoped report. Both still count alongside RAM and disk.
            auto projected=sample;
            const QJsonObject finding{{"check","Source check"},{"severity","warning"}};
            projected.findings.append(finding);
            projected.findings.append(finding);
            panel->setReadings(projected);
            if (!wait([&] {
                for (const auto *title : panel->findChildren<QLabel *>("diagnosticTitle"))
                    if (title->isVisible() && title->text()=="4 warnings to review") return true;
                return false;
            })) return fail(__LINE__);
            panel->setReadings(sample);
        }
        if (!capture("overview") || !click("inspect-ram") || route!="ram" || !click("copyCheckSummary") ||
            copy!="Synthetic health summary" || !click("openUpdateCenter") || route!="updates") return fail(__LINE__);
        checkpoint="overview-target";
        if (!DiagnosticTest::disclosure(control("otherChecks")) ||
            !DiagnosticTest::clickAt(control("openPrivacy"),QPoint(4,4)) || route!="security") return fail(__LINE__);
        panel->setView(Panel::Security);
        if (!ready() || !log->last().contains("--privacy") || log->last().contains("--inspect") ||
            !capture("privacy") || !click("copyCheckSummary") || copy!="Synthetic permission summary") return fail(__LINE__);
        checkpoint="monitoring-coverage";
        const auto priorCalls=log->count();
        auto *coverage=control("privacyMonitoringCoverage");
        const auto readings=panel->findChildren<QLabel *>("privacyCoverageReading");
        if (!coverage || coverage->accessibleName()!="Monitoring coverage" || readings.size()!=2 ||
            coverage->isChecked() || readings.first()->isVisible() || !DiagnosticTest::disclosure(coverage) ||
            !click("privacyMonitoringCoverage") || !readings.first()->isVisible() ||
            readings.first()->text()!="Process sampling · Partial snapshot · 18 s old" ||
            readings.first()->textFormat()!=Qt::PlainText ||
            readings.first()->accessibleDescription()!="Short runs can be missed." ||
            readings.last()->text()!="Network sampling · Unavailable" || control("privacySettingAction") ||
            !click("privacyMonitoringCoverage") || readings.last()->isVisible() || log->count()!=priorCalls)
            return fail(__LINE__);
        checkpoint="watch-start";
        auto *watchTimer=panel->findChild<QTimer *>("privacyWatchTimer");
        auto *picker=panel->findChild<QComboBox *>("privacyPicker");
        if (!picker || !watchTimer || watchTimer->interval()!=30000 || watchTimer->isActive() ||
            log->last().contains("--monitor") || control("closePrivacy")) return fail(__LINE__);
        picker->setCurrentIndex(1);
        if (!click("privacyWatch") || !ready() || !watchTimer->isActive() || control("privacyChanges") ||
            !log->last().contains("--monitor") || log->last().contains("--inspect") ||
            !panel->findChild<QLabel *>("privacyWatchSummary") ||
            panel->findChild<QLabel *>("privacyWatchSummary")->text()!="Baseline ready") return fail(__LINE__);
        const auto session=log->last().value(log->last().indexOf("--monitor")+1);
        log->alter("new-snapshot");
        if (!QMetaObject::invokeMethod(watchTimer,"timeout",Qt::DirectConnection) || !ready() ||
            !log->last().contains(session) || log->last().contains("--inspect") ||
            !panel->findChild<QComboBox *>("privacyPicker") ||
            panel->findChild<QComboBox *>("privacyPicker")->currentData()!="codex" ||
            !click("privacyChanges") || !panel->findChild<QLabel *>("privacyChangeRow") ||
            !click("copyCheckSummary") || copy!="Synthetic permission summary") return fail(__LINE__);
        if (!capture("watch")) return fail(__LINE__);
        scroll.resize(405,360);
        if (!capture("watch-narrow")) return fail(__LINE__);
        scroll.resize(860,690);
        if (!click("diagnosticRecheck") || (!local && !confirm(true,"Insights")) || !ready() ||
            !log->last().contains("--inspect") || !log->last().contains("--privacy") || !log->last().contains(session))
            return fail(__LINE__);
        log->alter({});
        if (!click("privacyWatch") || !ready() || watchTimer->isActive() || control("privacyChanges") ||
            log->last()!=QStringList{"privacy","--forget",session,"--json"}) return fail(__LINE__);
        if (!click("privacyWatch") || !ready() || log->last().contains(session)) return fail(__LINE__);
        const auto nextSession=log->last().value(log->last().indexOf("--monitor")+1);
        surface.hide();
        if (watchTimer->isActive() || panel->actions.readable() || control("privacyChanges") ||
            log->last()!=QStringList{"privacy","--forget",nextSession,"--json"}) return fail(__LINE__);
        panel->setView(1);
        surface.show();
        if (!ready() || log->last().contains("--privacy") || log->last().contains("--monitor")) return fail(__LINE__);
        if (!capture("updates") || bool(control("checkUpdate"))!=local || bool(control("updateHistory"))!=local ||
            bool(control("toolUpdateHistory"))!=local ||
            panel->findChild<QTableWidget *>() || !control("tool-gemini") || control("tool-gemini")->isVisible()) return fail(__LINE__);
        if (local) {
            const auto events=panel->findChildren<QLabel *>("toolUpdateEvent");
            const auto count=log->count();
            if (events.size()!=3 || events.first()->isVisible() ||
                !click("toolUpdateHistory") || !events.first()->isVisible() ||
                !events.at(0)->text().contains("uncertain") || !events.at(1)->text().contains("started") ||
                !events.at(2)->text().contains("blocked") || !click("toolUpdateHistory") ||
                events.first()->isVisible() || log->count()!=count) return fail(__LINE__);
        }
        checkpoint="compact-update-actions";
        {
            QScopedValueRollback<int> size(Dashboard::accessibility.textScale,130);
            QScopedValueRollback<bool> contrast(Dashboard::accessibility.increaseContrast,true);
            scroll.resize(405,360);
            scroll.setStyleSheet(dashboardTheme());
            panel->applyAccessibility();
            auto *header=control("tool-codex-desktop");
            auto *guide=control("guide-codex-desktop");
            auto *start=control("start-claude");
            if (!header || !guide || !start) return fail(__LINE__);
            scroll.ensureWidgetVisible(guide);
            const auto readable=[&] {
                if (scroll.horizontalScrollBar()->maximum()>0) return false;
                for (auto *item:{header,guide,start}) {
                    if (!item->isVisible() || item->height()<Dashboard::typeSize(44) ||
                        item->width()>scroll.viewport()->width() ||
                        (item!=header && item->width()<item->fontMetrics().horizontalAdvance(item->text())))
                        return false;
                }
                if (header->parentWidget()!=guide->parentWidget() ||
                    header->geometry().intersects(guide->geometry())) return false;
                for (const auto *line:header->findChildren<QLabel *>()) {
                    if (!line->isVisible()) continue;
                    if (line->height()+1<line->heightForWidth(line->width())) return false;
                }
                return true;
            };
            if (!wait(readable)) {
                detail=QString("horizontal=%1 headerHeight=%2 actionHeight=%3 required=%4")
                    .arg(scroll.horizontalScrollBar()->maximum()).arg(header->height()).arg(guide->height())
                    .arg(Dashboard::typeSize(44));
                return fail(__LINE__);
            }
            scroll.ensureWidgetVisible(guide);
            if (!prefix.isEmpty() && !scroll.grab().save(prefix+"-diagnostics-"+test+"-update-targets.png"))
                return fail(__LINE__);
        }
        scroll.setStyleSheet({});
        scroll.resize(860,690);
        panel->applyAccessibility();
        QCoreApplication::processEvents();
        checkpoint="release-targets";
        auto *guideCLI=control("guide-codex"),*guideDesktop=control("guide-codex-desktop");
        const auto baseline=log->count();
        if (!guideCLI || !guideDesktop || !guideCLI->isVisible() || !guideDesktop->isVisible() ||
            !guideCLI->accessibleName().contains("Codex CLI") ||
            !guideDesktop->accessibleName().contains("Codex Desktop") ||
            guideDesktop->text()!=(local ? "Get installer…":"Publisher guide") ||
            guideDesktop->height()<Dashboard::typeSize(44) || guideDesktop->focusPolicy()==Qt::NoFocus ||
            !control("tool-codex")->accessibleName().contains("CLI installation channel") ||
            (!local && (!guideDesktop->accessibleDescription().contains("Build server") ||
                        !control("tool-codex-desktop")->accessibleName().contains("Finish on Build server") ||
                        !control("tool-codex-desktop")->accessibleName().contains("administrator grant"))) ||
            !control("check-ollama") || !control("check-ollama")->isVisible() ||
            control("start-codex-desktop") || !url.isEmpty()) return fail(__LINE__);
        if (!DiagnosticTest::disclosure(control("tool-agentmeter")) ||
            !DiagnosticTest::disclosure(control("tool-codex")) ||
            !DiagnosticTest::disclosure(control("tool-codex-desktop")) ||
            !url.isEmpty() || log->count()!=baseline || !click("guide-codex-desktop") ||
            url!="https://developers.openai.com/codex/app/" || log->count()!=baseline) return fail(__LINE__);
        auto *handoff=panel->findChild<QLabel *>("toolOutcome-codex-desktop");
        if (!handoff || !handoff->text().contains(local ? "This computer":"Build server") ||
            !control("recheck-codex-desktop")) return fail(__LINE__);
        log->alter("changed-version");
        if (!click("recheck-codex-desktop") || (!local && !confirm(true,"Insights")) || !ready())
            return fail(__LINE__);
        auto *verified=panel->findChild<QLabel *>("toolObserved-codex-desktop");
        if (!verified || !verified->text().contains("Installed version · 2.1") ||
            !verified->text().contains("Previously observed 2.0") || log->launches()) return fail(__LINE__);
        log->alter({});
        auto *start=control("start-claude");
        if (!start || !start->isVisible() || !start->accessibleName().contains("Claude Code") ||
            start->text()!=(local ? "Update…" : "Push update…")) return fail(__LINE__);
        const auto selected=panel->actions.center()["items"].toArray().at(2).toObject();
        const auto source=panel->actions.report["source"].toString();
        panel->actions.report["source"]="shared";
        if (panel->actions.canStart(selected)) return fail(__LINE__);
        panel->actions.report["source"]=source;
        panel->actions.cacheOnly=true;
        if (panel->actions.canStart(selected)) return fail(__LINE__);
        panel->actions.cacheOnly=false;
        for (const auto *mutation:{"expired","identity","host","id","version","tool","method"}) {
            log->alter(mutation);
            if (!click("start-claude") || !ready() || !panel->actions.error || log->last().contains("--apply"))
                return fail(__LINE__);
            for (const auto *box:panel->findChildren<QMessageBox *>("developerReview"))
                if (box->isVisible()) return fail(__LINE__);
        }
        log->alter({});
        const auto host=local ? QString("This computer") : QString("build-server");
        if (!click("start-claude") || !ready() || !confirm(false,host) || log->last().contains("--apply"))
            return fail(__LINE__);
        if (!click("start-claude") || !ready()) return fail(__LINE__);
        panel->actions.report["freshUntil"]=1;
        if (!confirm(true,"3.1.0") || !ready() || log->last().contains("--apply")) return fail(__LINE__);
        panel->actions.report["freshUntil"]=QDateTime::currentSecsSinceEpoch()+90;
        if (!click("start-claude") || !ready()) return fail(__LINE__);
        panel->setView(2);
        if (confirm(true,host) || log->last().contains("--apply")) return fail(__LINE__);
        panel->setView(1);
        for (const auto *mutation:{"","changed-method"}) {
            log->alter(mutation);
            const int launches=log->launches();
            if (!click("start-claude") || !ready() || !confirm(true,"Use the installed updater.") ||
                !ready() || log->launches()!=launches+1 || control("start-claude") ||
                (local ? log->last()!=QStringList{"doctor","--json"} : !log->last().contains("--apply")))
                return fail(__LINE__);
            auto *outcome=panel->findChild<QLabel *>("toolOutcome-claude");
            const auto expected=*mutation ? "Could not confirm" : local ? "Updater started":"Start unconfirmed";
            if (!outcome || !outcome->text().contains(expected) || !click("recheck-claude") ||
                (!local && !confirm(true,"Insights")) || !ready() || !log->last().contains("--inspect") ||
                !control("start-claude") || panel->findChild<QLabel *>("toolOutcome-claude")) return fail(__LINE__);
            const auto *observed=panel->findChild<QLabel *>("toolObserved-claude");
            if (!observed || !observed->text().contains("Version unchanged · 3.1.0")) return fail(__LINE__);
        }
        if (local) {
            log->alter("blocked");
            if (!click("start-claude") || !ready() || !confirm(true,"Use the installed updater.") ||
                !ready() || log->last()!=QStringList{"doctor","--json"} || control("start-claude")) return fail(__LINE__);
            const auto *outcome=panel->findChild<QLabel *>("toolOutcome-claude");
            if (!outcome || !outcome->text().contains("blocked") || !click("recheck-claude") || !ready())
                return fail(__LINE__);
        }
        for (const auto *mutation:{"recent","duplicate"}) {
            const bool duplicate=QLatin1StringView(mutation)=="duplicate";
            if (!local && duplicate) continue;
            log->alter(mutation);
            const auto launches=log->launches();
            if (!click("start-claude") || !ready() ||
                (!duplicate && (!confirm(true,"Use the installed updater.") || !ready()))) return fail(__LINE__);
            auto *row=control("tool-claude");
            if (!row || !row->accessibleName().contains("Retry after") || !control("recheck-claude") ||
                control("start-claude") || log->launches()!=launches+(!duplicate ? 1:0)) return fail(__LINE__);
            if (!duplicate && !capture("recent-start")) return fail(__LINE__);
            const int calls=log->count();
            panel->actions.startTool(panel->actions.center()["items"].toArray().at(2).toObject());
            if (!ready() || log->count()!=calls || !click("recheck-claude") ||
                (!local && !confirm(true,"Insights")) || !ready() || control("start-claude") ||
                !control("recheck-claude") || !control("tool-claude")->accessibleName().contains("Retry after"))
                return fail(__LINE__);
            // Age the synthetic receipt. A new read will clear the matching
            // reservation from the synthetic ledger, without another apply.
            panel->actions.toolOutcomes["claude"]["retryAt"]=1;
            log->alter({});
            if (!click("recheck-claude") || (!local && !confirm(true,"Insights")) ||
                !ready() || !control("start-claude") || log->launches()!=launches+(!duplicate ? 1:0))
                return fail(__LINE__);
        }
        log->alter({});
        const auto before=log->count();
        if (!click("checkReleases") || !confirm(false,"approved publisher channels") || log->count()!=before ||
            !click("checkReleases") || !confirm(true,"GitHub") || !ready() || !log->last().contains("--refresh") ||
            log->last().contains("--tool")) return fail(__LINE__);
        if (!click("tool-codex") || !click("guide-codex") || url!="https://developers.openai.com/codex/cli/" ||
            !click("check-codex") || !confirm(true,"Codex CLI channel on GitHub") || !ready() ||
            log->last().mid(1,3)!=QStringList{"--refresh","--tool","codex"}) return fail(__LINE__);
        if (!capture("tool") || !click("defer-codex") || !ready() || !log->last().contains("--defer") ||
            !log->last().contains("--apply") || !click("deferredTools") || !click("defer-codex") ||
            !ready() || !log->last().contains("--restore")) return fail(__LINE__);
        if (local) {
            if (!click("checkUpdate") || !confirm(true,pin) || !ready() || !panel->findChild<QLabel *>("updatePath"))
                return fail(__LINE__);
            if (!click("updateHistory") || !click("download-"+downloadID) ||
                !click("resume-"+downloadID) || !ready() || !confirm(true,pin) || !ready() ||
                !click("discard-"+downloadID) || !ready() || !confirm(true,pin) || !ready() ||
                panel->findChild<QLabel *>("updatePath")) return fail(__LINE__);
        }
        panel->setView(2);
        if (!click("system-capacity") || !click("inspect-storage") || route!="storage" || !capture("system")) return fail(__LINE__);
        scroll.resize(405,360);
        if (!capture("narrow") || scroll.horizontalScrollBar()->maximum()>0) return fail(__LINE__);
        checkpoint="compact-system-target";
        if (!DiagnosticTest::disclosure(control("system-capacity"))) return fail(__LINE__);
        auto *last=control("checkNotes");
        if (!last || !click("checkNotes")) return fail(__LINE__);
        checkpoint="show-last-disclosure";
        scroll.ensureWidgetVisible(last);
        if (!wait([&]{return scroll.viewport()->rect().contains(last->mapTo(scroll.viewport(),last->rect().center()));}))
            return fail(__LINE__);
        // A long list must keep its last disclosure and approved installer
        // link reachable, even when no version check exists for that tool.
        checkpoint="long-tool-list";
        auto catalog=panel->actions.center();
        auto tools=catalog["items"].toArray();
        for (const auto *key:{"agy","grok","antigravity","antigravity-ide","chatgpt","claude-desktop",
                              "gemini-desktop","cursor","windsurf","zed","vscode","gpt4all","copilot","opencode"}) {
            tools.append(QJsonObject{{"id",key},{"name",key},{"kind","tool"},{"detected",true},{"installed","Unknown"},
                {"installedUnknown",true},{"state","unknown"},{"canCheck",false},{"guideLabel","Get installer…"},
                {"guideURL",QString(key)=="opencode" ? "https://opencode.ai/download":"https://example.invalid"}});
        }
        catalog["items"]=tools;
        panel->actions.report["updateCenter"]=catalog;
        panel->setView(1);
        const auto beforeChannel=log->count();
        for (const auto &scope:{QString(),QStringLiteral("Check both publisher channels for Grok CLI.")}) {
            const QJsonObject grok{{"id","grok"},{"name","Grok CLI"},{"detected",true},{"canCheck",true},
                {"state","unchecked"},{"installed","Unknown"},{"checkHint",scope}};
            auto known=tools;
            for (qsizetype i=0;i<known.size();++i)
                if (known.at(i)["id"]=="grok") known[i]=grok;
            catalog["items"]=known;
            panel->actions.report["updateCenter"]=catalog;
            panel->setView(1);
            if (!click("check-grok") || !confirm(false,scope.isEmpty() ? "legacy and unified":scope) ||
                log->count()!=beforeChannel) return fail(__LINE__);
        }
        QCoreApplication::processEvents();
        auto *end=control("tool-opencode");
        if (!end || !end->accessibleName().contains("Version unknown") || control("check-opencode") ||
            control("start-opencode") || control("guide-copilot") || !DiagnosticTest::disclosure(end) ||
            !click("tool-opencode")) return fail(__LINE__);
        QCoreApplication::processEvents();
        auto *guide=control("guide-opencode");
        if (!guide || !guide->isVisible()) return fail(__LINE__);
        scroll.ensureWidgetVisible(guide);
        if (!wait([&]{return scroll.viewport()->rect().contains(guide->mapTo(scroll.viewport(),guide->rect().center()));}) ||
            scroll.horizontalScrollBar()->maximum() || !click("guide-opencode") || url!="https://opencode.ai/download")
            return fail(__LINE__);
        if (!local) {
            panel->setView(0);
            panel->setView(Panel::Security);
            if (!ready() || !panel->findChild<QWidget *>("privacyReport")) return fail(__LINE__);
            checkpoint="historical-coverage";
            auto historical=privacyFixture();
            historical["detailed"]=false;
            historical["historical"]=true;
            panel->actions.report["privacy"]=historical;
            panel->actions.report["fresh"]=false;
            panel->actions.changed();
            if (!click("privacyMonitoringCoverage") || panel->findChild<QWidget *>("privacyReport") ||
                panel->findChildren<QLabel *>("privacyCoverageReading").size()!=2) return fail(__LINE__);
            historical.remove("observerCoverage");
            panel->actions.report["privacy"]=historical;
            panel->actions.changed();
            if (control("privacyMonitoringCoverage")) return fail(__LINE__);
            panel->actions.report["privacy"]=privacyFixture();
            panel->actions.changed();
            if (!control("privacyMonitoringCoverage") || !panel->findChild<QWidget *>("privacyReport")) return fail(__LINE__);
            checkpoint="revoked-privacy";
            if (!click("privacyWatch") || !ready()) return fail(__LINE__);
            panel->actions.revoke();
            if (control("system-capacity") || control("copyCheckSummary") || control("privacyMonitoringCoverage") ||
                watchTimer->isActive() || panel->actions.readable() || !log->last().contains("--forget") ||
                panel->findChild<QWidget *>("privacyReport")) return fail(__LINE__);
        }
    }
    return true;
}
} // namespace DeveloperChecksPanels
