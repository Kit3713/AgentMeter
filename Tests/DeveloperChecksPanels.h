#pragma once

#include "../Desktop/developerchecks.h"
#include <atomic>
#include <memory>

// All checks, version lookups and update results here are synthetic.
// No test opens an installer, probes the host or contacts a vendor.
namespace DeveloperChecksPanels {
inline bool bridge(QJsonObject context,const QString &folder) {
    if (context.value("home")!=folder || folder.isEmpty() || folder==QDir::homePath()) return false;
    context["fleetFolder"]=folder;
    const auto lookup=[context](const QString &name) {
        return Engine::query({"doctor","--json","--machine",name},{},context);
    };
    const auto shared=lookup("test-node");
    const auto display=shared.value("display").toObject();
    if (shared.value("source")!="shared" || shared.value("host")!="test-node" || shared.contains("update") ||
        shared.contains("expiresAt") || display.value("notes").toArray().isEmpty() ||
        display.value("rows").toArray().isEmpty()) return false;
    for (const QJsonValue raw : display.value("rows").toArray())
        if (raw["section"]=="AI tools") return false;
    const auto absent=lookup("absent-host");
    return absent.contains("error") && !absent.contains("display");
}
inline bool run() {
    using Dialog=Dashboard::DeveloperChecksDialog;
    const auto fail=[](int line){qWarning()<<"Developer checks assertion at line"<<line;return false;};
    const auto wait=[](auto ready) {
        const QDeadlineTimer deadline(5000);
        while (!ready() && !deadline.hasExpired()) {
            QCoreApplication::processEvents(QEventLoop::AllEvents,10);
            QThread::msleep(2);
        }
        return ready();
    };
    const auto prefix=qEnvironmentVariable("AGENTMETER_TEST_VIEW");
    const QString pin(64,'a'), id(32,'b');
    const QJsonObject offer{{"title","Review AgentMeter update"},{"detail","Download and verify the selected file."},
        {"version","0.9.0"},{"asset","AgentMeter-0.9.0.AppImage"},{"sha256",pin},{"action","Download update…"}};
    const QJsonArray rows{
        QJsonObject{{"section","AgentMeter"},{"title","AgentMeter"},{"value","0.8.1"},{"state","update"},
                    {"note","Version 0.9.0 available"}},
        QJsonObject{{"section","AI tools"},{"title","Codex CLI"},{"value","1.2.0"},{"state","ok"},
                    {"note","Matches the latest stable release"}},
        QJsonObject{{"section","AI tools"},{"title","Claude Code"},{"value","Unverified"},{"state","unknown"},
                    {"note","No supported installation metadata"}},
        QJsonObject{{"section","System"},{"title","Free space"},{"value","16 GB"},{"state","warning"},
                    {"note","Below 10%. Check build folders in Storage."}},
        QJsonObject{{"section","Drivers"},{"title","GPU"},{"value","Unavailable"},{"state","unknown"}},
        QJsonObject{{"section","Collector"},{"title","Resource sample"},{"value","10 s old"},{"state","info"}}};
    const QJsonObject display{{"title","Developer checks"},{"summary","1 AI tool verified · 1 update found"},
        {"source","Linux · Recorded at 14:15"},{"rows",rows},{"notes",QJsonArray{"Missing metadata is inconclusive."}}};
    const auto owner=QThread::currentThread();
    for (const QString &test : QStringList{"local","managed","legacy","replaced","expired"}) {
        const bool local=test=="local", legacy=test=="legacy";
        QJsonObject machine;
        if (!local) machine={{"host","build-server"},{"label","Build server"}};
        if (!local && !legacy) machine["machineID"]=id;
        auto invalid=std::make_shared<std::atomic<bool>>(false);
        auto count=std::make_shared<std::atomic<int>>(0);
        Dialog dialog(nullptr,machine,[=](const QStringList &args)->QJsonObject {
            const auto attempt=++*count;
            QStringList expected{"doctor","--json"};
            if (!local) expected<<"--machine"<<(legacy ? "build-server" : id);
            if (attempt==2) expected<<"--refresh";
            if (attempt==3 && local)
                expected=QStringList{"update","--version","0.9.0","--sha256",pin,"--apply","--json"};
            if (args!=expected || QThread::currentThread()==owner || attempt>3) {
                *invalid=true;
                return {{"error","Unexpected fixture request"}};
            }
            if (attempt==3) return {{"title","Download verified"},{"detail","Ready for review."},{"state","verified"},
                {"asset",offer.value("asset")},{"version","0.9.0"},{"action","downloaded"},{"verified",true},
                {"path","AgentMeter-0.9.0.AppImage"}};
            if (legacy) return {{"host","build-server"},{"display",QJsonObject{{"title","Developer checks"},
                {"notes",QJsonArray{"Update the reporter to see installed versions."}}}}};
            const auto now=QDateTime::currentSecsSinceEpoch();
            QJsonObject result{{"asOf",now},{"host",local ? "@local" : "report-name"},{"display",display}};
            if (!local) {
                result["machineID"]=test=="replaced" ? QString(32,'c') : id;
                result["expiresAt"]=test=="expired" ? now-1 : now+300;
            }
            if (!local || attempt>1) result["update"]=offer;
            return result;
        });
        auto *refresh=dialog.findChild<QPushButton *>("checkReleases");
        if (!refresh) return fail(__LINE__);
        const auto ready=[&] {return refresh->isEnabled() || dialog.findChildren<QLabel *>().size()>1;};
        const auto review=[&]()->QMessageBox * {
            for (auto *box : dialog.findChildren<QMessageBox *>("developerReview"))
                if (box->isVisible()) return box;
            return nullptr;
        };
        const auto update=[&]{return dialog.findChild<QPushButton *>("checkUpdate");};
        const auto names=[&]{return dialog.findChildren<QLabel *>("checkName");};
        dialog.show();
        if (test=="expired") {
            if (!wait([&] {
                for (auto *line : dialog.findChildren<QLabel *>()) if (line->text().contains("Access")) return true;
                return false;
            }) || !names().isEmpty() || update() || *invalid) return fail(__LINE__);
            continue;
        }
        if (!wait(ready) || update() || *count!=1 || *invalid) return fail(__LINE__);
        if (test=="replaced") {
            if (!names().isEmpty()) return fail(__LINE__);
            continue;
        }
        if (legacy) {
            const auto note=dialog.findChild<QLabel *>("checkNote");
            if (!note || !note->text().contains("Update the reporter") || !names().isEmpty()) return fail(__LINE__);
            continue;
        }
        if (names().size()!=rows.size()) return fail(__LINE__);
        refresh->click();
        if (!review() || !review()->text().contains("GitHub") || *count!=1) return fail(__LINE__);
        review()->reject();
        if (*count!=1) return fail(__LINE__);
        refresh->click();
        if (!review()) return fail(__LINE__);
        review()->button(QMessageBox::Yes)->click();
        if (!wait([&]{return refresh->isEnabled();}) || *count!=2 || *invalid || bool(update())!=local)
            return fail(__LINE__);
        QString geometry;
        auto *scroll=dialog.findChild<QScrollArea *>();
        auto *last=dialog.findChild<QLabel *>("checkNote");
        if (!scroll || !last) return fail(__LINE__);
        const auto readable=[&] {
            if (names().size()!=rows.size()) return false;
            if (scroll->widget()->height()>scroll->viewport()->height() &&
                (!scroll->verticalScrollBar()->isVisible() || scroll->verticalScrollBar()->maximum()<1)) {
                geometry=QString("report height=%1 viewport=%2 scroll range=%3")
                    .arg(scroll->widget()->height()).arg(scroll->viewport()->height()).arg(scroll->verticalScrollBar()->maximum());
                return false;
            }
            for (const auto *key : {"checkName","checkState","checkValue"}) {
                const auto cells=dialog.findChildren<QLabel *>(key);
                if (cells.size()!=rows.size()) return false;
                for (auto *cell : cells) {
                    const auto needed=cell->fontMetrics().height();
                    if (cell->isVisible() && cell->width()>0 && cell->height()>=needed) continue;
                    geometry=QString("%1 dialog=%2×%3 visible=%4 actual=%5 expected>=%6")
                        .arg(cell->objectName()).arg(dialog.width()).arg(dialog.height()).arg(cell->isVisible())
                        .arg(cell->height()).arg(needed);
                    return false;
                }
            }
            return true;
        };
        if (!wait(readable)) { qWarning()<<geometry; return fail(__LINE__); }
        if (!prefix.isEmpty() && !dialog.grab().save(prefix+"-doctor-"+test+".png")) return fail(__LINE__);
        dialog.resize(425,370);
        QCoreApplication::processEvents();
        if (!wait(readable)) { qWarning()<<geometry; return fail(__LINE__); }
        scroll->ensureWidgetVisible(last);
        if (!wait([&]{return scroll->viewport()->rect().contains(last->mapTo(scroll->viewport(),last->rect().center()));}))
            return fail(__LINE__);
        if (local) {
            update()->click();
            if (!review() || !review()->text().contains(pin) || !review()->text().contains("AgentMeter-0.9.0.AppImage") ||
                *count!=2) return fail(__LINE__);
            review()->button(QMessageBox::Yes)->click();
            if (!wait([&]{return refresh->isEnabled();}) || *count!=3 || update() || *invalid ||
                !dialog.findChild<QLabel *>("updatePath")) return fail(__LINE__);
        } else {
            dialog.revoke();
            if (!names().isEmpty() || refresh->isEnabled() || *count!=2) return fail(__LINE__);
        }
        dialog.reject();
    }
    return true;
}
} // namespace DeveloperChecksPanels
