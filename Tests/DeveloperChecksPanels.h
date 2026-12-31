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
        {"source",host+" · Linux · "+Dashboard::Diagnostics::time(now)},{"rows",rows},
        {"notes",QJsonArray{"A missing version means the installation could not be verified."}}};
    QJsonObject payload=QJsonDocument::fromJson(R"data({
      "updateCenter":{"title":"Update Center","summary":"2 updates available · 3 AI tools detected",
        "support":"Synthetic health summary","canCheck":true,"canInspect":true,"available":2,"attention":1,
        "items":[
          {"id":"agentmeter","name":"AgentMeter","kind":"app","detected":true,"state":"available",
           "status":"Update available","installed":"0.9.1","latest":"0.9.2","canCheck":true,"canDefer":true,
           "detail":"A new release is available.","guideURL":"https://github.com/Kit3713/AgentMeter/releases/latest","guideLabel":"Release notes"},
          {"id":"codex","name":"Codex CLI","kind":"tool","detected":true,"state":"available",
           "status":"Update available","installed":"1.1.0","latest":"1.2.0","canCheck":true,"canDefer":true,
           "detail":"Review the update instructions for your installation.",
           "guideURL":"https://developers.openai.com/codex/cli/","guideLabel":"Official guide"},
          {"id":"ollama","name":"Ollama","kind":"tool","detected":true,"state":"failed",
           "status":"Check failed","installed":"0.15.1","detail":"The publisher did not respond.","canCheck":true},
          {"id":"claude","name":"Claude Code","kind":"tool","detected":true,"state":"current",
           "status":"Up to date","installed":"3.1.0","latest":"3.1.0","canCheck":true,
           "detail":"Installed version matches the last check."},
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
    center["checkedAt"]=now-3600;
    auto record=offer;
    record["id"]=downloadID;
    record["title"]="Saved download";
    record["at"]=now-7200;
    record["canResume"]=true;
    record["canDiscard"]=true;
    center["history"]=QJsonArray{record};
    payload["updateCenter"]=center;
    return payload;
}
inline QJsonObject privacyFixture() {
    return QJsonDocument::fromJson(R"fixture({
        "summary":"3 detected tools · Review Claude Code settings","support":"Synthetic permission summary",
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
        if (args.value(0)!="doctor") return QJsonObject{{"error","Unexpected fixture request"}};
        auto result=example(machine);
        if (args.contains("--privacy")) result["privacy"]=privacyFixture();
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
                     "https://fixture@developers.openai.com/codex/cli/"})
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
            QStringList last() { QMutexLocker guard(&lock); return calls.isEmpty()?QStringList{}:calls.last(); }
            bool correct() { QMutexLocker guard(&lock); return !invalid; }
            int count() { QMutexLocker guard(&lock); return int(calls.size()); }
        };
        const auto log=std::make_shared<Log>();
        auto *panel=new Panel(nullptr,machine,[=](const QStringList &args)->QJsonObject {
            QMutexLocker guard(&log->lock);
            log->calls.append(args);
            if (QThread::currentThread()==owner) log->invalid=true;
            auto response=example(machine);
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
            if (args.contains("--privacy")) response["privacy"]=privacyFixture();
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
            const auto expectedSize=key=="narrow" ? QSize(405,360):QSize(860,690);
            if (scroll.size()!=expectedSize) {
                detail=QString("expected=%1x%2").arg(expectedSize.width()).arg(expectedSize.height());
                return false;
            }
            if (key=="narrow" || key=="updates" || key=="system" || key=="tool") {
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
            continue;
        }
        if (legacy || test=="stale") {
            checkpoint="restricted-updates";
            panel->setView(1);
            if (control("checkReleases") || control("checkUpdate") || !control("diagnosticRecheck"))
                return fail(__LINE__);
            if (legacy && !panel->findChild<QLabel *>("checkNote")) return fail(__LINE__);
            continue;
        }
        if (!capture("overview") || !click("inspect-ram") || route!="ram" || !click("copyCheckSummary") ||
            copy!="Synthetic health summary" || !click("openUpdateCenter") || route!="updates") return fail(__LINE__);
        if (!click("openPrivacy") || !ready() || !log->last().contains("--privacy") || log->last().contains("--inspect") ||
            !capture("privacy") || !click("copyCheckSummary") || copy!="Synthetic permission summary") return fail(__LINE__);
        if (!click("diagnosticRecheck") || (!local && !confirm(true,"Insights")) || !ready() ||
            !log->last().contains("--inspect") || !log->last().contains("--privacy") || !click("closePrivacy")) return fail(__LINE__);
        panel->setView(1);
        if (!capture("updates") || bool(control("checkUpdate"))!=local || bool(control("updateHistory"))!=local ||
            panel->findChild<QTableWidget *>() || !control("tool-gemini") || control("tool-gemini")->isVisible()) return fail(__LINE__);
        const auto before=log->count();
        if (!click("checkReleases") || !confirm(false,"GitHub") || log->count()!=before ||
            !click("checkReleases") || !confirm(true,"GitHub") || !ready() || !log->last().contains("--refresh") ||
            log->last().contains("--tool")) return fail(__LINE__);
        if (!click("tool-codex") || !click("guide-codex") || url!="https://developers.openai.com/codex/cli/" ||
            !click("check-codex") || !confirm(true,"Codex CLI") || !ready() ||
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
        auto *last=control("checkNotes");
        if (!last || !click("checkNotes")) return fail(__LINE__);
        checkpoint="show-last-disclosure";
        scroll.ensureWidgetVisible(last);
        if (!wait([&]{return scroll.viewport()->rect().contains(last->mapTo(scroll.viewport(),last->rect().center()));}))
            return fail(__LINE__);
        if (!local) {
            panel->setView(0);
            if (!click("openPrivacy") || !ready() || !panel->findChild<QWidget *>("privacyReport")) return fail(__LINE__);
            checkpoint="revoked-privacy";
            panel->actions.revoke();
            if (control("system-capacity") || control("copyCheckSummary") || panel->actions.readable() ||
                panel->findChild<QWidget *>("privacyReport")) return fail(__LINE__);
        }
    }
    return true;
}
} // namespace DeveloperChecksPanels
