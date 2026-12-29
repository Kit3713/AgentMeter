#pragma once
#include "../Desktop/fleettools.h"
#include <atomic>
#include <cstdio>

// Exercise the actual controller catalog against a synthetic read transport.
// No install, real SSH peer, provider check, device probe or folder scan.
namespace FleetToolsPanels {
inline int failureLine = 0;

// Exercise the handoff into the actual local management form. Preview may
// only happen after Review, and declining Apply must leave the target alone.
template<class Wait> bool confirmSelection(Wait wait, const FleetToolAction &intent) {
    struct Result { std::atomic<int> contacts{0}, unexpected{0}; };
    const auto calls = std::make_shared<Result>();
    const bool restore = intent.operation=="restore-index" || intent.operation=="restore-finance";
    const bool retention = intent.operation=="index-retention";
    const bool admin = restore || retention;
    const bool finance = intent.operation=="restore-finance";
    const auto request = [calls,intent,admin,finance,retention](const QStringList &args)->QJsonObject {
        if (args==QStringList{"manage","panel"}) {
            const QJsonObject key{{"label",admin ? "Backup ID":"Managed folder ID"}};
            const QJsonObject budget{{"label","Time budget in ms"},{"value","5000"}};
            const QJsonObject days{{"label","Days or all"},{"value","all"}};
            const auto fields = retention ? QJsonArray{days} : admin ? QJsonArray{key} : QJsonArray{key,budget};
            const QJsonObject form{{"title",intent.title},
                {"arguments",QJsonArray{"preview","demo",intent.operation}},{"fields",fields}};
            const QJsonObject local{{"id","@local"},{"cells",QJsonArray{"This computer"}}};
            const QJsonObject machine{{"id","demo"},{"machineID",intent.machineID},{"cells",QJsonArray{"demo"}},
                                      {"role",admin ? "administrator":"operator"},{"actions",QJsonArray{form}}};
            const QJsonObject section{{"title","Machines"},{"headers",QJsonArray{"Machine"}},
                                      {"rows",QJsonArray{local,machine}}};
            return {{"sections",QJsonArray{section}}};
        }
        QStringList expected{"manage","preview","demo",intent.operation,retention ? QStringLiteral("30"):intent.record};
        if (!admin) expected << "5000";
        expected << "--expected-id" << intent.machineID;
        if (args==expected) {
            ++calls->contacts;
            QJsonObject reply{{"description",admin ? "Verified recovery copy":"One approved folder"},
                {"phase","prepared"},{"request",QString(32,'e')},{"operation",intent.operation},
                {"host","demo"},{"target",intent.machineID},{"value",args.at(4)},
                {"required",finance ? "finance-restore" : admin ? "archive-control":"storage-control"},
                {"expires",QDateTime::currentSecsSinceEpoch()+120}};
            if (finance) reply["financeRestore"] = QJsonObject{{"backupID",intent.record},{"kind","price-history"}};
            else if (admin) reply["archive"] = QJsonObject{{"events",100}};
            return reply;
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
            if (admin) {
                const QString label = finance ? "Restore cost data" : retention ? "Apply retention" : "Restore backup";
                declined = declined && box->icon()==QMessageBox::Warning && box->button(QMessageBox::Yes)->text()==label &&
                    box->informativeText().contains(finance ? "finance-restore":"archive-control") &&
                    (!restore || box->text().contains(intent.record));
            }
            box->button(QMessageBox::No)->click();
        } else {
            const auto inputs = dialog->findChildren<QLineEdit *>();
            if (retention) {
                prefilled = inputs.size()==1 && !inputs.first()->isReadOnly() && inputs.first()->text()=="all";
                if (prefilled) inputs.first()->setText("30");
            } else {
                prefilled = inputs.size()==(restore?1:2) && inputs.at(0)->isReadOnly() && inputs.at(0)->text()==intent.record;
                if (restore && prefilled) {
                    const auto *field = inputs.at(0);
                    prefilled = field->width() >= field->fontMetrics().horizontalAdvance(intent.record)+20;
                }
                if (!restore) prefilled = prefilled && inputs.at(1)->text()=="5000" && !inputs.at(1)->isReadOnly();
            }
            prefilled = prefilled && !calls->contacts;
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
    bool planWindows = false;
    for (const auto &raw : catalog.value("tools").toArray()) {
        const auto item = raw.toObject();
        if (item.value("name")!="finance") continue;
        planWindows = FleetFiltersDialog::fields(item).contains("--plan-windows") &&
            item.value("liveOnlySwitches").toArray().contains("--plan-windows") &&
            item.value("switchPermissions").toObject().value("--plan-windows").toArray()==QJsonArray{"costs","insights"};
    }
    if (!planWindows) return failure(__LINE__);
    QFile file(QString::fromUtf8(STORAGE_PANEL_FIXTURE));
    if (!file.open(QIODevice::ReadOnly) || catalog.value("tools").toArray().isEmpty()) return failure(__LINE__);
    const auto data = QJsonDocument::fromJson(file.readAll()).object();
    struct State {
        const qint64 start = QDateTime::currentSecsSinceEpoch();
        std::atomic<int> live{0}, cache{0};
        std::atomic<int> writerLimit{0};
        std::atomic<int> localChanges{0}, savedReads{0};
        std::atomic<int> exports{0};
        std::atomic<bool> wrongView{false}, useFilters{false}, administrator{false}, oldBackup{false};
        std::atomic<bool> invalid{false}, changed{false}, expires{false}, hold{false};
        QSemaphore release;
    };
    const auto state = std::make_shared<State>();
    const auto request = [state,data,catalog](const QStringList &args) -> QJsonObject {
        const QString first(32,'a'), second(32,'b');
        const auto now = state->expires ? QDateTime::currentSecsSinceEpoch() : state->start;
        if (args == QStringList{"manage","list","--json"}) {
            return {{"rows",QJsonArray{
                QJsonObject{{"host","demo"},{"machineID",first},{"platform","Linux"},{"state","fresh"},
                            {"role",state->administrator ? "administrator":"operator"}},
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
            QJsonArray ops{QJsonObject{{"name","disk-audit"},{"required","storage-control"},
                                      {"eligibleRole",true},{"requiresPreview",true}}};
            // Simulate an outdated eligibleRole flag. Inventory must still
            // reject the administrator-only action for an operator.
            for (const auto &op : QStringList{"index-retention","restore-index","restore-finance"}) {
                const bool finance = op=="restore-finance";
                const QJsonArray scopes = finance ? QJsonArray{"costs","costs-control","finance-restore"} :
                                                   QJsonArray{"insights","index-control","archive-control"};
                ops.append(QJsonObject{{"name",op},{"required",scopes.last()},{"requiresAll",scopes},
                                       {"eligibleRole",true},{"requiresPreview",true}});
            }
            value["actions"] = ops;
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
        if (writers) {
            if (!args.contains("--until") || !args.contains("--by")) state->invalid = true;
            state->writerLimit = args.contains("--limit") ? args.value(args.indexOf("--limit")+1).toInt() : 20;
        }
        if (name=="lab compare" && (!args.contains("--before") || !args.contains("--after") ||
                                   !args.contains("1.0") || !args.contains("1.1")))
            state->invalid = true;
        auto report = writers ? data.value("writerDetails").toObject() : data;
        if (args.contains("--timezone")) {
            report["timeZone"] = "UTC";
            report["selections"] = QJsonObject{{"--timezone","UTC"},{"--bucket","day"}};
        }
        const auto permission = name.startsWith("finance") ? "costs" : (name.startsWith("storage") ? "storage":"insights");
        report["tool"] = name;
        if (saved) { report["view"] = "weekly"; report["revision"] = state->wrongView ? pin:serial; }
        report["fleet"] = QJsonObject{{"host",machine},{"machineID",state->changed ? second : id},
            {"source",source},{"expiresAt",now+(state->expires ? 2:600)},{"sampledAt",now-300},
            {"stale",true},{"ageSeconds",300},{"platform","Linux"},{"version","0.8.0"},{"permission",permission}};
        if (name=="summary") {
            const auto captured = QDateTime::currentSecsSinceEpoch();
            auto info = report.value("fleet").toObject();
            info["sampledAt"] = captured;
            info["ageSeconds"] = 0;
            info["observedAt"] = captured-91;
            info["freshUntil"] = captured;
            info["stale"] = false;
            report["fleet"] = info;
        }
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
        if (name=="index status" || name=="finance backups") {
            auto info = report.value("fleet").toObject();
            const auto captured = QDateTime::currentSecsSinceEpoch();
            info["sampledAt"] = captured;
            info["ageSeconds"] = 0;
            info["freshUntil"] = captured+(state->oldBackup ? -1:150);
            info["stale"] = false;
            report["fleet"] = info;
            const bool finance = name=="finance backups";
            const QJsonObject row{{"title",finance ? "Price history":"Manual backup"},{"value","16 MB"},
                {"actionKind",finance ? "finance-backup":"backup"},{"actionID",QString(32,'c')},
                {"note","Backup ID "+QString(32,'c')}};
            report["display"] = QJsonObject{{"title",finance ? "Cost backups":"Archive status"},{"rows",QJsonArray{row}}};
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
    const auto layoutFailure = [&](const char *stage,const QWidget *control=nullptr) {
        // Emit only fixed test labels and measurements. Windows GUI apps
        // can lose stderr, so leave the same bounded note in the test home.
        const QRect box = control ? control->geometry() : QRect();
        const QString widget = control ? control->objectName() : QStringLiteral("panel");
        const int text = control && qobject_cast<const QPushButton *>(control)
            ? control->fontMetrics().horizontalAdvance(static_cast<const QPushButton *>(control)->text()) : 0;
        const auto note = QStringLiteral("stage=%1 section=%2 report=%3 widget=%4 panel=%5x%6 hint=%7 min=%8 viewport=%9x%10 "
                                         "scrollX=%11 box=%12,%13,%14,%15 text=%16 refresh=%17")
            .arg(QString::fromLatin1(stage)).arg(sections->currentIndex()).arg(tools->currentIndex())
            .arg(widget.left(30)).arg(panel.width()).arg(panel.height()).arg(panel.minimumSizeHint().width())
            .arg(panel.minimumWidth()).arg(body->viewport()->width()).arg(body->viewport()->height())
            .arg(body->horizontalScrollBar()->maximum()).arg(box.x()).arg(box.y()).arg(box.width()).arg(box.height())
            .arg(text).arg(cache->fontMetrics().horizontalAdvance("Refresh")).toLatin1().left(250);
        std::fprintf(stderr,"Managed layout failure %s\n",note.constData());
        const auto home = qEnvironmentVariable("AGENTMETER_TEST_HOME");
        if (!home.isEmpty() && QFileInfo::exists(home+"/.agentmeter-test")) {
            QFile receipt(home+"/panel-layout-failure");
            if (receipt.open(QIODevice::WriteOnly | QIODevice::NewOnly)) receipt.write(note);
            const auto output = qEnvironmentVariable("AGENTMETER_TEST_VIEW");
            if (!output.isEmpty()) panel.grab().save(output+"-managed-layout-rejected.png");
        }
        return false;
    };
    const auto narrow = [&](int requestedHeight) {
        panel.resize(640,requestedHeight);
        QCoreApplication::processEvents();
        // A native Windows runner can cap height to the usable desktop at
        // high DPI. Require the complete width and inspect the actual space.
        if (panel.width()!=640) return layoutFailure("width");
        if (panel.height()<=0 || panel.height()>requestedHeight) return layoutFailure("height");
        if (!body->isVisible() || body->viewport()->height()<2*body->fontMetrics().lineSpacing())
            return layoutFailure("report-height",body);
        if (body->horizontalScrollBar()->maximum()) return layoutFailure("horizontal-scroll",body);
        QList<QRect> occupied;
        for (auto *control : panel.findChildren<QWidget *>(Qt::FindDirectChildrenOnly)) {
            if (!control->isVisible() || control->isWindow()) continue;
            const auto box = control->geometry();
            if (box.isEmpty() || !panel.rect().contains(box)) return layoutFailure("containment",control);
            for (const auto &other : std::as_const(occupied))
                if (box.intersects(other)) return layoutFailure("overlap",control);
            occupied << box;
            if (auto *button = qobject_cast<QPushButton *>(control)) {
                if (button->fontMetrics().horizontalAdvance(button->text())>button->width())
                    return layoutFailure("clipped-button",button);
            }
        }
        return true;
    };
    const auto fits = [&] {
        // Windows asks the expanded window for its minimum before delivering
        // resizeEvent. Exercise that constraint on every platform.
        panel.resize(1050,650);
        QCoreApplication::processEvents();
        if (panel.minimumSizeHint().width()>640 || panel.minimumWidth()>640)
            return layoutFailure("wide-minimum");
        return narrow(650) && narrow(490);
    };
    if (!preview(panel,"managed-storage")) return failure(__LINE__);
    if (!fits()) return failure(__LINE__);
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
    if (!previewView || !previewView->text().contains("weekly") ||
        !previewView->text().contains("explicitly grant this controller storage")) return failure(__LINE__);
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
    auto *rows = panel.findChild<QComboBox *>("fleetToolLimit");
    if (!rows || !rows->isVisible() || rows->currentData()!=100 || state->writerLimit!=100) return failure(__LINE__);
    for (const int count : {50,20}) {
        rows->setCurrentIndex(rows->findData(count));
        if (!wait(ready) || state->writerLimit!=count || state->live || !fits()) return failure(__LINE__);
    }
    back->click();
    if (!wait(ready) || tools->currentData()!="storage") return failure(__LINE__);
    tools->setCurrentIndex(tools->findData("storage folders"));
    if (!wait(ready)) return failure(__LINE__);
    auto *schedule = body->widget()->findChild<QPushButton *>("fleetToolPrefill");
    auto *scan = body->widget()->findChild<QPushButton *>("fleetToolFolderScan");
    if (!schedule || !schedule->isEnabled() || !scan || !scan->isEnabled()) return failure(__LINE__);
    scan->click();
    if (!actionOpened || panel.selectedAction().operation!="folder-scan" || state->live) return failure(__LINE__);
    if (!confirmSelection(wait,panel.selectedAction())) return failure(__LINE__);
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
        const auto nativeBuild = QStringLiteral("b123456789-") + QString(40,'a');
        before->setText("b4200-abcdef12");
        after->setText(nativeBuild);
        after->textEdited(after->text());
        if (after->text()!=nativeBuild || !review->isEnabled() || !cache->isEnabled() ||
            state->cache!=initial) return failure(__LINE__);
        after->setText(nativeBuild + "f");
        after->textEdited(after->text());
        if (review->isEnabled() || cache->isEnabled() || state->cache!=initial) return failure(__LINE__);
        before->setText("1.0");
        after->setText("1.1");
        after->textEdited(after->text());
        if (!review->isEnabled() || !cache->isEnabled() || state->cache!=initial) return failure(__LINE__);
        cache->click();
        if (!wait(ready) || state->invalid || state->live || !preview(panel,"managed-comparison") || !fits())
            return failure(__LINE__);
    }
    sections->setCurrentText("Activity");
    if (!wait(ready) || tools->currentData()!="summary" || !age->text().contains("Stale") ||
        !age->text().contains("1 min ago") || !age->toolTip().contains("Observed")) return failure(__LINE__);
    sections->setCurrentText("Diagnostics");
    if (!wait(ready) || tools->findData("index status")<0) return failure(__LINE__);
    tools->setCurrentIndex(tools->findData("index status"));
    const auto restoreButton = [&] { return body->widget()->findChild<QPushButton *>("fleetToolRestore"); };
    const auto retentionAction = [&]()->QAction * {
        actions->menu()->aboutToShow();
        const auto roots = actions->menu()->actions();
        for (auto *entry : roots) {
            if (!entry->menu()) continue;
            const auto children = entry->menu()->actions();
            for (auto *item : children)
                if (item->objectName()=="fleetShortcut-index-retention") return item;
        }
        return nullptr;
    };
    if (!wait(ready) || !restoreButton() || restoreButton()->isEnabled()) return failure(__LINE__);
    auto *blocked = retentionAction();
    if (!blocked || blocked->isEnabled()) return failure(__LINE__);
    state->administrator = true;
    auto *reload = panel.findChild<QPushButton *>("fleetToolReload");
    if (!reload || !reload->isEnabled()) return failure(__LINE__);
    reload->click();
    if (!wait(ready) || !restoreButton() || !restoreButton()->isEnabled()) return failure(__LINE__);
    auto *retention = retentionAction();
    if (!retention || !retention->isEnabled()) return failure(__LINE__);
    actionOpened = false;
    retention->trigger();
    if (!actionOpened || panel.selectedAction().operation!="index-retention" ||
        !confirmSelection(wait,panel.selectedAction())) return failure(__LINE__);
    for (bool finance : {false,true}) {
        if (finance) {
            sections->setCurrentText("Usage");
            if (!wait(ready) || tools->findData("finance backups")<0) return failure(__LINE__);
            tools->setCurrentIndex(tools->findData("finance backups"));
        }
        if (!wait(ready) || !restoreButton() || !restoreButton()->isEnabled() ||
            !preview(panel,finance ? "managed-cost-backups":"managed-archive") || !fits()) return failure(__LINE__);
        actionOpened = false;
        restoreButton()->click();
        const auto restore = panel.selectedAction();
        if (!actionOpened || restore.operation!=(finance ? "restore-finance":"restore-index") ||
            restore.record!=QString(32,'c') || state->live || !confirmSelection(wait,restore)) return failure(__LINE__);
        const QStringList pinned{"preview","demo",restore.operation,restore.record,"--expected-id",restore.machineID};
        const QJsonObject wrong{{"operation",finance ? "restore-index":"restore-finance"},
            {"target",restore.machineID},{"host","demo"},{"value",restore.record},{"request",QString(32,'e')}};
        if (FleetToolAction::matchesPreview(wrong,pinned)) return failure(__LINE__);
        state->oldBackup = true;
        cache->click();
        if (!wait(ready) || !restoreButton() || restoreButton()->isEnabled() || !age->text().contains("Stale"))
            return failure(__LINE__);
        state->oldBackup = false;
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
        if (!box || !box->text().contains(QString(32,'a')) || !box->text().contains("explicitly grant this controller costs") ||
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
