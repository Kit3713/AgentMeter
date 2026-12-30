#pragma once
#include "../Desktop/fleettools.h"
#include <atomic>
#include <cstdio>

// Synthetic additions are kept separate from the older shared fixture.
// No filesystem walks, device probes or agent connections are permitted.
namespace StorageEvidencePanels {
// Windows may route Qt warnings to the debugger. Preserve the first
// assertion in the isolated runner's bounded, synthetic-only receipt.
inline bool assertionFailure(int line, bool managed, const QByteArray &detail = {}) {
    auto note = QByteArray(managed ? "stage=managed-storage line=" : "stage=storage line=") + QByteArray::number(line);
    if (!detail.isEmpty()) note += " " + detail;
    note.truncate(250);
    std::fprintf(stderr,"Storage assertion failed %s\n",note.constData());
    const auto home = qEnvironmentVariable("AGENTMETER_TEST_HOME");
    if (!home.isEmpty() && QFileInfo::exists(home+"/.agentmeter-test")) {
        QFile receipt(home+"/panel-layout-failure");
        if (receipt.open(QIODevice::WriteOnly | QIODevice::NewOnly)) receipt.write(note);
    }
    return false;
}

inline QJsonObject report(QJsonObject sample, bool managed, bool resume) {
    const auto from = sample.value("from");
    auto summary = sample.value("summary").toObject();
    summary["missingProcessSamples"] = 12;
    summary["lostProcessEndpoints"] = 7;
    summary["lostChildEndpoints"] = 4;
    summary["endpointCoveragePartial"] = true;
    sample["summary"] = summary;
    sample["ioSource"] = "Linux paired task storage counters";
    sample["timeZone"] = "UTC";
    auto devices = sample.value("devices").toObject();
    auto drive = devices.value("devices").toArray().first().toObject();
    drive["percentUsed"] = 10;
    drive["ageSeconds"] = 30;
    drive["availableSparePct"] = 8;
    drive["spareMarginPoints"] = -2;
    drive["criticalWarning"] = 1;
    drive["criticalWarningReasons"] = QJsonArray{"Available spare below threshold"};
    drive["health"] = "warning";
    drive["hostWriteCommandsExact"] = "18446744073709551617";
    drive["powerCycles"] = 72;
    drive["enduranceWindow"] = QJsonObject{{"from",from},{"until",drive.value("sampledAt")},{"samples",8},
        {"firstPercentUsed",10},{"lastPercentUsed",10},{"changePoints",0}};
    drive["writeTrend"] = QJsonObject{{"state","measured"},{"from",from},{"until",drive.value("sampledAt")},
        {"samples",8},{"seconds",604770},{"hostBytesWritten",1512000000000LL},{"averageHostWriteBytesPerDay",216010714817LL}};
    drive["change"] = QJsonObject{{"state","measured"},{"previousAt",1798415910},{"seconds",60},
        {"hostBytesWritten",0},{"hostBytesWrittenLower",0},{"hostBytesWrittenUpper",511488},
        {"hostWriteCommands",2},{"powerCycles",0}};
    devices["devices"] = QJsonArray{drive};
    devices["alerts"] = QJsonObject{{"current",1},{"historical",0}};
    sample["devices"] = devices;
    auto footprint = sample.value("footprint").toObject();
    const QJsonObject observed{{"from",1797811201},{"until",1798324201},{"wholeSamples",true},{"samples",3500},{"ioKind","storage"},
        {"hostWriteBytes",703000000000LL},{"aiWriteBytes",264000000000LL},{"directWriteBytes",91000000000LL},
        {"childWriteBytes",173000000000LL},{"coveragePct",84.5},{"observerCoveragePct",70.5},
        {"measuredSeconds",433485},{"observerSeconds",361665},{"partial",true},{"missingProcessSamples",17},
        {"legacySamples",8},{"directOnly",true},{"comparison","inclusive-children"}};
    const QJsonObject peak{{"from",from},{"until",1798324200},{"homeUsedChangeBytes",24000000000LL},
        {"toolChangeBytes",6000000000LL},{"gapBytes",18000000000LL},{"scopeVerified",false},{"observed",observed}};
    footprint["balance"] = QJsonObject{{"state","reported"},{"from",from},{"until",footprint.value("at")},
        {"samples",4},{"homeUsedChangeBytes",2000000000LL},{"toolChangeBytes",4000000000LL},
        {"gapBytes",-2000000000LL},{"stale",true},{"scopeVerified",false},{"peak",peak}};
    const QJsonObject weights{{"name","GGUF weights"},{"files",4},{"allocatedBytes",4096},{"logicalBytes",8100},
                              {"growthBytes",-2048},{"logicalGrowthBytes",-1024}};
    const QJsonObject model{{"scope","models"},{"source","file-metadata"},{"at",1798324200},{"baselineAt",1797811200},
                            {"partial",false},{"rows",QJsonArray{weights}},
                            {"writers",QJsonObject{{"from",1797811201},{"until",1798324201},{"wholeSamples",true}}}};
    auto inventory = footprint.value("rows").toArray();
    inventory.append(QJsonObject{{"label","LM Studio"},{"allocatedBytes",4096},{"category","Models"},
                                 {"state","reported"},{"retained",model}});
    footprint["rows"] = inventory;
    sample["footprint"] = footprint;
    auto entry = sample.value("folders").toObject().value("folders").toArray().first().toObject();
    if (managed) {
        entry["id"] = QString(32,'a');
        // Even a legacy or unexpected plaintext label stays out of the
        // managed view. Only rank and measured storage should be visible.
        entry["largest"] = QJsonArray{QJsonObject{{"name","synthetic-private-folder"},
            {"allocatedBytes",71000000000LL},{"allocatedGrowthBytes",28000000000LL}}};
    }
    QJsonObject build{{"name",".build"},{"files",450},{"createdBytes",4000000000LL},
        {"allocatedBytes",7000000000LL},{"unchangedBytes",3000000000LL},{"changedBytes",900000000},
        {"privateBytes",QJsonValue::Null}};
    if (!resume) build["growthBytes"] = -1500000000;
    const QJsonObject target{{"name","Cargo build"},{"files",110},{"createdBytes",0},{"allocatedBytes",1000000000}};
    QJsonObject analysis{{"state",resume ? "in-progress" : "reported"},{"resumable",resume},
        {"from",from},{"until",1798324200},{"startedAt",1798415810},{"sampledAt",1798415910},{"entries",570},
        {"passes",2},{"allocatedBytes",8000000000LL},{"createdBytes",4000000000LL},{"unchangedBytes",3000000000LL},
        {"changedBytes",900000000},{"unknownCreatedBytes",1000000000},{"coveragePct",87.5},{"privateBytes",QJsonValue::Null},
        {"basis","footprint"},{"rows",QJsonArray{build,target}}};
    if (!resume) analysis["baselineAt"] = 1797812200;
    entry["analysis"] = analysis;
    entry["retained"] = QJsonObject{{"scope","project"},{"source","file-metadata"},{"at",1798415910},{"partial",true},
        {"rows",QJsonArray{QJsonObject{{"name","Git object packs"},{"files",7},{"logicalBytes",8765},{"allocatedBytes",8192}}}}};
    sample["folders"] = QJsonObject{{"folders",QJsonArray{entry}}};
    return sample;
}

inline QString text(const QWidget *panel,const char *name) {
    const auto *item = panel->findChild<QLabel *>(name);
    return item && item->isVisible() ? item->text() : QString();
}

inline QString details(QWidget *panel,const char *name) {
    auto *button = panel->findChild<QPushButton *>(name);
    if (!button || !button->isVisible()) return {};
    button->click();
    auto *page = QApplication::activeModalWidget();
    if (!page) return {};
    auto *body = page->findChild<QPlainTextEdit *>("storageDetailsText");
    const auto value = body ? body->toPlainText() : QString();
    page->close();
    QCoreApplication::processEvents();
    return value;
}

inline QStringList peakWriterArgs(bool labels, bool whole = true) {
    QStringList args{"storage","writers","--since","1797811201","--until","1798324201","--by","chain"};
    if (whole) args << "--whole-samples";
    if (labels) args << "--labels";
    return args + QStringList{"--limit","100","--json"};
}

inline bool inspectRise(QWidget *panel) {
    using namespace DiskWidgets;
    panel->findChild<QPushButton *>("storageDataDetails")->click();
    auto *dialog = QApplication::activeModalWidget();
    auto *explore = dialog ? dialog->findChild<QPushButton *>("storagePeakWriters") : nullptr;
    const auto *body = dialog ? dialog->findChild<QPlainTextEdit *>("storageDetailsText") : nullptr;
    if (!explore || !explore->isVisible() || !body || !dialog->findChild<QPushButton *>("storageRetainedWriters")) return false;
    const auto content = body->toPlainText();
    for (const auto &expected : QStringList{signedBytes(18000000000LL),bytes(703000000000LL),bytes(264000000000LL),
            bytes(91000000000LL),bytes(173000000000LL),percent(84.5),percent(70.5),"Partial coverage",
            "Linux paired task storage counters","count child writes twice","Missing process samples","totals only",
            "omit child processes","whole machine","retained","GGUF weights",signedBytes(-2048)})
        if (!content.contains(expected)) return false;
    explore->click();
    return QApplication::activeModalWidget()!=dialog;
}

// The machine picker opts into the local layout with scoped callbacks.
// A host switch destroys this instance and its open dialogs.
inline bool dashboardNavigation(const QJsonObject &snapshot) {
    const auto fail = [](int line) { return assertionFailure(line,true); };
    using Pair = QPair<QString,QString>;
    QList<Pair> periods, reviews;
    QList<QStringList> drill;
    int back = 0;
    QScrollArea scroll;
    scroll.setWidgetResizable(true);
    scroll.resize(852,700);
    const auto update = [&periods](QString start,QString end){ periods << Pair{start,end}; };
    const auto review = [&reviews](QString op,QString id){ reviews << Pair{op,id}; };
    auto *panel = new StoragePanel(nullptr,snapshot,[&drill](QStringList args){ drill << args; },
        [&reviews](QString id){ reviews << Pair{"folder-scan",id}; });
    panel->setManagedControls("7d",{},update,review);
    const QSet<QString> allowed{"write-budget","footprint-scan","health-refresh","disk-audit",
        "footprint-schedule","health-schedule","folder-schedule"};
    panel->setManagedActions(allowed);
    panel->setScanReviewAvailable(true);
    scroll.setWidget(panel);
    scroll.show();
    QCoreApplication::processEvents();
    auto *period = panel->findChild<QComboBox *>("storagePeriod");
    auto *presets = panel->findChild<QButtonGroup *>();
    auto *first = panel->findChild<QDateEdit *>("storageSince");
    auto *last = panel->findChild<QDateEdit *>("storageThrough");
    const auto button = [panel](const char *key){ return panel->findChild<QPushButton *>(key); };
    auto *refresh = button("storageRefresh");
    auto *apply = button("storageApply");
    if (!period || !presets || !first || !last || !refresh || !refresh->isVisible() || !apply ||
        period->currentData()!="7d" || presets->checkedId()!=period->currentIndex() ||
        !periods.isEmpty() || !reviews.isEmpty() || !drill.isEmpty()) return fail(__LINE__);
    const auto prefix = qEnvironmentVariable("AGENTMETER_TEST_VIEW");
    if (!prefix.isEmpty() && !panel->grab().save(prefix+"-storage-selected.png")) return fail(__LINE__);
    refresh->click();
    if (periods!=QList<Pair>{{"7d",{}}}) return fail(__LINE__);
    for (const auto &value : QStringList{"24h","7d","30d","90d"}) {
        const int index = period->findData(value);
        const auto before = periods.size();
        if (period->isVisible()) period->setCurrentIndex(index);
        else {
            auto *option = presets->button(index);
            if (!option || !option->isVisible()) return fail(__LINE__);
            option->click();
        }
        if (periods.size()!=before+1 || periods.last()!=Pair{value,{}}) return fail(__LINE__);
    }
    scroll.resize(440,600);
    QCoreApplication::processEvents();
    period->setCurrentIndex(period->findData("custom"));
    if (!period->isVisible() || !apply->isVisible() || periods.size()!=5) return fail(__LINE__);
    first->setDate(QDate(2025,1,1));
    last->setDate(QDate(2025,4,1));
    apply->click();
    if (periods.size()!=5 || !text(panel,"storageStatus").contains("90 days")) return fail(__LINE__);
    last->setDate(QDate(2025,1,3));
    apply->click();
    if (periods.size()!=6 || periods.last()!=Pair{"1735689600","1735948800"} || scroll.horizontalScrollBar()->maximum())
        return fail(__LINE__);
    panel->setManagedActions({});
    if (button("storageMeasure")->isEnabled() || button("storageHealth")->isEnabled() ||
        !details(panel,"storageAddFolder").contains("selected machine") || panel->findChild<QFileDialog *>())
        return fail(__LINE__);
    panel->setManagedActions(allowed);
    for (const auto &action : QList<Pair>{{"storageBudget","write-budget"},{"storageMeasure","footprint-scan"},
            {"storageHealth","health-refresh"},{"storageDiskAudit","disk-audit"}}) {
        auto *control = panel->findChild<QPushButton *>(action.first);
        if (!control || !control->isVisible() || !control->isEnabled()) return fail(__LINE__);
        control->click();
        if (reviews.isEmpty() || reviews.last()!=Pair{action.second,{}} || QApplication::activeModalWidget()) return fail(__LINE__);
    }
    for (const auto &entry : QList<Pair>{{"storageDataDetails","footprint-schedule"},
            {"storageHealthDetails","health-schedule"},{"storageFolderDetails","folder-schedule"}}) {
        panel->findChild<QPushButton *>(entry.first)->click();
        auto *dialog = QApplication::activeModalWidget();
        auto *schedule = dialog ? dialog->findChild<QPushButton *>("fleetStorageSchedule") : nullptr;
        if (!schedule || !schedule->isEnabled()) return fail(__LINE__);
        panel->setManagedActions({});
        if (schedule->isEnabled()) return fail(__LINE__);
        panel->setManagedActions(allowed);
        schedule->click();
        QCoreApplication::processEvents();
        const auto id = entry.second=="folder-schedule" ? QString(32,'a') : QString();
        if (reviews.last()!=Pair{entry.second,id} || QApplication::activeModalWidget()) return fail(__LINE__);
    }
    panel->setManagedActions({});
    button("storageHealth")->click();
    button("storageExplore")->click();
    if (reviews.size()!=7 || drill.size()!=1 || drill.last().value(1)!="writers" || drill.last().contains("--labels"))
        return fail(__LINE__);
    if (!inspectRise(panel) || drill.size()!=2 || drill.last()!=peakWriterArgs(false) || reviews.size()!=7)
        return fail(__LINE__);
    auto *hour = new StoragePanel(nullptr,snapshot,StoragePanel::Inspect{});
    hour->setManagedControls("1735689600","1735693200",update,review);
    hour->setManagedBack([&back]{ ++back; });
    scroll.setWidget(hour);
    hour->show();
    QCoreApplication::processEvents();
    auto *all = hour->findChild<QPushButton *>("storageAllDates");
    if (!all || !all->isVisible()) return fail(__LINE__);
    hour->findChild<QPushButton *>("storageRefresh")->click();
    all->click();
    if (periods.size()!=7 || periods.last()!=Pair{"1735689600","1735693200"} || back!=1 || reviews.size()!=7)
        return fail(__LINE__);

    // The largest rise may span the entire comparison. Keep its detail
    // even though the main card suppresses a duplicate interval.
    for (const auto &mode : QStringList{"transfer","outside","missing"}) {
        auto value = snapshot;
        value["ioSource"] = "Windows process transfers (file, network and device)";
        auto data = snapshot.value("footprint").toObject();
        auto balance = data.value("balance").toObject().value("peak").toObject();
        balance.remove("observed");
        auto peak = balance;
        if (mode!="missing") peak["observed"] = QJsonObject{{"from",mode=="outside" ? 1797811199 : 1797811201},
            {"until",1798324201},{"samples",1},{"hostWriteBytes",QJsonValue::Null},{"aiWriteBytes",0},
            {"ioKind","transfer"},{"partial",true}};
        balance["state"] = "reported";
        balance["peak"] = peak;
        data["balance"] = balance;
        value["footprint"] = data;
        auto *archived = new StoragePanel(nullptr,value,[&drill](QStringList args){ drill << args; });
        scroll.setWidget(archived);
        archived->show();
        QCoreApplication::processEvents();
        if (!text(archived,"storageBalancePeak").isEmpty()) return fail(__LINE__);
        archived->findChild<QPushButton *>("storageDataDetails")->click();
        auto *dialog = QApplication::activeModalWidget();
        const auto *body = dialog ? dialog->findChild<QPlainTextEdit *>("storageDetailsText") : nullptr;
        if (!body || bool(dialog->findChild<QPushButton *>("storagePeakWriters"))!=(mode=="transfer"))
            return fail(__LINE__);
        const auto lines = body->toPlainText();
        if (mode=="transfer" && (!lines.contains("Host writes · —") ||
            !lines.contains("AI transfers · "+DiskWidgets::bytes(0)) || !lines.contains("network traffic") ||
            lines.contains("AI process writes"))) return fail(__LINE__);
        if (mode=="missing" && lines.contains("Whole-machine archive")) return fail(__LINE__);
        if (mode=="transfer") {
            dialog->findChild<QPushButton *>("storagePeakWriters")->click();
            if (drill.size()!=3 || drill.last()!=peakWriterArgs(false,false)) return fail(__LINE__);
        } else dialog->close();
        QCoreApplication::processEvents();
    }
    if (drill.size()!=3) return fail(__LINE__);
    auto *between = new StoragePanel(nullptr,snapshot,[&drill](QStringList args){ drill << args; });
    scroll.setWidget(between);
    between->show();
    QCoreApplication::processEvents();
    between->findChild<QPushButton *>("storageDataDetails")->click();
    auto *dialog = QApplication::activeModalWidget();
    auto *betweenButton = dialog ? dialog->findChild<QPushButton *>("storageRetainedWriters") : nullptr;
    if (!betweenButton || !betweenButton->isVisible()) return fail(__LINE__);
    betweenButton->click();
    return (drill.size()==4 && drill.last()==peakWriterArgs(false)) || fail(__LINE__);
}

template<class Wait> bool run(const QJsonObject &sample, Wait wait) {
    using namespace DiskWidgets;
    const auto fail = [](int line) { return assertionFailure(line,false); };
    const auto initial = report(sample,false,true);
    const auto completed = report(sample,false,false);
    const auto id = initial.value("folders").toObject().value("folders").toArray().first().toObject().value("id").toString();
    struct State {
        std::atomic<int> scans{0}, reads{0}, live{0}, writers{0}, remoteWriters{0}, unexpected{0};
        std::atomic<bool> stale{false}, viewer{false}, revoked{false};
        std::atomic<bool> omitSampling{false};
    };
    auto calls = std::make_shared<State>();
    const auto query = [calls,initial,completed,id](const QStringList &args) -> QJsonObject {
        if (args==QStringList{"storage","--labels","--json","--since","7d"}) {
            ++calls->reads;
            return calls->scans ? completed : initial;
        }
        auto nested = peakWriterArgs(true);
        nested[7] = "run";
        nested << "--filter-by" << "chain" << "--filter" << "0d474ad3cc497bb0";
        if (args==peakWriterArgs(true) || args==nested) {
            ++calls->writers;
            auto details = initial.value("writerDetails").toObject();
            details["from"] = 1797811201;
            details["until"] = 1798324201;
            details["wholeSamples"] = true;
            details["by"] = args.at(7);
            return details;
        }
        if (args==QStringList{"storage","folders","scan","--id",id,"--labels","--budget-ms","30000","--json"}) ++calls->scans;
        else ++calls->unexpected;
        return {};
    };
    QScrollArea scroll;
    scroll.setWidgetResizable(true);
    scroll.resize(440,620);
    auto *local = new StoragePanel(nullptr,query);
    scroll.setWidget(local);
    scroll.show();
    auto *scan = local->findChild<QPushButton *>("storageScan");
    auto *investigate = local->findChild<QPushButton *>("storageInvestigate");
    if (!scan || !investigate || !wait([&]{ return scan->isVisible() && scan->isEnabled() && calls->reads==1; }) ||
        scan->text()!="Continue scan" || calls->scans || calls->unexpected) return fail(__LINE__);
    if (!text(local,"storageBalanceAmounts").contains(signedBytes(4000000000LL)) ||
        !text(local,"storageBalanceGap").contains(signedBytes(-2000000000LL)) ||
        !text(local,"storageBalanceDates").contains("Stale") || !text(local,"storageBalanceNote").contains("volume ID") ||
        !text(local,"storageBalancePeak").contains(signedBytes(18000000000LL)) ||
        !text(local,"storageProcessCoverage").contains("12") || !text(local,"storageProcessCoverage").contains("Partial") ||
        !text(local,"storageProcessCoverage").contains("7 · Children included · 4") ||
        !text(local,"storageProcessCoverage").contains("lack process exit counts") ||
        !text(local,"storageDeviceDelta").contains(QLocale().toString(511488)) ||
        !text(local,"storageDeviceTrend").contains(bytes(216010714817LL)) ||
        !text(local,"storageHealthState").contains("below threshold") ||
        text(local,"storageEnduranceWindow").count(percent(10))!=2 || !text(local,"storageWear").contains("before AgentMeter") ||
        !text(local,"storageEnduranceWindow").contains("Rounding")) return fail(__LINE__);
    if (!text(local,"storageRetained").contains(bytes(4000000000LL)) ||
        !text(local,"storageRetainedRows").startsWith(".build") || !text(local,"storageRetainedRows").contains(bytes(0)) ||
        !text(local,"storageRetainedCoverage").contains(percent(87.5))) return fail(__LINE__);
    investigate->click();
    QCoreApplication::processEvents();
    if (!scroll.verticalScrollBar()->value() || calls->scans) return fail(__LINE__);
    const auto health = details(local,"storageHealthDetails");
    const auto folder = details(local,"storageFolderDetails");
    if (!health.contains("18446744073709551617") || !health.contains("Power cycles · 0") ||
        !health.contains("zero change") || !folder.contains("APFS private allocation · —") ||
        !folder.contains("Net change · —") || !folder.contains("previous complete") ||
        !folder.contains("Git object packs") || !folder.contains("Partial metadata scan") ||
        calls->writers || !inspectRise(local)) return fail(__LINE__);
    const auto writersReady = [&] {
        auto *dialog = QApplication::activeModalWidget();
        auto *table = dialog ? dialog->findChild<QTreeWidget *>("writerRanking") : nullptr;
        return table && table->isVisible() && table->topLevelItemCount()==2;
    };
    if (!wait(writersReady) || calls->writers!=1 || calls->scans || calls->unexpected) return fail(__LINE__);
    auto *dialog = QApplication::activeModalWidget();
    if (!text(dialog,"writerPeriod").contains("Complete samples only")) return fail(__LINE__);
    dialog->findChild<QPushButton *>("writerDrill")->click();
    if (!wait(writersReady) || calls->writers!=2 || calls->unexpected) return fail(__LINE__);
    dialog->findChild<QPushButton *>("writerReset")->click();
    if (!wait(writersReady) || calls->writers!=2 || calls->unexpected) return fail(__LINE__);
    QApplication::activeModalWidget()->close();
    QCoreApplication::processEvents();
    const auto prefix = qEnvironmentVariable("AGENTMETER_TEST_VIEW");
    auto *add = local->findChild<QPushButton *>("storageAddFolder");
    auto *budget = local->findChild<QPushButton *>("storageBudget");
    auto *refresh = local->findChild<QPushButton *>("storageRefresh");
    if (!add || !budget || !refresh) return fail(__LINE__);
    const auto fullAlert = budget->text();
    const auto scanHelp = scan->toolTip();
    const auto fits = [&](int width, bool wide) {
        scroll.resize(width,620);
        QCoreApplication::processEvents();
        QCoreApplication::sendPostedEvents(nullptr,QEvent::LayoutRequest);
        const auto overflow = scroll.horizontalScrollBar()->maximum();
        for (auto *button : {scan,add,budget,refresh}) {
            const int textWidth = button->fontMetrics().horizontalAdvance(button->text());
            const int required = qMax(textWidth,button->sizeHint().width());
            if (!overflow && button->isVisible() && button->width()>=required &&
                button->parentWidget()->rect().contains(button->geometry()) &&
                (button->text()==button->accessibleName() ||
                 (wide && button->toolTip().contains(button->accessibleName())))) continue;
            const auto note = QStringLiteral("wide=%1 requested=%2 viewport=%3 panel=%4 "
                "scrollX=%5 expectedScrollX=0 button=%6 visible=%7 parent=%8 x=%9 actual=%10 required=%11 text=%12 full=%13")
                .arg(int(wide)).arg(width).arg(scroll.viewport()->width()).arg(local->width()).arg(overflow)
                .arg(button->objectName()).arg(int(button->isVisible())).arg(button->parentWidget()->width())
                .arg(button->x()).arg(button->width()).arg(required).arg(textWidth)
                .arg(button->fontMetrics().horizontalAdvance(button->accessibleName())).toLatin1().left(250);
            if (!prefix.isEmpty()) local->grab().save(prefix+"-storage-layout-rejected.png");
            return assertionFailure(__LINE__,false,note);
        }
        return true;
    };
    for (int width : {360,440,1050}) {
        if (!fits(width,false)) return fail(__LINE__);
        if (width>=440 && !prefix.isEmpty() && !local->grab().save(prefix+"-storage-evidence-"+QString::number(width)+".png"))
            return fail(__LINE__);
    }
    // Force wide glyphs independently of the computer's installed fonts
    // and DPI. Exercise both a narrow window and the two-column transition.
    const auto alertStyle = budget->styleSheet();
    for (auto *button : {scan,add,budget,refresh}) button->setStyleSheet("font-size:22px;letter-spacing:3px;");
    for (int width : {360,440,754,1050}) if (!fits(width,true)) return fail(__LINE__);

    // Use the actual row widths. A native window can be capped by the screen
    // and letter spacing can be rounded differently at fractional DPI.
    const auto available = [](QPushButton *button) {
        return button->parentWidget()->layout()->contentsRect().width();
    };
    const auto fullWidth = [](QPushButton *button) {
        QStyleOptionButton option;
        option.initFrom(button);
        option.text = button->accessibleName();
        const auto text = option.fontMetrics.size(Qt::TextShowMnemonic,option.text);
        const auto padded = button->style()->sizeFromContents(QStyle::CT_PushButton,&option,text,button);
        return qMax(text.width(),padded.width());
    };
    int restoreWidth = 1050;
    int wideCard = available(scan), wideToolbar = available(budget);
    if (!fits(360,true)) return fail(__LINE__);
    const int narrowCard = available(scan), narrowToolbar = available(budget);
    // At the two-column breakpoint each card can be nearly as narrow as
    // the 360px case. Keep that layout check, then use one wider column
    // to verify that all full labels return with the synthetic font.
    if (wideCard-narrowCard<80 || wideToolbar-narrowToolbar<80) {
        restoreWidth = 640;
        if (!fits(restoreWidth,true)) return fail(__LINE__);
        wideCard = available(scan);
        wideToolbar = available(budget);
        if (!fits(360,true)) return fail(__LINE__);
    }
    for (auto *button : {scan,add,budget}) {
        const int narrow = button==budget ? narrowToolbar : narrowCard;
        const int wide = button==budget ? wideToolbar : wideCard;
        if (button->accessibleName().isEmpty() || narrow<=0 || wide<=narrow) return fail(__LINE__);
        const int inset = qMin(12,(wide-narrow)/4);
        const int target = qBound(narrow+inset,370,wide-inset);
        int best = -1, distance = wide;
        const auto measure = [&](int spacing) {
            button->setStyleSheet(QStringLiteral("font-size:16px;letter-spacing:%1px;").arg(spacing));
            button->ensurePolished();
            return fullWidth(button);
        };
        for (int low=0, high=64; low<=high;) {
            const int spacing = (low+high)/2;
            const int width = measure(spacing);
            if (width>narrow && width<wide && qAbs(width-target)<distance) {
                best = spacing;
                distance = qAbs(width-target);
            }
            if (width<target) low = spacing+1;
            else high = spacing-1;
        }
        const int measured = best<0 ? 0 : measure(best);
        if (measured<=narrow || measured>=wide)
            return assertionFailure(__LINE__,false,QStringLiteral("button=%1 narrow=%2 full=%3 wide=%4")
                .arg(button->objectName()).arg(narrow).arg(measured).arg(wide).toLatin1());
    }
    const auto shortened = [&] {
        return scan->text()=="Continue" && scan->accessibleName()=="Continue scan" && scan->toolTip().contains(scanHelp) &&
            fullWidth(scan)>available(scan) && fullWidth(add)>available(add) && fullWidth(budget)>available(budget) &&
            add->text()=="Add…" && add->accessibleName()=="Add folder…" &&
            budget->text()=="Alert" && budget->accessibleName()==fullAlert;
    };
    if (!fits(360,true) || !shortened()) return fail(__LINE__);
    if (!fits(360,true) || !shortened()) return fail(__LINE__);
    if (!fits(restoreWidth,true) || scan->text()!="Continue scan" || add->text()!="Add folder…" ||
        budget->text()!=fullAlert || scan->toolTip()!=scanHelp) return fail(__LINE__);
    if (!fits(360,true) || !shortened()) return fail(__LINE__);
    for (auto *button : {scan,add,refresh}) button->setStyleSheet({});
    budget->setStyleSheet(alertStyle);
    if (!fits(360,false) || scan->text()!="Continue scan" || add->text()!="Add folder…" ||
        budget->text()!=fullAlert || scan->toolTip()!=scanHelp) return fail(__LINE__);
    scan->click();
    if (!wait([&]{ return scan->isEnabled() && calls->reads==2; }) ||
        calls->scans!=1 || calls->unexpected || scan->text()!="Scan now" ||
        !details(local,"storageFolderDetails").contains(signedBytes(-1500000000))) return fail(__LINE__);
    const auto expectedRanking = text(local,"storageRetainedRows");
    scroll.hide();

    auto managed = report(sample,true,true);
    const QString host("desk"), machine(32,'b');
    const auto now = QDateTime::currentSecsSinceEpoch();
    QJsonObject meta{{"host",host},{"machineID",machine},{"permission","storage"},{"sampledAt",now},
        {"expiresAt",now+600},{"source","cached"},{"stale",false}};
    managed["fleet"] = meta;
    managed["tool"] = "storage";
    if (!dashboardNavigation(managed)) return fail(__LINE__);
    const auto request = [calls,managed,host,machine](const QStringList &args) -> QJsonObject {
        if (args==QStringList{"manage","list","--json"})
            return {{"rows",QJsonArray{QJsonObject{{"host",host},{"machineID",machine},
                {"role",calls->viewer ? "viewer" : "operator"}}}}};
        if (args==QStringList{"manage","tools",host,"--json"}) {
            const QJsonObject tool{{"name","storage"},{"area","Storage"},{"page","Overview"},{"displayType","storage"},
                {"permission","storage"},{"arguments",QJsonArray{"storage"}},{"range",true},{"access","authorized"},
                {"expiresAt",managed.value("fleet").toObject().value("expiresAt")}};
            auto writers = tool;
            writers["name"] = "storage writers";
            writers["arguments"] = QJsonArray{"storage","writers"};
            writers["displayType"] = "writers";
            writers["limited"] = true;
            writers["groups"] = QJsonArray{"chain","run"};
            writers["switches"] = QJsonArray{"--whole-samples"};
            const QJsonObject action{{"name","folder-scan"},{"eligibleRole",!calls->revoked},{"requiresPreview",true},
                {"required","storage-control"},{"requiresAll",QJsonArray{"storage","storage-control"}}};
            auto health = action;
            health["name"] = "health-refresh";
            return {{"host",host},{"machineID",machine},{"enrolled",true},{"controlRoute",true},
                {"tools",QJsonArray{tool,writers}},{"actions",QJsonArray{action,health}}};
        }
        if (args==QStringList{"manage","inspect",host,"storage","--since","7d","--expected-id",machine,
                             "--source","cached","--json"}) {
            auto result = managed;
            if (calls->stale) {
                auto info = managed.value("fleet").toObject();
                info["stale"] = true;
                result["fleet"] = info;
            }
            return result;
        }
        if (args.value(4)=="writers") {
            const bool nested = calls->remoteWriters==1;
            QStringList expected{"manage","inspect",host,"storage","writers","--since","1797811201",
                "--until","1798324201","--by",nested ? "run" : "chain","--limit","100"};
            if (nested) expected << "--filter-by" << "chain" << "--filter" << "0d474ad3cc497bb0";
            expected << "--whole-samples" << "--expected-id" << machine << "--source" << "cached" << "--json";
            if (args!=expected) { ++calls->unexpected; return {{"error","Unexpected writer selection"}}; }
            ++calls->remoteWriters;
            auto result = managed.value("writerDetails").toObject();
            result["tool"] = "storage writers";
            result["by"] = nested ? "run" : "chain";
            result["from"] = 1797811201;
            result["until"] = 1798324201;
            result["fleet"] = managed.value("fleet");
            if (!calls->omitSampling) result["wholeSamples"] = true;
            return result;
        }
        if (args.contains("live")) {
            const QList<QStringList> periods{{"7d"},{"30d"},{"30d"},{"1735689600","--until","1735948800"}};
            const int index = calls->live++;
            const auto start = QStringList{"manage","inspect",host,"storage","--since"};
            const auto target = QStringList{"--expected-id",machine,"--source","live","--json"};
            if (index<periods.size() && args==start+periods.at(index)+target) {
                auto result = managed;
                auto info = result.value("fleet").toObject();
                info["source"] = "live";
                result["fleet"] = info;
                return result;
            }
        }
        ++calls->unexpected;
        return {{"error","Unexpected request"}};
    };
    bool review = false;
    FleetToolsPanel fleet(nullptr,host,"Storage","Overview",[&](bool show){ review = show; },request);
    fleet.resize(660,560);
    fleet.show();
    auto *body = fleet.findChild<QScrollArea *>("fleetToolBody");
    if (!body || !wait([&]{ return body->widget() && body->isVisible(); })) return fail(__LINE__);
    auto *remote = body->widget();
    auto *selected = remote->findChild<QComboBox *>("storageFolder");
    auto *reviewScan = remote->findChild<QPushButton *>("fleetStorageFolderScan");
    if (!selected || selected->currentText()!="Folder AAAAAAAA" || !reviewScan ||
        !reviewScan->isEnabled() || reviewScan->text()!="Continue scan…" || review ||
        text(remote,"storageRetainedRows")!=expectedRanking ||
        !text(remote,"storageBalanceGap").contains(signedBytes(-2000000000LL)) ||
        !text(remote,"storageDeviceTrend").contains(bytes(216010714817LL))) return fail(__LINE__);
    const auto masked = details(remote,"storageFolderDetails");
    const auto expectedEntry = "Subfolder 1 · " + bytes(71000000000LL) + " on disk · " + bytes(28000000000LL) + " added";
    if (!masked.contains("Largest entries") || !masked.contains(expectedEntry) || !masked.contains("Git object packs") ||
        masked.contains("synthetic-private-folder"))
        return fail(__LINE__);
    reviewScan->click();
    const auto action = fleet.selectedAction();
    if (!review || calls->unexpected || action.operation!="folder-scan" || action.record!=QString(32,'a') ||
        action.machineID!=machine || action.host!=host) return fail(__LINE__);
    const QJsonObject form{{"arguments",QJsonArray{"preview",host,"folder-scan"}},
        {"fields",QJsonArray{QJsonObject{},QJsonObject{{"value","5000"}}}}};
    const auto suggested = action.prefill({{"id",host},{"machineID",machine},{"actions",QJsonArray{form}}}).value("fields").toArray();
    if (suggested.size()!=2 || suggested.at(1).toObject().value("value")!="30000" ||
        suggested.at(1).toObject().value("locked").toBool()) return fail(__LINE__);
    auto *reload = fleet.findChild<QPushButton *>("fleetToolReload");
    if (!reload) return fail(__LINE__);
    review = false;
    for (auto *condition : {&calls->stale,&calls->viewer,&calls->revoked}) {
        *condition = true;
        reload->click();
        if (!wait([&]{ return body->widget() && body->isVisible(); })) return fail(__LINE__);
        auto *disabled = body->widget()->findChild<QPushButton *>("fleetStorageFolderScan");
        if (!disabled || disabled->isEnabled() || text(body->widget(),"storageScanAccess").isEmpty() ||
            text(body->widget(),"storageRetainedRows")!=expectedRanking) return fail(__LINE__);
        disabled->click();
        if (review || calls->unexpected) return fail(__LINE__);
        *condition = false;
    }
    const QJsonObject row{{"actionKind","folder"},{"actionID",QString(32,'a')}};
    for (const auto &field : QStringList{"stale","permission","expiresAt","freshUntil"}) {
        auto invalid = managed;
        auto changed = meta;
        if (field=="stale") changed[field] = true;
        else if (field=="permission") changed[field] = "insights";
        else changed[field] = now;
        invalid["fleet"] = changed;
        if (!FleetToolAction::from(row,invalid,true).operation.isEmpty()) return fail(__LINE__);
    }
    managed["folders"] = QJsonObject{};
    if (!FleetToolAction::from(row,managed,true).operation.isEmpty()) return fail(__LINE__);
    const auto writerLoaded = [&](int count) {
        return wait([&] { return body->widget() && body->widget()->objectName()=="storageWriterDialog" &&
            text(body->widget(),"writerPeriod").contains("Complete samples only") && calls->remoteWriters==count; });
    };
    if (!inspectRise(body->widget()) || !writerLoaded(1)) return fail(__LINE__);
    body->widget()->findChild<QPushButton *>("writerDrill")->click();
    if (!writerLoaded(2)) return fail(__LINE__);
    body->widget()->findChild<QPushButton *>("writerReset")->click();
    if (!writerLoaded(3) || calls->unexpected) return fail(__LINE__);
    calls->omitSampling = true;
    fleet.findChild<QPushButton *>("fleetToolCached")->click();
    if (!wait([&]{ return text(&fleet,"fleetToolMessage").contains("sampling mode"); }) ||
        calls->remoteWriters!=4 || body->widget() || calls->unexpected) return fail(__LINE__);
    fleet.hide();
    // Verify the actual machine-picker adapter dispatches only typed reads,
    // bound to the granted installation. Actions stop at the review form.
    const QJsonObject route{{"tool","storage"},{"permission","storage"},{"automatic",true},
        {"arguments",QJsonArray{"storage","--since","7d"}}};
    const QJsonObject target{{"mode","managed"},{"enrolled",true},{"controlRoute",true},{"host",host},
        {"label","Fixture laptop"},{"machineID",machine},{"role","operator"},{"platform","Windows"},
        {"pages",QJsonObject{{"Storage/Overview",route}}}};
    Dashboard::MachineVisit visit;
    FleetToolsPanel pinned(nullptr,host,"Storage","Overview",[&](bool show){ review = show; },request);
    pinned.pinDashboard(target,&visit,[]{});
    pinned.resize(850,690);
    pinned.show();
    auto *reportArea = pinned.findChild<QScrollArea *>("fleetToolBody");
    const auto loaded = [&](int n) {
        return wait([&] { return reportArea && reportArea->widget() && reportArea->isVisible() &&
            reportArea->widget()->objectName()=="storageOverview" && calls->live==n; });
    };
    if (!loaded(1) || pinned.findChild<QComboBox *>("fleetToolPeriod")->isVisible()) return fail(__LINE__);
    auto *period = reportArea->widget()->findChild<QComboBox *>("storagePeriod");
    auto *group = reportArea->widget()->findChild<QButtonGroup *>();
    if (!group || !period || period->currentData()!="7d") return fail(__LINE__);
    if (period->isVisible()) period->setCurrentIndex(period->findData("30d"));
    else group->button(period->findData("30d"))->click();
    if (!loaded(2) || reportArea->widget()->findChild<QComboBox *>("storagePeriod")->currentData()!="30d")
        return fail(__LINE__);
    reportArea->widget()->findChild<QPushButton *>("storageRefresh")->click();
    if (!loaded(3)) return fail(__LINE__);
    auto *dates = reportArea->widget();
    period = dates->findChild<QComboBox *>("storagePeriod");
    period->setCurrentIndex(period->findData("custom"));
    dates->findChild<QDateEdit *>("storageSince")->setDate(QDate(2025,1,1));
    dates->findChild<QDateEdit *>("storageThrough")->setDate(QDate(2025,1,3));
    dates->findChild<QPushButton *>("storageApply")->click();
    if (!loaded(4) || review || calls->unexpected) return fail(__LINE__);
    auto *check = reportArea->widget()->findChild<QPushButton *>("storageHealth");
    if (!check || !check->isEnabled() || !check->isVisible()) return fail(__LINE__);
    check->click();
    const auto proposal = pinned.selectedAction();
    if (!review || proposal.operation!="health-refresh" || proposal.machineID!=machine ||
        proposal.host!=host || calls->live!=4 || calls->unexpected) return fail(__LINE__);
    pinned.hide();
    // A historical drive interval remains useful while a missing balance
    // cannot be replaced by a zero from the latest allocation.
    auto disk = managed.value("devices").toObject();
    auto drive = disk.value("devices").toArray().first().toObject();
    drive["state"] = "stale";
    drive["observedHealth"] = "warning";
    auto trend = drive.value("writeTrend").toObject();
    trend["state"] = "historical";
    drive["writeTrend"] = trend;
    drive["change"] = QJsonObject{{"state","historical"},{"seconds",60},{"hostBytesWritten",512000},
        {"hostBytesWrittenLowerExact","512"},{"hostBytesWrittenUpperExact","1023488"}};
    disk["devices"] = QJsonArray{drive};
    managed["devices"] = disk;
    managed["footprint"] = QJsonObject{{"balance",QJsonObject{{"state","unavailable"}}}};
    auto *historical = new StoragePanel(nullptr,managed,StoragePanel::Inspect{});
    scroll.setWidget(historical);
    scroll.show();
    QCoreApplication::processEvents();
    if (!text(historical,"storageDeviceTrend").contains("Historical average") ||
        !text(historical,"storageDeviceDelta").contains("512 to 1023488 B") ||
        !text(historical,"storageBalanceNote").contains("two complete") ||
        !text(historical,"storageBalanceGap").isEmpty() || !text(historical,"storageRetained").isEmpty())
        return fail(__LINE__);
    return true;
}
} // namespace StorageEvidencePanels
