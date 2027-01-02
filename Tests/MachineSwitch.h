// The desktop's isolated self-test injects all targets, tools and requests.
// No real profile, reporter, filesystem scan or account is consulted.
bool Window::exerciseMachines(const Snapshot &snapshot,const Snapshot &resource) {
    if (!testing || TestProfile::interactive()) return failure(__LINE__);
    const auto fail=[](int line) { qWarning() << "Machine switch assertion at line" << line; return false; };
    const auto wait=[](auto ready) {
        const QDeadlineTimer deadline(5000);
        do {
            QCoreApplication::processEvents(QEventLoop::AllEvents,15);
            if (ready()) return true;
            QThread::msleep(2);
        } while (!deadline.hasExpired());
        return false;
    };
    const auto choose=[this](const QString &alias) {
        for (auto *item : machineMenu->actions()) {
            if (item->data()!=alias) continue;
            item->trigger();
            return true;
        }
        return false;
    };
    const auto readonly=[](QString host, QString platform, bool stale) {
        QJsonObject pages;
        for (const auto &section : Dashboard::sections()) for (const auto &tab : section.tabs) {
            const auto key=QString::fromLatin1(section.name)+"/"+QString::fromLatin1(tab.title);
            pages[key]=QJsonObject{{"title",key},{"subtitle","Shared snapshot"},
                {"rows",QJsonArray{QJsonObject{{"title","AI memory"},{"value","83 MB"},{"note","Reported by "+host}}}}};
        }
        pages["Usage/History"]=QJsonObject{{"title","Usage history"},{"rows",QJsonArray{
            QJsonObject{{"title","Reported usage"},{"value","82,104 tokens"}},
            QJsonObject{{"title","Codex"},{"value","82,104 tokens"}}}}};
        return QJsonObject{{"host",host},{"label",host},{"platform",platform},{"local",false},
            {"machineID",QJsonValue::Null},{"selectionKey","legacy:"+host},{"connection","folder"},
            {"mode","report"},{"enrolled",false},{"controlRoute",false},{"readRoute",false},
            {"state",stale?"stale":"fresh"},{"fresh",!stale},{"detail",stale ?
                "Windows · Shared folder · 3 h ago · Historical · Read only" :
                "Linux · Headless reporter · 12 s ago · Read only"},{"overview","AI memory 83 MB"},{"pages",pages}};
    };
    const auto remote=readonly("test-headless","Linux",false);
    const auto offline=readonly("test-win","Windows",true);
    const auto local=Dashboard::localMachine();
    auto enrolled=readonly("test-desk","Windows",false);
    const auto id=QString(32,'a');
    enrolled["selectionKey"]="managed:"+id;
    enrolled["machineID"]=id;
    enrolled["connection"]="ssh";
    enrolled["mode"]="managed";
    enrolled["role"]="observer";
    enrolled["enrolled"]=true;
    enrolled["controlRoute"]=true;
    enrolled["readRoute"]=true;
    enrolled["detail"]="Windows · Direct SSH · 4 s ago · Current report";
    enrolled["pages"]=QJsonObject{{"Usage/History",remote["pages"]["Usage/History"]},{"Storage/Overview",QJsonObject{
        {"title","Shared transfer reading"},{"tool","storage"},{"permission","storage"},
        {"arguments",QJsonArray{"storage","--since","7d"}},{"automatic",true}}}};
    struct Fixture {
        std::atomic<int> queries{0},live{0},cached{0},days{7};
        std::atomic<bool> unexpected{false},deny{false},hold{false},unknown{false},stale{false};
        QSemaphore waiting,release;
    };
    auto state=std::make_shared<Fixture>();
    machineQuery=[state,id](const QStringList &args) -> QJsonObject {
        ++state->queries;
        const auto now=QDateTime::currentSecsSinceEpoch();
        if (args==QStringList{"manage","tools","test-desk","--json"}) {
            const QJsonObject item{{"name","storage"},{"area","Storage"},{"page","Overview"},{"title","Storage"},
                {"arguments",QJsonArray{"storage"}},{"permission","storage"},{"range",true},{"displayType","storage"},
                {"access",state->deny ? "denied" : state->unknown ? "unknown" : "authorized"},{"expiresAt",now+300}};
            return {{"host","test-desk"},{"machineID",id},{"enrolled",true},{"controlRoute",!state->stale},
                    {"tools",QJsonArray{item}}};
        }
        const auto source=args.value(9);
        const int days=state->days;
        if (args!=QStringList{"manage","inspect","test-desk","storage","--since",QString::number(days)+"d","--expected-id",id,
                             "--source",source,"--json"} || (source!="live" && source!="cached")) {
            state->unexpected=true;
            return {{"error","Unexpected request"}};
        }
        if (source=="live") ++state->live; else ++state->cached;
        if (state->hold) { state->waiting.release(); state->release.tryAcquire(1,3000); }
        if (state->deny || (state->unknown && source=="cached")) return {{"error","No authorized snapshot"}};
        QJsonArray series;
        const int hostGB[]={3,8,4,7,9,6,5};
        const int transfersMB[]={300,1700,550,1100,1900,850,600};
        for (int i=0;i<7;++i) {
            const auto at=now-(7-i)*86400;
            series.append(QJsonObject{{"from",at},{"until",at+86400},{"hostWriteBytes",hostGB[i]*1000000000LL},
                {"aiWriteBytes",transfersMB[i]*1000000LL},{"measuredSeconds",82944},{"coveragePct",96}});
        }
        const QJsonArray writers{
            QJsonObject{{"name","rustc"},{"provider","Codex"},{"role","child"},{"writeBytes",3200000000LL}},
            QJsonObject{{"name","Codex"},{"provider","Codex"},{"role","direct"},{"writeBytes",2000000000LL}},
            QJsonObject{{"name","cargo"},{"provider","Codex"},{"role","child"},{"writeBytes",1800000000LL}}};
        const QJsonObject volume{{"role","system"},{"availableBytes",392000000000LL},{"totalBytes",1000000000000LL}};
        const QJsonObject drive{{"state","fresh"},{"health","passed"},{"percentUsed",4},{"sampledAt",now-60}};
        const QJsonObject folder{{"id",QString(32,'f')},{"alias","Folder 1"},{"allocatedBytes",12500000000LL},
            {"allocatedGrowthBytes",2300000000LL},{"lastScan",now-300},{"state","ready"}};
        return {{"tool","storage"},{"from",now-days*86400},{"until",now},{"ioKind","transfer"},{"bucket","day"},
            {"series",series},{"writers",writers},{"folders",QJsonObject{{"folders",QJsonArray{folder}}}},
            {"devices",QJsonObject{{"volumes",QJsonArray{volume}},{"devices",QJsonArray{drive}}}},
            {"footprint",QJsonObject{{"at",now-240},{"allocatedBytes",30400000000LL},{"sharePct",5},
                {"growthBytes",1270000000LL}}},
            {"source","archive"},{"summary",QJsonObject{{"hostWriteBytes",42000000000LL},{"aiWriteBytes",7000000000LL},
              {"directWriteBytes",2000000000LL},{"childWriteBytes",5000000000LL},{"samples",9677},
              {"measuredSeconds",580608},{"coveragePct",96},{"observerCoveragePct",90},{"monitorWriteBytes",42000000},
              {"peakWriteBps",38100000},{"peakAt",now-86000},{"spaceChangeBytes",3020000000LL}}},
            {"fleet",QJsonObject{{"host","test-desk"},{"machineID",id},{"permission","storage"},{"source",source},
              {"sampledAt",now},{"expiresAt",now+300},{"stale",bool(state->stale)},{"platform","Windows"}}}};
    };
    const auto inventory=[&](const QJsonObject &target) {
        QJsonArray rows{local,remote,offline};
        if (!target.isEmpty()) rows.append(target);
        receiveMachines({{"dashboard",rows}});
    };
    const auto visibleBody=[this]() -> QWidget * {
        if (!machinePanel || !machinePanel->isVisible()) return nullptr;
        auto *body=machinePanel->findChild<QScrollArea *>("fleetToolBody");
        return body && body->isVisible() ? body->widget() : nullptr;
    };
    const auto shared=[&] { return visibleBody() && visibleBody()->property("machineSharedReport").toBool(); };
    const auto storage=[&] { return visibleBody() && visibleBody()->objectName()=="storageOverview"; };
    const auto concealed=[this] {
        if (!rail->isVisible() || !workspace->isVisible() || status->isVisible() || !metrics->isHidden() ||
            traffic->isVisible() || insights->isVisible() || security->isVisible() || details->isVisible() || providerCaption->isVisible() ||
            connection->isVisible()) return false;
        for (auto *provider : std::as_const(providers)) if (provider->isVisible()) return false;
        return true;
    };
    const auto screenshot=[this](const QString &name) {
        const auto prefix=qEnvironmentVariable("AGENTMETER_TEST_VIEW");
        QCoreApplication::processEvents();
        if (!prefix.isEmpty()) grab().save(prefix+"-machine-"+name+".png");
    };
    const auto oldSize=size();
    resize(1120,870);
    // A reply for an earlier selection can arrive after the user has
    // already chosen a second machine. It must leave the pending view alone.
    auto firstCard=remote,secondCard=offline;
    firstCard.remove("pages");
    secondCard.remove("pages");
    receiveMachines({{"dashboard",QJsonArray{local,firstCard,secondCard}}});
    if (!choose("test-headless") || !machineWaiting->isVisible() || !concealed()) return fail(__LINE__);
    const auto earlier=machineRevision;
    if (!choose("test-win") || !machineWaiting->isVisible() || !concealed()) return fail(__LINE__);
    finishMachineList("test-headless",earlier,{{"dashboard",QJsonArray{local,remote,secondCard}}});
    if (!machineWaiting->isVisible() || machinePanel || !machineWaiting->text().contains("test-win"))
        return fail(__LINE__);
    finishMachineList("test-win",machineRevision,{{"dashboard",QJsonArray{local,firstCard,offline}}});
    if (!shared() || !concealed() || machinePanel->selectedMachine()!="test-win") return fail(__LINE__);
    inventory(enrolled);
    if (!qEnvironmentVariableIsEmpty("AGENTMETER_TEST_VIEW")) {
        machineMenu->popup(machineChoice->mapToGlobal(machineChoice->rect().bottomLeft()));
        qApp->processEvents();
        machineMenu->grab().save(qEnvironmentVariable("AGENTMETER_TEST_VIEW")+"-machine-menu.png");
        machineMenu->hide();
    }
    if (!choose("test-headless") || !shared() || !concealed() || currentPage!=Page::Agents ||
        !reportedUsage->text().contains("82,104") || !widgetAction->isVisible()) return fail(__LINE__);
    // A saved local custom layout must disappear immediately on opening the
    // machine widget, even if the headless source has no readable metrics.
    const auto previousWidget=glanceSettings;
    const auto widgetVisible=panel.isVisible();
    widgetAction->click();
    if (!panel.isVisible() || !panel.windowTitle().contains("test-headless") ||
        !tray.toolTip().contains("test-headless") || tray.toolTip().contains("This computer") ||
        !panelCosts->isHidden() || !panelCosts->text().isEmpty() || !panelState->text().isEmpty() ||
        badgeReading(1)>=0 || badgeReading(2)>=0 || badgeReading(3)>=0 ||
        glanceReader.report.target.scope!="machine" || glanceReader.report.target.host!="test-headless" ||
        !glanceReader.report.target.valid || glanceSettings.scope!="dashboard") return fail(__LINE__);
    for (auto *label:std::as_const(widgets))
        if (!label->isHidden() || !label->text().isEmpty() || !label->toolTip().isEmpty()) return fail(__LINE__);
    const auto priorLayouts=savedLayouts;
    Glance::Layout sampleLayout;
    sampleLayout.name="Private fixture";
    if (!savedLayouts.put(sampleLayout)) return fail(__LINE__);
    setPresentation(true);
    showLayouts();
    if (!presenting || !readout->isHidden() || !panel.windowTitle().contains("Presentation mode") ||
        tray.toolTip().contains("test-headless") || traySignature!="hidden" ||
        glanceMenu.status->text().contains("test-headless") || !panelCosts->isHidden()) return fail(__LINE__);
    for (auto *action:layoutMenu->actions()) if (action->text().contains("Private fixture")) return fail(__LINE__);
    for (auto *action:std::as_const(lines))
        if (action->text().contains("test-headless") || action->text().contains("82,104")) return fail(__LINE__);
    savedLayouts=priorLayouts;
    setPresentation(false);
    if (!panel.windowTitle().contains("test-headless") || readout->isHidden()) return fail(__LINE__);
    panel.setVisible(widgetVisible);
    applyGlance(previousWidget);
    for (const auto &section : Dashboard::sections()) for (const auto &item : section.tabs) {
        if (item.page==Page::Machines || item.page==Page::Management) continue;
        navigate(item.page);
        display(snapshot);
        if (item.page==Page::Security) {
            const auto opened=[&](const QString &host) {
                return wait([&]{return machineChecks && machineChecks->isSecurity() && machineChecks->isVisible() &&
                    !machineChecks->actions.busy && machineChecks->actions.host==host;}) &&
                    machineChecks->actions.readable() && machineChecks->actions.privacy && !machinePanel &&
                    machineChecks->findChild<QAbstractButton *>("privacyWatch") &&
                    !machineChecks->actions.watching() && !machineChecks->findChild<QPushButton *>("privacySettingAction") &&
                    heading->text()==QString::fromLatin1(section.name) && concealed();
            };
            if (!opened("test-headless") || machineChecks->actions.report.contains("privacyPermissions") ||
                machineChecks->findChild<QAbstractButton *>("privacy-0-settings")) return fail(__LINE__);
            screenshot("security");
            machineChecks->findChild<QAbstractButton *>("privacyWatch")->click();
            if (!wait([&]{return machineChecks->actions.watching() && !machineChecks->actions.busy;}) ||
                !choose("test-win") || !opened("test-win") || !machineChecks->actions.historical() ||
                !choose("test-desk") || !opened("test-desk") ||
                machineChecks->actions.report.value("privacyPermissions").toArray()!=QJsonArray{"insights","ai-privacy"} ||
                !machineChecks->findChild<QAbstractButton *>("privacy-0-settings")) return fail(__LINE__);
            screenshot("security-granted");
            if (!choose("test-headless") || !opened("test-headless") ||
                machineChecks->findChild<QAbstractButton *>("privacy-0-settings")) return fail(__LINE__);
            continue;
        }
        if (!shared() || !concealed() || currentPage!=item.page || machinePanel->selectedMachine()!="test-headless" ||
            heading->text()!=QString::fromLatin1(section.name) || machineChoice->accessibleName()!="test-headless")
            return fail(__LINE__);
        if (item.page==Page::Diagnostics) {
            auto *picker=sectionTabs->findChild<QComboBox *>("dashboardChooser");
            if (!picker || picker->count()!=4) return fail(__LINE__);
            for (int tab : {1,2}) {
                picker->setCurrentIndex(tab);
                if (!wait([&]{return machineChecks && !machineChecks->actions.busy;}) ||
                    machinePanel || !concealed() || !machineChecks->actions.readable() ||
                    machineChecks->actions.host!="test-headless" || machineChecks->findChild<QPushButton *>("checkUpdate") ||
                    machineChecks->findChild<QAbstractButton *>("updateHistory") ||
                    machineChecks->findChild<QAbstractButton *>("tool-codex")) return fail(__LINE__);
                screenshot(tab==1 ? "update-center":"system");
            }
            picker->setCurrentIndex(0);
            if (!wait(shared) || machineChecks || !concealed()) return fail(__LINE__);
        }
    }
    openSettings();
    if (heading->text()!="Settings" || !shared() || !concealed()) return fail(__LINE__);
    // Opening display preferences for a read-only headless host may never
    // switch hosts, initiate a remote query or authorize an action.
    const auto accessibleViews=[&] {
        navigate(Page::Performance);
        if (!shared() || !concealed() || !choose("@local") || !localPage()) return false;
        auto current=resource;
        current.now=snapshot.now+2;
        auto previous=current;
        previous.now-=15;
        previous.files+=17;
        display(previous);
        const auto priorStatus=status->accessibleName();
        display(current,true);
        if (data.now!=current.now || status->accessibleName()!=priorStatus) return false;
        display(data);
        if (status->accessibleName()==priorStatus) return false;
        screenshot("accessibility-performance");
        navigate(Page::Local);
        if (!insights->isVisible() || !Dashboard::accessibility.increaseContrast) return false;
        screenshot("accessibility-local-ai");
        navigate(Page::Machines);
        if (!allMachines->isVisible()) return false;
        screenshot("accessibility-fleet");
        if (!choose("test-headless") || !concealed() || !shared()) return false;
        display(snapshot);
        openSettings();
        return accessibilityButton->isVisible() && Dashboard::accessibility.textScale==130;
    };
    if (!accessibilityButton->isVisible() || !AccessibilityPanels::run(accessibilityButton,prefs,accessibleViews) ||
        !shared() || !concealed() || state->queries || machinePanel->selectedMachine()!="test-headless")
        return fail(__LINE__);
    if (!choose("test-win") || !machineSettings || !shared() || !concealed()) return fail(__LINE__);
    navigate(Page::Machines);
    if (!choose("test-headless") || !machineSettings || heading->text()!="Settings" || !shared())
        return fail(__LINE__);
    bool sawSettings=false;
    QTimer checkDialog;
    QTimer::singleShot(0,&checkDialog,[&] {
        auto *dialog=qobject_cast<QDialog *>(QApplication::activeModalWidget());
        sawSettings=dialog && dialog->windowTitle()=="AgentMeter settings" &&
                    dialog->findChild<QWidget *>("accessibilityPanel");
        if (dialog) dialog->reject();
    });
    if (!choose("@local") || !sawSettings || !localPage() || machineSettings) return fail(__LINE__);
    navigate(Page::Storage);
    if (!choose("test-win") || !shared() || !concealed() || currentPage!=Page::Storage || state->queries ||
        !machinePanel->findChild<QLabel *>("machineSource")->text().contains("Historical")) return fail(__LINE__);
    screenshot("readonly");
    if (!choose("test-desk") || !wait(storage) || !concealed() || state->live!=1 || state->cached ||
        visibleBody()->findChildren<QFrame *>("storageSurface").size()<6 ||
        visibleBody()->findChild<QComboBox *>("storagePeriod")->currentData()!="7d") return fail(__LINE__);
    screenshot("storage");
    auto *add=visibleBody()->findChild<QPushButton *>("storageAddFolder");
    if (!add || !add->isVisible() || !add->toolTip().contains("selected machine") ||
        visibleBody()->findChildren<QLabel *>("storageWriter").size()!=3) return fail(__LINE__);
    add->click();
    auto *help=visibleBody()->findChild<QPlainTextEdit *>("storageDetailsText");
    if (!help || !help->toPlainText().contains("selected machine") || !help->toPlainText().contains("headless") ||
        !help->isReadOnly() || state->live!=1 || state->cached) return fail(__LINE__);
    help->window()->close();
    if (workspace->horizontalScrollBar()->maximum()>0) return fail(__LINE__);
    resize(690,530);
    screenshot("compact");
    if (!collapsed || !concealed() || machineChoice->accessibleName()!="test-desk") return fail(__LINE__);
    resize(1120,870);
    // Keep the exact period when the same installation becomes unreachable.
    // A default 7d request would be a different snapshot.
    state->days=30;
    const auto *panel=machinePanel;
    auto *range=visibleBody()->findChild<QComboBox *>("storagePeriod");
    range->setCurrentIndex(range->findData("30d"));
    if (!wait([&] { return storage() && state->live==2; })) return fail(__LINE__);
    state->stale=true;
    auto stale=enrolled;
    stale["readRoute"]=stale["controlRoute"]=false;
    stale["detail"]="Windows · Direct SSH · 1 h ago · Cached reads only";
    inventory(stale);
    if (!wait(storage) || panel!=machinePanel || state->cached!=1 || state->live!=2 ||
        visibleBody()->findChild<QComboBox *>("storagePeriod")->currentData()!="30d" ||
        !machinePanel->findChild<QLabel *>("fleetToolAge")->text().contains("Stale")) return fail(__LINE__);
    state->stale=false;
    state->deny=true;
    inventory(enrolled);
    if (!wait(shared) || state->live!=2 || state->cached!=2 || !concealed()) return fail(__LINE__);
    state->deny=false;
    state->unknown=true;
    state->days=7;
    if (!choose("test-desk") || !wait(shared) || state->live!=2 || state->cached!=3) return fail(__LINE__);
    machinePanel->findChild<QPushButton *>("machineVisit")->click();
    auto *review=machinePanel->findChild<QMessageBox *>("machineVisitReview");
    if (!review || state->live!=2) return fail(__LINE__);
    review->button(QMessageBox::Yes)->click();
    if (!wait(storage) || state->live!=3 || !visit.active()) return fail(__LINE__);
    state->unknown=false;
    auto *selector=machinePanel->findChild<QComboBox *>("fleetToolSelector");
    selector->setCurrentIndex(selector->findData("@shared"));
    if (!shared() || visit.active()) return fail(__LINE__);
    inventory(stale);
    if (!wait(shared) || selector->currentData()!="@shared") return fail(__LINE__);
    auto reportOnly=stale;
    reportOnly["enrolled"]=false;
    reportOnly["mode"]="report";
    inventory(reportOnly);
    if (!shared()) return fail(__LINE__);
    inventory(enrolled);
    if (!wait(shared) || selector->currentData()!="@shared" || state->cached!=3 || state->live!=3)
        return fail(__LINE__);
    state->hold=true;
    selector->setCurrentIndex(selector->findData("storage"));
    if (!wait([&] {return state->waiting.tryAcquire();})) return fail(__LINE__);
    auto denied=enrolled;
    auto deniedPages=enrolled.value("pages").toObject();
    auto blocked=deniedPages.value("Storage/Overview").toObject();
    blocked["access"]="denied";
    blocked["automatic"]=false;
    deniedPages["Storage/Overview"]=blocked;
    denied["pages"]=deniedPages;
    inventory(denied);
    state->hold=false;
    state->release.release();
    if (!shared() || visit.active() || state->live!=4) return fail(__LINE__);
    inventory(enrolled);
    machinePanel->findChild<QPushButton *>("fleetToolReload")->click();
    if (!wait(storage) || state->live!=5) return fail(__LINE__);
    auto replaced=enrolled;
    replaced["machineID"]=QString(32,'c');
    replaced["selectionKey"]="managed:"+QString(32,'c');
    inventory(replaced);
    if (!shared() || !concealed() || !machineMissing || visit.active() || storage()) return fail(__LINE__);
    inventory(enrolled);
    state->hold=true;
    if (!choose("test-desk") || !wait([&] {return state->waiting.available()>0;})) return fail(__LINE__);
    inventory({});
    state->release.release();
    if (!shared() || !concealed() || !machineMissing || currentPage!=Page::Storage) return fail(__LINE__);
    if (!choose("test-headless") || !shared() || machinePanel->selectedMachine()!="test-headless") return fail(__LINE__);
    navigate(Page::Machines);
    screenshot("fleet");
    if (allMachines->isHidden() || fleetPage->isVisible() || metrics->isVisible() ||
        machineChoice->accessibleName()!="All machines") return fail(__LINE__);
    if (!choose("test-win") || currentPage!=Page::Storage || !shared() || !concealed()) return fail(__LINE__);
    auto ambiguous=offline;
    ambiguous["host"]="TEST-WIN";
    receiveMachines({{"dashboard",QJsonArray{local,remote,offline,ambiguous}}});
    if (!machineMissing || machineIssue.isEmpty() || !concealed() || machineRows.size()!=2) return fail(__LINE__);
    navigate(Page::Agents);
    if (!choose("@local") || remotePage() || machinePanel || !traffic->isVisible() || !status->isVisible() ||
        !metrics->isVisible() || state->unexpected) return fail(__LINE__);
    const auto stamp=QDateTime::currentSecsSinceEpoch();
    const QJsonObject active{{"state","current"},{"count",2},{"observed",stamp},{"validUntil",stamp+91},
                             {"summary","Claude · 2 waiting · oldest 1m 42s"}};
    if (Dashboard::activeWait(active,stamp+91)) return fail(__LINE__);
    auto pending=remote,here=local,expired=offline;
    pending["waiting"]=active;
    here["waiting"]=active;
    expired["waiting"]=active;
    receiveMachines({{"dashboard",QJsonArray{here,pending,expired}}});
    const auto openWait=[&](const QString &alias) {
        QCoreApplication::processEvents();
        for (auto *button:allMachines->findChildren<QPushButton *>("openMachineWaits")) {
            if (button->isVisible() && button->property("host")==alias) { button->click(); return true; }
        }
        return false;
    };
    navigate(Page::Machines);
    screenshot("fleet-waiting");
    if (openWait("test-win") || !openWait("test-headless") || currentPage!=Page::Agents ||
        !shared() || !concealed() || state->unexpected) return fail(__LINE__);
    navigate(Page::Machines);
    if (!openWait("@local")) return fail(__LINE__);
    if (currentPage!=Page::Agents || !localPage()) return fail(__LINE__);
    if (view->currentData()!="waiting") return fail(__LINE__);
    view->setCurrentIndex(0);
    const auto openSecurity=[&](const QString &alias) {
        QCoreApplication::processEvents();
        for (auto *button:allMachines->findChildren<QPushButton *>("openMachineSecurity")) {
            if (button->isVisible() && button->property("host")==alias && !button->accessibleName().isEmpty()) {
                button->click();
                return true;
            }
        }
        return false;
    };
    navigate(Page::Machines);
    if (!openSecurity("test-headless") || currentPage!=Page::Security || !remotePage() ||
        !machineChecks || !machineChecks->isSecurity() || machineChecks->actions.host!="test-headless" ||
        machineSettings || state->unexpected) return fail(__LINE__);
    navigate(Page::Machines);
    if (!openSecurity("@local") || currentPage!=Page::Security || !localPage() ||
        !security->isVisible() || machineSettings || state->unexpected) return fail(__LINE__);
    navigate(Page::Agents);
    resize(oldSize);
    machineQuery={};
    receiveMachines({{"dashboard",QJsonArray{local}}});
    return true;
}
