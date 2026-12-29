#pragma once
#include "../Desktop/fleettools.h"
#include <atomic>

// Exercise the actual controller catalog against a synthetic read transport.
// No install, real SSH peer, provider check, device probe or folder scan.
namespace FleetToolsPanels {
inline int failureLine = 0;

// Exercise the handoff into the actual local management form. Preview may
// only happen after Review, and declining Apply must leave the target alone.
template<class Wait> bool confirmFolder(Wait wait, const FleetToolAction &intent) {
    struct Result { std::atomic<int> contacts{0}, unexpected{0}; };
    const auto calls = std::make_shared<Result>();
    const auto request = [calls,intent](const QStringList &args)->QJsonObject {
        if (args==QStringList{"manage","panel"}) {
            const QJsonObject key{{"label","Managed folder ID"}};
            const QJsonObject budget{{"label","Time budget in ms"},{"value","5000"}};
            const QJsonObject form{{"title","Measure a registered folder"},
                {"arguments",QJsonArray{"preview","demo","folder-scan"}},{"fields",QJsonArray{key,budget}}};
            const QJsonObject local{{"id","@local"},{"cells",QJsonArray{"This computer"}}};
            const QJsonObject machine{{"id","demo"},{"machineID",intent.machineID},{"cells",QJsonArray{"demo"}},
                                      {"actions",QJsonArray{form}}};
            const QJsonObject section{{"title","Machines"},{"headers",QJsonArray{"Machine"}},
                                      {"rows",QJsonArray{local,machine}}};
            return {{"sections",QJsonArray{section}}};
        }
        if (args==QStringList{"manage","preview","demo","folder-scan",intent.record,"5000","--expected-id",intent.machineID}) {
            ++calls->contacts;
            return {{"description","One approved folder"},{"phase","prepared"},{"request","sample-ticket"},
                    {"expires",QDateTime::currentSecsSinceEpoch()+120}};
        }
        ++calls->unexpected;
        return {{"error","Unexpected synthetic action."}};
    };
    FleetControlPanel management(nullptr,request);
    bool prefilled = false, declined = false;
    QTimer decide;
    QObject::connect(&decide,&QTimer::timeout,&management,[&] {
        auto *dialog = qobject_cast<QDialog *>(QApplication::activeModalWidget());
        if (!dialog || dialog->parentWidget()!=&management) return;
        if (auto *box = qobject_cast<QMessageBox *>(dialog)) {
            declined = prefilled && calls->contacts==1 && box->defaultButton()==box->button(QMessageBox::No);
            box->button(QMessageBox::No)->click();
        } else {
            const auto inputs = dialog->findChildren<QLineEdit *>();
            prefilled = inputs.size()==2 && inputs.at(0)->isReadOnly() && inputs.at(0)->text()==intent.record &&
                inputs.at(1)->text()=="5000" && !inputs.at(1)->isReadOnly() && !calls->contacts;
            if (prefilled) dialog->accept(); else dialog->reject();
        }
    });
    decide.start(std::chrono::milliseconds(5));
    management.selectMachine("demo",intent);
    management.show();
    return wait([&] { return declined && management.readyForTest(); }) && !calls->unexpected && calls->contacts==1;
}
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
        const qint64 start = QDateTime::currentSecsSinceEpoch();
        std::atomic<int> live{0}, cache{0};
        std::atomic<int> localChanges{0}, savedReads{0};
        std::atomic<int> exports{0};
        std::atomic<bool> wrongView{false}, useFilters{false};
        std::atomic<bool> invalid{false}, changed{false}, expires{false}, hold{false};
        QSemaphore release;
    };
    const auto state = std::make_shared<State>();
    const auto request = [state,data,catalog](const QStringList &args) -> QJsonObject {
        const QString first(32,'a'), second(32,'b');
        const auto now = state->expires ? QDateTime::currentSecsSinceEpoch() : state->start;
        if (args == QStringList{"manage","list","--json"}) {
            return {{"rows",QJsonArray{
                QJsonObject{{"host","demo"},{"machineID",first},{"platform","Linux"},{"state","fresh"},{"role","operator"}},
                QJsonObject{{"host","backup"},{"machineID",second},{"platform","Windows"},{"state","stale"}}}}};
        }
        const auto serial = QString(32,'e'), pin = QString(32,'d');
        if (args == QStringList{"manage","views","--host","demo","--expected-id",first,"--json"}) {
            const auto view = QJsonObject{{"host","demo"},{"name","weekly"},{"revision",serial},
                {"machineID",first},{"tool","storage"},{"state","ready"},
                {"arguments",QJsonArray{"storage","--since","7d"}}};
            auto unrelated = view;
            unrelated["machineID"] = second;
            unrelated["name"] = "other";
            QJsonArray rows{unrelated};
            if (state->localChanges==1) rows.append(view);
            return {{"rows",rows}};
        }
        if (args.value(1)=="save-view") {
            const auto apply = args.contains("--apply");
            QStringList expected{"manage","save-view","weekly","demo","storage","--since","7d","--expected-id",first};
            if (apply) expected << "--enrollment-revision" << pin << "--apply";
            expected << "--json";
            if (args!=expected || state->localChanges) state->invalid = true;
            if (apply) ++state->localChanges;
            return {{"name","weekly"},{"host","demo"},{"machineID",first},{"tool","storage"},
                {"arguments",QJsonArray{"storage","--since","7d"}},{"enrollmentRevision",pin},{"applied",apply}};
        }
        if (args.value(1)=="remove-view") {
            const bool apply = args.contains("--apply");
            QStringList expected{"manage","remove-view","weekly","--expected-id",first,"--revision",serial};
            if (apply) expected << "--apply";
            expected << "--json";
            if (args!=expected || state->localChanges!=1) state->invalid = true;
            if (apply) ++state->localChanges;
            return {{"name","weekly"},{"revision",serial},{"applied",apply}};
        }
        const bool saved = args.value(1)=="open-view";
        const auto machine = saved ? QStringLiteral("demo") : args.value(2);
        const auto id = machine == "demo" ? first : second;
        if (args == QStringList{"manage","tools",machine,"--json"}) {
            auto value = catalog;
            value["host"] = machine;
            value["machineID"] = id;
            value["enrolled"] = true;
            value["reason"] = "Last report is stale. Cached access only.";
            value["controlRoute"] = machine == "demo";
            value["actions"] = QJsonArray{QJsonObject{{"name","disk-audit"},{"required","storage-control"},
                                                     {"eligibleRole",true},{"requiresPreview",true}}};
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
        const bool csv = args.last()=="--csv";
        const auto suffix = QStringList{"--expected-id",id,"--source",source,csv ? "--csv":"--json"};
        if (csv) {
            if (source!="cached") state->invalid = true;
            ++state->exports;
        }
        if (saved) {
            if (args!=QStringList{"manage","open-view","weekly","--revision",serial}+suffix ||
                state->localChanges!=1) state->invalid = true;
            if (!csv) ++state->savedReads;
        }
        if ((!saved && args.mid(0,3)!=prefix) || args.mid(args.size()-5)!=suffix ||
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
        const auto name = saved ? QStringLiteral("storage") : args.value(4).startsWith('-') ? args.value(3) :
            args.value(3) + " " + args.value(4);
        if (args.contains("--bucket")) {
            state->useFilters = args.value(args.indexOf("--bucket")+1)=="day" && args.contains("--timezone") &&
                args.value(args.indexOf("--timezone")+1)=="UTC";
        }
        if (writers && (!args.contains("--until") || !args.contains("--by") || !args.contains("100")))
            state->invalid = true;
        if (name=="lab compare" && (!args.contains("--before") || !args.contains("--after") ||
                                   !args.contains("1.0") || !args.contains("1.1")))
            state->invalid = true;
        auto report = writers ? data.value("writerDetails").toObject() : data;
        if (args.contains("--timezone")) {
            report["timeZone"] = "UTC";
            report["selections"] = QJsonObject{{"--timezone","UTC"},{"--bucket","day"}};
        }
        const auto permission = name=="finance" ? "costs" : (name.startsWith("storage") ? "storage":"insights");
        report["tool"] = name;
        if (saved) { report["view"] = "weekly"; report["revision"] = state->wrongView ? pin:serial; }
        report["fleet"] = QJsonObject{{"host",machine},{"machineID",state->changed ? second : id},
            {"source",source},{"expiresAt",now+(state->expires ? 2:600)},{"sampledAt",now-300},
            {"stale",true},{"ageSeconds",300},{"platform","Linux"},{"version","0.8.0"},{"permission",permission}};
        if (csv) {
            report["csv"] = state->wrongView ? "mismatched\n" : "machine,source\ndemo,cached\n";
            return report;
        }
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
    QTemporaryDir output;
    if (!output.isValid()) return failure(__LINE__);
    QString exportPath;
    FleetToolsPanel panel(nullptr,"","Storage","Overview",[&](bool access){
        if (access) actionOpened = true; else returned = true;
    },request,[&](QWidget *,const QString &name){
        exportPath = output.filePath(name);
        return exportPath;
    });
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
        // Windows asks the expanded window for its minimum before delivering
        // resizeEvent. Exercise that constraint on every platform.
        panel.resize(1050,650);
        QCoreApplication::processEvents();
        if (panel.minimumSizeHint().width()>640 || panel.minimumWidth()>640) {
            qWarning()<<"Managed wide layout cannot shrink"<<panel.minimumSizeHint()<<panel.minimumSize();
            return false;
        }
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
    auto *views = panel.findChild<QPushButton *>("fleetToolViews");
    auto *exitView = panel.findChild<QPushButton *>("fleetToolExitView");
    if (!views || !exitView || !views->isEnabled()) return failure(__LINE__);
    views->click();
    auto *dialog = qobject_cast<QDialog *>(QApplication::activeModalWidget());
    if (!dialog || !wait([&] { return dialog->isEnabled(); })) return failure(__LINE__);
    auto *list = dialog->findChild<QListWidget *>("fleetSavedRows");
    auto *name = dialog->findChild<QLineEdit *>("fleetSavedName");
    auto *save = dialog->findChild<QPushButton *>("fleetSavedAdd");
    auto *remove = dialog->findChild<QPushButton *>("fleetSavedRemove");
    auto *apply = dialog->findChild<QPushButton *>("fleetSavedApply");
    auto *cancel = dialog->findChild<QPushButton *>("fleetSavedCancel");
    auto *open = dialog->findChild<QPushButton *>("fleetSavedOpen");
    if (!list || list->count() || !name || !save || !remove || !apply || !cancel || !open) return failure(__LINE__);
    name->setText("--source");
    if (save->isEnabled()) return failure(__LINE__);
    name->setText("weekly");
    save->click();
    if (!wait([&] { return apply->isVisible(); }) || state->invalid || state->localChanges) return failure(__LINE__);
    apply->click();
    if (!wait([&] { return dialog->isEnabled() && list->count()==1; }) || state->localChanges!=1)
        return failure(__LINE__);
    remove->click();
    if (!wait([&] { return apply->isVisible(); }) || state->invalid || state->localChanges!=1) return failure(__LINE__);
    cancel->click();
    open->click();
    if (!wait(ready) || !exitView->isVisible() || state->savedReads!=1 || state->live || !fits())
        return failure(__LINE__);
    auto *csv = panel.findChild<QPushButton *>("fleetToolCSV");
    if (!csv || !csv->isVisible() || !csv->isEnabled()) return failure(__LINE__);
    csv->click();
    if (!wait(ready) || state->exports!=1 || state->live || state->invalid ||
        exportPath!=output.filePath("AgentMeter-storage.csv")) return failure(__LINE__);
    const auto content = [&] {
        QFile file(exportPath);
        return file.open(QIODevice::ReadOnly) ? file.readAll() : QByteArray();
    };
    if (content()!="machine,source\ndemo,cached\n") return failure(__LINE__);
    review->click();
    auto *previewView = qobject_cast<QMessageBox *>(QApplication::activeModalWidget());
    if (!previewView || !previewView->text().contains("weekly")) return failure(__LINE__);
    previewView->button(QMessageBox::Cancel)->click();
    state->wrongView = true;
    csv->click();
    if (!wait(ready) || state->exports!=2 || state->live || !note->text().contains("changed") ||
        content()!="machine,source\ndemo,cached\n") return failure(__LINE__);
    cache->click();
    if (!wait([&] {return cache->isEnabled();}) || body->isVisible() || state->savedReads!=2 ||
        state->live || !note->text().contains("match")) return failure(__LINE__);
    state->wrongView = false;
    exitView->click();
    if (!wait(ready) || state->invalid || state->live) return failure(__LINE__);
    auto *filterButton = panel.findChild<QPushButton *>("fleetToolFilters");
    if (!filterButton || !filterButton->isVisible()) return failure(__LINE__);
    filterButton->click();
    auto *editor = qobject_cast<QDialog *>(QApplication::activeModalWidget());
    if (!editor || editor->objectName()!="fleetFilters") return failure(__LINE__);
    auto *bucket = editor->findChild<QComboBox *>("fleetFilter--bucket");
    auto *zone = editor->findChild<QComboBox *>("fleetFilter--timezone");
    auto *use = editor->findChild<QPushButton *>("fleetFiltersUse");
    auto *custom = editor->findChild<QCheckBox *>("fleetCustomPeriod");
    auto *start = editor->findChild<QDateTimeEdit *>("fleetCustomStart");
    auto *end = editor->findChild<QDateTimeEdit *>("fleetCustomEnd");
    if (!bucket || !zone || !use || !custom || !start || !end) return failure(__LINE__);
    custom->setChecked(true);
    start->setDateTime(end->dateTime());
    if (use->isEnabled()) return failure(__LINE__);
    start->setDateTime(end->dateTime().addDays(-7));
    if (!use->isEnabled()) return failure(__LINE__);
    custom->setChecked(false);
    bucket->setCurrentIndex(bucket->findData("day"));
    zone->setCurrentIndex(zone->findData("UTC"));
    use->click();
    if (!wait(ready) || !state->useFilters || state->live || !fits()) return failure(__LINE__);
    for (const auto *name : {"storageMeasure","storageHealth","storageAddFolder","storageDiskAudit","storageRefresh"}) {
        const auto *button = body->widget()->findChild<QPushButton *>(name);
        if (button && (button->isVisible() || button->isEnabled())) return failure(__LINE__);
    }
    auto *explore = body->widget()->findChild<QPushButton *>("storageExplore");
    if (!explore || !explore->isVisible()) return failure(__LINE__);
    explore->click();
    if (!wait(ready) || tools->currentData()!="storage writers" || !back->isVisible() ||
        body->widget()->objectName()!="storageWriterDialog" || state->live || !state->useFilters) return failure(__LINE__);
    if (!preview(panel,"managed-writers") || !fits()) return failure(__LINE__);
    back->click();
    if (!wait(ready) || tools->currentData()!="storage") return failure(__LINE__);
    tools->setCurrentIndex(tools->findData("storage folders"));
    if (!wait(ready)) return failure(__LINE__);
    auto *schedule = body->widget()->findChild<QPushButton *>("fleetToolPrefill");
    auto *scan = body->widget()->findChild<QPushButton *>("fleetToolFolderScan");
    if (!schedule || !schedule->isEnabled() || !scan || !scan->isEnabled()) return failure(__LINE__);
    scan->click();
    if (!actionOpened || panel.selectedAction().operation!="folder-scan" || state->live) return failure(__LINE__);
    if (!confirmFolder(wait,panel.selectedAction())) return failure(__LINE__);
    actionOpened = false;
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
    auto *actions = panel.findChild<QPushButton *>("fleetToolActions");
    if (!actions || !actions->isVisible() || !actions->menu()) return failure(__LINE__);
    actions->menu()->aboutToShow();
    auto *audit = actions->menu()->findChild<QAction *>("fleetShortcut-disk-audit");
    if (!audit || !audit->isEnabled()) return failure(__LINE__);
    actionOpened = false;
    audit->trigger();
    if (!actionOpened || state->live || panel.selectedAction().operation!="disk-audit") return failure(__LINE__);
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
        if (!wait(ready) || state->invalid || state->live || !preview(panel,"managed-comparison") || !fits())
            return failure(__LINE__);
    }
    sections->setCurrentText("Usage");
    if (!wait(ready) || state->live) return failure(__LINE__);
    tools->setCurrentIndex(tools->findData("finance"));
    if (!wait(ready) || body->widget()->objectName()!="fleetToolTable" || !preview(panel,"managed-summary") || !fits())
        return failure(__LINE__);
    if (csv->isVisible()) return failure(__LINE__);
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
