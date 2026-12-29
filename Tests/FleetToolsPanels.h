#pragma once
#include "../Desktop/fleettools.h"
#include <atomic>

// Exercise the actual controller catalog against a synthetic read transport.
// No install, real SSH peer, provider check, device probe or folder scan.
namespace FleetToolsPanels {
inline int failureLine = 0;
template<class Wait, class Preview> bool run(Wait wait, Preview preview) {
    const auto failure = [](int line) {
        failureLine = line;
        qWarning() << "Managed tools assertion at line" << line;
        return false;
    };
    const auto catalog = Engine::query({"manage","tools","--json"});
    QFile file(QString::fromUtf8(STORAGE_PANEL_FIXTURE));
    if (!file.open(QIODevice::ReadOnly) || catalog.value("tools").toArray().isEmpty()) return failure(__LINE__);
    const auto data = QJsonDocument::fromJson(file.readAll()).object();
    struct State {
        std::atomic<int> live{0}, cache{0};
        std::atomic<bool> invalid{false}, changed{false}, expires{false}, hold{false};
        QSemaphore release;
    };
    const auto state = std::make_shared<State>();
    const auto request = [state,data,catalog](const QStringList &args) -> QJsonObject {
        const QString first(32,'a'), second(32,'b');
        const auto now = QDateTime::currentSecsSinceEpoch();
        if (args == QStringList{"manage","list","--json"}) {
            return {{"rows",QJsonArray{
                QJsonObject{{"host","demo"},{"machineID",first},{"platform","Linux"},{"state","fresh"},{"role","operator"}},
                QJsonObject{{"host","backup"},{"machineID",second},{"platform","Windows"},{"state","stale"}}}}};
        }
        const auto machine = args.value(2);
        const auto id = machine == "demo" ? first : second;
        if (args == QStringList{"manage","tools",machine,"--json"}) {
            auto value = catalog;
            value["host"] = machine;
            value["machineID"] = id;
            value["enrolled"] = true;
            value["reason"] = "Last report is stale. Cached access only.";
            value["controlRoute"] = machine == "demo";
            auto tools = QJsonArray();
            for (const auto &row : catalog.value("tools").toArray()) {
                auto item = row.toObject();
                item["access"] = "authorized";
                item["expiresAt"] = now + 600;
                tools.append(item);
            }
            value["tools"] = tools;
            return value;
        }
        const auto source = args.value(args.size()-2);
        const auto prefix = QStringList{"manage","inspect",machine};
        const auto suffix = QStringList{"--expected-id",id,"--source",source,"--json"};
        if (args.mid(0,3)!=prefix || args.mid(args.size()-5)!=suffix ||
            (machine!="demo" && machine!="backup") || (source!="live" && source!="cached")) {
            state->invalid = true;
            return {{"error","Unexpected route"}};
        }
        for (const auto *flag : {"--labels","--apply","--refresh","--start","--scan","--path"}) {
            if (args.contains(flag)) state->invalid = true;
        }
        if (source=="live") {
            if (machine!="demo") state->invalid = true;
            ++state->live;
            if (state->hold && !state->release.tryAcquire(1,5000)) state->invalid = true;
        } else ++state->cache;
        const bool writers = args.value(4)=="writers";
        const auto name = args.value(4).startsWith('-') ? args.value(3) :
            args.value(3) + " " + args.value(4);
        if (writers && (!args.contains("--until") || !args.contains("--by") || !args.contains("100")))
            state->invalid = true;
        if (name=="lab compare" && (!args.contains("--before") || !args.contains("--after") ||
                                   !args.contains("1.0") || !args.contains("1.1")))
            state->invalid = true;
        auto report = writers ? data.value("writerDetails").toObject() : data;
        const auto permission = name=="finance" ? "costs" : (name.startsWith("storage") ? "storage":"insights");
        report["tool"] = name;
        report["fleet"] = QJsonObject{{"host",machine},{"machineID",state->changed ? second : id},
            {"source",source},{"expiresAt",now+(state->expires ? 2:600)},{"sampledAt",now-300},
            {"stale",true},{"ageSeconds",300},{"platform","Linux"},{"version","0.8.0"},{"permission",permission}};
        report["display"] = QJsonObject{{"title","Monthly usage"},{"subtitle","Sample data"},
            {"partial",true},{"notes",QJsonArray{"Some samples are missing."}},
            {"rows",QJsonArray{QJsonObject{{"title","Observed usage"},{"value","16,204"},
                                          {"note","Measured tokens in the selected period"}}}}};
        if (name=="storage folders") {
            const QJsonObject folder{{"title","Folder 1"},{"value","16 GB"},{"actionKind","folder"},
                                     {"actionID",QString(32,'c')},{"note","Selected folder"}};
            report["display"] = QJsonObject{{"title","Build folders"},{"rows",QJsonArray{folder}}};
        }
        return report;
    };

    bool returned = false, actionOpened = false;
    FleetToolsPanel panel(nullptr,"","Storage","Overview",[&](bool access){
        if (access) actionOpened = true; else returned = true;
    },request);
    auto *machines = panel.findChild<QComboBox *>("fleetToolMachine");
    auto *sections = panel.findChild<QComboBox *>("fleetToolSection");
    auto *tools = panel.findChild<QComboBox *>("fleetToolSelector");
    auto *body = panel.findChild<QScrollArea *>("fleetToolBody");
    auto *age = panel.findChild<QLabel *>("fleetToolAge");
    auto *review = panel.findChild<QPushButton *>("fleetToolLive");
    auto *cache = panel.findChild<QPushButton *>("fleetToolCached");
    auto *back = panel.findChild<QPushButton *>("fleetToolBack");
    auto *note = panel.findChild<QLabel *>("fleetToolMessage");
    if (!machines || !sections || !tools || !body || !age || !review || !cache || !back || !note) return failure(__LINE__);
    panel.resize(900,650);
    panel.show();
    const auto ready = [&] { return cache->isEnabled() && body->isVisible() && body->widget()!=nullptr; };
    if (!wait([&] { return machines->count()==3; }) || state->cache || state->live) return failure(__LINE__);
    machines->setCurrentIndex(1);
    if (!wait(ready) || tools->currentData()!="storage" || !review->isEnabled() || state->live ||
        !age->text().contains("Cache") || !age->text().contains("Stale") ||
        !age->text().contains("Partial") || !age->text().contains("demo")) return failure(__LINE__);
    const auto fits = [&] {
        panel.resize(640,650);
        QCoreApplication::processEvents();
        if (panel.width()!=640 || panel.height()!=650 || body->horizontalScrollBar()->maximum()) return false;
        for (auto *control : panel.findChildren<QWidget *>(Qt::FindDirectChildrenOnly)) {
            if (!control->isVisible() || control->isWindow()) continue;
            if (!panel.rect().contains(control->geometry()) || control->width()<=0) return false;
            if (auto *button = qobject_cast<QPushButton *>(control)) {
                if (button->fontMetrics().horizontalAdvance(button->text())>button->width()) return false;
            }
        }
        return true;
    };
    if (!preview(panel,"managed-storage") || !fits()) return failure(__LINE__);
    for (const auto *name : {"storageMeasure","storageHealth","storageAddFolder","storageDiskAudit","storageRefresh"}) {
        const auto *button = body->widget()->findChild<QPushButton *>(name);
        if (button && (button->isVisible() || button->isEnabled())) return failure(__LINE__);
    }
    auto *explore = body->widget()->findChild<QPushButton *>("storageExplore");
    if (!explore || !explore->isVisible()) return failure(__LINE__);
    explore->click();
    if (!wait(ready) || tools->currentData()!="storage writers" || !back->isVisible() ||
        body->widget()->objectName()!="storageWriterDialog" || state->live) return failure(__LINE__);
    if (!preview(panel,"managed-writers") || !fits()) return failure(__LINE__);
    back->click();
    if (!wait(ready) || tools->currentData()!="storage") return failure(__LINE__);
    tools->setCurrentIndex(tools->findData("storage folders"));
    if (!wait(ready)) return failure(__LINE__);
    auto *schedule = body->widget()->findChild<QPushButton *>("fleetToolPrefill");
    if (!schedule || !schedule->isEnabled()) return failure(__LINE__);
    schedule->click();
    const auto action = panel.selectedAction();
    if (!actionOpened || action.operation!="folder-schedule" || action.record!=QString(32,'c') ||
        action.host!="demo" || state->live) return failure(__LINE__);
    const QJsonObject form{{"arguments",QJsonArray{"preview","demo","folder-schedule"}},
                           {"fields",QJsonArray{QJsonObject{{"label","Folder ID"}},QJsonObject{{"label","Hours"}}}}};
    QJsonObject machine{{"id","demo"},{"machineID",QString(32,'a')},{"actions",QJsonArray{form}}};
    const auto selected = action.prefill(machine);
    if (selected.value("expectedTarget")!=QString(32,'a') ||
        !selected.value("fields").toArray().at(0).toObject().value("locked").toBool()) return failure(__LINE__);
    machine["machineID"] = QString(32,'d');
    if (!action.prefill(machine).isEmpty()) return failure(__LINE__);
    const int seen = state->cache;
    const auto unavailable = tools->findData("local/Working directory consent");
    if (unavailable < 0) return failure(__LINE__);
    tools->setCurrentIndex(unavailable);
    if (review->isVisible() || cache->isVisible() || body->isVisible() || state->cache!=seen || state->live)
        return failure(__LINE__);
    sections->setCurrentText("Local AI");
    if (!wait(ready) || state->live) return failure(__LINE__);
    const auto compare = tools->findData("lab compare");
    if (compare>=0) {
        const int initial = state->cache;
        tools->setCurrentIndex(compare);
        auto *before = panel.findChild<QLineEdit *>("fleetToolBefore");
        auto *after = panel.findChild<QLineEdit *>("fleetToolAfter");
        if (!before || !after || !before->isVisible() || !after->isVisible() || cache->isEnabled() ||
            review->isEnabled()) return failure(__LINE__);
        before->setText("1.0");
        after->setText("--source live");
        after->textEdited(after->text());
        if (review->isEnabled() || cache->isEnabled() || state->cache!=initial) return failure(__LINE__);
        after->setText("1.1");
        after->textEdited(after->text());
        if (!review->isEnabled() || !cache->isEnabled() || state->cache!=initial) return failure(__LINE__);
        cache->click();
        if (!wait(ready) || state->invalid || state->live || !preview(panel,"managed-comparison")) return failure(__LINE__);
    }
    sections->setCurrentText("Usage");
    if (!wait(ready) || state->live) return failure(__LINE__);
    tools->setCurrentIndex(tools->findData("finance"));
    if (!wait(ready) || body->widget()->objectName()!="fleetToolTable" || !preview(panel,"managed-summary"))
        return failure(__LINE__);
    const auto confirm = [&](QMessageBox::StandardButton button) {
        review->click();
        auto *box = qobject_cast<QMessageBox *>(QApplication::activeModalWidget());
        if (!box || !box->text().contains(QString(32,'a')) || !box->text().contains("costs") ||
            !box->text().contains("demo") || box->defaultButton()!=box->button(QMessageBox::Cancel)) return false;
        box->button(button)->click();
        return true;
    };
    if (!confirm(QMessageBox::Cancel) || state->live) return failure(__LINE__);
    if (!confirm(QMessageBox::Yes) || !wait(ready) || state->live!=1 || !age->text().contains("Live read"))
        return failure(__LINE__);
    state->changed = true;
    cache->click();
    if (!wait([&] {return cache->isEnabled();}) || body->isVisible() || !note->text().contains("match"))
        return failure(__LINE__);
    state->changed = false;
    state->hold = true;
    if (!confirm(QMessageBox::Yes) || !wait([&]{return state->live==2;})) return failure(__LINE__);
    machines->setCurrentIndex(2);
    state->release.release();
    if (!wait(ready) || !age->text().contains("backup") || review->isEnabled()) return failure(__LINE__);
    state->expires = true;
    cache->click();
    if (!wait(ready) || !wait([&]{ return !body->isVisible() && note->text().contains("expired"); }))
        return failure(__LINE__);
    panel.findChild<QPushButton *>("fleetToolLocal")->click();
    return returned && !state->invalid && state->live==2;
}
}
