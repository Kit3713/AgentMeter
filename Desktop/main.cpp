#include "dashboardtheme.h"
#include "activitydelegate.h"
#include "workspace.h"
#include "fleettools.h"
#include "machineview.h"
#include "discoverypanel.h"
#include "hub.h"
#include "reportersetup.h"
#include "dayhistory.h"
#include "timerpanel.h"
#include "glanceoptions.h"
#include "glancelayouts.h"
#include "developerchecks.h"
#include "claudeconnection.h"
#include "priceeditor.h"
#include "modelprofile.h"
#include "usagechart.h"
#include "live.h"
#include "fleet.h"
#include "insights.h"
#include "navigation.h"
#include "planallowance.h"
#include "planexplanation.h"
#include "testprofile.h"
#include "../Tests/InteractiveDesktop.h"
#include "../Tests/ActivityPreview.h"
#include "../Tests/QuotaPacePanels.h"
#include "../Tests/GlanceQtPanels.h"
#include "../Tests/GlanceQtForecast.h"
#include "../Tests/ReporterSetupPanels.h"
#include "../Tests/DayHistoryPanels.h"
#include "../Tests/AccessibilityPanels.h"
#include "../Tests/WatchdogPanels.h"
#include "../Tests/DeveloperChecksPanels.h"
#include <QtWidgets>
#include <QRawFont>
#include <QtConcurrent/QtConcurrentRun>
#include <algorithm>
#include <optional>

namespace {
namespace Glance = Dashboard::Glance;
QString compact(qint64 n)
{
    const QStringList suffix{"","K","M","B","T"};
    double v = n;
    int i = 0;
    while (v >= 1000 && i < 4) { v /= 1000; ++i; }
    return QString::number(v,'f',!i ? 0 : v >= 100 ? 1 : 2) + suffix[i];
}



const QStringList accents = {Dashboard::accent, "#73baff", "#c4a1ff", "#ffb570", "#ff91b5"};
QString tint(int n) { return accents.value(n,accents.first()); }

void applyAppearance(int color, bool compactCards)
{
    const auto chosen = tint(color);
    qApp->setProperty("dashboardAccent", QColor(chosen));
    const auto css = dashboardTheme(chosen, compactCards);
    if (css != qApp->styleSheet()) qApp->setStyleSheet(css);
}

QIcon icon(double percent = -1, QString color=accents.first(), bool ringOnly=false)
{
    if (percent<0 && !TestProfile::interactive()) return QIcon(":/AgentMeter.png");
    QPixmap px(64,64);
    px.fill(Qt::transparent);
    QPainter p(&px);
    p.setRenderHint(QPainter::Antialiasing);
    if (TestProfile::interactive()) {
        p.setPen(Qt::NoPen);
        p.setBrush(QColor("#ffc65b"));
        p.drawRoundedRect(px.rect(),18,18);
        auto font=p.font();
        font.setPixelSize(48);
        font.setBold(true);
        p.setFont(font);
        p.setPen(QColor("#172431"));
        p.drawText(px.rect(),Qt::AlignCenter,"T");
        p.end();
        return QIcon(px);
    }
    p.setBrush(QColor("#112934"));
    p.setPen(Qt::NoPen);
    p.drawRoundedRect(px.rect(),18,18);
    p.setPen(QPen(QColor("#415262"),ringOnly?10:5));
    p.drawEllipse(QRect(6,6,52,52));
    p.setPen(QPen(QColor(color),ringOnly?10:5,Qt::SolidLine,Qt::RoundCap,Qt::RoundJoin));
    {
        p.drawArc(QRect(6,6,52,52),90*16,-qRound(qBound(0.,percent,100.)*57.6));
        if (ringOnly) { p.end(); return QIcon(px); }
        p.setPen(Qt::white);
        QFont font;
        font.setBold(true);
        const auto label=Limits::gaugeNumber(percent);
        font.setPixelSize(label.size() < 3 ? 26 : 20);
        p.setFont(font);
        p.drawText(px.rect(),Qt::AlignCenter,label);
    }
    return QIcon(px);
}

const QStringList fields{"Tokens today","Excl. reads","Cache hit","Tokens / min","AI CPU","AI memory",
                         "AI reads / s","AI writes / s","AI processes","Output","Active minutes",
                         "Peak minute","Cache writes","Thinking","Records","Long input","Codex left","Claude left","AG Gemini left","AG Claude/GPT left","Busy agents","Recent agents"
                         ,"Linked GPU ms/s","Worker GPU ms/s","System GPU","Est. active agents","API estimate","Terminal jobs","Subagents","Fresh input","Cache reads","Previous hour","Disk reads / s","Disk writes / s","Direct writes / s","Child writes / s"
};
QString reading(int id, const Snapshot &s)
{
    const auto &m = s.all;
    auto value = [&](QString key, QString unit) {
        const auto n = s.impact[key];
        if (!n.isDouble()) return QString("—");
        if (unit == "%" || unit == " ms/s") return QString::number(n.toDouble(),'f',1) + unit;
        if (unit=="B") return byteLabel(n,key.endsWith("Bps"));
        return compact(qRound64(n.toDouble())) + unit;
    };
    switch (id) {
    case 0: return compact(m.total());
    case 1: return compact(m.fresh+m.output);
    case 2: return m.cacheLabel();
    case 3: {
        if (s.engineMeter.value("perMinute").isDouble())
            return compact(s.engineMeter.value("perMinute").toInteger());
        qint64 tokens = 0;
        for (int i = 1; i <= 15; ++i) tokens += m.minutes.value(s.now/60-i).total();
        return s.now-QDateTime::fromSecsSinceEpoch(s.now).date().startOfDay().toSecsSinceEpoch() < 900 ?
               QString("—") : compact(tokens/15);
    }
    case 4: return value("cpuPct","%");
    case 5: return value("memoryBytes","B");
    case 6: return value("readBps","B");
    case 7: return value("writeBps","B");
    case 8: return value("linkedProcesses","");
    case 32: return value("diskReadBps","B");
    case 33: return value("diskWriteBps","B");
    case 34: return value("directWriteBps","B");
    case 35: return value("childWriteBps","B");
    case 9: return compact(m.output);
    case 10: return QString::number(m.minutes.size());
    case 11: return compact(m.peakMinute());
    case 12: return m.writesKnown ? compact(m.write)+(m.writesKnown<m.records ? "*" : "") : "—";
    case 13: return m.thinkingKnown ? compact(m.thinking)+(m.thinkingKnown<m.records ? "*" : "") : "—";
    case 14: return compact(m.records);
    case 15: return compact(m.longInput);
    case 20: return QString::number(s.busy.size());
    case 21: return QString::number(s.agents().size()-s.busy.size());
    case 22: return value("aiGPUMsPerSecond"," ms/s");
    case 23: return value("runtimeGPUMsPerSecond"," ms/s");
    case 24: return value("systemGPUPercent","%");
    case 25: {
        int n=0;
        for (auto v : s.estimates()) n+=v.toInt();
        return "≈"+QString::number(n);
    }
    case 26: return m.money();
    case 27: {
        int n=0; for (const auto &v : s.jobs) n+=int(v.size());
        return QString::number(n);
    }
    case 29: return compact(m.fresh);
    case 30: return m.cacheReadsLabel(compact(m.cached));
    case 31: {
        if (s.engineMeter.value("projectedHour").isDouble())
            return compact(s.engineMeter.value("projectedHour").toInteger());
        const auto start=QDateTime::fromSecsSinceEpoch(s.now).date().startOfDay().toSecsSinceEpoch();
        if (s.now-start<3600) return "—";
        qint64 sum=0;
        for (int i=1;i<=60;++i) sum+=m.minutes.value(s.now/60-i).total();
        return compact(sum);
    }
    case 28: {
        int n=0; for (const auto &v : s.subagents) n+=int(v.size());
        return QString::number(n);
    }
    default: {
        if (id<16 || id>19) return QString("—");
        const auto quota=Limits::tightest(s.quotas,id-16);
        return quota.minutes ? Limits::gaugeNumber(quota.left,1)+(quota.minutes==300 ? "% 5h" : "% 7d")
                             : QString("—");
    }
    }
}

// A form in a scrollable tab is sized from its minimum hint. A wrapped
// tray preview otherwise reserves a single line and the form takes the
// extra lines out of the widget tiles above it.
class TrayPreviewLabel final : public QLabel {
public:
    QSize minimumSizeHint() const override {
        auto size = QLabel::minimumSizeHint();
        size.setHeight(qMax(size.height(), heightForWidth(qMax(width(), size.width()))));
        return size;
    }
protected:
    void resizeEvent(QResizeEvent *event) override {
        QLabel::resizeEvent(event);
        if (event->oldSize().width() != event->size().width()) updateGeometry();
    }
};

class Window : public QWidget {
    QSettings prefs;
    Dashboard::ReadingCadence cadence;
    QPushButton *accessibilityButton = new QPushButton(tr("Accessibility…"));
    QWidget *fleetPage=new QWidget;
    using Page = Dashboard::Page;
    Page currentPage = Page::Agents;
    Dashboard::SectionTabs *sectionTabs = new Dashboard::SectionTabs;
    Dashboard::Panels *details = new Dashboard::Panels;
    FleetToolsPanel *managedTools = nullptr;
    FleetToolsPanel *machinePanel = nullptr;
    QVBoxLayout *machineCenter = new QVBoxLayout;
    QLabel *machineWaiting = new QLabel;
    QWidget *machineInfo = new QWidget;
    QLabel *machineInfoTitle = new QLabel, *machineInfoSource = new QLabel, *reportedUsage = new QLabel;
    QPushButton *machineAccess = new QPushButton("Manage access…");
    QPushButton *machineUsage = new QPushButton("Usage history");
    Dashboard::MachineOverview *allMachines = new Dashboard::MachineOverview;
    QWidget *fleetBar = new QWidget;
    QPushButton *newComputer = new QPushButton("Add computer…");
    QPushButton *advancedFleet = new QPushButton("Connections and details");
    SidebarButton *machineChoice = new SidebarButton(SidebarButton::Role::Machine);
    // Keep the menu outside the rail's transparent child style.
    QMenu *machineMenu = new QMenu(this);
    QJsonArray machineRows{Dashboard::localMachine()};
    QJsonObject machine;
    bool waitingRequested=false;
    bool timersRequested=false;
    QString machineIssue;
    Dashboard::MachineVisit visit;
    Page lastMachinePage = Page::Agents;
    bool machineSettings = false;
    bool lastMachineSettings = false;
    bool readingMachines = false, machinesAgain = false, machineMissing = false;
    quint64 machineRevision = 0;
    qint64 lastInventory = 0;
    FleetToolsPanel::Query machineQuery;
    QGridLayout *toolbar = new QGridLayout;
    QScrollArea *navigation = new QScrollArea;
    QPushButton *connection = new QPushButton("Connect usage…");
    QPushButton *dayHistory = new QPushButton("Day history…");
    QPointer<Dashboard::DayHistoryDialog> dayWindow;
    int diagnosticView=0;
    bool thresholdSettings=false;
    QPointer<Dashboard::DeveloperChecksPanel> machineChecks;
    QPushButton *timerBadge=new QPushButton(tr("Timers…"));
    QPointer<Dashboard::Watchdogs::LocalDialog> timerWindow;
    QTimer timerBadgeExpiry;
    bool navigating = false;
    bool stackedToolbar = false;
    QComboBox *costHost=new QComboBox;
    QMap<QString,QJsonObject> comparisons;
    CostComparison *costTable=new CostComparison;
    QLabel *folderState=new QLabel;
    QPushButton *disconnectFolder=new QPushButton("Disconnect folder");
    QLabel *fleetBanner=new QLabel;
    QTreeWidget *hosts=new QTreeWidget;
    QComboBox *fleetHost=new QComboBox, *fleetField=new QComboBox;
    ResourceTrend *fleetChart=new ResourceTrend;
    QJsonObject histories;
    void drawHistory() {
        const auto points=histories.value(fleetHost->currentText()).toArray();
        const int field=fleetField->currentIndex()+1;
        const bool cpuMetric=field==1 || field==4;
        QList<QPair<qint64,double>> values;
        for (QJsonValue raw : points) {
            const auto p=raw.toArray();
            const auto n=p.at(field).toInteger();
            const auto t=p.at(0).toInteger();
            if (!values.isEmpty()) for (auto m=values.last().first/60+1;m<t/60;++m) values.append({m*60,-1});
            values.append({t,n<0 ? -1. : n/(cpuMetric?10.:1048576.)});
        }
        fleetChart->set(values,cpuMetric?"%":field==2?" MiB":" MiB/s","Reported hour · Arrow keys show local time",{0,60});
        for (QWidget *w : QList<QWidget*>{fleetHost,fleetField,fleetChart}) w->setVisible(!points.isEmpty());
    }
    struct FleetView {
        QJsonObject inventory, local;
        QString folder;
        bool folderAvailable = false;
    };
    QFutureWatcher<FleetView> fleetReader;
    bool readingFleet=false, readAgain=false;
    QTimer pollTimer;
    std::shared_ptr<Hub::Publisher> publisher;
    bool publishing=false, publishAgain=false;
    QString hubStatus;
    // Only value snapshots and shared services enter the pool. The window
    // owns the completion connection and gets every UI update on its thread.
    template<class Task, class Completion>
    void fleetTask(Task task, Completion completion) {
        using Job = QFutureWatcher<decltype(task())>;
        auto *job=new Job(this);
        connect(job,&Job::finished,this,[job,completion=std::move(completion)]{
            const auto result=job->result();
            job->deleteLater();
            completion(result);
        });
        job->setFuture(QtConcurrent::run(std::move(task)));
    }
    void publishFleet() {
        if (testing || TestProfile::interactive()) return;
        if (publishing) { publishAgain=true; return; }
        publishing=true;
        if (!publisher) {
            publisher=Hub::Publisher::background();
            connect(qApp,&QCoreApplication::aboutToQuit,this,[this]{
                pollTimer.stop();
                publisher->stop();
            });
        }
        fleetTask([writer=publisher,sample=data]{return writer->tick(&sample);},
                  [this](const QString &status){
            publishing=false;
            hubStatus=status;
            describeHost();
            if (publishAgain) { publishAgain=false; publishFleet(); }
        });
    }
    bool setupRunning = false;
    bool remoteSetup(const Hub::Reporter &reporter={},const std::optional<Hub::Viewing> &draft={}) {
        if (setupRunning || TestProfile::interactive()) return false;
        Hub::ReporterSetup dlg(this,reporter,[this](const QString &host){ return reporterFor(host); });
        while (dlg.exec()==QDialog::Accepted) {
            const auto p = dlg.selection();
            const auto plan=p.preview();
            if (plan.isEmpty()) {
                QMessageBox::warning(this,"Check setup","Use short SSH aliases. Enter a unique aggregator name together with at least one sharing option.");
                continue;
            }
            QMessageBox review(QMessageBox::Question,tr("Review reporter setup"),plan,QMessageBox::Cancel,this);
            review.setTextFormat(Qt::PlainText);
            auto *apply = review.addButton(tr("Apply to %1").arg(p.host),QMessageBox::AcceptRole);
            review.setDefaultButton(QMessageBox::Cancel);
            review.exec();
            if (review.clickedButton()!=apply) continue;
            if (testing || setupRunning) return false;
            const auto latest = reporterFor(p.host);
            if (latest.revoked || (p.install && latest.current)) {
                QMessageBox::warning(this,tr("Check setup"),latest.revoked ? latest.note :
                    tr("AgentMeter is already installed for this login. Review the plan without installation."));
                continue;
            }
            setupRunning = true;
            describeHost();
            fleetTask([p]{return p.apply();},[this,p,reporter,draft](const QString &error) {
                setupRunning = false;
                describeHost();
                if (error.isEmpty()) {
                    QMessageBox done(QMessageBox::Information, tr("Setup complete"),
                        tr("AgentMeter verified on %1. ").arg(p.host) + (p.history ? tr("Background reporting and local history configured.") :
                        p.start ? tr("Background polling configured.") : tr("Existing collector settings preserved.")),
                        QMessageBox::Close,this);
                    const bool saved = !draft && !reporter.host.isEmpty();
                    done.setInformativeText(saved ? tr("Your reporting connection is unchanged.") :
                        tr("Choose a separate reporting login for viewing when ready."));
                    QPushButton *viewing = nullptr;
                    if (!saved) viewing = done.addButton(tr("Set up viewing…"),QMessageBox::ActionRole);
                    else if (!pollingPaused(reporter.host))
                        viewing = done.addButton(tr("Refresh connection"),QMessageBox::ActionRole);
                    done.setDefaultButton(QMessageBox::Close);
                    done.exec();
                    if (viewing && done.clickedButton()==viewing) {
                        if (saved) pollSelected(reporter.host);
                        else {
                            auto pendingView = draft.value_or(Hub::Viewing{});
                            pendingView.os = p.os;
                            pendingView.models = false;
                            addComputerFor(p.host,pendingView);
                        }
                    }
                    if (p.phone && QMessageBox::question(this,"Private phone address","Copy this machine’s private phone path to the clipboard? Append it to the private HTTPS address.")==QMessageBox::Yes) {
                        auto path=new QFutureWatcher<QString>(this);
                        connect(path,&QFutureWatcher<QString>::finished,this,[this,path]{
                            auto value=path->result(); path->deleteLater();
                            if (value.isEmpty()) QMessageBox::warning(this,"Phone","Unable to read the private path.");
                            else QApplication::clipboard()->setText(value);
                        });
                        path->setFuture(QtConcurrent::run([p]{ QString v; p.apply(&v); return v; }));
                    }
                }
                else QMessageBox::warning(this,"Setup incomplete",error);
            });
            return true;
        }
        return false;
    }
    void configureHub() {
        QDialog dlg(this);
        dlg.setWindowTitle("Fleet aggregator");
        QFormLayout form(&dlg);
        auto role=Hub::role();
        QLabel info("Collect once here while AgentMeter runs. Use an always-on computer for access while your laptop sleeps. Each machine needs a unique name.");
        info.setWordWrap(true); info.setMinimumWidth(370);
        form.addRow(&info);
        QLineEdit name(role.value("name").toString());
        name.setPlaceholderText("Example: studio-server");
        form.addRow("This machine",&name);
        QCheckBox phone("Serve a read-only phone summary on 127.0.0.1:8098");
        QCheckBox share("Allow fleet export over existing SSH connections");
        phone.setChecked(!role.value("key").toString().isEmpty());
        share.setChecked(role.value("share").toBool());
        form.addRow(&phone); form.addRow(&share);
        QLabel privacy("Phone includes linked fleets. SSH shares this computer and direct machines only, without model names or session titles. Use a private HTTPS proxy on your LAN or VPN. Keep the phone path private. Saving rotates the path.");
        privacy.setWordWrap(true); form.addRow(&privacy);
        QPushButton copy("Copy private phone path");
        copy.setEnabled(phone.isChecked()); form.addRow(&copy);
        connect(&copy,&QPushButton::clicked,&dlg,[&]{
            const auto key=Hub::role().value("key").toString();
            if (!key.isEmpty()) { QApplication::clipboard()->setText("/"+key+"/feed.json"); copy.setText("Copied · append to your HTTPS address"); }
        });
        QDialogButtonBox buttons(QDialogButtonBox::Save|QDialogButtonBox::Cancel);
        auto off=buttons.addButton("Turn off",QDialogButtonBox::DestructiveRole);
        off->setEnabled(!role.isEmpty());
        connect(off,&QPushButton::clicked,&dlg,[&]{dlg.done(2);});
        connect(&buttons,&QDialogButtonBox::accepted,&dlg,&QDialog::accept);
        connect(&buttons,&QDialogButtonBox::rejected,&dlg,&QDialog::reject);
        form.addRow(&buttons);
        const int result=dlg.exec();
        if (!result) return;
        const bool servePhone=result==1 && phone.isChecked();
        fleetTask([result,alias=name.text().trimmed(),servePhone,exporting=share.isChecked()]{
            return result==2 ? Hub::disable() : Hub::configure(alias,servePhone,exporting);
        },[this,servePhone](bool ok){
            if (!ok) {
                QMessageBox::warning(this,"Fleet","Check the unique name, sharing options and storage permissions.");
                return;
            }
            publishFleet();
            refreshFleet();
            if (servePhone) QMessageBox::information(this,"Phone setup","Forward your private HTTPS address to http://127.0.0.1:8098. Reopen Aggregator and copy the new phone path to append to that address.");
        });
    }
    QSet<QString> pending;
    QHash<QString,Hub::PollResult> notices;
    QJsonArray registrations, directReports;
    QString registrationError;
    quint64 registrationRevision=0;
    bool changingRegistration=false, readingRegistrations=false;
    QWidget *connectionControls = new QWidget;
    QComboBox *connections=new QComboBox;
    QLabel *connectionState=new QLabel;
    QLabel *reporterState=Hub::setupNote({});
    QPushButton *setupConnection=new QPushButton("Set up reporter…");
    QPushButton *addConnection=new QPushButton("Add via SSH…");
    QPushButton *retryPolling=new QPushButton("Refresh");
    QPushButton *pausePolling=new QPushButton("Pause");
    QPushButton *forgetConnection=new QPushButton("Disconnect");
    QJsonObject registration(const QString &host) const {
        for (QJsonValue peer : registrations)
            if (peer["host"].toString()==host) return peer.toObject();
        return {};
    }
    bool pollingPaused(const QString &host) const { return registration(host).value("paused").toBool(true); }
    Hub::Reporter reporterFor(const QString &host) const {
        for (QJsonValue peer : registrations) {
            const auto name=peer["host"].toString();
            if (!name.isEmpty() && name.compare(host,Qt::CaseInsensitive)==0)
                return Hub::Reporter::saved(peer.toObject(),directReports,notices.value(name));
        }
        return {};
    }
    void connectionButtons() {
        const auto host=connections->currentText();
        connectionControls->setVisible(connections->count() > 0);
        const bool enabled=!host.isEmpty() && !changingRegistration;
        const bool paused=pollingPaused(host);
        newComputer->setEnabled(!changingRegistration && !setupRunning);
        addConnection->setEnabled(!changingRegistration && !setupRunning);
        setupConnection->setEnabled(enabled && !setupRunning);
        setupConnection->setVisible(!host.isEmpty());
        reporterState->setVisible(!host.isEmpty());
        if (!host.isEmpty()) reporterState->setText(reporterFor(host).note);
        pausePolling->setText(enabled && paused ? "Resume" : "Pause");
        pausePolling->setEnabled(enabled);
        retryPolling->setEnabled(enabled && !paused && !pending.contains(host));
        forgetConnection->setEnabled(enabled);
    }
    void describeHost() {
        QStringList lines;
        if (setupRunning) lines<<tr("Setting up reporter…");
        if (!hubStatus.isEmpty()) lines<<hubStatus;
        if (!registrationError.isEmpty()) lines<<registrationError;
        for (QJsonValue p : std::as_const(registrations)) {
            const auto name=p["host"].toString();
            lines<<name+(p["hub"].toBool()?" (aggregator)":"")+"   ·   "+(p["paused"].toBool() ? "Polling paused" :
                pending.contains(name) ? "Refreshing…" : notices.contains(name) ? notices.value(name).status : tr("Waiting for report"));
        }
        connectionState->setText(lines.join("\n"));
        connectionState->setVisible(!lines.isEmpty());
        connectionButtons();
    }
    void showRegistrations(const QJsonObject &reply) {
        const auto rows=reply.value("connections");
        registrationError=rows.isArray() ? QString{} : reply.value("error").toString("Fleet connections unavailable.");
        registrations=rows.toArray();
        const auto selected=connections->currentText();
        const QSignalBlocker guard(connections);
        connections->clear();
        for (QJsonValue p : std::as_const(registrations)) connections->addItem(p["host"].toString());
        connections->setCurrentText(selected);
        notices.removeIf([this](auto item){return connections->findText(item.key())<0;});
        describeHost();
    }
    void reloadRegistrations(const QString &only={},bool poll=true) {
        const auto revision=++registrationRevision;
        readingRegistrations=true;
        fleetTask([]{return Hub::list();},[this,revision,only,poll](const QJsonObject &reply){
            if (revision!=registrationRevision) return;
            readingRegistrations=false;
            changingRegistration=false;
            showRegistrations(reply);
            if (!only.isEmpty()) connections->setCurrentText(only);
            if (poll) pollSelected(only);
            refreshFleet();
        });
    }
    template<class Task>
    void changeRegistration(Task update, const QString &failure, const QString &only={}) {
        if (changingRegistration || testing || TestProfile::interactive()) return;
        changingRegistration=true;
        ++registrationRevision; // Discard any connection list read before this change.
        connectionButtons();
        fleetTask(std::move(update),[this,failure,only](bool ok){
            reloadRegistrations(only,ok);
            if (!ok) QMessageBox::warning(this,"Fleet",failure);
        });
    }
    QFuture<QJsonObject> folderHistory;
    void pollFleet() {
        if (testing || TestProfile::interactive()) return;
        publishFleet();
        if (!prefs.value("fleetFolder").toString().isEmpty() && !folderHistory.isRunning()) {
            const auto capture=[] {
                return Hub::claim() ? Engine::query({"manage"},{{"fleetAction","recordFolder"}}) : QJsonObject{};
            };
            folderHistory=QtConcurrent::run(capture);
        }
        if (!changingRegistration && !readingRegistrations) reloadRegistrations();
    }
    void pollSelected(const QString &only) {
        if (testing || TestProfile::interactive() || changingRegistration) return;
        for (QJsonValue p : std::as_const(registrations)) {
            const auto host=p["host"].toString();
            if (p["paused"].toBool(true) || (!only.isEmpty() && host!=only)) continue;
            if (pending.contains(host)) continue;
            pending.insert(host);
            fleetTask([p,automatic=only.isEmpty()] {
                return Hub::claim() ? Hub::pull(p,automatic) : Hub::PollResult{QString("Using background watcher or storage unavailable")};
            },[this,host,p](Hub::PollResult result){
                pending.remove(host);
                const auto saved = registration(host);
                if (!saved.value("paused").toBool(true) && saved.value("id")==p["id"] &&
                    saved.value("windows")==p["windows"] && saved.value("hub")==p["hub"] &&
                    (!result.deferred || !notices.contains(host))) {
                    if (result.status=="ok") result.status="Updated "+QTime::currentTime().toString("hh:mm:ss");
                    else if (result.cliMissing) result.status=tr("No CLI found for this login");
                    notices[host]=result;
                }
                describeHost();
                if (pending.isEmpty()) refreshFleet();
            });
        }
        describeHost();
    }
    void addComputer() { addComputerFor({},{}); }
    void addComputerFor(const QString &verified,const Hub::Viewing &draft) {
        if (setupRunning || TestProfile::interactive()) return;
        QDialog dlg(this);
        dlg.setWindowTitle("Add computer or server");
        QFormLayout form(&dlg);
        form.setRowWrapPolicy(QFormLayout::WrapLongRows);
        form.setFieldGrowthPolicy(QFormLayout::AllNonFixedFieldsGrow);
        QLabel info("Connect a trusted SSH login for AgentMeter reports. Each minute, collect activity, quotas and resource use. Prompts and commands stay on the reporter.");
        if (!verified.isEmpty()) info.setText(tr("Setup verified for %1. Choose a trusted SSH alias restricted to AgentMeter reports when available. Connecting adds shared readings. Detailed tabs need separate permission on the reporter.").arg(verified));
        info.setWordWrap(true); info.setMinimumWidth(340);
        form.addRow(&info);
        QLineEdit alias(draft.host);
        alias.setObjectName("viewingLogin");
        form.addRow("Reporting SSH alias",&alias);
        QComboBox system;
        Hub::setupSystems(&system,draft.os);
        form.addRow("System",&system);
        QCheckBox models("Include model names");
        models.setChecked(draft.models); form.addRow(&models);
        QCheckBox link("Read a linked aggregator instead of one machine");
        QLineEdit exclude(draft.exclude); exclude.setPlaceholderText("This machine’s name there (optional)");
        exclude.setEnabled(false);
        form.addRow(&link); form.addRow("Exclude",&exclude);
        connect(&link,&QCheckBox::toggled,&dlg,[&](bool on){exclude.setEnabled(on);models.setDisabled(on);});
        link.setChecked(draft.link);
        if (verified.isEmpty()) form.addRow(Hub::setupNote(tr("Need AgentMeter or a background collector? Set up the reporter first, then return here to connect.")));
        QDialogButtonBox actions(QDialogButtonBox::Ok|QDialogButtonBox::Cancel);
        auto ok=actions.button(QDialogButtonBox::Ok);
        ok->setText("Connect"); ok->setEnabled(Hub::valid(alias.text().trimmed()));
        constexpr int setupRequested = 2;
        if (verified.isEmpty()) {
            auto *setup = actions.addButton(tr("Set up reporter…"),QDialogButtonBox::ActionRole);
            setup->setObjectName("addReporterSetup");
            setup->setAutoDefault(false);
            connect(setup,&QPushButton::clicked,&dlg,[&dlg]{dlg.done(setupRequested);});
        }
        connect(&alias,&QLineEdit::textChanged,&dlg,[ok](const QString &v){ok->setEnabled(Hub::valid(v.trimmed()));});
        connect(&actions,&QDialogButtonBox::accepted,&dlg,&QDialog::accept);
        connect(&actions,&QDialogButtonBox::rejected,&dlg,&QDialog::reject);
        form.addRow(&actions);
        dlg.resize(Dashboard::typeSize(500),dlg.sizeHint().height());
        for (;;) {
            const auto action = dlg.exec();
            const Hub::Viewing view{alias.text().trimmed(),system.currentData().toString(),exclude.text().trimmed(),
                                    models.isChecked(),link.isChecked()};
            if (action==setupRequested) {
                const auto selected = reporterFor(view.host);
                if (!selected.host.isEmpty()) {
                    if (remoteSetup(selected)) return;
                } else if (remoteSetup({Hub::valid(view.host) ? view.host : QString(),view.os,{}},view)) return;
                continue;
            }
            if (action==QDialog::Accepted) {
                changeRegistration([view] {
                    return Hub::add(view.host,view.os=="windows",!view.link && view.models,view.link,view.link ? view.exclude : QString{});
                },"Check the alias, permissions or 16-host limit.",view.host);
            }
            return;
        }
    }
    void refreshFleet() {
        if (TestProfile::interactive() || currentPage!=Page::Machines || !advancedFleet->isChecked()) return;
        if (readingFleet) { readAgain=true; return; }
        readingFleet=true;
        const auto folder=prefs.value("fleetFolder").toString();
        fleetReader.setFuture(QtConcurrent::run([sample=data,fixture=testing,folder] {
            FleetView view;
            view.inventory=fixture ? QJsonObject{{"hosts",0},{"machines",QJsonArray{}}} : Hub::inventory(true);
            view.folder=folder;
            view.folderAvailable=!folder.isEmpty() && QDir(folder).exists();
            if (sample.now) {
                auto local=Fleet::report(sample,"local",sample.sampleSeconds,true,true);
                if (!local.isEmpty()) {
                    local["connection"]="local"; local["fresh"]=true; local["ageSeconds"]=0;
                    // Keep render-only prices out of the versioned machine report.
                    if (local.value("localUsage").isArray() && !sample.localComparison.isEmpty())
                        local.insert("localComparison",sample.localComparison);
                    view.local=local;
                }
            }
            return view;
        }));
    }
    void renderFleet(const FleetView &view) {
        if (currentPage!=Page::Machines || !advancedFleet->isChecked()) return;
        const auto error=Hub::inventoryError(view.inventory);
        const auto f=error.isEmpty() ? view.inventory : QJsonObject{};
        const auto live=f["hosts"].toInt();
        const auto reporting=f["reporting"].toObject();
        const auto transfers=f["windowsTransferBps"].isDouble();
        const QStringList titles{"Remote AI CPU","AI memory",transfers ? "Process I/O out" : "AI writes / sec","API estimate"};
        const QStringList values{f["aiCPUPercent"].isDouble()?QString::number(f["aiCPUPercent"].toDouble(),'f',1)+"%":QString("—"),
            byteLabel(f["memoryBytes"]),byteLabel(f["writeBps"],true),
            f["estimatedLabel"].toString("—")};
        const auto jobCount=reporting["jobs"].toInt() ? QString::number(f["jobs"].toInteger()) : QString("—");
        const auto priced=reporting["incompletePricing"].toInt() ? QString("Partial pricing") :
            f["records"].toInteger() ? QString("%1 / %2 priced").arg(f["priced"].toInteger()).arg(f["records"].toInteger()) :
            QString("No priced records");
        const auto cores=f["reportingCores"].toInt();
        const QStringList notes{cores ? QString("%1 reporting cores").arg(cores) : QString("No CPU readings"),
            QString("%1 / %2 reporting").arg(reporting["memoryBytes"].toInt()).arg(live),
            QString("%1 shell jobs").arg(jobCount),priced};
        for (int i=0;i<cards.size();++i) {
            const auto note=!error.isEmpty() ? QString("Unavailable") : live ? notes[i] : QString("No live remotes");
            setReading(i, titles.at(i), values.at(i), note);
            cards.at(i)->setVisible(live > 0);
            cards.at(i)->setToolTip(error.isEmpty() ? "Fresh remote reports only · "+notes[i] : error);
        }
        arrangeReadings();
        QSet<QString> expanded;
        for (int i=0;i<hosts->topLevelItemCount();++i)
            if (hosts->topLevelItem(i)->isExpanded()) expanded.insert(hosts->topLevelItem(i)->text(0));
        hosts->clear();
        histories={};
        const auto selectedHost=fleetHost->currentText();
        QSignalBlocker guard(fleetHost);
        fleetHost->clear();
        fleetBanner->setToolTip(error);
        fleetBanner->setText(!error.isEmpty() ? "Fleet inventory unavailable. "+error :
            f["machines"].toArray().isEmpty() ? "Add a trusted computer or select a reports folder." :
            QString("Remote fleet   ·   %1 live hosts  ·  %2 agents  ·  %3 tokens  ·  %4 partial  ·  %5 ignored")
            .arg(f["hosts"].toInt()).arg(reporting["estimatedAgents"].toInt() ? QString("≈%1").arg(f["estimatedAgents"].toInteger()) : QString("—"))
            .arg(reporting["tokens"].toInt() ? compact(f["tokens"].toInteger()) : QString("—"))
            .arg(f["partialHosts"].toInt()).arg(f["ignored"].toInt()));
        if (f.value("incomplete").toBool())
            fleetBanner->setText(fleetBanner->text()+"\nIncomplete inventory. Some remote reports are unavailable.");
        if (f["hosts"].toInt()>0) {
            auto leader=[&](const QString &key,const QString &caption) {
                auto row=f["leaders"][key].toObject();
                QString label=row["host"].toString("—");
                if (!row.isEmpty()) label+=" "+(key=="cpuPercent" ? QString::number(row["value"].toDouble(),'f',1)+"%" :
                    byteLabel(row["value"],key=="writeBps"));
                else if (reporting[key].toInt()) label=key=="cpuPercent" ? "0%" : key=="writeBps" ? "0 B/s" : "0 B";
                return caption+"  "+label+QString(" (%1/%2)").arg(f["reporting"][key].toInt()).arg(f["hosts"].toInt());
            };
            fleetBanner->setText(fleetBanner->text()+"\n"+leader("cpuPercent","Top CPU")+"    ·    "+
                leader("memoryBytes","Memory")+"    ·    "+leader("writeBps",transfers ? "Process I/O out":"Writes"));
            if (transfers)
                fleetBanner->setText(fleetBanner->text()+"\nWindows transfers include file, network and device activity.");
            fleetBanner->setToolTip("Highest positive measurements on fresh hosts. Counts show reporting hosts / live hosts.");
        }
        auto show=[](QJsonValue v) {return v.isDouble() ? QString::number(v.toDouble(),'f',1) : QString("—");};
        auto size=[](QJsonValue v) {return v.isDouble() ? compact(v.toInteger()) : QString("—");};
        const auto reads = [&](const QJsonValue &row) {
            const auto value = row["values"].isObject() ? row["values"]["cached"] : row["cached"];
            return Fleet::cacheReadsLabel(row.toObject(),size(value));
        };
        const auto &path=view.folder;
        folderState->setVisible(!path.isEmpty());
        disconnectFolder->setVisible(!path.isEmpty());
        folderState->setText(path.isEmpty() ? "No folder connected" : view.folderAvailable ? QDir(path).dirName() : "Folder unavailable");
        folderState->setToolTip(path);
        auto machines=f["machines"].toArray();
        directReports=machines;
        connectionButtons();
        const auto subscriptions=f["accounts"].toArray();
        if (!subscriptions.isEmpty()) {
            auto group=new QTreeWidgetItem(hosts,QStringList{"Remote accounts",QString::number(subscriptions.size())});
            for (QJsonValue row : subscriptions) {
                QStringList quota;
                for (QJsonValue w : row["windows"].toArray())
                    quota<<(w["minutes"].toInt()==300 ? QString("5h "):QString("7d "))+
                        (w["uncapped"].toInt() ? QString("Unlimited") : show(w["remainingPct"])+"% left");
                auto item=new QTreeWidgetItem(group,QStringList{row["tool"].toString()+" · "+row["account"].toString(),
                    row["hosts"].toVariant().toStringList().join(", "),quota.join(" · "),{},{},{},
                    size(row["input"]),reads(row),size(row["output"]),show(row["estimatedUSD"])});
                item->setToolTip(0,"Host totals include each machine’s usage today. Linked accounts share one reading per window.");
            }
        }
        const QString previous=costHost->currentData().toString();
        QSignalBlocker costGuard(costHost);
        comparisons.clear();
        costHost->clear();
        costHost->addItem("Compare local AI savings by machine…",QString());
        if (f["savingsHosts"].toInt()) {
            costHost->addItem(QString("Remote fleet · %1/%2 live hosts").arg(f["savingsHosts"].toInt()).arg(f["hosts"].toInt()),"@remote");
            comparisons["@remote"]=f["localComparison"].toObject();
        }
        if (!view.local.isEmpty()) machines.prepend(view.local);
        for (QJsonValue r : machines) {
            const bool here=r["connection"]=="local";
            const auto id=here ? QString("This computer") : r["id"].toString();
            if (r["fresh"].toBool() && r["localComparison"].isObject()) {
                costHost->addItem(id,id);
                comparisons[id]=r["localComparison"].toObject();
            }
            if (r["history"].isArray()) {
                histories[id]=r["history"];
                fleetHost->addItem(id);
            }
            auto host=new QTreeWidgetItem(hosts,QStringList{id,r["platform"].toString(),r["fresh"].toBool()?"Live":"Stale",
                show(r["aiCPUPercent"]),byteLabel(r["aiMemoryBytes"]),byteLabel(r["writeBytesPerSecond"],true)});
            const auto via=r["connection"].toString();
            host->setText(1,r["platform"].toString()+" · "+(via.startsWith("hub:") ? "Via "+via.mid(4) :
                here ? QString("Local") : via=="ssh" ? QString("SSH") : QString("Folder")));
            if (r["systemCPUPercent"].isDouble()) new QTreeWidgetItem(host,QStringList{"System","Whole machine","",show(r["systemCPUPercent"])});
            if (here) host->setToolTip(0,"This computer is separate from remote totals.");
            else {
                const auto findings=r["diagnostics"].toArray();
                const auto target=via.startsWith("hub:") ? via.mid(4) : via=="ssh" ? id : QString();
                const QMap<QString,QString> names{{"cpuPct","AI CPU"},{"runtimeCPUPercent","Runtime CPU"},
                    {"memoryBytes","AI memory"},{"writeBps",r["platform"]=="Windows" ? "AI transfers":"AI writes"},{"coverage","Report"}};
                if (!findings.isEmpty()) {
                    auto group=new QTreeWidgetItem(host,QStringList{"Diagnostics",findings.first()["state"].toString()});
                    group->setExpanded(true);
                    for (QJsonValue row : findings) {
                        auto format=[&](QJsonValue v) {
                            if (!v.isDouble()) return QString("—");
                            if (row["unit"]=="percent") return QString::number(v.toDouble(),'f',1)+"%";
                            return byteLabel(v,row["unit"]=="bytes/s");
                        };
                        const auto metric=row["metric"].toString();
                        QString line=names.value(metric)+"   ·   "+row["state"].toString();
                        if (metric!="coverage") line+=QString("   ·   %1 → %2   ·   %3/15 → %4/5 min")
                            .arg(format(row["baselineMedian"]),format(row["recentMedian"]))
                            .arg(row["baselineSamples"].toInt()).arg(row["recentSamples"].toInt());
                        auto item=new QTreeWidgetItem(group,QStringList{line});
                        item->setFirstColumnSpanned(true);
                        item->setToolTip(0,line+"\n"+row["action"].toString());
                        if (row["rank"].toInt()>=2) item->setForeground(0,QColor("#ffac76"));
                        auto action=new QTreeWidgetItem(item,QStringList{row["action"].toString()});
                        action->setFirstColumnSpanned(true);
                    }
                    QString alias;
                    for (int index=0;index<connections->count();++index)
                        if (Hub::id(connections->itemText(index))==target) alias=connections->itemText(index);
                    if (!alias.isEmpty()) {
                        auto button=new QPushButton("Refresh "+alias);
                        button->setEnabled(!pollingPaused(alias) && !pending.contains(alias));
                        connect(button,&QPushButton::clicked,this,[this,alias]{pollSelected(alias);});
                        hosts->setItemWidget(group,1,button);
                        group->setText(2,findings.first()["state"].toString());
                    }
                }
            }
            if (r["diskWriteBytesPerSecond"].isDouble() || r["readBytesPerSecond"].isDouble()) {
                new QTreeWidgetItem(host,QStringList{"AI reads",r["platform"]=="Windows"?"Transfers":"Storage",byteLabel(r["readBytesPerSecond"],true)});
                new QTreeWidgetItem(host,QStringList{"Host disk","Reads",byteLabel(r["diskReadBytesPerSecond"],true),"","",byteLabel(r["diskWriteBytesPerSecond"],true)});
                new QTreeWidgetItem(host,QStringList{"AI clients","Direct writes","","","",byteLabel(r["directWriteBytesPerSecond"],true)});
                new QTreeWidgetItem(host,QStringList{"Child tools","Writes","","","",byteLabel(r["childWriteBytesPerSecond"],true)});
            }
            for (QJsonValue t : r["tools"].toArray())
                new QTreeWidgetItem(host,QStringList{t["id"].toString(),"",size(t["agents"]),show(t["cpuPercent"]),
                    byteLabel(t["memoryBytes"]),byteLabel(t["writeBps"],true),size(t["input"]),reads(t),size(t["output"]),show(t["estimatedUSD"])});
            if (r["tools"].toArray().isEmpty()) for (QJsonValue t : r["tokens"].toArray())
                new QTreeWidgetItem(host,QStringList{t["provider"].toString(),"Tokens only","","","","",
                    size(t["input"]),reads(t),size(t["output"])});
            for (QJsonValue t : r["models"].toArray())
                new QTreeWidgetItem(host,QStringList{t["model"].toString(),t["tool"].toString(),"","","","",
                    size(t["input"]),reads(t),size(t["output"])});
            host->setText(2,host->text(2)+QString(" · %1s").arg(qMax<qint64>(0,r["ageSeconds"].toInteger())));
            if (r["fresh"].toBool()) {
                const auto readings=r["readings"].toObject();
                for (const auto &group : readings.keys()) {
                    const auto rows=readings.value(group).toArray();
                    auto header=new QTreeWidgetItem(host,QStringList{group+"  ·  "+QString::number(rows.size())});
                    for (QJsonValue entry : rows) {
                        const auto v=entry["values"].toObject();
                        const auto state=group=="quotas" ? (v.value("minutes").toInt()==300 ? QString("5h ") : QString("7d "))+
                            (v.value("uncapped").toInt() ? QString("Unlimited") : show(v.value("remainingPct"))+"% left") :
                            group=="agents" ? QString(v.value("running").toInt()?"Busy":"Recent") : QString();
                        auto item=new QTreeWidgetItem(header,QStringList{entry["tool"].toString()+(entry["account"].isString() ? " · "+entry["account"].toString().left(8):QString()),entry["model"].toString(),state,
                            show(v.value("cpuPct")),byteLabel(v.value("memoryBytes")),byteLabel(v.value("writeBps"),true),
                            size(v.value("input")),reads(entry),size(v.value("output")),show(v.value("estimatedUSD"))});
                        for (auto field=v.begin();field!=v.end();++field)
                            new QTreeWidgetItem(item,QStringList{field.key(),QString::number(field.value().toDouble(),'g',12)});
                    }
                }
            }
            if (r["truncated"].toBool()) new QTreeWidgetItem(host,QStringList{"Some rows omitted"});
            host->setExpanded(expanded.contains(id));
        }
        costHost->setCurrentIndex(qMax(0,costHost->findData(previous)));
        costHost->setVisible(costHost->count()>1);
        costTable->load(comparisons.value(costHost->currentData().toString()));
        if (histories.contains(selectedHost)) fleetHost->setCurrentText(selectedHost);
        drawHistory();
    }
    QList<SidebarButton*> links;
    QList<ProviderButton*> providers;
    QVBoxLayout *providerLayout=new QVBoxLayout;
    QLabel *heading=new QLabel;
    QScrollArea *workspace=new QScrollArea;
    void resetScroll() {
        workspace->horizontalScrollBar()->setValue(0);
        workspace->verticalScrollBar()->setValue(0);
    }
    void highlight()
    {
        const int active = Dashboard::sectionOf(currentPage);
        for (int i = 0; i < links.size(); ++i) links.at(i)->setChecked(!machineSettings && i == active);
        for (auto *button : std::as_const(providers)) button->setChecked(source == button->text());
        heading->setText(machineSettings ? QString("Settings") : QString::fromLatin1(Dashboard::sections().at(active).name));
    }
    bool showsUsage() const
    {
        return !remotePage() && (currentPage == Page::Agents || currentPage == Page::History);
    }
    bool fleetSection() const { return currentPage==Page::Machines || currentPage==Page::Management; }
    bool remotePage() const { return !machine.isEmpty() && !fleetSection(); }
    bool localPage() const { return machine.isEmpty() && !fleetSection(); }

    void machineCaption() {
        const auto label = fleetSection() ? QString("All machines") : machine.isEmpty() ? QString("This computer") :
                           Dashboard::machineName(machine);
        machineChoice->setText(collapsed ? QString() : QString(label).replace('&',"&&"));
        machineChoice->setAccessibleName(label);
        const auto hint = label+"  ·  Switch machine";
        machineChoice->setToolTip(Qt::convertFromPlainText(hint));
        machineChoice->setAccessibleDescription(hint);
        machineInfo->setVisible(!collapsed && !localPage());
        widgetAction->setVisible(true);
        widgetAction->setToolTip(localPage() ? tr("Show or hide the floating widget") :
                                 tr("Show the widget for this dashboard"));
        syncGlance();
    }

    void showMachineInfo() {
        if (localPage()) { machineInfo->hide(); return; }
        const auto version=machine.value("version").toString();
        const auto descriptor=fleetSection() ? QString("All machines") :
            machineMissing ? QString("Unavailable") : machine.value("mode")=="managed" ?
                QString("Managed computer") : QString("Shared report");
        machineInfoTitle->setText(descriptor);
        machineInfoSource->setText(fleetSection() ? QString("Choose a machine to open its dashboard.") :
            Dashboard::machineDetail(machine)+(version.isEmpty() ? QString() : "\nAgentMeter "+version));
        machineAccess->setVisible(remotePage() && !machineMissing);
        const auto entries=machine.value("pages").toObject().value("Usage/History").toObject().value("rows").toArray();
        QStringList usage;
        if (remotePage() && !entries.isEmpty()) {
            usage << (machine.value("fresh").toBool() ? "Reported usage" : "Last reported usage");
            for (const auto &v : entries) {
                const auto row=v.toObject();
                const auto title=row.value("title").toString();
                const auto value=row.value("value").toString();
                if (!value.isEmpty()) usage << (title=="Reported usage" ? value : title+"\n"+value);
            }
        }
        reportedUsage->setText(usage.join("\n\n"));
        reportedUsage->setVisible(!usage.isEmpty());
        machineUsage->setVisible(!usage.isEmpty());
        machineInfo->setVisible(!collapsed);
    }

    void showMachineMenu() {
        machineMenu->clear();
        static const QMap<QString,QString> states{{"fresh","Current"},{"stale","Stale"},{"partial","Partial"},
            {"missing","No report"},{"clock-skew","Check clock"}};
        for (const auto &v : std::as_const(machineRows)) {
            const auto row=v.toObject();
            const bool local=row.value("local").toBool();
            auto label=Dashboard::machineName(row);
            if (!local) {
                const auto os=row.value("platform").toString();
                if (!os.isEmpty()) label+="   ·   "+os;
                const auto state=states.value(row.value("state").toString());
                if (!state.isEmpty()) label+="   ·   "+state;
                if (row.value("mode")=="report") label+="   ·   Read only";
            }
            auto *item=machineMenu->addAction(label.replace("&","&&"));
            item->setData(row.value("host").toString());
            item->setToolTip(Dashboard::machineDetail(row));
            item->setCheckable(true);
            item->setChecked(!fleetSection() && (local ? machine.isEmpty() : Dashboard::sameMachine(row,machine)));
            connect(item,&QAction::triggered,this,[this,row] { chooseMachine(row); });
            if (local) machineMenu->addSeparator();
        }
        if (!machineIssue.isEmpty()) machineMenu->addAction(machineIssue)->setEnabled(false);
        if (machineRows.size()>1) machineMenu->addSeparator();
        auto *overview=machineMenu->addAction("All machines");
        overview->setCheckable(true);
        overview->setChecked(fleetSection());
        connect(overview,&QAction::triggered,this,[this] { navigate(Page::Machines); });
        machineMenu->addAction("Refresh machine list",this,[this] { refreshMachines(); });
        machineMenu->addSeparator();
        machineMenu->addAction(tr("Accessibility…"),this,[this] { openAccessibility(); });
    }

    void machineOverview() {
        if (currentPage!=Page::Machines || advancedFleet->isChecked()) return;
        const auto now=QDateTime::currentSecsSinceEpoch();
        QString local=tr("Waiting for current local measurements");
        if (data.now && data.collectionError.isEmpty() && data.now<=now+10 && data.now>=now-150) {
            local=tr("%1 agents   ·   %2 tokens today").arg(reading(25,data),reading(0,data));
            const auto cpu=data.impact.value("systemCPUPercent");
            if (cpu.isDouble()) local+=tr("   ·   System CPU %1%").arg(cpu.toDouble(),0,'f',1);
            if (data.impact.value("noAIDetected").toBool()) local+=tr("   ·   No AI detected");
            else local+=tr("   ·   %1 AI CPU   ·   %2 AI memory").arg(reading(4,data),reading(5,data));
        }
        auto inventory=machineRows;
        if (!inventory.isEmpty() && !data.timers.isEmpty()) {
            auto here=inventory.at(0).toObject();
            if (here.value("local").toBool() && data.timers.value("asOf").toInteger()>=here.value("timers").toObject().value("asOf").toInteger()) {
                here["timers"]=data.timers;
                inventory[0]=here;
            }
        }
        allMachines->display(inventory,local,machineIssue);
    }

    enum class MachineDestination { Last, Waiting, Timers, Security };
    void chooseMachine(const QJsonObject &requested,MachineDestination destination=MachineDestination::Last) {
        if (TestProfile::interactive()) return;
        const bool waiting=destination==MachineDestination::Waiting;
        const bool timers=destination==MachineDestination::Timers;
        const bool privatePage=destination==MachineDestination::Security;
        if ((waiting || privatePage) && currentPage!=Page::Machines) return;
        const bool settings=destination==MachineDestination::Last && (fleetSection() ? lastMachineSettings : machineSettings);
        const bool changed=!Dashboard::sameMachine(machine,requested);
        if (changed) securityBar->closeReview();
        if (requested.value("local").toBool()) {
            if (waiting && (machineRows.isEmpty() || !Dashboard::activeWait(machineRows.first()["waiting"].toObject()))) return;
            machine={};
        }
        else {
            QJsonObject current;
            for (QJsonValue row : std::as_const(machineRows))
                if (!row["local"].toBool() && Dashboard::sameMachine(requested,row.toObject())) current=row.toObject();
            if (current.isEmpty()) { refreshMachines(); return; }
            if (waiting && (current.value("state")!="fresh" || !Dashboard::activeWait(current.value("waiting").toObject()))) return;
            machine=current;
            if (!testing) {
                machine.remove("pages");
                machine.remove("sharedReport");
            }
        }
        ++machineRevision;
        visit.stop();
        if (changed) visit.cachedOnly=false;
        machineMissing=false;
        waitingRequested=waiting && !machine.isEmpty();
        timersRequested=timers && !machine.isEmpty();
        const auto next=privatePage ? Page::Security : waiting || timers ? Page::Agents :
            fleetSection() ? lastMachinePage : currentPage;
        navigate(next,{},settings);
        if (waiting && localPage()) {
            agentSearch->clear();
            view->setCurrentIndex(view->findData("waiting"));
        }
        machineChoice->setFocus(Qt::OtherFocusReason);
        if (settings && localPage()) customize();
    }

    void receiveMachines(const QJsonObject &result) {
        const auto rows=result.value("dashboard").toArray();
        const bool ready=!result.contains("error") && !rows.isEmpty() && rows.first()["local"].toBool() &&
                         rows.first()["host"]=="@local";
        machineIssue=!ready ? QString("Machine list unavailable. Refresh Fleet to try again.") :
                     result.value("dashboardIncomplete").toBool() || result.value("ignored").toInteger()>0 ?
                       QString("Some machine reports are unavailable or omitted.") : QString();
        machineRows=QJsonArray{ready ? rows.first().toObject() : Dashboard::localMachine()};
        QHash<QString,int> aliases;
        if (ready) for (QJsonValue row : rows) ++aliases[row["host"].toString().toLower()];
        if (ready) for (qsizetype i=1;i<rows.size();++i) {
            const auto row=rows.at(i).toObject();
            const auto id=row.value("machineID");
            const auto name=row.value("host").toString();
            if (!Fleet::valid(name) || aliases.value(name.toLower())!=1 || !row.value("local").isBool() ||
                row.value("local").toBool() || (!id.isNull() && !FleetToolAction::id(id.toString())) ||
                row.value("selectionKey").toString().isEmpty() ||
                !QStringList{"fresh","partial","stale","missing","clock-skew"}.contains(row.value("state").toString())) {
                machineIssue="Some machine identities could not be verified.";
                continue;
            }
            machineRows.append(row);
        }
        if (!machine.isEmpty()) {
            QJsonObject found;
            for (QJsonValue v : std::as_const(machineRows))
                if (!v["local"].toBool() && Dashboard::sameMachine(machine,v.toObject())) found=v.toObject();
            if (found.isEmpty() || machineMissing) {
                // A revoked enrollment or replacement at the same alias must
                // never redirect an open page to the local or a new host.
                visit.stop();
                const bool firstLoss=!machineMissing;
                machineMissing=true;
                machine={{"host",machine.value("host")},{"label",Dashboard::machineName(machine)},
                         {"detail","Machine unavailable or access changed. Choose a machine to continue."}};
                if (remotePage() && firstLoss) navigate(currentPage,{},machineSettings);
            } else {
                if (!Dashboard::sameRoute(machine,found)) {
                    visit.stop();
                    if (dayWindow && remotePage()) dayWindow->reject();
                    if (machineChecks && remotePage()) machineChecks->actions.revoke();
                }
                machine=found;
                if (machineChecks) machineChecks->updatePrivateTarget(machine);
                if (machineChecks && machineChecks->actions.report.value("expiresAt").isDouble()) {
                    // The privacy preview always blocks automatic reads. The
                    // base Insights receipt is on Diagnostics and the narrower
                    // privacy grant is revalidated by the view's controller.
                    const auto access=machine.value("pages")["Diagnostics/Overview"]["access"].toString();
                    if (access=="denied" || access=="expired" || access=="blocked") machineChecks->actions.revoke();
                }
                if (remotePage() && !machinePanel && !machineChecks && !machine.value("pages").toObject().isEmpty())
                    navigate(currentPage,{},machineSettings);
                else if (machinePanel) machinePanel->updateDashboard(machine);
            }
        }
        machineCaption();
        showTimerBadge();
        showMachineInfo();
        showMachineMenu();
        machineOverview();
    }
    QString requestedMachine() const {
        return remotePage() && !machineMissing ? machine.value("host").toString() : QString();
    }
    void finishMachineList(const QString &requested,quint64 ticket,const QJsonObject &result) {
        readingMachines=false;
        if (ticket==machineRevision && requestedMachine()==requested) receiveMachines(result);
        else machinesAgain=true;
        if (machinesAgain) { machinesAgain=false; refreshMachines(); }
    }

    void refreshMachines() {
        if (TestProfile::interactive() || testing || !isVisible()) return;
        if (readingMachines) { machinesAgain=true; return; }
        readingMachines=true;
        lastInventory=QDateTime::currentSecsSinceEpoch();
        const auto requested=requestedMachine();
        fleetTask([requested] {
            QStringList args{"manage","list","--dashboard"};
            if (!requested.isEmpty()) args << "--selected" << requested;
            return Engine::query(args << "--json");
        },[this,requested,ticket=machineRevision](const QJsonObject &result) {
            finishMachineList(requested,ticket,result);
        });
    }

    void machineContent() {
        machineWaiting->hide();
        const bool securityPage=currentPage==Page::Security;
        const bool useChecks=!machineSettings && !machineMissing &&
            (securityPage || (currentPage==Page::Diagnostics && diagnosticView>0));
        if (machineChecks && remotePage() && useChecks && machineChecks->isSecurity()==securityPage &&
            machineChecks->property("selectionKey").toString()==machine.value("selectionKey").toString() &&
            machineChecks->actions.host==machine.value("host") && machineChecks->actions.identity==machine.value("machineID").toString()) {
            if (securityPage) machineChecks->updatePrivateTarget(machine);
            else machineChecks->setView(diagnosticView);
            return;
        }
        if (machineChecks) {
            machineChecks->hide();
            machineCenter->removeWidget(machineChecks);
            machineChecks->deleteLater();
            machineChecks.clear();
        }
        if (machinePanel) {
            machinePanel->hide();
            machineCenter->removeWidget(machinePanel);
            machinePanel->deleteLater();
            machinePanel=nullptr;
        }
        if (!remotePage()) return;
        if (!machineMissing && machine.value("pages").toObject().isEmpty()) {
            machineWaiting->setText(QString("Reading saved measurements for %1…").arg(Dashboard::machineName(machine)));
            machineWaiting->show();
            refreshMachines();
            return;
        }
        if (useChecks) {
            auto *checks=new Dashboard::DeveloperChecksPanel(nullptr,machine,
                testing ? DeveloperChecksPanels::windowQuery(machine) : Dashboard::DeveloperChecksPanel::Query{});
            machineChecks=checks;
            checks->monitor(&securityNotices);
            checks->setProperty("selectionKey",machine.value("selectionKey").toString());
            checks->actions.cacheOnly=visit.cachedOnly;
            checks->openTarget=[this,checks](const QString &target) {
                if (machineChecks==checks && remotePage()) inspectFinding(target);
            };
            checks->viewAccess=[this,checks] {
                if (machineChecks==checks && remotePage() && !machineMissing) machineAccess->click();
            };
            checks->setView(securityPage ? Dashboard::DeveloperChecksPanel::Security : diagnosticView);
            machineCenter->addWidget(checks,1);
            checks->show();
            return;
        }
        const auto &section=Dashboard::sections().at(Dashboard::sectionOf(currentPage));
        QString tab;
        for (const auto &item : section.tabs) if (item.page==currentPage) tab=QString::fromLatin1(item.title);
        const auto area=machineSettings ? QString("Settings") : QString::fromLatin1(section.name);
        auto *next=new FleetToolsPanel(nullptr,machine.value("host").toString(),area,machineSettings ? area : tab,
            [this](bool manage) {
                if (!machinePanel) return;
                if (!manage) { chooseMachine(Dashboard::localMachine()); return; }
                const auto target=machinePanel->selectedMachine();
                const auto action=machinePanel->selectedAction();
                const auto id=machine.value("machineID");
                navigate(Page::Management);
                details->selectMachine(target,action,id);
            },machineQuery);
        next->openPerformance=[this,next] {
            if (machinePanel==next && !machineMissing && remotePage()) navigate(Page::Performance);
        };
        if (!machineMissing) next->openDiagnosticTarget=[this,next](const QString &target) {
            if (machinePanel==next && remotePage()) inspectFinding(target);
        };
        if (testing) next->diagnosticQuery=DeveloperChecksPanels::windowQuery(machine);
        next->pinDashboard(machine,&visit,[this] { refreshMachines(); },waitingRequested,timersRequested);
        machinePanel=next;
        machineCenter->addWidget(next,1);
        next->show();
    }
    void closeTools()
    {
        if (!managedTools) return;
        managedTools->hide();
        managedTools->deleteLater();
        managedTools = nullptr;
        rail->show();
        workspace->show();
        arrangeDashboard();
        machineChoice->setFocus(Qt::OtherFocusReason);
    }
    void openTools(const QString &machine = {})
    {
        if (managedTools || TestProfile::interactive()) return;
        const auto origin = currentPage == Page::Management ? Page::Storage : currentPage;
        const auto &section = Dashboard::sections().at(Dashboard::sectionOf(origin));
        QString title;
        for (const auto &tab : section.tabs) if (tab.page==origin) title = QString::fromLatin1(tab.title);
        managedTools = new FleetToolsPanel(this,machine,QString::fromLatin1(section.name),title,[this](bool manage) {
            const auto selected = managedTools->selectedMachine();
            const auto action = managedTools->selectedAction();
            const auto id = managedTools->selectedInstallation();
            closeTools();
            if (manage) navigate(Page::Management);
            if (currentPage==Page::Management) details->selectMachine(selected,action,id);
        });
        rail->hide();
        workspace->hide();
        layout()->addWidget(managedTools);
        managedTools->show();
    }
    void openSettings() {
        if (remotePage()) navigate(currentPage,{},true);
        else customize();
    }
    void openAccessibility() {
        QDialog dialog(this);
        dialog.setWindowTitle(tr("Accessibility · This device"));
        dialog.setObjectName("accessibilityDialog");
        auto *box=new QVBoxLayout(&dialog);
        auto *title=new QLabel(tr("Accessibility"),&dialog);
        title->setObjectName("heading");
        box->addWidget(title);
        auto *scroll=new QScrollArea(&dialog);
        scroll->setWidgetResizable(true);
        scroll->setFrameShape(QFrame::NoFrame);
        scroll->setHorizontalScrollBarPolicy(Qt::ScrollBarAlwaysOff);
        auto *options=new Dashboard::AccessibilityPanel;
        scroll->setWidget(options);
        box->addWidget(scroll);
        auto *buttons=new QDialogButtonBox(QDialogButtonBox::Save|QDialogButtonBox::Cancel,&dialog);
        box->addWidget(buttons);
        connect(buttons,&QDialogButtonBox::accepted,&dialog,&QDialog::accept);
        connect(buttons,&QDialogButtonBox::rejected,&dialog,&QDialog::reject);
        const auto room=screen()->availableGeometry().size()-QSize(40,85);
        dialog.resize(QSize(Dashboard::typeSize(490),Dashboard::typeSize(490)).boundedTo(room));
        if (dialog.exec()!=QDialog::Accepted) return;
        options->choices().save(prefs);
        appearance();
        arrangeDashboard();
        if (localPage()) display(data);
        else update();
    }
    void openDayHistory() {
        using Dialog=Dashboard::DayHistoryDialog;
        if (dayWindow || dayHistory->isHidden() || testing) return;
        const bool fleet=fleetSection();
        const auto scope=fleet ? Dialog::Scope::Fleet : remotePage() ? Dialog::Scope::Selected : Dialog::Scope::Local;
        QString target, label=fleet ? tr("All machines") : tr("This computer");
        if (scope==Dialog::Scope::Selected) {
            if (machineMissing || !Fleet::valid(machine.value("host").toString())) return;
            target=machine.value("machineID").toString();
            if (target.isEmpty()) target=machine.value("host").toString();
            label=Dashboard::machineName(machine);
        }
        dayWindow=new Dialog(this,scope,target,label);
        dayWindow->setAttribute(Qt::WA_DeleteOnClose);
        dayWindow->open();
    }
    void openDiagnostics(int view) {
        diagnosticView=qBound(0,view,2);
        navigate(Page::Diagnostics);
    }
    void inspectFinding(const QString &target) {
        if (currentPage!=Page::Diagnostics || machineSettings || machineMissing) return;
        if (target=="security") navigate(Page::Security);
        else if (target=="updates" || target=="system") openDiagnostics(target=="updates" ? 1:2);
        else if (target=="access") { if (remotePage()) machineAccess->click(); }
        else if (target=="settings") {
            const QScopedValueRollback<bool> focus(thresholdSettings,true);
            openSettings();
        } else if (target=="agents") {
            navigate(Page::Agents);
            if (localPage()) {
                agentSearch->clear();
                view->setCurrentIndex(view->findData("attention"));
            }
        } else if (target=="history") navigate(Page::History);
        else if (target=="quotas") navigate(Page::Quotas);
        else if (target=="disk") navigate(Page::IO);
        else if (target=="storage") navigate(Page::Storage);
        else if (target=="incidents") navigate(Page::Incidents);
        else if (target=="performance" || target=="cpu" || target=="ram") {
            navigate(Page::Performance);
            const int index=target=="ram" ? 1 : 0;
            if (localPage()) {
                insights->focusMetric(index);
                if (index<cards.size() && cards.at(index)->isVisible()) cards.at(index)->setFocus(Qt::OtherFocusReason);
            } else if (machinePanel) machinePanel->focusDiagnosticMetric(index);
        }
    }
    void showTimerBadge() {
        timerBadgeExpiry.stop();
        const auto now=QDateTime::currentSecsSinceEpoch();
        const bool remote=remotePage();
        const auto info=remote ? machine.value("timers").toObject() : data.timers;
        const auto until=machine.value("freshUntil").toInteger();
        const bool past=remote && (!machine.value("fresh").toBool() || until<=now);
        const Dashboard::Watchdogs::Summary summary(info,past,now);
        const bool activity=currentPage==Page::Agents || currentPage==Page::Execution;
        timerBadge->setVisible(!fleetSection() && !machineSettings && !machineMissing &&
                               (activity || summary.due()));
        timerBadge->setEnabled(!TestProfile::interactive() && (!remote || (machine.value("mode")=="managed" &&
                                machine.value("enrolled").toBool())));
        const bool narrow=width()-rail->width()<Dashboard::typeSize(800);
        QString text=tr("Timers…");
        if (summary.due()) text=tr("Timers · %1 expired").arg(summary.expired);
        else if (summary.available && summary.active && !summary.historical) {
            text=tr("Timers · %1").arg(summary.active);
            if (!narrow && summary.next>now) text+=" · "+Dashboard::Watchdogs::timeLabel(summary.next);
        }
        timerBadge->setText(text);
        const auto context=remote ? Dashboard::machineName(machine) : tr("This computer");
        const auto hint=tr("Timers · %1 · %2").arg(context,summary.text());
        timerBadge->setAccessibleName(hint);
        timerBadge->setToolTip(Qt::convertFromPlainText(hint+"\n"+(remote ?
            tr("Review timers on this machine. Condition details require Insights access.") :
            tr("Set a timer or receive alerts for quotas, token rates and resource use."))));
        const auto css=summary.due() ? QStringLiteral("color:%1;font-weight:600;").arg(Dashboard::warning.name()) : QString();
        if (timerBadge->styleSheet()!=css) timerBadge->setStyleSheet(css);
        if (remote && !past && summary.available) {
            const auto cutoff=summary.next>now ? qMin(summary.next,until):until;
            timerBadgeExpiry.start(int(qMin<qint64>(86400,cutoff-now)*1000));
        }
    }
    void openTimers() {
        if (testing || TestProfile::interactive()) return;
        if (remotePage()) {
            if (machineMissing || machine.value("mode")!="managed" || !machine.value("enrolled").toBool()) return;
            timersRequested=true;
            waitingRequested=false;
            navigate(Page::Agents);
            return;
        }
        if (timerWindow) { timerWindow->raise(); return; }
        timerWindow=new Dashboard::Watchdogs::LocalDialog(this,prefs.value("notifyTimers",false).toBool());
        timerWindow->setAttribute(Qt::WA_DeleteOnClose);
        timerWindow->updated=[this](const QJsonObject &summary) {
            if (summary.value("asOf").toInteger()<data.timers.value("asOf").toInteger()) return;
            data.timers=summary;
            showTimerBadge();
            machineOverview();
            if (!watcher.isRunning() && timer.isActive()) schedule();
        };
        timerWindow->notify=[this](bool enabled){prefs.setValue("notifyTimers",enabled);};
        timerWindow->open();
    }
    void navigate(Page next, const QString &provider = {}, bool settings = false)
    {
        if (navigating) return;
        if (dayWindow) dayWindow->reject();
        if (timerWindow) timerWindow->reject();
        closeTools();
        {
            const QScopedValueRollback<bool> changing(navigating, true);
            const QSignalBlocker quietSource(sources), quietGroup(group), quietTable(table);
            const bool keepRange = currentPage == Page::History && next == Page::History;
            currentPage = next;
            if (next!=Page::Agents || settings) waitingRequested=false;
            if (next!=Page::Agents || settings) timersRequested=false;
            machineSettings=settings && remotePage();
            if (!fleetSection()) {
                lastMachinePage=next;
                lastMachineSettings=machineSettings;
            }
            else visit.stop();
            source = next == Page::History && localPage() ? provider : QString();
            sources->setCurrentIndex(source.isEmpty() ? 0 : sources->findData(source));
            sources->setToolTip(sources->currentText());
            highlight();
            if (next!=Page::Diagnostics) diagnosticView=0;
            sectionTabs->display(next,diagnosticView);
            if (machineSettings) sectionTabs->hide();
            accessibilityButton->setVisible(machineSettings);
            connection->setVisible(localPage() && next == Page::Quotas);
            dayHistory->setVisible(!machineSettings && (fleetSection() ||
                ((next==Page::Agents || next==Page::Execution) && !machineMissing)));
            status->setVisible(localPage() && next!=Page::Security);
            showMachineInfo();
            providerCaption->setVisible(localPage() && !collapsed);
            for (auto *button : std::as_const(providers)) button->setVisible(localPage());
            diagnosticsBadge();
            traffic->setVisible(showsUsage());
            if (next!=Page::Machines) {
                QSignalBlocker quiet(advancedFleet);
                advancedFleet->setChecked(false);
                advancedFleet->setText("Connections and details");
            }
            fleetBar->setVisible(next==Page::Machines);
            newComputer->setVisible(!advancedFleet->isChecked());
            allMachines->setVisible(next==Page::Machines && !advancedFleet->isChecked());
            fleetPage->setVisible(next==Page::Machines && advancedFleet->isChecked());
            details->display(remotePage() ? Page::Machines : next);
            const int insight = remotePage() ? 0 : next == Page::Performance ? 1 : next == Page::IO ? 2 :
                                next == Page::Local ? 3 : next == Page::Quotas ? 4 :
                                next == Page::Diagnostics ? 5 : 0;
            insights->setVisible(insight != 0);
            security->setVisible(localPage() && next==Page::Security);
            // Never show counters from a previous view while a new sample loads.
            for (auto *card : std::as_const(cards)) card->hide();
            for (auto *card : std::as_const(resourceCards)) card->hide();
            metrics->hide();
            if (insight==5) insights->checks->setView(diagnosticView);
            insights->showPage(insight);
            machineContent();
            if (showsUsage()) {
                if (!keepRange) period->setCurrentIndex(0);
                const bool home = next == Page::Agents;
                datesPanel->setVisible(!home);
                group->setItemText(0, source.isEmpty() ? "Providers" : "Daily");
                group->setCurrentIndex(home ? 3 : source.isEmpty() ? 0 : 1);
                table->clearSelection();
                chosen.clear();
                first = end = -1;
                bars->clear();
            }
        }
        if (next==Page::Machines) { machineOverview(); refreshFleet(); refreshMachines(); }
        arrangeDashboard();
        updateCards();
        fill();
        resetScroll();
    }

    void openSection(int section)
    {
        const auto &entry = Dashboard::sections().at(section);
        if (entry.tabs.constFirst().page==Page::Diagnostics) diagnosticView=0;
        navigate(entry.tabs.constFirst().page);
        navigation->ensureWidgetVisible(links.at(section), 0, 2);
    }
    void installShortcuts()
    {
        const auto shortcut = [this](const QKeySequence &key, auto run) {
            auto *action = new QShortcut(key, this);
            action->setAutoRepeat(false);
            connect(action, &QShortcut::activated, this, run);
        };
        const auto direct = {Page::Analytics, Page::Execution, Page::Incidents, Page::Lab, Page::Costs, Page::Management};
        int index = 0;
        for (Page page : direct)
            shortcut(QKeySequence("Ctrl+Shift+" + QString::number(++index)), [this, page] { navigate(page); });
        shortcut(QKeySequence("Ctrl+9"), [this] { navigate(Page::Analytics); });
        shortcut(QKeySequence("Ctrl+Shift+["), [this] { sectionTabs->advance(-1); });
        shortcut(QKeySequence("Ctrl+Shift+]"), [this] { sectionTabs->advance(1); });
        shortcut(QKeySequence("Ctrl+,"), [this] { openSettings(); });
        shortcut(QKeySequence("Ctrl+Alt+A"), [this] { openAccessibility(); });
        shortcut(QKeySequence::Refresh, [this] {
            if (localPage()) display(data);
            else refreshMachines();
        });
        shortcut(QKeySequence::Find, [this] {
            if (machinePanel) {
                auto *field=machinePanel->findChild<QLineEdit *>("machineActivitySearch");
                if (field && field->isVisible()) { field->setFocus(Qt::ShortcutFocusReason); field->selectAll(); }
            } else if (agentSearch->isVisible()) {
                agentSearch->setFocus(Qt::ShortcutFocusReason);
                agentSearch->selectAll();
            } else if (insights->isVisible()) {
                insights->focusSearch();
            }
        });
    }
    Insights *insights = new Insights;
    Dashboard::DeveloperChecksPanel *security=new Dashboard::DeveloperChecksPanel(nullptr);
    QWidget *traffic = new QWidget;
    QComboBox *period = new QComboBox;
    QDateEdit *from = new QDateEdit(QDate::currentDate().addDays(-6));
    QDateEdit *through = new QDateEdit(QDate::currentDate());
    QPushButton *load = new QPushButton("Load range");
    QFutureWatcher<Snapshot> history;
    quint64 rangeRevision = 0;
    quint64 requestedRange = 0;
    QFutureWatcher<QJsonObject> planWatcher;
    QTimer quotaExpiry;
    PlanAllowance::Strip *allowance = new PlanAllowance::Strip;
    QPointer<PlanAllowance::Explanation> explanation;
    QJsonObject cliLimits;
    QuotaSchedule planSchedule;
    QMap<QString,QString> planWarnings;
    Snapshot data, past;
    bool historic() const { return period->currentIndex()>0 && past.now!=0; }
    Snapshot &scopeData() { return historic() ? past : data; }
    void refreshExplanation(const QString &key) {
        if (!explanation || !explanation->isVisible()) return;
        const auto ticket=explanation->revision();
        if (testing || data.engineContext.isEmpty()) { explanation->display({},ticket); return; }
        fleetTask([key,profile=data.engineContext] {
            return Engine::query({"quotas","--account",key,"--latest","--explain","--json"},{},profile);
        },[target=explanation,ticket](const QJsonObject &report) {
            if (target && target->isVisible()) target->display(report,ticket);
        });
    }
    void explainAllowance() {
        const auto account=Accounts::index(source);
        if (account<0 || currentPage!=Page::History || !localPage() || explanation) return;
        const auto key=Accounts::all().at(account).key;
        auto *dialog=new PlanAllowance::Explanation(this,key,source,data.quotas.value(Limits::key(account,300)).toObject(),
            data.quotas.value(Limits::key(account,10080)).toObject());
        explanation=dialog;
        dialog->setAttribute(Qt::WA_DeleteOnClose);
        dialog->open();
        refreshExplanation(key);
    }
    void showAllowance() {
        const int account = currentPage==Page::History && localPage() ? Accounts::index(source) : -1;
        if (account>=0) {
            // The token table may be filtered to a past period or a single
            // model. The live plan always uses the current account snapshot.
            const auto five=data.quotas.value(Limits::key(account,300)).toObject();
            const auto week=data.quotas.value(Limits::key(account,10080)).toObject();
            allowance->set(source,five,week,QDateTime::currentSecsSinceEpoch());
            const auto key=Accounts::all().at(account).key;
            if (explanation && explanation->observe(key,five,week)) refreshExplanation(key);
        } else if (explanation) explanation->reject();
        allowance->setVisible(account>=0);
    }
    void scheduleQuotaExpiry() {
        quotaExpiry.stop();
        const auto clock = QDateTime::currentMSecsSinceEpoch();
        const auto now = clock/1000;
        qint64 next = 0;
        for (const auto &value : std::as_const(data.quotas)) {
            const auto window = value.toObject();
            for (const auto stamp : {QuotaPace::validUntil(window),window.value("validUntil").toInteger(),
                                      window.value("planGuidance").toObject().value("validUntil").toInteger(),
                                      QuotaPace::pattern(window,now).value("validUntil").toInteger(),
                                      window.value("reset").toInteger()}) {
                if (stamp>now && (!next || stamp<next)) next = stamp;
            }
        }
        if (next) quotaExpiry.start(int(qMin<qint64>(86400,next-now)*1000-clock%1000));
    }
    void checkLimits() {
        // Check one configured home at a time. Re-read preferences before
        // starting the next process, including after a user turns checks off.
        if (testing || !planSchedule.idle() || TestProfile::active()) return;
        const auto now = QuotaSchedule::Clock::now();
        const auto &profiles = Accounts::all();
        const QStringList checks{"checkCodex","checkClaude","checkAgy"};
        const QStringList tools{"codex","claude","agy"};
        int selected = -1;
        auto oldest = now;
        for (int i = 0; i < profiles.size(); ++i) {
            const auto &profile = profiles.at(i);
            if (profile.kind < 0 || profile.kind > 2 || !prefs.value(checks.at(profile.kind),false).toBool()) continue;
            if (!planSchedule.eligible(profile.key,now)) continue;
            const auto last = planSchedule.last(profile.key);
            if (!last) { selected = i; break; }
            if (*last >= oldest) continue;
            selected = i;
            oldest = *last;
        }
        if (selected < 0) return;
        const auto &profile = profiles.at(selected);
        const auto tool = tools.at(profile.kind);
        const auto ticket = planSchedule.queue(profile.key,profile.kind);
        if (!ticket) return;
        const auto read = [tool,selected,ticket] { return Limits::check(tool,selected,ticket); };
        planWatcher.setFuture(QtConcurrent::run(read));
    }
    QLocalServer server;
    qint64 lastSummary = 0;
    QSystemTrayIcon tray{icon()};
    QMenu popup;
    Dashboard::PrivateReview::Notices securityNotices;
    Dashboard::PrivateReview::NoticeBar *securityBar=new Dashboard::PrivateReview::NoticeBar(&securityNotices);
    QWidget panel;
    Glance::Panel *readout=new Glance::Panel;
    Glance::Menu glanceMenu;
    Glance::Copies mirrors;
    Glance::Reader glanceReader;
    Glance::Settings glanceSettings;
    Glance::Layouts savedLayouts;
    QAction *presentation=new QAction(tr("Presentation mode"),this);
    QMenu *layoutMenu=new QMenu(tr("Saved layouts"),&glanceMenu);
    bool presenting=false;
    Glance::Routine routine;
    bool glanceReady=false;
    QString localState,traySignature;
    QLabel *panelCosts = new QLabel;
    void updatePanelCosts() {
        const auto periods = data.widgetComparison.value("periods").toArray();
        const auto totals = data.widgetComparison.value("totals").toArray();
        const auto models = data.widgetComparison.value("rows").toArray();
        const bool visible = prefs.value("panelSavings",true).toBool() && periods.size() == 4 &&
                             totals.size() == periods.size() && !models.isEmpty();
        panelCosts->setVisible(visible);
        if (!visible) return;
        QString text = "<b>Local AI · API equivalent</b>";
        if (data.partial || data.unreadable) text += " · partial";
        text += "<table cellspacing='4'><tr><td>USD</td>";
        const auto cell = [](const QString &label) { return "<td align='right'>" + label.toHtmlEscaped() + "</td>"; };
        for (const auto &label : periods) text += cell(label.toString());
        for (const QJsonValue model : models) {
            text += "</tr><tr><td>" + model["model"].toString().toHtmlEscaped() + "</td>";
            const auto labels = model["labels"].toArray();
            for (const auto &amount : labels) text += cell(amount.toString("—"));
        }
        text += "</tr><tr><td>Tokens</td>";
        for (const auto &total : totals) text += cell(total.isDouble() ? compact(total.toInteger()) : QString("—"));
        panelCosts->setText(text+"</tr></table>");
        panelCosts->setToolTip("Week starts Monday. Month starts on the first. Estimates exclude electricity, hardware and subscriptions.");
    }
    QVBoxLayout *tiles = new QVBoxLayout(&panel);
    QGridLayout *metricGrid = new QGridLayout;
    QString accentColor=accents.first();
    int panelLayout=0;
    bool dense=false;
    void appearance() {
        Dashboard::setAccessibility(Dashboard::Accessibility::read(prefs));
        routine.reset();
        glanceSettings=Glance::Settings::read(prefs);
        savedLayouts=Glance::Layouts::read(prefs);
        presenting=!TestProfile::interactive() && prefs.value("glancePresentation",false).toBool();
        presentation->setChecked(presenting);
        if (TestProfile::interactive() || (testing && !prefs.contains("glancePreset")))
            glanceSettings.chooseView("custom");
        const int color=prefs.value("accentIndex",0).toInt();
        accentColor=tint(color);
        dense=prefs.value("denseCards",false).toBool();
        applyAppearance(color,dense);
        for (int i = 0; i < links.size(); ++i) links.at(i)->setIcon(sectionIcon(i));
        panelLayout=qBound(0,prefs.value("panelLayout",0).toInt(),2);
        panel.setWindowOpacity(Dashboard::accessibility.increaseContrast ? 1. :
                               qBound(60,prefs.value("panelOpacity",94).toInt(),100)/100.);
        metricGrid->setSpacing(panelLayout==2 ? 3 : 7);
        const int columns=panelLayout==0 ? 2 : 1;
        for (auto label : widgets) metricGrid->removeWidget(label);
        for (int i=0;i<widgets.size();++i) {
            widgets[i]->setMinimumWidth(columns==2 ? 150 : 265);
            widgets[i]->setStyleSheet(panelLayout==2 ? "QLabel#tile {padding:6px;}" : "");
            metricGrid->addWidget(widgets[i],i/columns,i%columns);
        }
    }
    Glance::Limit badgeLimit(int badge) const {
        const int kind=badge>=3 && badge<=6 ? badge-3 : -1;
        const auto time=Glance::now();
        if (!glanceSettings.legacy() || kind<0)
            return glanceReader.report.tightest(kind,time);
        Glance::Limit result;
        result.provider=kind;
        // Custom slots retain the four original local account choices.
        const auto q=Limits::tightest(data.quotas,kind);
        if (!q.minutes) return result;
        const auto row=data.quotas.value(Limits::key(kind,q.minutes)).toObject();
        result.reset=row["reset"].toInteger();
        result.minutes=q.minutes;
        result.left=result.reset>time && row["validUntil"].toInteger()>time ? q.left : -2;
        return result;
    }
    double badgeReading(int badge) const {
        if (badge>=3) return badgeLimit(badge).left;
        if (badge!=1 && badge!=2) return -1;
        const auto &report=glanceReader.report;
        if (report.target.scope=="local") {
            if (!data.now || !data.collectionError.isEmpty() || data.now+150<=Glance::now()) return -1;
            return badge==1 ? data.impact["cpuPct"].toDouble(-1) : data.all.json()["cachePct"].toDouble(-1);
        }
        if (badge==1 && report.current(Glance::now())) {
            for (const auto &metric:report.metrics)
                if (metric.id=="ai.cpu") return metric.value;
        }
        return -1;
    }
    QIcon trayImage(int badge,const QString &color,bool ringOnly) const {
        const auto &style=glanceSettings.marks;
        if (badge>=3 && !TestProfile::interactive() && style.view!=Glance::Style::Gauge) {
            const auto limit=badgeLimit(badge);
            const auto logo=Glance::trayLogo(limit.provider,limit.left,style);
            if (!logo.isNull()) return logo;
        }
        return icon(badgeReading(badge),color,ringOnly);
    }
    void renderGlance() {
        if (!glanceReady) return;
        for (auto *action:glanceMenu.actions()) {
            if (action==presentation || action==layoutMenu->menuAction() || action==glanceMenu.status) continue;
            action->setVisible(!presenting);
        }
        if (presenting) {
            mirrors.clear();
            readout->set({},{});
            readout->hide();
            glanceMenu.set({},{});
            glanceMenu.status->setText(tr("Presentation mode"));
            glanceMenu.refresh->setVisible(false);
            panel.setWindowTitle(tr("AgentMeter · Presentation mode"));
            panelState->setText(tr("Presentation mode · Readings hidden"));
            panelState->show();
            panelCosts->clear();
            panelCosts->hide();
            for (int i=0;i<4;++i) {
                widgets[i]->clear();
                widgets[i]->setToolTip({});
                widgets[i]->hide();
                lines[i]->setText(!i ? tr("Presentation mode · Readings hidden") : QString());
                lines[i]->setVisible(!i);
            }
            tray.setToolTip(tr("AgentMeter · Presentation mode"));
            if (traySignature!="hidden") {traySignature="hidden";tray.setIcon(icon());}
            return;
        }
        readout->setHidden(TestProfile::interactive());
        const auto &report=glanceReader.report;
        const auto time=Glance::now();
        const auto custom=glanceSettings.legacy();
        const auto target=report.target.title();
        readout->set(report,glanceSettings);
        glanceMenu.set(glanceSettings,report);
        mirrors.sync(panel,*readout,report,glanceSettings);
        if (!TestProfile::interactive()) panel.setWindowTitle("AgentMeter  ·  "+target);
        panelState->setVisible(custom);
        QStringList tooltip;
        if (custom) {
            panelState->setText((TestProfile::interactive() ? "AgentMeter test profile   /   " :
                                 "This computer   /   ")+localState);
            updatePanelCosts();
            tooltip<<(TestProfile::interactive() ? "AgentMeter test profile  ·  " :
                      "AgentMeter  ·  This computer  ·  ")+localState;
            for (int i=0;i<4;++i) {
                int k=slotId("widget",i);
                widgets[i]->setText(widgetValue(k,panelLayout,accentColor));
                widgets[i]->setVisible(k>=0);
                k=slotId("tray",i);
                lines[i]->setVisible(k>=0);
                if (k<0) continue;
                const auto text=fields[k]+"    "+reading(k,data);
                lines[i]->setText(text);
                tooltip<<text;
            }
        } else {
            panelState->clear();
            panelCosts->clear();
            panelCosts->hide();
            QStringList items{target+" · "+report.evidence(time)};
            if (!report.current(time) || report.target.preset!="quota" || report.quotas.isEmpty())
                items<<report.headline(time);
            if (report.current(time)) {
                if (report.target.preset=="quota") {
                    for (const auto &limit:report.quotas) {
                        items<<limit.label+" · "+limit.period()+"  "+Glance::percentage(limit.left)+
                               (limit.forecast.isEmpty() ? QString() : " · "+limit.forecast);
                        if (items.size()>=4) break;
                    }
                } else if (!report.detail.isEmpty()) items<<report.detail;
            }
            for (int i=0;i<4;++i) {
                widgets[i]->clear();
                widgets[i]->setToolTip({});
                widgets[i]->hide();
                lines[i]->setText(items.value(i).replace('&',"&&"));
                lines[i]->setVisible(i<items.size());
            }
            tooltip=items;
            tooltip.first().prepend("AgentMeter · ");
        }
        const auto badge=glanceSettings.badge;
        if (badge>0 && !TestProfile::interactive()) {
            const auto left=badgeReading(badge);
            const auto quota=badge>=3 ? badgeLimit(badge) : Glance::Limit{};
            QString label=quota.label.isEmpty() ? Glance::trayChoices.at(badge) :
                quota.label+" · "+quota.period()+" left";
            if (badge>=3 && !Glance::caution(left).isEmpty()) label+=" · "+Glance::caution(left);
            const auto value=badge==2 && report.target.scope!="local" ? tr("This computer only") : Glance::percentage(left);
            if (quota.label.isEmpty() || !std::any_of(tooltip.cbegin(),tooltip.cend(),[&](const QString &line){
                return line.startsWith(quota.label+" · "+quota.period()+"  ");
            })) tooltip.insert(1,label+"  "+value);
        }
        const auto text=tooltip.join("\n");
        if (tray.toolTip()!=text) tray.setToolTip(text);
        const auto &style=glanceSettings.marks;
        const auto limit=badge>=3 ? badgeLimit(badge) : Glance::Limit{};
        const auto signature=QString("%1/%2/%3/%4/%5/%6/%7/%8/%9").arg(badge)
            .arg(badge>=3 ? limit.left : badgeReading(badge),0,'f',3).arg(limit.provider)
            .arg(style.scheme()).arg(style.view).arg(style.dark()).arg(style.percent)
            .arg(glanceSettings.ringOnly).arg(accentColor);
        if (signature!=traySignature) {
            traySignature=signature;
            tray.setIcon(trayImage(badge,accentColor,glanceSettings.ringOnly));
        }
    }
    void syncGlance() {
        if (!glanceReady) return;
        const auto target=presenting ? Glance::Selection{} :
            Glance::Selection::forView(glanceSettings,machine,machineMissing,fleetSection());
        const bool active=!presenting && !testing && !TestProfile::active() && !qEnvironmentVariableIsSet("AGENTMETER_TEST_HOME") &&
            (!glanceSettings.legacy() || glanceSettings.notify || glanceSettings.quiet || glanceSettings.badge==7) &&
            (panel.isVisible() || (tray.isVisible() && QSystemTrayIcon::isSystemTrayAvailable()));
        glanceReader.select(target,active);
        renderGlance();
    }
    void applyGlance(const Glance::Settings &settings) {
        if (TestProfile::interactive()) return;
        glanceSettings=settings;
        glanceSettings.save(prefs);
        routine.reset();
        syncGlance();
        updateSources();
    }
    Glance::Layout captureLayout() const {
        Glance::Layout result;
        result.display=glanceSettings;
        if (!result.pin(Glance::Selection::forView(glanceSettings,machine,machineMissing,fleetSection()))) {
            result.display.scope="invalid";
            return result;
        }
        result.arrangement=panelLayout;
        result.opacity=qBound(60,prefs.value("panelOpacity",94).toInt(),100);
        result.top=prefs.value("top",true).toBool();
        result.savings=prefs.value("panelSavings",true).toBool();
        for (int i=0;i<8;++i) result.fields[i]=slotId(i<4 ? "widget":"tray",i%4);
        return result;
    }
    void applyLayout(const Glance::Layout &item) {
        if (!item.id.isEmpty() && !item.valid()) return;
        savedLayouts.active=item.id;
        savedLayouts.save(prefs);
        item.applyTo(glanceSettings).save(prefs);
        prefs.setValue("panelLayout",item.arrangement);
        prefs.setValue("panelOpacity",item.opacity);
        prefs.setValue("top",item.top);
        prefs.setValue("panelSavings",item.savings);
        for (int i=0;i<8;++i)
            prefs.setValue(QString(i<4 ? "widget":"tray")+QString::number(i%4),item.fields.at(i));
        const bool visible=panel.isVisible();
        panel.setWindowFlag(Qt::WindowStaysOnTopHint,item.top);
        appearance();
        syncGlance();
        updateSources();
        if (visible && !panel.isVisible()) panel.show();
    }
    void setPresentation(bool hidden) {
        presenting=hidden;
        presentation->setChecked(hidden);
        prefs.setValue("glancePresentation",hidden);
        routine.reset();
        QToolTip::hideText();
        layoutMenu->clear();
        syncGlance();
    }
    void showLayouts() {
        layoutMenu->clear();
        for (int i=0;i<savedLayouts.entries.size();++i) {
            const auto &item=savedLayouts.entries.at(i);
            const auto label=savedLayouts.label(i,presenting).replace('&',"&&");
            auto *choose=layoutMenu->addAction(label,this,[this,id=item.id] {
                const auto index=savedLayouts.position(id);
                if (index>=0) applyLayout(savedLayouts.entries.at(index));
            });
            choose->setCheckable(true);
            choose->setChecked(item.id==savedLayouts.active);
        }
        if (!savedLayouts.entries.isEmpty()) layoutMenu->addSeparator();
        if (!presenting) {
            const bool selected=savedLayouts.position(savedLayouts.active)>=0;
            for (bool update:{false,true}) {
                auto *action=layoutMenu->addAction(update ? tr("Update layout") : tr("Save as…"),this,[this,update] {
                    auto item=captureLayout();
                    if (item.display.scope=="invalid") return;
                    if (savedLayouts.store(panel.isVisible() ? &panel : nullptr,item,update))
                        applyLayout(savedLayouts.entries.at(savedLayouts.position(savedLayouts.active)));
                });
                const auto source=Glance::Selection::forView(glanceSettings,machine,machineMissing,fleetSection());
                const bool canPin=source.valid && (source.scope!="machine" || Glance::installationID(source.id));
                action->setEnabled(canPin && (update ? selected : savedLayouts.entries.size()<Glance::Layouts::limit));
                if (!canPin) action->setToolTip(tr("Saving a machine requires a verified installation identity."));
            }
            layoutMenu->addAction(tr("Delete…"),this,[this] {
                if (savedLayouts.remove(panel.isVisible() ? &panel : nullptr)) savedLayouts.save(prefs);
            })->setEnabled(selected);
        }
        layoutMenu->addAction(tr("Reset appearance"),this,[this]{applyLayout({});});
    }
    void setupGlance() {
        presentation->setCheckable(true);
        presentation->setChecked(presenting);
        if (!TestProfile::interactive()) {
            popup.addAction(presentation);
            popup.addMenu(layoutMenu);
            glanceMenu.insertAction(glanceMenu.status,presentation);
            glanceMenu.insertMenu(glanceMenu.status,layoutMenu);
            connect(presentation,&QAction::triggered,this,&Window::setPresentation);
            connect(layoutMenu,&QMenu::aboutToShow,this,&Window::showLayouts);
        }
        glanceReader.changed=[this](const Glance::Report &report) {
            renderGlance();
            if (testing || TestProfile::active() || !tray.isVisible() || !Dashboard::Watchdogs::canNotify()) {
                routine.reset();return;
            }
            const bool active=QGuiApplication::applicationState()==Qt::ApplicationActive;
            const auto signal=routine.observe(glanceSettings,report,Glance::now(),active,presenting);
            if (signal==Glance::Routine::Waiting)
                tray.showMessage("AgentMeter",tr("Input may be needed. Open AgentMeter to review."),QSystemTrayIcon::Information);
            if (signal==Glance::Routine::Quiet)
                tray.showMessage(tr("Agent activity went quiet"),
                    tr("No busy or waiting agents in the selected view. Completion is unconfirmed."),QSystemTrayIcon::Information);
        };
        readout->changeScope=[this](const QString &value) {
            auto settings=glanceSettings;
            settings.chooseScope(value);
            applyGlance(settings);
        };
        readout->changeView=[this](const QString &value) {
            auto settings=glanceSettings;
            settings.chooseView(value);
            applyGlance(settings);
        };
        glanceMenu.apply=[this](const Glance::Settings &s){applyGlance(s);};
        glanceMenu.reload=[this]{glanceReader.refresh();};
        panel.setAttribute(Qt::WA_ShowWithoutActivating);
        panel.installEventFilter(this);
        connect(&popup,&QMenu::aboutToShow,this,&Window::syncGlance);
        connect(qApp,&QGuiApplication::screenAdded,this,&Window::syncGlance);
        connect(qApp,&QGuiApplication::screenRemoved,this,&Window::syncGlance);
        connect(QGuiApplication::styleHints(),&QStyleHints::colorSchemeChanged,this,&Window::syncGlance);
        // The legacy geometry flag is written when the app quits. Remember
        // this first choice now so a new install never flips to custom slots.
        if (!testing && !TestProfile::active() && !prefs.contains("glancePreset"))
            prefs.setValue("glancePreset",glanceSettings.preset);
        glanceReady=true;
        syncGlance();
    }
    QString widgetValue(int k,int layout,const QString &color) const {
        if (k<0) return {};
        return fields[k]+(layout==0?"<br>":"  ·  ")+QString("<span style='color:%1;font-size:%2px'><b>%3</b></span>")
            .arg(color).arg(Dashboard::typeSize(layout==0 ? 22 : layout==1 ? 19 : 15)).arg(reading(k,data).toHtmlEscaped());
    }
    QList<SummaryReading *> cards, resourceCards;
    QList<QLabel*> widgets;
    QWidget *rail = new QWidget;
    QLabel *brandName = new QLabel;
    SidebarButton *settingsAction = new SidebarButton;
    SidebarButton *widgetAction = new SidebarButton;
    SidebarButton *collapseAction = new SidebarButton;
    bool collapsed = false;
    int warningCount = 0;
    QTabBar *scopeTabs = new QTabBar;
    QLabel *providerCaption = nullptr;
    QFrame *metrics = new QFrame;
    QGridLayout *strip = new QGridLayout(metrics);
    QWidget *datesPanel = new QWidget;
    QBoxLayout *dateControls = new QBoxLayout(QBoxLayout::LeftToRight, datesPanel);
    QVBoxLayout *body = new QVBoxLayout(traffic);
    QWidget *graphPanel = new QWidget;
    QBoxLayout *filters = new QBoxLayout(QBoxLayout::LeftToRight);
    QBoxLayout *charts = new QBoxLayout(QBoxLayout::LeftToRight);
    int tileColumns = 0, visibleReadings = 0;
    void fitOverview()
    {
        if (fittingOverview || columns->currentIndex()!=0 || table->columnCount() <= chartColumn) return;
        const QScopedValueRollback<bool> fitting(fittingOverview,true);
        auto *header = table->horizontalHeader();
        const int space = table->viewport()->width();
        const bool sessions = group->currentIndex() >= 2 && !historic();
        table->setColumnHidden(modelColumn, !sessions || space < Dashboard::typeSize(1030));
        table->setColumnHidden(14, !sessions || space < Dashboard::typeSize(645));
        table->setColumnHidden(statusColumn, !sessions || space < Dashboard::typeSize(735));
        table->setColumnHidden(chartColumn, !sessions || first >= 0 || space < Dashboard::typeSize(840));
        // Inline hidden status and model labels in the session column. Keep
        // other measurements available by scrolling inside the table.
        const int available = space - (header->length() - header->sectionSize(0));
        const int minimum = sessions ? Dashboard::typeSize(220) : 215;
        table->setColumnWidth(0, (std::max)(minimum, available));
    }
    bool eventFilter(QObject *obj,QEvent *event) override {
        if (obj==&panel && (event->type()==QEvent::Show || event->type()==QEvent::Hide ||
                            event->type()==QEvent::ScreenChangeInternal))
            QTimer::singleShot(0,this,&Window::syncGlance);
        if (auto *button = qobject_cast<QAbstractButton *>(obj); button && rail->isAncestorOf(button)) {
            if (event->type() == QEvent::FocusIn && navigation->isAncestorOf(button))
                navigation->ensureWidgetVisible(button,0,4);
            if (event->type() == QEvent::KeyPress) {
                auto *key = static_cast<QKeyEvent *>(event);
                if (key->modifiers() == Qt::NoModifier) {
                    if (key->key() == Qt::Key_F2 && !button->toolTip().isEmpty()) {
                        QToolTip::showText(button->mapToGlobal(button->rect().bottomLeft()),button->toolTip(),button);
                        return true;
                    }
                    // Arrow keys only move focus. A remote view is opened
                    // after explicit activation with Space or Return.
                    if (button->objectName() == "nav") {
                        const int current = links.indexOf(dynamic_cast<SidebarButton *>(button));
                        const int last = int(links.size())-1;
                        const int target = key->key()==Qt::Key_Up ? qMax(0,current-1) :
                            key->key()==Qt::Key_Down ? qMin(last,current+1) :
                            key->key()==Qt::Key_Home ? 0 : key->key()==Qt::Key_End ? last : -1;
                        if (current >= 0 && target >= 0) {
                            links.at(target)->setFocus(Qt::ShortcutFocusReason);
                            return true;
                        }
                    }
                    if (key->key()==Qt::Key_Return || key->key()==Qt::Key_Enter) {
                        if (!key->isAutoRepeat()) button->click();
                        return true;
                    }
                }
            }
        }
        if (event->type()==QEvent::Resize && obj==table->viewport()) {
            fitOverview();
            emptyState->setGeometry(table->viewport()->rect());
        }
        return QWidget::eventFilter(obj,event);
    }
    void setReading(int i, const QString &title, const QString &value, const QString &note,
                    bool linked = false, bool standalone = false)
    {
        auto *label = i<cards.size() ? cards.at(i) : resourceCards.at(i-cards.size());
        const int symbol = title.contains("CPU") ? 2 : title.contains("memory") ? 9 :
                           title.contains("agent") ? 5 : title.contains("/ s") || title.startsWith("Disk") ||
                           title.contains("reads") || title.contains("writes") ? 3 : 1;
        label->setProperty("performance",currentPage==Page::Performance);
        label->setProperty("metricIndex",currentPage==Page::Performance ? i%4 : -1);
        label->setProperty("aiScope",linked);
        label->setProperty("standalone",standalone);
        label->display(symbol, title, value, note, dense);
        label->show();
    }
    void arrangeReadings()
    {
        const int available = width() - rail->width() - 60;
        const int count = available < 4 * Dashboard::typeSize(171) ? 2 : 4;
        const auto readings = cards + resourceCards;
        int visible = 0;
        for (int i = 0; i < readings.size(); ++i)
            if (!readings.at(i)->isHidden()) visible |= 1 << i;
        const bool performance = currentPage==Page::Performance;
        const bool paired = performance && visible==0xff;
        const bool layoutChanged = performance != metrics->property("comparison").toBool();
        const bool changed = layoutChanged || tileColumns != count || visibleReadings != visible;
        if (layoutChanged) {
            metrics->setProperty("comparison",performance);
            metrics->style()->unpolish(metrics);
            metrics->style()->polish(metrics);
            strip->setContentsMargins(performance ? QMargins() : QMargins(3,10,3,10));
            strip->setHorizontalSpacing(performance ? 10 : 6);
            strip->setVerticalSpacing(performance ? 0 : 6);
        }
        if (changed) {
            for (auto *card : readings) strip->removeWidget(card);
            tileColumns = count;
            visibleReadings = visible;
        }
        int position = 0;
        for (auto *card : readings) {
            if (card->isHidden()) continue;
            card->setCompact(height() < 590);
            if (changed) {
                card->setDivider(position % count != 0);
                const int row = paired ? 2*((position%4)/count) + position/4 : position/count;
                strip->addWidget(card, row, position % count);
            }
            ++position;
        }
        if (changed)
            for (int i = 0; i < 4; ++i) strip->setColumnStretch(i, i < count && i < position ? 1 : 0);
        metrics->setVisible(position > 0);
    }
    void diagnosticsBadge()
    {
        auto *diagnostics = links.at(Dashboard::sectionOf(Page::Diagnostics));
        diagnostics->setWarnings(localPage() ? warningCount : 0);
        const auto count = warningCount==1 ? tr("1 warning") : tr("%1 warnings").arg(QLocale().toString(warningCount));
        const auto hint = localPage() ? tr("Diagnostics · %1").arg(count) : tr("Diagnostics");
        diagnostics->setAccessibleDescription(localPage() ? count : hint);
        diagnostics->setToolTip(hint+"   "+QKeySequence("Ctrl+7").toString(QKeySequence::NativeText));
    }

    void arrangeSidebar()
    {
        const bool automatic = width() < Dashboard::typeSize(960);
        const bool compact = automatic || prefs.value("collapseSidebar",false).toBool();
        collapseAction->setVisible(!automatic);
        if (compact != collapsed || settingsAction->accessibleName().isEmpty()) {
            collapsed = compact;
            brandName->setVisible(!compact);
            providerCaption->setVisible(localPage() && !compact);
            for (auto *link : std::as_const(links)) {
                link->setText(compact ? QString() : link->accessibleName());
            }
            const auto action = [compact](QPushButton *button, int symbol, const QString &label) {
                button->setIcon(sectionIcon(symbol));
                button->setIconSize(QSize(19,19));
                button->setText(compact ? QString() : label);
                button->setAccessibleName(label);
            };
            action(settingsAction,15,"Settings");
            action(machineChoice,12,"This computer");
            action(widgetAction,8,"Desktop widget");
            action(collapseAction,10,compact ? "Expand sidebar" : "Collapse sidebar");
            collapseAction->setToolTip(collapseAction->accessibleName());
            diagnosticsBadge();
        }
        rail->setFixedWidth(compact ? qMin(90,Dashboard::typeSize(70)) :
                            Dashboard::typeSize(width() < Dashboard::typeSize(1110) ? 202 : 228));
        machineCaption();
    }

    void arrangeFilters()
    {
        const int room = width() - rail->width() - 55;
        const int controls = columns->sizeHint().width() + (clear->isHidden() ? 0 : clear->sizeHint().width()+8);
        const bool wide = room > scopeTabs->sizeHint().width() + controls + Dashboard::typeSize(235);
        scopeTabs->setVisible(wide);
        view->setVisible(!wide);
        filters->setDirection(room < controls + Dashboard::typeSize(290) ?
                              QBoxLayout::TopToBottom : QBoxLayout::LeftToRight);
        agentSearch->setPlaceholderText(room < 680 ? "Search" : "Search sessions");
    }

    void arrangeDashboard()
    {
        arrangeSidebar();
        showTimerBadge();
        const int room = width() - rail->width();
        const bool stacked = room < Dashboard::typeSize(750);
        if (stacked != stackedToolbar) {
            stackedToolbar = stacked;
            toolbar->removeWidget(sectionTabs);
            toolbar->removeWidget(heading);
            toolbar->addWidget(heading, 0, 0, 1, stacked ? 2 : 1);
            if (stacked) toolbar->addWidget(sectionTabs, 1, 0, 1, 4);
            else toolbar->addWidget(sectionTabs, 0, 1);
        }
        const auto direction = room < Dashboard::typeSize(695) ? QBoxLayout::TopToBottom : QBoxLayout::LeftToRight;
        dateControls->setDirection(direction);
        arrangeFilters();
        footnote->setVisible(currentPage != Page::Agents || width() >= 920);
        const int plotHeight = currentPage == Page::Agents && height() < 580 ? 62 : height() < 740 ? 86 : 100;
        cpu->setMinimumHeight(plotHeight);
        bars->setMinimumHeight(plotHeight);
        arrangeReadings();
    }
    void resizeEvent(QResizeEvent *event) override
    {
        QWidget::resizeEvent(event);
        arrangeDashboard();
    }
    void showEvent(QShowEvent *event) override {
        QWidget::showEvent(event);
        refreshMachines();
    }
    void hideEvent(QHideEvent *event) override {
        visit.stop();
        QWidget::hideEvent(event);
    }
    QList<QAction*> lines;
    QLabel *status = new QLabel, *summary = new QLabel, *panelState = new QLabel;
    QTableWidget *table = new QTableWidget;
    const int modelColumn = 24 + int(detailNames().size());
    const int statusColumn = modelColumn + 1, chartColumn = modelColumn + 2;
    const int recentColumn = modelColumn - 4;
    ActivityDelegate *activityCells = new ActivityDelegate(table,modelColumn);
    QWidget *emptyState = new QWidget(table->viewport());
    QLabel *emptyTitle = new QLabel(emptyState);
    QPushButton *showAll = new QPushButton("Show all sessions", emptyState);
    bool fittingOverview = false;
    QLabel *footnote=new QLabel;
    QPushButton *clear=new QPushButton("Clear filters");
    QComboBox *columns=new QComboBox;
    ResourceTrend *cpu=new ResourceTrend;
    QList<QPair<qint64,double>> recentCPU;
    QLabel *cpuHeading=new QLabel("AI CPU   ·   live");
    QLabel *trafficHeading=new QLabel("Token traffic   ·   last hour");
    QFrame *cpuBox=new QFrame, *usageBox=new QFrame;
    QComboBox *group = new QComboBox, *range = new QComboBox;
    UsageChart *bars = new UsageChart;
    ModelProfilePanel *profile = new ModelProfilePanel;
    QComboBox *metric = new QComboBox;
    qint64 first = -1, end = -1;
    QLabel *selection = new QLabel, *legend = new QLabel;
    void resetSlice() { first = end = -1; bars->clear(); fill(); }
    QTimer timer;
    std::shared_ptr<Reader> reader = std::make_shared<Reader>();
    QFutureWatcher<Snapshot> watcher;
    bool testing;
    bool previewTilesFit = false;
    static bool tilesFit(const QList<QLabel *> &items) {
        return items.size() == 4 && std::all_of(items.cbegin(), items.cend(), [](const QLabel *tile) {
            return tile->isVisible() && !tile->text().isEmpty() && tile->height() >= tile->sizeHint().height();
        });
    }
    QString chosen;
    QComboBox *view = new QComboBox;
    QLineEdit *agentSearch = new QLineEdit;
    QLabel *evidence = new QLabel;
    QScrollArea *detailPane = new QScrollArea;
    QWidget *triage = new QWidget;
    QString reviewLabel(const QString &key) const {
        const auto a=data.agentReview(key);
        QStringList parts;
        for (const QString k : {"failed","blocked","limited"})
            if (a[k].toInt()) parts<<QString::number(a[k].toInt())+" "+k;
        if (a.contains("cacheBeforePct")) parts<<QString("Cache %1% → %2%").arg(a["cacheBeforePct"].toInt()).arg(a["cacheAfterPct"].toInt());
        if (a["longRun"].toBool()) parts<<"Busy ≥15 min";
        return parts.join(" · ");
    }
    QComboBox *sources = new QComboBox;
    QString source;
    QMap<QString,Metrics> scoped;
    Metrics sourceTotal;
    QString providerTip(const QString &name) const {
        const auto m = data.providers.value(name);
        QStringList text{name+" · "+QLocale().toString(m.total())+" tokens today",
            QString("Input excl. reads %1   ·   Output %2").arg(m.fresh).arg(m.output),
            QString("Cache reads %1   ·   Input hit rate %2").arg(m.cacheReadsLabel(),m.cacheLabel()),
            m.cacheCoverage()};
        const int i = Accounts::index(name);
        if (!data.providers.contains(name)) {
            text = {name+tr(" · No token records today")};
            if (i<0) text << tr("Check the log location in Settings.");
        }
        const auto now = QDateTime::currentSecsSinceEpoch();
        if (i>=0) for (int minutes : {300,10080}) {
            const PlanAllowance::Reading plan(data.quotas.value(Limits::key(i,minutes)).toObject(),now);
            text << (minutes==300 ? tr("5h  ") : tr("Weekly  ")) + plan.summary();
        }
        return text.join("\n");
    }
    void updateSources() {
        QStringList names = data.providers.keys();
        for (const auto &name : data.detected) if (!names.contains(name)) names << name;
        for (const auto &name : past.providers.keys()) if (!names.contains(name)) names << name;
        const auto order = Limits::providers();
        for (int i = 0; i < order.size(); ++i) {
            const auto &name = order.at(i);
            if (!names.contains(name) && (data.quotas.contains(Limits::key(i,300)) ||
                                          data.quotas.contains(Limits::key(i,10080)))) names << name;
        }
        if (!source.isEmpty() && !names.contains(source)) names << source;
        names.sort();
        for (int i=order.size()-1;i>=0;--i) if (names.removeOne(order[i])) names.prepend(order[i]);
        while (providers.size()>names.size()) delete providers.takeLast();
        while (providers.size()<names.size()) {
            auto button=new ProviderButton;
            button->installEventFilter(this);
            providerLayout->addWidget(button);
            providers<<button;
            connect(button, &QAbstractButton::clicked, this, [this,button] {
                navigate(Page::History,button->text());
            });
        }
        const QSignalBlocker block(sources);
        while (sources->count()>names.size()+1) sources->removeItem(sources->count()-1);
        for (int j=0;j<names.size();++j) {
            const auto &name = names.at(j);
            if (j+1==sources->count()) sources->addItem(name,name);
            else if (sources->itemData(j+1)!=name) {
                sources->setItemData(j+1,name);
                sources->setItemText(j+1,name);
            }
            const bool known=data.providers.contains(name);
            const QString hint = providerTip(name);
            sources->setItemData(j+1,Qt::convertFromPlainText(hint),Qt::ToolTipRole);
            providers.at(j)->refresh(name,known ? compact(data.providers.value(name).total()) : QString("No logs"),data.quotas,hint,glanceSettings.marks);
            providers.at(j)->setVisible(localPage());
        }
        sources->setCurrentIndex(source.isEmpty() ? 0 : names.indexOf(source)+1);
        highlight();
    }
    void rebuildScope() {
        auto &snapshot = scopeData();
        scoped.clear();
        sourceTotal = source.isEmpty() ? snapshot.all : snapshot.providers.value(source);
        if (!source.isEmpty() && group->currentIndex()==0) {
            for (auto [minute,bucket] : std::as_const(sourceTotal.minutes).asKeyValueRange()) {
                auto &day = scoped[QDateTime::fromSecsSinceEpoch(minute*60).date().toString(Qt::ISODate)];
                day.combine(bucket);
                day.minutes.insert(minute,bucket);
            }
            return;
        }
        if (group->currentIndex()==3) {
            const auto active=snapshot.agents(view->currentData().toString());
            const auto term=agentSearch->text().trimmed();
            for (auto [key,m] : active.asKeyValueRange()) {
                if (!source.isEmpty() && !key.startsWith(source+" · ")) continue;
                if (term.isEmpty() || Snapshot::matchesAgent(key,snapshot.agentInfo(key),term)) scoped.insert(key,m);
            }
            return;
        }
        const auto &items = group->currentIndex()==1 ? snapshot.models :
            group->currentIndex()==2 ? snapshot.sessions : snapshot.providers;
        if (source.isEmpty()) { scoped=items; return; }
        const auto prefix = source+" · ";
        for (auto [key,m] : items.asKeyValueRange()) {
            if (key.startsWith(prefix)) scoped.insert(key,m);
        }
    }
    int slotId(QString key, int i) const {
        const QList<int> defaults=key=="dashboard" ? QList<int>{25,0,4,5} : key=="widget" ? QList<int>{0,25,4,5} : QList<int>{0,3,4,5};
        return qBound(-1,prefs.value(key+QString::number(i),defaults[i]).toInt(),int(fields.size())-1);
    }
    void reveal() { showNormal(); raise(); activateWindow(); }
    void scan() {
        if (watcher.isRunning()) return;
        const auto path = prefs.value("local").toString();
        // Claim pending desktop alerts only when this window can deliver
        // them. A headless collector or a hidden tray leaves them pending.
        const bool notify=!TestProfile::interactive() && prefs.value("notifyTimers",false).toBool() &&
                          tray.isVisible() && Dashboard::Watchdogs::canNotify();
        const auto read = [ptr=reader,path,windows=cliLimits,notify] {
            ptr->setQuotaObservations(windows);
            return ptr->scan(TestProfile::home(),path,false,false,false,true,notify);
        };
        watcher.setFuture(QtConcurrent::run(read));
    }
    void schedule() {
        const int seconds = data.nextPollSeconds(!isVisible() && !panel.isVisible(),prefs.value("interval",15).toInt());
        const auto deadline=data.timers.value("nextDeadline").toInteger();
        const auto wait=deadline>0 ? qBound(qint64(100),deadline*1000-QDateTime::currentMSecsSinceEpoch(),qint64(seconds)*1000) :
            qint64(seconds)*1000;
        timer.start(int(wait));
    }
    void customize() {
        if (TestProfile::interactive()) return;
        QDialog dialog(this);
        dialog.setWindowTitle("AgentMeter settings");
        auto layout=new QVBoxLayout(&dialog);
        auto sections=new QTabWidget;
        auto scroll=new QScrollArea;
        scroll->setWidgetResizable(true);
        scroll->setFrameShape(QFrame::NoFrame);
        scroll->setWidget(sections);
        layout->addWidget(scroll);
        auto form=new QFormLayout;
        auto sourcesPage=new QWidget;
        sourcesPage->setLayout(form);
        sections->addTab(sourcesPage,"Sources and pricing");
        auto displayPage=new QWidget;
        auto displayForm=new QFormLayout(displayPage);
        auto *glanceForm=new Glance::Options(glanceSettings);
        auto *layoutEditor=new Glance::LayoutEditor(savedLayouts,presenting);
        sections->addTab(glanceForm,"Widget and tray");
        sections->addTab(layoutEditor,tr("Saved layouts"));
        sections->addTab(displayPage,"Custom slots");
        auto children=new QCheckBox("Include tools launched by AI clients");
        children->setChecked(prefs.value("includeChildren",true).toBool());
        auto health=new QWidget;
        auto thresholds=new QFormLayout(health);
        thresholds->addRow(children);
        auto threshold=[&](QString label,QString id,int fallback,int maximum,QString suffix) {
            auto spin=new QSpinBox;
            spin->setRange(1,maximum);
            spin->setValue(prefs.value(id,fallback).toInt());
            spin->setSuffix(suffix);
            thresholds->addRow(label,spin);
            return spin;
        };
        auto cpuLimit=threshold("AI CPU","warnCPU",60,100," %");
        auto ramLimit=threshold("AI memory","warnRAM",25,100," % of RAM");
        auto writeLimit=threshold("AI write rate","warnWrite",25,1000," MB/s");
        auto *notifyTimers=Dashboard::Watchdogs::notifications(prefs.value("notifyTimers",false).toBool());
        thresholds->addRow(notifyTimers);
        auto guidance=new QLabel("Diagnostics flags a sample at or above a threshold. Windows process I/O includes network and device transfers. Host disk rates are separate.");
        guidance->setWordWrap(true);
        thresholds->addRow(guidance);
        auto priceButton=new QPushButton("API prices…");
        form->addRow(priceButton);
        connect(priceButton,&QPushButton::clicked,&dialog,[&]{editPrices(&dialog);});
        QList<QComboBox*> picks;
        auto stylePage=new QWidget;
        auto styleForm=new QFormLayout(stylePage);
        sections->addTab(stylePage,"Appearance");
        auto *accessibility=new Dashboard::AccessibilityPanel;
        sections->addTab(accessibility,tr("Accessibility"));
        sections->addTab(health,"Diagnostics");
        if (thresholdSettings) sections->setCurrentWidget(health);
        auto colors=new QComboBox;
        colors->addItems({"Mint","Sky","Iris","Amber","Rose"});
        for (int n=0;n<accents.size();++n) {
            QPixmap dot(14,14); dot.fill(QColor(tint(n))); colors->setItemIcon(n,QIcon(dot));
        }
        colors->setCurrentIndex(qBound(0,prefs.value("accentIndex",0).toInt(),4));
        styleForm->addRow("Accent",colors);
        auto compact=new QCheckBox("Compact cards and rows");
        compact->setChecked(dense);
        styleForm->addRow(compact);
        auto hideTraffic=new QCheckBox("Hide token traffic");
        auto hideCPU=new QCheckBox("Hide CPU chart");
        hideTraffic->setChecked(prefs.value("hideTraffic").toBool());
        hideCPU->setChecked(prefs.value("hideCPU").toBool());
        styleForm->addRow(hideTraffic,hideCPU);
        const QStringList areas{"widget","tray","dashboard"};
        for (const auto &key : areas) {
            auto target=key=="dashboard" ? styleForm : displayForm;
            target->addRow(new QLabel(key=="dashboard" ? "AGENTS  ·  overview cards" : key=="tray" ? "TRAY  ·  menu and tooltip" : "WIDGET  ·  floating panel"));
            auto row = new QGridLayout;
            for (int i = 0; i < 4; ++i) {
                auto combo = new QComboBox;
                combo->addItem("Off");
                combo->addItems(fields);
                combo->setCurrentIndex(slotId(key,i)+1);
                row->addWidget(combo,i/2,i%2);
                picks.append(combo);
            }
            target->addRow(row);
        }
        auto checkCodex = new QCheckBox("Check Codex account limits");
        auto checkAgy = new QCheckBox("Check Antigravity limits");
        auto checkClaude = new QCheckBox("Check Claude subscription limits with /usage");
        checkClaude->setChecked(prefs.value("checkClaude",false).toBool());
        checkClaude->setToolTip("Open a separate CLI for each profile. Requires a compatible signed-in Claude Code and a supported terminal.");
        checkCodex->setChecked(prefs.value("checkCodex").toBool());
        checkAgy->setChecked(prefs.value("checkAgy").toBool());
        form->addRow(checkCodex,checkAgy);
        form->addRow(checkClaude);
        auto checkNote = new QLabel("Optional checks contact signed-in CLIs at most once every 3 minutes per profile. Existing sessions are left alone.");
        checkNote->setWordWrap(true);
        form->addRow(checkNote);
        for (auto it = planWarnings.cbegin(); it != planWarnings.cend(); ++it) {
            auto message = new QLabel(it.key() + " · " + it.value());
            message->setTextFormat(Qt::PlainText);
            message->setWordWrap(true);
            form->addRow(message);
        }
        auto sourcesHint=new QLabel("Token counts use local sessions. A running app can have no logs for today. Codex uses CODEX_HOME or ~/.codex. Claude uses CLAUDE_CONFIG_DIR or ~/.claude. Sessions in WSL need a Linux reporter.");
        sourcesHint->setWordWrap(true); sourcesHint->setMinimumWidth(320);
        form->addRow(sourcesHint);
        auto manage=new QPushButton("Manage Claude and Codex accounts…");
        form->addRow(manage);
        connect(manage,&QPushButton::clicked,&dialog,[&dialog]{
            const auto profiles=Accounts::load();
            if (profiles.isEmpty()) return;
            QStringList options{"Add Claude Code…","Add Codex…"};
            QList<int> indexes;
            for (int i=0;i<profiles.size();++i) if (profiles[i].kind<=1) {
                indexes<<i;
                options<<profiles[i].name()+" · "+profiles[i].key+(profiles[i].link.isEmpty()?"":" · linked");
            }
            auto choose=[&](QString prompt,QStringList choices) {
                return QInputDialog::getItem(&dialog,"Accounts",prompt,choices,0,false);
            };
            int selection=options.indexOf(choose("Use a separate log folder for each login.",options));
            if (selection<0) return;
            QStringList args;
            if (selection<2) {
                auto label=QInputDialog::getText(&dialog,"Add account","Short local label");
                if (label.isEmpty()) return;
                auto folder=QFileDialog::getExistingDirectory(&dialog,selection ? "Choose CODEX_HOME / sessions" : "Choose CLAUDE_CONFIG_DIR / projects");
                if (folder.isEmpty()) return;
                args={"add",selection ? "codex":"claude",label,folder};
            } else {
                const int i=indexes[selection-2];
                const auto &p=profiles[i];
                QStringList actions{"Link subscription across machines"};
                if (!p.link.isEmpty()) actions<<"Unlink";
                if (i>=4) actions<<"Remove profile";
                if (p.kind==1 && Accounts::index(p.name())==i && Accounts::all().at(i).key==p.key)
                    actions<<"Connect limits"<<"Disconnect limits";
                auto action=choose(p.name()+"\n"+p.folder,actions);
                if (action.isEmpty()) return;
                if (action.endsWith("limits")) {
                    const auto state=ClaudeConnection::status(action.startsWith("Connect")?"connect":"disconnect",i);
                    QMessageBox::information(&dialog,"Claude status line",state["configuration"].toString());
                    return;
                }
                if (action.startsWith("Link")) {
                    bool ok=false;
                    auto code=QInputDialog::getText(&dialog,"Link subscription","Paste the code from the same plan or leave blank to generate one.",QLineEdit::Normal,p.link,&ok);
                    if (!ok) return;
                    args={"link",p.key};
                    if (!code.isEmpty()) args<<code;
                } else if (action=="Unlink") args={"unlink",p.key};
                else {
                    if (QMessageBox::question(&dialog,"Remove profile","Stop monitoring this folder? Disconnect any Claude status line first. Logs stay on disk.")!=QMessageBox::Yes) return;
                    args={"remove",p.key};
                }
            }
            auto result=Accounts::edit(args);
            if (result.contains("error")) { QMessageBox::warning(&dialog,"Accounts",result["error"].toString()); return; }
            QMessageBox box(QMessageBox::Information,"Accounts",result["account"].toString()+" · Reopen AgentMeter to apply.\n"+result["link"].toString(),QMessageBox::Ok,&dialog);
            box.setTextInteractionFlags(Qt::TextSelectableByMouse);
            box.exec();
        });
        auto connectClaude=new QPushButton;
        auto receipt=new QLabel;
        receipt->setWordWrap(true);
        receipt->setMinimumWidth(340);
        receipt->setTextFormat(Qt::PlainText);
        auto refreshClaude=[=]{
            const auto r=ClaudeConnection::status();
            const auto state=r["configuration"].toString();
            const bool linked=state=="configured";
            connectClaude->setText(linked ? "Disconnect Claude quotas" : "Connect Claude quotas");
            connectClaude->setEnabled(linked || state=="off");
            QString description=linked ? "Status line configured." : state=="off" ? "Token logs and subscription limits are separate." :
                state=="custom" ? "A custom status line is already installed. AgentMeter will preserve it." :
                "Check the installed CLI and Claude settings file ("+state+").";
            QStringList reports;
            if (r.contains("five_hour")) reports<<"5h";
            if (r.contains("seven_day")) reports<<"7d";
            if (!reports.isEmpty()) description+=" Receiving "+reports.join(" and ")+" limits.";
            else if (linked) description+=r.contains("lastReceipt") ? " No fresh limits. Check your Claude Code subscription." :
                " Waiting for a quota report. Use Claude Code in a new terminal with your subscription. Desktop alone may not send limits.";
            receipt->setText(description);
        };
        connectClaude->setToolTip(ClaudeConnection::path());
        form->addRow(connectClaude);
        form->addRow(receipt);
        refreshClaude();
        QTimer receiptTimer;
        connect(&receiptTimer,&QTimer::timeout,&dialog,refreshClaude);
        receiptTimer.start(5000);
        connect(connectClaude,&QPushButton::clicked,&dialog,[&]{
            const bool remove=ClaudeConnection::status()["configuration"]=="configured";
            const auto question=remove ? "Remove only AgentMeter’s Claude Code status line?" :
                "Add AgentMeter to your personal Claude Code status line? It receives local status data and stores only quota windows. Existing commands are preserved.";
            if (QMessageBox::question(&dialog,"Claude Code subscription",question+QString("\n\n")+ClaudeConnection::path())!=QMessageBox::Yes) return;
            const auto r=ClaudeConnection::status(remove?"disconnect":"connect");
            if (r["configuration"]!=(remove?"off":"configured"))
                QMessageBox::warning(&dialog,"Claude Code","Could not change the connection. Check settings and try again.");
            refreshClaude();
        });
        auto badge = new QComboBox;
        badge->addItems(Glance::trayChoices);
        badge->setCurrentIndex(glanceSettings.badge);
        auto *glanceLayout=static_cast<QFormLayout *>(glanceForm->layout());
        glanceLayout->insertRow(2,"Tray icon",badge);
        auto ringOnly=new QCheckBox("Hide numbers in circular tray gauges");
        ringOnly->setChecked(prefs.value("ringOnly").toBool());
        glanceLayout->insertRow(3,ringOnly);
        auto mode=new QComboBox;
        mode->addItems({"Grid","List","Compact"});
        mode->setCurrentIndex(panelLayout);
        styleForm->addRow("Widget layout",mode);
        auto opacity=new QSpinBox;
        opacity->setRange(60,100); opacity->setSuffix("%");
        opacity->setValue(prefs.value("panelOpacity",94).toInt());
        styleForm->addRow("Widget opacity",opacity);
        auto preview=new QGridLayout;
        auto iconPreview=new QLabel;
        auto menuPreview=new TrayPreviewLabel;
        styleForm->addRow("Local custom slots preview",iconPreview);
        styleForm->addRow(preview);
        styleForm->addRow(menuPreview);
        auto reset=new QPushButton("Reset appearance");
        styleForm->addRow(reset);
        auto interval = new QComboBox;
        for (int n : {5,15,30,60}) interval->addItem(QString::number(n)+" seconds",n);
        interval->setCurrentIndex(interval->findData(prefs.value("interval",15).toInt()));
        form->addRow("Refresh",interval);
        auto top = new QCheckBox("Keep widget above windows");
        top->setChecked(prefs.value("top",true).toBool());
        glanceLayout->insertRow(4,top);
        auto showSavings=new QCheckBox("Show local AI at Claude API prices when available");
        showSavings->setChecked(prefs.value("panelSavings",true).toBool());
        displayForm->addRow(showSavings);
        QList<QLabel*> samples;
        for (int i=0;i<4;++i) {
            auto sample=new QLabel(stylePage);
            sample->setObjectName("tile");
            samples.append(sample);
        }
        auto updatePreview=[&] {
            auto color=tint(colors->currentIndex());
            if (layoutEditor->presentation->isChecked() || presenting) {
                iconPreview->setPixmap(icon().pixmap(30,30));
                for (auto *sample:samples) {sample->clear();sample->hide();}
                menuPreview->setText(tr("Presentation mode · Readings hidden"));
                return;
            }
            iconPreview->setPixmap(trayImage(badge->currentIndex(),color,ringOnly->isChecked()).pixmap(30,30));
            int cols=mode->currentIndex()==0 ? 2 : 1;
            QStringList trayText;
            int position=0;
            for (auto label:samples) preview->removeWidget(label);
            for (int i=0;i<4;++i) {
                int k=picks[i]->currentIndex()-1;
                samples[i]->setVisible(k>=0);
                if (k>=0) {
                    samples[i]->setText(widgetValue(k,mode->currentIndex(),color));
                    samples[i]->setStyleSheet("QLabel#tile {padding:6px;}");
                    preview->addWidget(samples[i],position/cols,position%cols);
                    ++position;
                }
                int t=picks[i+4]->currentIndex()-1;
                if (t>=0) trayText<<fields[t]+"  "+reading(t,data);
            }
            preview->invalidate();
            preview->activate();
            menuPreview->setWordWrap(true);
            menuPreview->setTextFormat(Qt::PlainText);
            menuPreview->setText(trayText.join("    ·    "));
        };
        layoutEditor->capture=[&] {
            Glance::Layout choice;
            choice.display=glanceForm->value();
            const auto target=Glance::Selection::forView(choice.display,machine,machineMissing,fleetSection());
            if (!choice.pin(target)) {choice.display.scope="invalid";return choice;}
            choice.display.badge=badge->currentIndex();
            choice.display.ringOnly=ringOnly->isChecked();
            choice.arrangement=mode->currentIndex();
            choice.opacity=opacity->value();
            choice.top=top->isChecked();
            choice.savings=showSavings->isChecked();
            for (int i=0;i<8;++i) choice.fields[i]=picks.at(i)->currentIndex()-1;
            return choice;
        };
        layoutEditor->choose=[&](const Glance::Layout &choice) {
            glanceForm->displayOnly(choice.applyTo(glanceForm->value()));
            badge->setCurrentIndex(choice.display.badge);
            ringOnly->setChecked(choice.display.ringOnly);
            mode->setCurrentIndex(choice.arrangement);
            opacity->setValue(choice.opacity);
            top->setChecked(choice.top);
            showSavings->setChecked(choice.savings);
            for (int i=0;i<8;++i) picks.at(i)->setCurrentIndex(choice.fields.at(i)+1);
            updatePreview();
        };
        connect(layoutEditor->presentation,&QCheckBox::toggled,&dialog,updatePreview);
        for (auto combo:picks) connect(combo,&QComboBox::currentIndexChanged,&dialog,updatePreview);
        for (auto combo:{colors,mode,badge}) connect(combo,&QComboBox::currentIndexChanged,&dialog,updatePreview);
        connect(ringOnly,&QCheckBox::toggled,&dialog,updatePreview);
        connect(reset,&QPushButton::clicked,&dialog,[&] {
            colors->setCurrentIndex(0); mode->setCurrentIndex(0); badge->setCurrentIndex(0);
            opacity->setValue(94); top->setChecked(true);
            for (auto check:{compact,hideTraffic,hideCPU,ringOnly}) check->setChecked(false);
            const QList<int> ids{0,25,4,5,0,3,4,5,25,0,4,5};
            for (int i=0;i<picks.size();++i) picks[i]->setCurrentIndex(ids[i]+1);
        });
        updatePreview();
        auto path = new QLineEdit(prefs.value("local").toString());
        path->setPlaceholderText("Optional local model JSONL folder");
        auto browse = new QPushButton("Browse…");
        connect(browse,&QPushButton::clicked,&dialog,[&]{
            QString p = QFileDialog::getExistingDirectory(&dialog,"Dedicated usage folder");
            if (!p.isEmpty()) path->setText(p);
        });
        form->addRow(path,browse);
        auto feeds = new QPushButton("Open API usage folders…");
        connect(feeds,&QPushButton::clicked,&dialog,[]{
            const auto path = QDir::homePath()+"/.agentmeter/feeds";
            if (QDir().mkpath(path)) QDesktopServices::openUrl(QUrl::fromLocalFile(path));
        });
        auto addFeed = new QPushButton("Add provider…");
        connect(addFeed,&QPushButton::clicked,&dialog,[&dialog]{
            const auto name = QInputDialog::getText(&dialog,"Add provider",
                "Name the new local JSONL folder for this provider or account.").trimmed();
            if (name.isEmpty()) return;
            const auto base = QDir::homePath()+"/.agentmeter/feeds";
            if (!QRegularExpression("^[A-Za-z0-9][A-Za-z0-9 _.-]{0,47}$").match(name).hasMatch() ||
                name.endsWith('.') || !QDir().mkpath(base) || !QDir(base).mkdir(name)) {
                QMessageBox::warning(&dialog,"Could not add folder","Use a new name of 1–48 characters starting with a letter or digit.");
                return;
            }
            QDesktopServices::openUrl(QUrl::fromLocalFile(base+"/"+name));
        });
        form->addRow(addFeed,feeds);
        form->addRow(new QLabel("One folder per provider, with JSONL usage logs. Examples: DeepSeek and Qwen."));
        form->addRow(new QLabel("Default logs  ·  Claude Code, Codex, Grok and Antigravity\nChoose a dedicated folder for local AI usage logs only."));
        auto buttons = new QDialogButtonBox(QDialogButtonBox::Save|QDialogButtonBox::Cancel);
        layout->addWidget(buttons);
        connect(buttons,&QDialogButtonBox::accepted,&dialog,[&]{
            if (!path->text().isEmpty() && path->text()!=prefs.value("local").toString()) {
                const auto plan=Engine::query({"local-config","--folder",path->text()});
                if (!plan.value("folder").isString()) {
                    QMessageBox::warning(&dialog,"Folder unavailable",plan.value("error").toString("Choose a dedicated usage folder."));
                    return;
                }
                path->setText(plan.value("folder").toString());
            }
            dialog.accept();
        });
        connect(buttons,&QDialogButtonBox::rejected,&dialog,&QDialog::reject);
        const auto room=screen()->availableGeometry().size()-QSize(40,85);
        dialog.resize(QSize(Dashboard::typeSize(740),Dashboard::typeSize(720)).boundedTo(room));
        if (testing) QTimer::singleShot(0,&dialog,[&] {
            sections->setCurrentWidget(stylePage);
            colors->setCurrentIndex(2);
            mode->setCurrentIndex(2);
            compact->setChecked(true);
            hideCPU->setChecked(true);
            picks[8]->setCurrentIndex(27);
            picks[1]->setCurrentIndex(31);
            badge->setCurrentIndex(1);
            auto prefix=qEnvironmentVariable("AGENTMETER_TEST_VIEW");
            QTimer::singleShot(0,&dialog,[this,&dialog,&samples,menuPreview,prefix] {
                if (!prefix.isEmpty()) dialog.grab().save(prefix+"-appearance.png");
                previewTilesFit = tilesFit(samples) && menuPreview->height() >= menuPreview->heightForWidth(menuPreview->width());
                dialog.accept();
            });
        });
        if (dialog.exec()!=QDialog::Accepted) return;
        for (int i = 0; i < picks.size(); ++i)
            prefs.setValue(areas[i/4]+QString::number(i%4),picks[i]->currentIndex()-1);
        prefs.setValue("accentIndex",colors->currentIndex());
        prefs.setValue("panelLayout",mode->currentIndex());
        prefs.setValue("panelOpacity",opacity->value());
        prefs.setValue("denseCards",compact->isChecked());
        prefs.setValue("hideTraffic",hideTraffic->isChecked());
        prefs.setValue("hideCPU",hideCPU->isChecked());
        layoutEditor->layouts.save(prefs);
        prefs.setValue("glancePresentation",layoutEditor->presentation->isChecked());
        layoutMenu->clear();
        QToolTip::hideText();
        auto selectedGlance=glanceForm->value();
        selectedGlance.badge=badge->currentIndex();
        selectedGlance.ringOnly=ringOnly->isChecked();
        selectedGlance.save(prefs);
        accessibility->choices().save(prefs);
        appearance();
        arrangeDashboard();
        const auto updateCheck = [this](const QString &setting, int kind, bool enabled) {
            if (prefs.value(setting,false).toBool() == enabled) return;
            prefs.setValue(setting,enabled);
            if (enabled) return;
            planSchedule.revoke(kind);
            const auto &profiles = Accounts::all();
            for (int i=0;i<profiles.size();++i) {
                const auto &profile = profiles.at(i);
                if (profile.kind != kind && !(kind==2 && profile.kind==3)) continue;
                planWarnings.remove(profile.key);
                for (int minutes : {300,10080}) cliLimits.remove(Limits::key(i,minutes));
            }
        };
        updateCheck("checkCodex",0,checkCodex->isChecked());
        updateCheck("checkClaude",1,checkClaude->isChecked());
        updateCheck("checkAgy",2,checkAgy->isChecked());
        checkLimits();
        prefs.setValue("interval",interval->currentData());
        prefs.setValue("includeChildren",children->isChecked());
        prefs.setValue("warnCPU",cpuLimit->value());
        prefs.setValue("warnRAM",ramLimit->value());
        prefs.setValue("warnWrite",writeLimit->value());
        if (notifyTimers->isEnabled()) prefs.setValue("notifyTimers",notifyTimers->isChecked());
        prefs.setValue("top",top->isChecked());
        prefs.setValue("panelSavings",showSavings->isChecked());
        bool visible = panel.isVisible();
        panel.setWindowFlag(Qt::WindowStaysOnTopHint,top->isChecked());
        if (visible) panel.show();
        if (path->text()!=prefs.value("local").toString()) {
            prefs.setValue("local",path->text());
            ++rangeRevision;
            past = {};
            watcher.waitForFinished();
            reader = std::make_shared<Reader>();
            data = {};
            scan();
        }
        display(data);
    }
    void plot() {
        if (navigating || !showsUsage()) return;
        const auto &groups = scoped;
        auto it = groups.constFind(chosen);
        const bool live=group->currentIndex()==3 && !historic();
        triage->setVisible(live);
        detailPane->setVisible(live && it != groups.cend());
        if (live) {
            QStringList lines;
            if (it != groups.cend()) {
                const auto info=data.agentInfo(chosen);
                if (data.sessionNames.contains(chosen)) lines<<data.sessionNames.value(chosen);
                lines<<chosen;
                if (info.contains("pid")) lines<<"PID "+QString::number(info["pid"].toInteger());
                if (info.contains("signal")) lines << info["signal"].toString();
                if (table->isColumnHidden(14)) {
                    const auto rate = data.activity.value(chosen).value("last15mCachePct");
                    const bool partial = data.activity.value(chosen).value("last15mCachePartial").toBool();
                    lines << "15m cache hit " + (rate.isDouble() ?
                        QLocale().toString(rate.toDouble(),'f',1) + (partial ? "%*" : "%") : QString("—"));
                }
                if (info.contains("lastActivity")) lines<<"Last activity "+QDateTime::fromSecsSinceEpoch(info["lastActivity"].toInteger()).toString("hh:mm:ss");
                if (!reviewLabel(chosen).isEmpty()) lines<<reviewLabel(chosen);
                lines<<QString("%1 reported stops in 15 min").arg(info["review"]["reported"].toInt());
                for (const auto &child : info["children"].toArray()) lines<<"Child "+child.toString();
                for (QJsonValue job : info["jobs"].toArray())
                    lines<<QString("%1 · PID %2 · %3").arg(job["id"].toString()).arg(job["pid"].toInt()).arg(job["tools"].toVariant().toStringList().join(" + "));
            }
            auto text=lines.join("   ·   ");
            const auto prefix=chosen+"/";
            QStringList ids;
            const auto &helpers = std::as_const(data.helpers);
            if (it != groups.cend())
                for (auto i = helpers.lowerBound(prefix); i != helpers.end() && i.key().startsWith(prefix); ++i)
                    ids << i.key();
            if (it!=groups.cend() && !ids.isEmpty()) {
                std::sort(ids.begin(),ids.end(),[&](const QString &a,const QString &b){
                    return data.helpers.constFind(a)->total()>data.helpers.constFind(b)->total();
                });
                text+="\nToday · included in session · estimated API cost (* partial)";
                for (const auto &key : std::as_const(ids)) {
                    const auto &usage=*data.helpers.constFind(key);
                    auto label=key.mid(prefix.size());
                    if (label=="unattributed") label="Parent / unattributed";
                    text+=QString("\n%1   %2 total   %3 uncached   %4 cache reads   %5 out   %6   %7")
                        .arg(label).arg(usage.total()).arg(usage.fresh+usage.output).arg(usage.cacheReadsLabel()).arg(usage.output)
                        .arg(usage.money(),data.helperModels.value(key).values().join(", "));
                }
            }
            detailPane->setMaximumHeight(ids.isEmpty() ? 76 : 175);
            evidence->setText(text);
        }
        const auto &m = it==groups.cend() ? sourceTotal : it.value();
        if (group->currentIndex()==1 && it!=groups.cend()) {
            const auto &snap=scopeData();
            if (first<0) profile->inspect(m,snap.periodStart,snap.periodEnd,chosen,groups,first,end);
            else profile->inspect(m.slice(first,end),qMax(first*60,snap.periodStart),qMin(end*60,snap.periodEnd),chosen,groups,first,end);
        } else profile->hide();
        if (first<0 && group->currentIndex()==1 && !historic() && !period->currentIndex())
            selection->setText(profile->comparing() ? "Today  ·  choose No comparison to restore timeline" : "Today  ·  select a bar or row");
        // Reuse the timeline area for comparisons on compact displays.
        const bool home = currentPage == Page::Agents;
        usageBox->setVisible(!profile->comparing() && (!home || !prefs.value("hideTraffic").toBool()));
        trafficHeading->setVisible(!profile->comparing());
        cpuBox->setVisible(home && !prefs.value("hideCPU").toBool());
        group->setVisible(!home);
        bars->setVisible(!profile->comparing());
        legend->setVisible(!profile->comparing() && !home);
        summary->setVisible(!home);
        graphPanel->setVisible(!home || !usageBox->isHidden() || !cpuBox->isHidden());
        footnote->setVisible(!home || width() >= 920);
        footnote->setText(home ? "15m excl. omits cache reads. Change compares the prior 15 minutes.   * Partial reporting    — Unknown" :
                              "An asterisk marks partial reporting. A dash means the value is unavailable.");
        clear->setVisible(first>=0 || !chosen.isEmpty() || (live && !agentSearch->text().isEmpty()));
        selection->setVisible(!home || first >= 0);
        if (home && view->currentData() == "attention")
            footnote->setText("Review includes recent failures, blocked or limited responses, sharp cache drops and long runs. A long run can be healthy.");
        arrangeFilters();
        metric->setVisible(!home && !profile->comparing());
        range->setVisible(!profile->comparing() && !period->currentIndex() && (!home || !prefs.value("hideTraffic").toBool()));
        const auto endAt = historic() ? qMin(past.now,through->date().addDays(1).startOfDay().toSecsSinceEpoch()-1) : data.now;
        const auto rangeStart = period->currentIndex()==4 && !past.all.minutes.isEmpty() ?
             past.all.minutes.firstKey()*60 : from->date().startOfDay().toSecsSinceEpoch();
        const auto step = historic() ? qMax(1,int((endAt-rangeStart)/3600)+1) :
                          range->currentIndex()==0 ? 1 : range->currentIndex()==1 ? 5 : 30;
        legend->setText(metric->currentIndex()==0
            ? "<span style='color:#50cdb8'>● Fresh input</span>　<span style='color:#9e92fa'>● Cache reads</span>　<span style='color:#f0b579'>● Output</span>　 ·　Use arrow keys for values"
            : "Clock intervals today    ·    Use arrow keys to inspect values and gaps");
        bars->setOverview(home);
        if (!usageBox->isHidden())
            bars->set(m,endAt,step,home?0:metric->currentIndex(),home?"Total":metric->currentText(),first,historic() ? rangeStart/60 : -1);
        trafficHeading->setText(home ? (chosen.isEmpty() ? QString("Token traffic") : QString("Selected session")) :
                                metric->currentIndex() == 0 ? QString("Token traffic") : metric->currentText());
        const auto focus = it == groups.cend() ? QString() : chosen + "    ·    " +
            QLocale().toString(m.total()) + (historic() ? " in range    ·    " : " today    ·    ");
        summary->setText(focus + QString::number(m.minutes.size()) + " active min    ·    " +
                         compact(m.peakMinute()) + " peak/min");
        if (historic() && !past.collectionError.isEmpty()) {
            summary->setText("Range unavailable · "+past.collectionError);
            selection->setText("Could not read the selected range");
            bars->hide();
            legend->hide();
            profile->hide();
        } else if (historic() && past.partial) {
            summary->setText(past.coverageMessage()+"   ·   "+summary->text());
        }
        if (historic()) selection->setToolTip(selection->text()+"\n"+summary->text());
    }
    void fill() {
        if (navigating) return;
        showAllowance();
        if (!showsUsage()) return;
        rebuildScope();
        const auto &groups = scoped;
        QSignalBlocker block(table);
        table->setSortingEnabled(false);
        table->clearSelection();
        const auto scope = first<0 ? sourceTotal : sourceTotal.slice(first,end);
        if (currentPage == Page::History) {
            // Scope every number in the header to the selected provider and range.
            const bool known=scope.records>0;
            auto amount=[&](qint64 n){ return known ? compact(n) : QString("—"); };
            const QStringList names{first>=0 ? "Selected tokens" : historic() ? "Range tokens" : "Tokens today",
                "Fresh input","Cache reads","API estimate"};
            const QStringList values{amount(scope.total()),amount(scope.fresh),scope.cacheReadsLabel(amount(scope.cached)),scope.money()};
            const auto missing = !scopeData().collectionError.isEmpty() ? "Unavailable" :
                                 scopeData().partial ? "Check coverage" : "No matching logs";
            const QStringList notes{known ? compact(scope.fresh+scope.output)+" excluding reads" : QString(missing),
                amount(scope.output)+" output",scope.cacheRate() >= 0 ? scope.cacheLabel()+" input hit rate" : "Cache rate unknown",
                QString("%1 / %2 priced").arg(scope.priced).arg(scope.records)};
            for (int i = 0; i < cards.size(); ++i)
                setReading(i, names.at(i), values.at(i), notes.at(i));
            cards.at(2)->setToolTip(cards.at(2)->toolTip()+"\n"+scope.cacheCoverage());
            arrangeReadings();
        }
        selection->setText(first<0 ? (historic() ? QString("Range  ·  %1  ·  %2")
                           .arg(scope.records==1 ? QString("1 record") : QString("%1 records").arg(scope.records),
                                past.unreadable==1 ? QString("1 read error") : QString("%1 read errors").arg(past.unreadable)) : QString("Today  ·  select a bar or row")) :
                           QDateTime::fromSecsSinceEpoch(first*60).toString(historic() ? "dd MMM hh:mm" : "hh:mm")+"   ·   "+
                           QLocale().toString(scope.total())+" tokens   ·   "+QString::number(scope.records)+" records");
        if (historic() && past.partial && past.collectionError.isEmpty())
            selection->setText("Partial range   ·   "+selection->text());
        if (group->currentIndex()==3 && !historic() && first < 0) {
            const auto estimates=data.estimates();
            QStringList counts;
            for (auto it=estimates.begin();it!=estimates.end();++it) counts<<it.key()+" "+QString::number(it.value().toInt());
            if (source.isEmpty()) {
                const auto count = counts.isEmpty() ? QString("No active agents detected") :
                                   "Estimated active   ·   " + counts.join("   ·   ");
                selection->setText(count);
                if (currentPage == Page::Agents && !cards.isEmpty() && slotId("dashboard",0)==25)
                    cards.constFirst()->setToolTip(Qt::convertFromPlainText(count +
                        "\nFor each provider, use the larger of active sessions plus subagents in the past minute "
                        "or nested AI commands. The Active filter includes two minutes of activity."));
            }
        }
        table->setRowCount(int(groups.size()));
        const bool liveSession = !historic() && group->currentIndex()>=2;
        const bool rollingCache = currentPage == Page::Agents && first < 0 && columns->currentIndex() == 0;
        table->horizontalHeaderItem(14)->setToolTip(rollingCache ?
            "Share of input read from cache in the last 15 minutes" : "Share of input read from cache for this row");
        if (liveSession && first < 0) activityCells->setTrends(groups, data.now);
        else activityCells->setTrends({}, 0);
        const int prices=15+int(detailNames().size()), live=prices+5;
        auto header=table->horizontalHeader();
        for (int j=0;j<table->columnCount();++j) {
            bool show=j<=1;
            const auto detailName=detailNames().value(j-15);
            switch (columns->currentIndex()) {
            case 0: show|=liveSession ? j==live || j==live+3 || j==14 : j==2 || j==3 || j==4 || j==prices; break;
            case 1: show|=j<15 || j==15 || j==16 || j>=live; break;
            case 2: show|=j==6 || detailName.endsWith("-ms") || detailName.endsWith("-tps"); break;
            case 3: show|=j==6 || detailName=="tool-calls" || outcomes().contains(detailName); break;
            case 4: show|=j>=prices && j<live; break;
            default: show=true;
            }
            if (j >= modelColumn) show = liveSession && (columns->currentIndex() == 0 || columns->currentIndex() == 5)
                                              && (j != chartColumn || first < 0);
            table->setColumnHidden(j,!show || (!liveSession && j>=live));
        }
        header->setSectionResizeMode(0,columns->currentIndex()==0 ? QHeaderView::Fixed : QHeaderView::Interactive);
        fitOverview();
        table->horizontalHeaderItem(0)->setTextAlignment(Qt::AlignLeft|Qt::AlignVCenter);
        table->horizontalHeaderItem(0)->setText(!source.isEmpty() && group->currentIndex()==0 ? "Day" : group->currentText());
        table->horizontalHeaderItem(1)->setText(first >= 0 ? "Selected" : historic() ? "Total" : "Today");
        table->verticalHeader()->setDefaultSectionSize(Dashboard::typeSize(liveSession ? (dense?46:58) : (dense?32:40)));
        if (table->isColumnHidden(header->sortIndicatorSection())) table->sortByColumn(1,Qt::DescendingOrder);
        int r = 0;
        for (auto [name,source] : groups.asKeyValueRange()) {
            const auto m = first < 0 ? source : source.slice(first,end);
            if (first>=0 && !m.records) continue;
            const auto activity = liveSession ? data.activity.value(name) : QJsonObject{};
            auto title = new QTableWidgetItem(name);
            title->setData(Qt::UserRole,name);
            if (!historic() && group->currentIndex()>=2) {
                const auto busy = data.busy.contains(name);
                const auto t = busy ? data.busy.value(name) : data.lastSeen.value(name);
                auto state = data.agentState(name);
                if (!state.isEmpty()) state[0] = state.at(0).toUpper();
                auto detail = QString("%1 · %2s · %3 · %4").arg(state).arg(qMax<qint64>(0,data.now-t))
                    .arg(data.sessionModels.value(name,"—"),name);
                if (data.jobs.contains(name)) detail.prepend(QString("%1 jobs · ").arg(data.jobs.value(name).size()));
                if (!data.subagents.value(name).isEmpty()) detail.prepend(QString("%1 subs · ").arg(data.subagents.value(name).size()));
                const auto reasons=reviewLabel(name);
                if (!reasons.isEmpty()) detail.prepend(reasons+" · ");
                const auto label = data.sessionNames.value(name);
                const auto model = data.sessionModels.value(name, "—");
                const auto seconds = (std::max)(qint64(0), data.now - t);
                const auto age = !t ? QString() : seconds >= 3600 ? QString("%1h %2m").arg(seconds / 3600).arg(seconds % 3600 / 60) :
                                 seconds >= 60 ? QString("%1m").arg(seconds / 60) : QString("%1s").arg(seconds);
                const auto caption = label.isEmpty() ? name.section(" · ",0,0) : label;
                QStringList sub;
                if (!age.isEmpty()) sub << (age + (busy ? " busy" : " ago"));
                if (!reasons.isEmpty()) sub << reasons;
                sub << (label.isEmpty() ? name.section(" · ",1) : name);
                if (!label.isEmpty()) detail.prepend(label+" · ");
                title->setText(caption);
                title->setData(ActivityDelegate::State, state);
                title->setData(ActivityDelegate::Subtitle, sub.join("   ·   "));
                title->setData(ActivityDelegate::Attention, !reasons.isEmpty());
                title->setData(Qt::AccessibleTextRole, detail);
                title->setData(Qt::UserRole+1, detail);
                auto *modelItem = new QTableWidgetItem(model);
                modelItem->setToolTip(Qt::convertFromPlainText(model));
                table->setItem(r,modelColumn,modelItem);
                auto *statusItem = new QTableWidgetItem(state);
                statusItem->setData(ActivityDelegate::State,state);
                statusItem->setData(ActivityDelegate::Attention,!reasons.isEmpty());
                statusItem->setToolTip(Qt::convertFromPlainText(detail));
                table->setItem(r,statusColumn,statusItem);
                auto *plotItem = new QTableWidgetItem;
                plotItem->setData(Qt::UserRole,name);
                plotItem->setData(ActivityDelegate::State,state);
                plotItem->setData(ActivityDelegate::Attention,!reasons.isEmpty());
                const auto recent = activity.value("last15mRecords");
                if (recent.isDouble()) plotItem->setData(Qt::DisplayRole,recent.toInteger());
                const auto activityTip = "Fresh input and output per clock minute, including this minute. Sort by responses in the last 15 minutes.";
                plotItem->setData(Qt::AccessibleTextRole,activityTip);
                plotItem->setToolTip(activityTip);
                table->setItem(r,chartColumn,plotItem);
            }
            QStringList hints{liveSession ? title->data(Qt::UserRole+1).toString() : title->text()};
            for (QJsonValue job : data.jobs.value(name))
                hints<<QString("%1 · PID %2 · %3").arg(job["id"].toString()).arg(job["pid"].toInt()).arg(job["tools"].toArray().toVariantList().isEmpty() ? "Shell" : job["tools"].toVariant().toStringList().join(" + "));
            if (liveSession && first < 0) hints << "Bars show fresh input and output per clock minute, including this minute.";
            title->setToolTip(Qt::convertFromPlainText(hints.join("\n")));
            table->setItem(r,0,title);
            int c = 1;
            auto cell = [&](qint64 n, qint64 known = -1) {
                // Build the requested column set. Responsive session fields
                // remain populated so a resize can reveal them immediately.
                if (table->isColumnHidden(c)) { ++c; return; }
                auto item = new QTableWidgetItem;
                item->setTextAlignment(Qt::AlignRight|Qt::AlignVCenter);
                if (known==0 || n<0) item->setText("—");
                else item->setData(Qt::DisplayRole,n);
                if (known>=0) {
                    item->setToolTip(QString("%1 of %2 records report this field").arg(known).arg(m.records));
                    if (known<m.records) {
                        item->setForeground(Dashboard::warning);
                        item->setData(ActivityDelegate::Partial, true);
                    }
                }
                table->setItem(r,c++,item);
            };
            auto cacheCell = [&](bool percentage) {
                if (table->isColumnHidden(c) && !(percentage && liveSession && columns->currentIndex()==0)) {
                    ++c;
                    return;
                }
                auto *item = new QTableWidgetItem;
                item->setTextAlignment(Qt::AlignRight|Qt::AlignVCenter);
                if (percentage) item->setData(ActivityDelegate::Format,ActivityDelegate::Percentage);
                bool partial;
                if (percentage && rollingCache) {
                    const auto rate = activity.value("last15mCachePct");
                    if (rate.isDouble()) item->setData(Qt::DisplayRole,rate.toDouble());
                    else item->setText("—");
                    partial = activity.value("last15mCachePartial").toBool();
                    const auto records = activity.value("last15mRecords").toInteger();
                    item->setToolTip(records ? QString("Cache reads reported in %1 of %2 records in the last 15 minutes")
                        .arg(activity.value("last15mCacheKnown").toInteger()).arg(records) :
                        QString("No cache measurements in the last 15 minutes"));
                } else {
                    const auto evidence = m.cacheEvidence();
                    partial = evidence == 1;
                    if (!evidence || (percentage && m.cacheRate() < 0)) item->setText("—");
                    else if (percentage) item->setData(Qt::DisplayRole,m.cacheRate());
                    else item->setData(Qt::DisplayRole,m.cached);
                    item->setToolTip(m.cacheCoverage());
                }
                if (partial) {
                    item->setForeground(Dashboard::warning);
                    item->setData(ActivityDelegate::Partial,true);
                }
                table->setItem(r,c++,item);
            };
            cell(m.total()); cell(m.fresh); cacheCell(false); cell(m.output); cell(m.fresh+m.output);
            cell(m.records); cell(m.write,m.writesKnown); cell(m.thinking,m.thinkingKnown);
            cell(m.minutes.size());
            if (table->isColumnHidden(c)) ++c;
            else cell(m.peakMinute());
            cell(m.peak); cell(m.longInput);
            cell(m.metric(11)); cacheCell(true);
            for (int k = 0; k < detailNames().size(); ++k) {
                if (table->isColumnHidden(c)) ++c;
                else cell(m.metric(k+12),m.samples.value(detailNames().at(k)));
            }
            for (double dollars : {m.usd(),m.inputUSD,m.cachedUSD,m.writeUSD,m.outputUSD}) {
                if (table->isColumnHidden(c)) { ++c; continue; }
                auto price=new QTableWidgetItem;
                if (m.priced) price->setData(Qt::DisplayRole,qRound64(dollars*1e9)/1e9);
                else price->setText("—");
                price->setTextAlignment(Qt::AlignRight | Qt::AlignVCenter);
                price->setData(ActivityDelegate::Format, ActivityDelegate::Dollars);
                if (m.priced<m.records) {
                    price->setForeground(Dashboard::warning);
                    price->setData(ActivityDelegate::Partial, true);
                }
                price->setToolTip(QString("Standard API equivalent in USD · %1/%2 priced · %3 assumptions · excludes plan fees")
                    .arg(m.priced).arg(m.records).arg(m.assumed) + (m.priced ? "\n$" + QLocale().toString(dollars,'g',9) : QString()));
                table->setItem(r,c++,price);
            }
            if (liveSession) {
                cell(activity.value("last15mUncached").toInteger(-1));
                cell(activity.value("last15mOutput").toInteger(-1));
                cell(activity.value("last15mRecords").toInteger(-1));
                auto delta = new QTableWidgetItem;
                const auto change = activity.value("delta15mUncached");
                if (change.isDouble()) delta->setData(Qt::DisplayRole, change.toInteger());
                else delta->setText("—");
                delta->setTextAlignment(Qt::AlignRight|Qt::AlignVCenter);
                delta->setData(ActivityDelegate::Format, ActivityDelegate::Delta);
                table->setItem(r,c,delta);
            }
            ++r;
        }
        table->setRowCount(r);
        table->setSortingEnabled(true);
        table->setAccessibleName(liveSession ? QString("Sessions, %1 shown").arg(r) : group->currentText());
        if (liveSession) table->horizontalHeaderItem(0)->setText(QString("Sessions  ·  %1").arg(QLocale().toString(r)));
        if (!r && liveSession) {
            const auto scope = view->currentData().toString();
            const auto title = !agentSearch->text().isEmpty() || first >= 0 ? "No matching sessions" :
                               scope == "attention" ? "No review signals" : scope == "waiting" ? "No waiting sessions" :
                               scope == "running" ? "No running sessions" : scope == "today" ? "No sessions recorded today" :
                               "No active sessions";
            emptyTitle->setText(data.collectionError.isEmpty() ? title : "Collection unavailable");
            showAll->setVisible(!data.sessions.isEmpty() || first >= 0 || !agentSearch->text().isEmpty());
            emptyState->setGeometry(table->viewport()->rect());
            emptyState->raise();
        }
        emptyState->setVisible(!r && liveSession);
        if (period->currentIndex() && !historic())
            selection->setText(history.isRunning() ? "Reading history…   ·   Today shown" : "Today shown   ·   Load range to apply dates");
        if (!groups.contains(chosen)) chosen.clear();
        for (int i=0;i<table->rowCount();++i)
            if (table->item(i,0)->data(Qt::UserRole).toString()==chosen) table->selectRow(i);
        selection->setToolTip(selection->text());
        plot();
    }
    void toggleWidget() {
        panel.setVisible(!panel.isVisible());
        syncGlance();
        prefs.setValue("shown",panel.isVisible());
    }
    void closeEvent(QCloseEvent *e) override {
        closeTools();
        if (!testing && tray.isVisible() && QSystemTrayIcon::isSystemTrayAvailable()) {
            e->ignore();
            hide();
        } else {
            e->accept();
            qApp->quit();
        }
    }
public:
    explicit Window(bool test=false)
        : prefs(test || TestProfile::interactive() ? QSettings::IniFormat : QSettings::NativeFormat, QSettings::UserScope,
                QCoreApplication::organizationName(), QCoreApplication::applicationName()), testing(test) {
        if (TestProfile::interactive()) prefs.setFallbacksEnabled(false);
        setMinimumWidth(660);
        setWindowTitle(TestProfile::interactive() ? "AgentMeter  ·  Test profile" : "AgentMeter  ·  Task Manager for AI");
        setWindowIcon(icon());
        auto shell=new QHBoxLayout(this);
        shell->setSpacing(0);
        shell->setContentsMargins(0,0,0,0);
        rail->setObjectName("rail");
        rail->setFixedWidth(240);
        shell->addWidget(rail);
        auto side=new QVBoxLayout(rail);
        side->setContentsMargins(10,14,10,10);
        side->setSpacing(8);
        auto brand=new QHBoxLayout;
        auto logo=new QLabel;
        logo->setPixmap(icon().pixmap(34,34));
        brandName->setObjectName("brand");
        brandName->setText(TestProfile::interactive()
            ? "AgentMeter<br><span style='font-size:12px;color:#ffc65b'>TEST PROFILE</span>" : "AgentMeter");
        brandName->setSizePolicy(QSizePolicy::Ignored,QSizePolicy::Preferred);
        brand->setSpacing(10);
        brand->setContentsMargins(0,0,0,3);
        brand->addSpacing(3);
        brand->addWidget(logo);
        brand->addWidget(brandName,1);
        side->addLayout(brand);
        machineChoice->setObjectName("dashboardMachine");
        for (auto *button : {machineChoice,widgetAction,settingsAction,collapseAction}) button->installEventFilter(this);
        machineChoice->setEnabled(!TestProfile::interactive());
        machineChoice->setMenu(machineMenu);
        machineMenu->setObjectName("dashboardMachineMenu");
        machineMenu->setToolTipsVisible(true);
        showMachineMenu();
        connect(machineMenu,&QMenu::aboutToShow,this,[this] { showMachineMenu(); refreshMachines(); });
        machineChoice->setCursor(Qt::PointingHandCursor);
        details->inspect = [this](const QString &host) { openTools(host); };
        side->addWidget(machineChoice);
        auto *scroll = navigation;
        scroll->setObjectName("navigationScroll");
        scroll->setWidgetResizable(true);
        scroll->setFrameShape(QFrame::NoFrame);
        scroll->setHorizontalScrollBarPolicy(Qt::ScrollBarAlwaysOff);
        auto menu=new QWidget;
        auto nav=new QVBoxLayout(menu);
        nav->setContentsMargins(0,4,0,0);
        nav->setSpacing(3);
        scroll->setWidget(menu);
        side->addWidget(scroll,1);
        auto section=[&](QString label){
            auto caption=new QLabel(label);
            caption->setObjectName("caption");
            caption->setSizePolicy(QSizePolicy::Ignored,QSizePolicy::Fixed);
            nav->addWidget(caption);
            return caption;
        };
        const auto &sections = Dashboard::sections();
        for (int i = 0; i < sections.size(); ++i) {
            const auto label = QString::fromLatin1(sections.at(i).name);
            auto *link = new SidebarButton(SidebarButton::Role::Section);
            link->setIcon(sectionIcon(i));
            link->setText(label);
            link->setObjectName("nav");
            link->setAccessibleName(label);
            link->setCheckable(true);
            link->setIconSize(QSize(20,20));
            link->installEventFilter(this);
            auto *shortcut = new QShortcut(QKeySequence("Ctrl+" + QString::number(i+1)), this);
            link->setToolTip(label + "   " + shortcut->key().toString(QKeySequence::NativeText));
            shortcut->setAutoRepeat(false);
            connect(shortcut,&QShortcut::activated,link,&QPushButton::click);
            links << link;
            nav->addWidget(link);
            connect(link,&QPushButton::clicked,this,[this,i] { openSection(i); });
        }
        nav->addSpacing(11);
        providerCaption = section("PROVIDERS TODAY");
        providerLayout->setSpacing(2);
        nav->addLayout(providerLayout);
        auto *info=new QVBoxLayout(machineInfo);
        info->setContentsMargins(10,3,10,0);
        info->setSpacing(8);
        for (auto *label : {machineInfoTitle,machineInfoSource,reportedUsage}) {
            label->setObjectName(label==machineInfoTitle ? "chartTitle" : "subtle");
            label->setTextFormat(Qt::PlainText);
            label->setWordWrap(true);
            label->setSizePolicy(QSizePolicy::Ignored,QSizePolicy::Preferred);
        }
        info->addWidget(machineInfoTitle);
        info->addWidget(machineInfoSource);
        info->addWidget(machineAccess);
        info->addWidget(reportedUsage);
        info->addWidget(machineUsage);
        for (auto *button : {machineAccess,machineUsage}) {
            button->setCursor(Qt::PointingHandCursor);
            button->setSizePolicy(QSizePolicy::Ignored,QSizePolicy::Fixed);
        }
        connect(machineUsage,&QPushButton::clicked,this,[this] { if (remotePage()) navigate(Page::History); });
        connect(machineAccess,&QPushButton::clicked,this,[this] {
            if (!remotePage() || machineMissing) return;
            const auto host=machine.value("host").toString();
            const auto id=machine.value("machineID");
            navigate(Page::Management);
            details->selectMachine(host,{},id);
        });
        nav->addWidget(machineInfo);
        machineInfo->hide();
        nav->addStretch();
        auto *separator = new QFrame;
        separator->setObjectName("sidebarDivider");
        separator->setFixedHeight(1);
        side->addWidget(separator);
        auto *settings = settingsAction;
        settings->setObjectName("dashboardSettings");
        settings->setEnabled(!TestProfile::interactive());
        auto *widget = widgetAction;
        widget->setObjectName("toggleWidget");
        auto *actions = new QVBoxLayout;
        actions->setSpacing(2);
        settings->setToolTip("Settings   " + QKeySequence("Ctrl+,").toString(QKeySequence::NativeText));
        widget->setToolTip("Show or hide the floating usage widget");
        actions->addWidget(widget);
        actions->addWidget(settings);
        actions->addWidget(collapseAction);
        collapseAction->setObjectName("toggleSidebar");
        collapseAction->setCursor(Qt::PointingHandCursor);
        connect(collapseAction,&QPushButton::clicked,this,[this] {
            prefs.setValue("collapseSidebar", !collapsed);
            arrangeDashboard();
        });
        side->addLayout(actions);
        connect(widget,&QPushButton::clicked,this,[this] {
            if (!TestProfile::interactive() && !localPage() && glanceSettings.scope!="dashboard") {
                auto settings=glanceSettings;
                settings.chooseScope("dashboard");
                applyGlance(settings);
                if (panel.isVisible()) return;
            }
            toggleWidget();
        });
        connect(settings,&QPushButton::clicked,this,&Window::openSettings);
        auto page=new QWidget;
        workspace->setObjectName("dashboardScroll");
        workspace->setWidgetResizable(true);
        workspace->setFrameShape(QFrame::NoFrame);
        workspace->setWidget(page);
        auto *dashboardArea=new QVBoxLayout;
        dashboardArea->setContentsMargins(0,0,0,0);
        dashboardArea->setSpacing(0);
        dashboardArea->addWidget(securityBar);
        dashboardArea->addWidget(workspace,1);
        shell->addLayout(dashboardArea,1);
        auto layout = new QVBoxLayout(page);
        layout->setContentsMargins(20,16,20,14);
        layout->setSpacing(12);
        heading->setObjectName("heading");
        heading->setTextFormat(Qt::PlainText);
        heading->setSizePolicy(QSizePolicy::Preferred, QSizePolicy::Preferred);
        status->setSizePolicy(QSizePolicy::Preferred,QSizePolicy::Preferred);
        status->setTextFormat(Qt::RichText);
        status->setMinimumWidth(100);
        status->setMaximumWidth(295);
        status->setWordWrap(false);
        status->setAlignment(Qt::AlignRight | Qt::AlignVCenter);
        status->setObjectName("status");
        connection->setEnabled(!TestProfile::interactive());
        connection->setToolTip("Connect Claude Code, Codex and Antigravity usage in Settings");
        connect(connection,&QPushButton::clicked,this,&Window::customize);
        connection->hide();
        sectionTabs->activated = [this](Page selected) { navigate(selected); };
        sectionTabs->diagnosticActivated = [this](int view) { openDiagnostics(view); };
        toolbar->setHorizontalSpacing(18);
        toolbar->setVerticalSpacing(8);
        toolbar->addWidget(heading,0,0);
        toolbar->addWidget(sectionTabs,0,1);
        auto *pageActions=new QHBoxLayout;
        pageActions->setSpacing(6);
        accessibilityButton->setObjectName("machineAccessibility");
        accessibilityButton->setToolTip(tr("Adjust display settings on this device") + "   " +
            QKeySequence("Ctrl+Alt+A").toString(QKeySequence::NativeText));
        accessibilityButton->setAccessibleName(tr("Accessibility on this device"));
        accessibilityButton->hide();
        connect(accessibilityButton,&QPushButton::clicked,this,&Window::openAccessibility);
        pageActions->addWidget(accessibilityButton);
        dayHistory->setObjectName("openDayHistory");
        dayHistory->setToolTip(tr("Compare calendar dates and weekday totals across providers."));
        connect(dayHistory,&QPushButton::clicked,this,&Window::openDayHistory);
        pageActions->addWidget(dayHistory);
        timerBadge->setObjectName("dashboardTimers");
        pageActions->addWidget(timerBadge);
        connect(timerBadge,&QPushButton::clicked,this,&Window::openTimers);
        timerBadgeExpiry.setSingleShot(true);
        connect(&timerBadgeExpiry,&QTimer::timeout,this,&Window::showTimerBadge);
        pageActions->addWidget(connection);
        toolbar->addLayout(pageActions,0,2);
        toolbar->addWidget(status,0,3);
        toolbar->setColumnStretch(1,1);
        layout->addLayout(toolbar);
        metrics->setObjectName("metrics");
        strip->setContentsMargins(3,10,3,10);
        strip->setSpacing(6);
        for (int i=0;i<4;++i) {
            auto *label = new SummaryReading(metrics);
            strip->addWidget(label,0,i);
            cards.append(label);
            auto *ai = new SummaryReading(metrics);
            ai->setObjectName("resourceAI");
            ai->hide();
            resourceCards.append(ai);
        }
        layout->addWidget(metrics);
        sources->setObjectName("historyProvider");
        sources->setAccessibleName("Usage provider");
        sources->addItem("All providers", QString());
        sources->setSizeAdjustPolicy(QComboBox::AdjustToMinimumContentsLengthWithIcon);
        sources->setMinimumContentsLength(7);
        sources->setMaximumWidth(260);

        layout->addWidget(insights,1);
        security->setView(Dashboard::DeveloperChecksPanel::Security);
        security->hide();
        layout->addWidget(security,1);
        layout->addWidget(traffic,1);
        layout->addLayout(machineCenter);
        machineWaiting->setTextFormat(Qt::PlainText);
        machineWaiting->setWordWrap(true);
        machineWaiting->setAlignment(Qt::AlignTop);
        machineWaiting->setObjectName("machineLoading");
        machineCenter->addWidget(machineWaiting,1);
        machineWaiting->hide();
        auto *overviewTools=new QHBoxLayout(fleetBar);
        overviewTools->setContentsMargins(0,0,0,0);
        auto *overviewLabel=new QLabel("All machines");
        overviewLabel->setObjectName("chartTitle");
        overviewTools->addWidget(overviewLabel,1);
        auto *reloadFleet=new QPushButton("Refresh");
        newComputer->setObjectName("addFleetComputer");
        connect(newComputer,&QPushButton::clicked,this,[this] {
            if (changingRegistration || setupRunning || TestProfile::interactive()) return;
            advancedFleet->setChecked(true);
            addComputer();
        });
        reloadFleet->setAccessibleName("Refresh cached machine reports");
        connect(reloadFleet,&QPushButton::clicked,this,[this] { refreshMachines(); refreshFleet(); });
        advancedFleet->setObjectName("fleetAdvanced");
        advancedFleet->setCheckable(true);
        connect(advancedFleet,&QPushButton::toggled,this,[this](bool checked) {
            advancedFleet->setText(checked ? "Back to overview" : "Connections and details");
            navigate(Page::Machines);
        });
        overviewTools->addWidget(newComputer);
        overviewTools->addWidget(reloadFleet);
        overviewTools->addWidget(advancedFleet);
        allMachines->open=[this](const QJsonObject &row){ chooseMachine(row); };
        allMachines->openTimers=[this](const QJsonObject &row) {
            if (currentPage!=Page::Machines) return;
            if (row.value("local").toBool()) openTimers();
            else chooseMachine(row,MachineDestination::Timers);
        };
        allMachines->openWaiting=[this](const QJsonObject &row){ chooseMachine(row,MachineDestination::Waiting); };
        allMachines->openSecurity=[this](const QJsonObject &row){ chooseMachine(row,MachineDestination::Security); };
        layout->addWidget(fleetBar);
        layout->addWidget(allMachines,1);
        fleetBar->hide();
        allMachines->hide();
        auto fleetLayout=new QVBoxLayout(fleetPage);
        fleetLayout->setContentsMargins(0,0,0,0);
        auto fleetHead=new QHBoxLayout;
        auto chooseFolder=new QPushButton("Reports folder…");
        fleetHead->addWidget(fleetBanner,1);
        auto *methods = new QHBoxLayout;
        auto *folders = new QHBoxLayout;
        auto *options = new QPushButton("More…");
        options->setAccessibleName("More connection options");
        options->setToolTip("Remote setup, aggregator settings and reporter discovery");
        options->setCheckable(true);
        methods->addWidget(addConnection);
        methods->addWidget(chooseFolder);
        methods->addStretch();
        methods->addWidget(options);
        auto *extra = new QWidget;
        auto *tools = new QVBoxLayout(extra);
        tools->setContentsMargins(0,0,0,0);
        auto *setup = new QHBoxLayout;
        auto *setupButton = new QPushButton("Set up reporter…");
        setup->addWidget(setupButton);
        connect(setupButton,&QPushButton::clicked,this,[this]{remoteSetup();});
        auto *hubButton = new QPushButton("Aggregator…");
        setup->addWidget(hubButton);
        setup->addStretch();
        tools->addLayout(setup);
        tools->addWidget(new DiscoveryPanel(extra));
        extra->hide();
        connect(hubButton,&QPushButton::clicked,this,&Window::configureHub);
        connect(options,&QPushButton::toggled,extra,&QWidget::setVisible);
        folders->addWidget(folderState,1);
        folderState->setTextFormat(Qt::PlainText);
        folderState->setMinimumWidth(0);
        folderState->setSizePolicy(QSizePolicy::Ignored,QSizePolicy::Preferred);
        folders->addWidget(disconnectFolder);
        connect(disconnectFolder,&QPushButton::clicked,this,[this]{prefs.remove("fleetFolder");refreshFleet();});
        fleetLayout->addLayout(methods);
        fleetLayout->addLayout(folders);
        fleetLayout->addWidget(extra);
        fleetBanner->setTextFormat(Qt::PlainText);
        fleetBanner->setWordWrap(true);
        fleetLayout->addLayout(fleetHead);
        auto *manage = new QHBoxLayout(connectionControls);
        manage->setContentsMargins(0,0,0,0);
        for (auto *label : {fleetBanner, connectionState, folderState}) {
            label->setObjectName("subtle");
            label->setSizePolicy(QSizePolicy::Ignored,QSizePolicy::Preferred);
        }
        folderState->hide();
        disconnectFolder->hide();

        connections->setAccessibleName("SSH hosts");
        connect(connections,&QComboBox::currentTextChanged,this,&Window::connectionButtons);
        connect(pausePolling,&QPushButton::clicked,this,[this]{
            const auto host=connections->currentText();
            if (host.isEmpty()) return;
            changeRegistration([host,pause=!pollingPaused(host)]{return Hub::setPaused(host,pause);},
                               "Could not update polling.",host);
        });
        pausePolling->setToolTip("Pause polling here. Running tasks on the other computer continue.");
        retryPolling->setToolTip("Refresh the selected SSH connection");
        connectionButtons();
        connections->setSizeAdjustPolicy(QComboBox::AdjustToMinimumContentsLengthWithIcon);
        manage->addWidget(connections,1); manage->addWidget(retryPolling); manage->addWidget(pausePolling); manage->addWidget(forgetConnection);
        fleetLayout->addWidget(connectionControls);
        auto *reporter = new QHBoxLayout;
        reporter->addWidget(reporterState,1);
        reporter->addWidget(setupConnection);
        setupConnection->setObjectName("setupConnection");
        connect(setupConnection,&QPushButton::clicked,this,[this] {
            const auto target=reporterFor(connections->currentText());
            if (!target.host.isEmpty()) remoteSetup(target);
        });
        fleetLayout->addLayout(reporter);
        connectionState->setWordWrap(true);
        connectionState->setTextFormat(Qt::PlainText);
        fleetLayout->addWidget(connectionState);
        connect(addConnection,&QPushButton::clicked,this,&Window::addComputer);
        connect(retryPolling,&QPushButton::clicked,this,[this]{
            const auto name=connections->currentText();
            if (!name.isEmpty()) pollSelected(name);
            refreshFleet();
        });
        connect(forgetConnection,&QPushButton::clicked,this,[this]{
            const auto name=connections->currentText();
            if (!name.isEmpty() && QMessageBox::question(this,"Disconnect "+name,"Stop polling and remove the cached report?")==QMessageBox::Yes) {
                changeRegistration([name]{return Hub::remove(name);},"Could not remove the connection.");
            }
        });
        connect(&pollTimer,&QTimer::timeout,this,&Window::pollFleet);
        hosts->setHeaderLabels({"Host / Tool","OS / Source","Status / Est.","CPU %","RAM","Writes","Input","Cached","Output","API est. $"});
        hosts->headerItem()->setToolTip(7,"Cache reads · — unavailable · * subtotal with incomplete or unknown coverage");
        hosts->setColumnWidth(0,165);
        hosts->setColumnWidth(1,145);
        hosts->setColumnWidth(2,105);
        hosts->setColumnWidth(3,68);
        hosts->setMinimumHeight(165);
        hosts->setAccessibleName("Machines and connected providers");
        hosts->setAlternatingRowColors(true);
        hosts->setHorizontalScrollMode(QAbstractItemView::ScrollPerPixel);
        hosts->setMouseTracking(true);
        fleetLayout->addWidget(hosts,1);
        auto trendControls=new QHBoxLayout;
        fleetHost->setAccessibleName("History host");
        fleetField->addItems({"AI CPU","AI memory","AI write rate","Runtime CPU"});
        trendControls->addWidget(fleetHost);
        trendControls->addWidget(fleetField);
        trendControls->addStretch();
        fleetLayout->addLayout(trendControls);
        fleetLayout->addWidget(fleetChart);
        costHost->setAccessibleName("Local cost comparisons by machine");
        fleetLayout->addWidget(costHost);
        fleetLayout->addWidget(costTable);
        connect(costHost,&QComboBox::currentIndexChanged,this,[this]{costTable->load(comparisons.value(costHost->currentData().toString()));});
        connect(fleetHost,&QComboBox::currentIndexChanged,this,[this]{drawHistory();});
        connect(fleetField,&QComboBox::currentIndexChanged,this,[this]{drawHistory();});
        drawHistory();
        layout->addWidget(fleetPage,1);
        if (TestProfile::interactive()) {
            fleetBar->setEnabled(false);
            allMachines->setEnabled(false);
            fleetPage->setEnabled(false);
            fleetBanner->setText("Test profile  ·  Discovery and remote access are disabled.");
        }
        fleetPage->hide();
        layout->addWidget(details,1);
        details->hide();
        connect(chooseFolder,&QPushButton::clicked,this,[this] {
            auto path=QFileDialog::getExistingDirectory(this,"Private Fleet reports folder");
            if (!path.isEmpty()) { prefs.setValue("fleetFolder",path); refreshFleet(); }
        });
        connect(&fleetReader,&QFutureWatcher<FleetView>::finished,this,[this]{
            const auto view=fleetReader.result();
            readingFleet=false;
            if (view.folder==prefs.value("fleetFolder").toString()) renderFleet(view);
            if (readAgain) { readAgain=false; refreshFleet(); }
        });
        body->setSpacing(10);
        body->setContentsMargins(0,0,0,0);
        dateControls->setContentsMargins(0,0,0,0);
        auto *dateScope = new QHBoxLayout;
        auto *dates = new QHBoxLayout;
        period->addItems({"Today","7 days","Month","30 days","All time","Custom"});
        period->setAccessibleName("History period");
        from->setAccessibleName("First date");
        through->setAccessibleName("Last date");
        dateScope->addWidget(sources, 2);
        dateScope->addWidget(period);
        dateScope->addWidget(group);
        dateScope->addStretch(1);
        dateControls->addLayout(dateScope);
        dateControls->addLayout(dates);
        for (auto *date : {from,through}) {
            date->setCalendarPopup(true);
            date->setDisplayFormat("yyyy-MM-dd");
            date->setMaximumDate(QDate::currentDate());
            dates->addWidget(date);
        }
        load->setToolTip("Read saved measurements for the selected dates. The live collector keeps importing in the background.");
        dates->addWidget(load);
        dates->addStretch();
        body->addWidget(datesPanel);
        body->addWidget(allowance);
        allowance->onExplain([this]{explainAllowance();});
        allowance->hide();
        auto *graphs = new QVBoxLayout(graphPanel);
        graphs->setContentsMargins(0,0,0,0);
        auto *chartHead = new QHBoxLayout;
        summary->setTextFormat(Qt::PlainText);
        selection->setTextFormat(Qt::PlainText);
        summary->setMinimumWidth(120);
        summary->setSizePolicy(QSizePolicy::Ignored,QSizePolicy::Preferred);
        summary->setWordWrap(true);
        summary->setObjectName("subtle");
        chartHead->addWidget(summary,1);
        metric->addItems({"Total","Fresh input","Cache reads","Output","Excl. reads","Records","Writes","Thinking","Max excl.","Long input","Cache hit %","Avg output"});
        metric->addItems({"5m cache writes","1h cache writes","Web searches","Web fetches","Mean turn (ms)","Mean first token (ms)",
                          "Mean load (ms)","Mean decode (ms)","Mean prefill (ms)","Mean total (ms)"});
        metric->addItems({"Decode tok/s","Prefill tok/s","Mean reported tok/s","Audio input","Audio output","Prediction accepted","Prediction rejected","Tool prompt tokens",
                          "Tool calls","Normal stops","Limit stops","Tool stops","Safety stops","Failed records","Other stops","Mean queue (ms)"});
        metric->addItem("API cost");
        metric->setAccessibleName("Timeline measure");
        metric->setMinimumContentsLength(8);
        metric->setSizeAdjustPolicy(QComboBox::AdjustToMinimumContentsLengthWithIcon);
        metric->setMaximumWidth(210);
        range->addItems({"1h · 1 min","5h · 5 min","Day · 30 min"});
        range->setMaximumWidth(136);
        range->setAccessibleName("Timeline range and interval");
        legend->setObjectName("subtle");
        legend->setWordWrap(true);
        range->setToolTip("Last hour, last 5 hours or today, by clock interval");
        chartHead->addWidget(metric,1);
        graphs->addLayout(chartHead);
        auto left=new QVBoxLayout(usageBox);
        auto right=new QVBoxLayout(cpuBox);
        for (auto box : {usageBox,cpuBox}) {
            box->setObjectName("chartBox");
            charts->addWidget(box,1);
        }
        for (auto title : {trafficHeading,cpuHeading}) {
            title->setObjectName("chartTitle");
            title->setWordWrap(true);
            title->setSizePolicy(QSizePolicy::Ignored,QSizePolicy::Preferred);
        }
        auto *trendTitle = new QHBoxLayout;
        trendTitle->addWidget(trafficHeading, 1);
        trendTitle->addWidget(range);
        left->addLayout(trendTitle);
        left->addWidget(legend);
        left->addWidget(bars);
        right->addWidget(cpuHeading);
        right->addWidget(cpu);
        cpu->setOverview();
        cpuHeading->setMinimumHeight(range->sizeHint().height());
        cpu->setAccessibleName("AI CPU history. Click a sample to inspect performance.");
        cpu->inspect=[this](qint64){ navigate(Page::Performance); };
        graphs->addLayout(charts);
        graphPanel->setSizePolicy(QSizePolicy::Expanding,QSizePolicy::Maximum);
        body->addWidget(graphPanel);
        selection->setSizePolicy(QSizePolicy::Ignored,QSizePolicy::Preferred);
        selection->setMinimumWidth(65);
        group->addItems({"Providers","Models","Sessions","Live agents"});
        group->setAccessibleName("Usage breakdown");
        selection->setObjectName("subtle");
        selection->setWordWrap(true);
        bars->inspect = [this](qint64 lo,qint64 hi){first=lo; end=hi; if (group->currentIndex()!=1) chosen.clear(); fill();};
        columns->addItems({"Overview","Tokens","Timing","Outcomes","Cost","All columns"});
        columns->setAccessibleName("Table columns");
        columns->setMaximumWidth(160);
        if (!testing) columns->setCurrentIndex(qBound(0,prefs.value("columnSet",0).toInt(),5));
        connect(columns,&QComboBox::currentIndexChanged,this,[this](int i){
            if (!testing) prefs.setValue("columnSet",i);
            table->clearContents();
            fill();
        });
        auto *scopeControls = new QHBoxLayout;
        scopeControls->addStretch(0);
        scopeControls->addWidget(selection,1);
        scopeControls->addWidget(columns);
        scopeControls->addWidget(clear);
        auto *searchControls = new QHBoxLayout(triage);
        searchControls->setContentsMargins(0,0,0,0);
        view->setSizeAdjustPolicy(QComboBox::AdjustToMinimumContentsLengthWithIcon);
        view->setMinimumContentsLength(12);
        view->setAccessibleName("Agent filter");
        view->setObjectName("agentView");
        view->addItem("Active","recent");
        view->addItem("Running","running");
        view->addItem("Waiting","waiting");
        view->addItem("Needs attention","attention");
        view->addItem("All sessions today","today");
        view->setItemData(0,"Busy now or active in the last two minutes",Qt::ToolTipRole);
        if (!testing) {
            // Older dashboards saved the row number before Waiting was added.
            static const QStringList legacy = {"recent","running","attention","today"};
            const auto scope = prefs.value("agentScope",legacy.value(prefs.value("agentView",0).toInt())).toString();
            view->setCurrentIndex((std::max)(0,view->findData(scope)));
        }
        agentSearch->setObjectName("agentSearch");
        agentSearch->setAccessibleName("Search sessions");
        agentSearch->setPlaceholderText("Search sessions");
        agentSearch->setMinimumWidth(92);
        agentSearch->setToolTip("Search by provider, model, session, PID, job or child   " +
                                QKeySequence(QKeySequence::Find).toString(QKeySequence::NativeText));
        agentSearch->setClearButtonEnabled(true);
        scopeTabs->setObjectName("agentChoices");
        scopeTabs->setProperty("segmented",true);
        scopeTabs->setAccessibleName("Agent filter");
        scopeTabs->setDrawBase(false);
        scopeTabs->setExpanding(false);
        scopeTabs->setUsesScrollButtons(false);
        scopeTabs->setFocusPolicy(Qt::StrongFocus);
        const QStringList choices = {"Active", "Running", "Waiting", "Review", "All"};
        for (int i = 0; i < choices.size(); ++i) {
            scopeTabs->addTab(choices.at(i));
            scopeTabs->setTabToolTip(i, view->itemData(i,Qt::ToolTipRole).toString().isEmpty() ?
                                     view->itemText(i) : view->itemData(i,Qt::ToolTipRole).toString());
        }
        scopeTabs->setCurrentIndex(view->currentIndex());
        connect(scopeTabs,&QTabBar::currentChanged,view,&QComboBox::setCurrentIndex);
        connect(view,&QComboBox::currentIndexChanged,scopeTabs,&QTabBar::setCurrentIndex);
        agentSearch->addAction(sectionIcon(11), QLineEdit::LeadingPosition);
        searchControls->addWidget(scopeTabs);
        searchControls->addWidget(view);
        searchControls->addWidget(agentSearch,1);
        filters->addWidget(triage,2);
        filters->addLayout(scopeControls);
        body->addLayout(filters);
        evidence->setObjectName("subtle");
        evidence->setTextFormat(Qt::PlainText);
        evidence->setTextInteractionFlags(Qt::TextSelectableByMouse|Qt::TextSelectableByKeyboard);
        evidence->setWordWrap(true);
        detailPane->setFrameShape(QFrame::NoFrame);
        detailPane->setWidgetResizable(true);
        detailPane->setWidget(evidence);
        detailPane->setMaximumHeight(76);
        detailPane->setMinimumHeight(50);
        connect(view,&QComboBox::currentIndexChanged,this,[this](int i){
            if (!testing) prefs.setValue("agentScope", view->itemData(i));
            resetSlice();
        });
        connect(agentSearch,&QLineEdit::textChanged,this,[this]{fill();});
        profile->onComparison([this]{ plot(); });
        body->addWidget(profile);
        auto *emptyLayout = new QVBoxLayout(emptyState);
        emptyTitle->setObjectName("chartTitle");
        emptyState->setObjectName("emptySessions");
        showAll->setObjectName("showAllSessions");
        emptyLayout->addStretch();
        emptyLayout->addWidget(emptyTitle,0,Qt::AlignCenter);
        emptyLayout->addWidget(showAll,0,Qt::AlignCenter);
        emptyLayout->addStretch();
        emptyState->hide();
        connect(showAll,&QPushButton::clicked,this,[this] {
            const QSignalBlocker quiet(agentSearch);
            agentSearch->clear();
            chosen.clear();
            if (group->currentIndex() != 3) group->setCurrentIndex(3);
            if (view->currentData() == "today") resetSlice();
            else view->setCurrentIndex(view->findData("today"));
        });
        table->setObjectName("usageRows");
        table->setItemDelegate(activityCells);
        table->setMinimumHeight(165);
        table->viewport()->installEventFilter(this);
        body->addWidget(table,1);
        body->addWidget(detailPane);
        table->verticalHeader()->hide();
        table->verticalHeader()->setDefaultSectionSize(37);
        table->setEditTriggers(QAbstractItemView::NoEditTriggers);
        table->setSelectionMode(QAbstractItemView::SingleSelection);
        table->setSelectionBehavior(QAbstractItemView::SelectRows);
        table->setShowGrid(false);
        table->setAlternatingRowColors(true);
        table->setColumnCount(chartColumn+1);
        table->setHorizontalHeaderLabels(QStringList{"Source","Total","Fresh input","Cache reads","Output","Excl. reads",
            "Records","Writes","Thinking","Active min","Peak / min","Max excl.","Long input","Avg output","Cache hit %"}+detailNames()+QStringList{"API est. $","Input $","Read $","Write $","Output $","15m excl.","15m output","15m records","Change","Model","Status","Activity"});
        table->setColumnWidth(0,205);
        table->setHorizontalScrollMode(QAbstractItemView::ScrollPerPixel);
        table->setTabKeyNavigation(false);
        table->setVerticalScrollMode(QAbstractItemView::ScrollPerPixel);
        table->setMouseTracking(true);
        table->setWordWrap(false);
        table->horizontalHeader()->setDefaultSectionSize(Dashboard::typeSize(123));
        table->horizontalHeader()->setDefaultAlignment(Qt::AlignCenter);
        table->horizontalHeaderItem(chartColumn)->setToolTip("Fresh input and output over 15 clock minutes, scaled per session");
        table->horizontalHeaderItem(recentColumn)->setToolTip("Fresh input and output during the last 15 minutes");
        table->horizontalHeaderItem(recentColumn+3)->setToolTip("Change from the previous 15 minutes, excluding cache reads");
        table->horizontalHeader()->setSectionsMovable(true);
        auto *head = table->horizontalHeader();
        // Keep the logical indices for stored table layouts and numerical
        // sorting. New overview fields follow the session name when visible.
        int position = 1;
        for (int logical : {modelColumn,statusColumn,chartColumn,recentColumn,recentColumn+3,
                            recentColumn+1,recentColumn+2,14,1,recentColumn-5})
            head->moveSection(head->visualIndex(logical),position++);
        for (int logical : {recentColumn, recentColumn + 3, 14, 1})
            table->setColumnWidth(logical,Dashboard::typeSize(110));
        table->setColumnWidth(modelColumn,Dashboard::typeSize(170));
        table->setColumnWidth(statusColumn,Dashboard::typeSize(96));
        table->setColumnWidth(chartColumn,Dashboard::typeSize(108));
        table->setColumnWidth(14,Dashboard::typeSize(104));
        table->setColumnWidth(1,Dashboard::typeSize(102));
        table->setColumnWidth(recentColumn+3,Dashboard::typeSize(98));
        table->sortByColumn(recentColumn,Qt::DescendingOrder);
        auto note=footnote;
        note->setWordWrap(true);
        note->setObjectName("subtle");
        body->addWidget(note);
        connect(table,&QTableWidget::itemSelectionChanged,this,[this]{
            int i = table->currentRow();
            if (i >= 0 && table->item(i,0)) chosen = table->item(i,0)->data(Qt::UserRole).toString();
            plot();
        });
        connect(clear,&QPushButton::clicked,this,[this]{
            const QSignalBlocker quietSearch(agentSearch), quietTable(table);
            table->clearSelection();
            chosen.clear();
            agentSearch->clear();
            resetSlice();
        });
        connect(group,&QComboBox::currentIndexChanged,this,[this]{
            chosen.clear();
            table->clearSelection();
            table->setColumnWidth(0,group->currentIndex()>=2 ? 365 : 215);
            fill();
        });
        connect(range,&QComboBox::currentIndexChanged,this,[this]{ resetSlice(); });
        connect(metric,&QComboBox::currentIndexChanged,this,[this]{ plot(); });
        insights->openPerformance=[this] {
            if (localPage() && currentPage==Page::Local) navigate(Page::Performance);
        };
        insights->hostTrend=[this](int index,const QList<QPair<qint64,double>> &series) {
            if (localPage() && currentPage==Page::Performance && index>=0 && index<cards.size())
                cards.at(index)->setTrend(series);
        };
        insights->resourceSelection=[this](const QJsonObject &panel) {
            if (!localPage() || (currentPage!=Page::Performance && currentPage!=Page::IO)) return;
            const auto metrics=panel.value("metrics").toArray();
            int count=0;
            for (const auto &scope : {QStringLiteral("host"),QStringLiteral("ai")}) {
                for (const auto &item : metrics) {
                    const auto row=item.toObject();
                    if (row.value("scope")!=scope || count>=8) continue;
                    setReading(count++,row.value("title").toString(),row.value("value").toString("—"),
                               row.value("note").toString(),scope=="ai",metrics.size()!=8);
                }
            }
            const auto all=cards+resourceCards;
            for (int i=count;i<all.size();++i) all.at(i)->hide();
            arrangeReadings();
        };
        insights->checks->openTarget=[this](const QString &target) { if (localPage()) inspectFinding(target); };
        insights->checks->capture=[this] { if (localPage() && !testing && !TestProfile::interactive()) scan(); };
        insights->checks->actions.enabled=!TestProfile::interactive();
        if (testing) insights->checks->actions.query=DeveloperChecksPanels::windowQuery({});
        security->actions.enabled=insights->checks->actions.enabled;
        security->actions.query=insights->checks->actions.query;
        security->capture=insights->checks->capture;
        insights->openProvider = [this](const QString &name) {
            if (sources->findData(name) > 0) navigate(Page::History, name);
        };
        insights->compareAll = [this]{
            navigate(Page::History);
            metric->setCurrentIndex(0);
        };
        connect(sources,&QComboBox::currentIndexChanged,this,[this](int index) {
            if (index >= 0) navigate(Page::History, sources->itemData(index).toString());
        });
        const auto drillProvider = [this](int row, int) {
            if (currentPage != Page::History || !source.isEmpty() || group->currentIndex()!=0 || !table->item(row,0)) return;
            insights->openProvider(table->item(row,0)->data(Qt::UserRole).toString());
        };
        connect(table, &QTableWidget::cellClicked, this, drillProvider);
        connect(table, &QTableWidget::cellActivated, this, drillProvider);
        connect(period,&QComboBox::currentIndexChanged,this,[this](int index){
            ++rangeRevision;
            const auto today = QDate::currentDate();
            const auto start = index==1 ? today.addDays(-6) : index==2 ? QDate(today.year(),today.month(),1) :
                index==3 ? today.addDays(-29) : index==4 ? QDate(1970,1,1) : today;
            for (auto *date : {from,through}) {
                date->setMaximumDate(today);
                date->setVisible(index>0);
                date->setEnabled(index==5);
            }
            from->setDate(start);
            through->setDate(today);
            load->setVisible(index>0);
            range->setVisible(!index);
            past = {};
            if (index>0 && group->currentIndex()==3) {
                group->setCurrentIndex(0);
            }
            if (index>0) {
                group->removeItem(3);
                selection->setText("Choose Load range to read indexed history");
            } else if (group->count()==3) group->addItem("Live agents");
            resetSlice();
        });
        for (auto *date : {from,through}) connect(date,&QDateEdit::dateChanged,this,[this]{
            ++rangeRevision;
            past = {};
            resetSlice();
        });
        connect(load,&QPushButton::clicked,this,[this]{
            if (history.isRunning() || through->date()<from->date()) {
                selection->setText("Check dates or wait for the current scan.");
                return;
            }
            chosen.clear();
            const auto start = from->date(), stop = through->date();
            requestedRange = rangeRevision;
            auto path = prefs.value("local").toString();
            load->setEnabled(false);
            load->setText("Reading…");
            period->setEnabled(false);
            from->setEnabled(false);
            through->setEnabled(false);
            history.setFuture(QtConcurrent::run([start,stop,path]{
                return Reader::history(TestProfile::home(),path,start,stop);
            }));
        });
        connect(&history,&QFutureWatcher<Snapshot>::finished,this,[this]{
            if (period->currentIndex() && requestedRange == rangeRevision) past = history.result();
            updateSources();
            load->setText("Load range");
            load->setEnabled(true);
            period->setEnabled(true);
            from->setEnabled(period->currentIndex()==5);
            through->setEnabled(period->currentIndex()==5);
            resetSlice();
        });
        quotaExpiry.setSingleShot(true);
        quotaExpiry.setTimerType(Qt::PreciseTimer);
        connect(&quotaExpiry,&QTimer::timeout,this,[this] {
            // Expiry is a presentation update. It never starts a provider check.
            data.quotas = Limits::fresh(data.quotas,QDateTime::currentSecsSinceEpoch());
            updateSources();
            showAllowance();
            if (localPage() && currentPage==Page::Quotas) insights->reading(data);
            if (localPage() && currentPage==Page::Costs) details->allowancesChanged();
            scheduleQuotaExpiry();
        });
        connect(&planWatcher,&QFutureWatcher<QJsonObject>::finished,this,[this]{
            const auto result = planWatcher.result();
            const auto activeCheck = planSchedule.finished();
            if (!activeCheck.isEmpty()) {
                const auto issue = result.value("warning").toString(result.value("error").toString());
                if (issue.isEmpty()) planWarnings.remove(activeCheck);
                else planWarnings.insert(activeCheck,issue);
                cliLimits = Limits::merge(cliLimits,result.value("windows").toObject(),QDateTime::currentSecsSinceEpoch());
            }
            display(data);
        });
        installShortcuts();
        from->hide(); through->hide(); load->hide();
        navigate(Page::Agents);
        resize(1260,810);
        panel.setWindowTitle(TestProfile::interactive() ? "AgentMeter  ·  Test profile widget" : "AgentMeter  ·  Today");
        panel.setWindowIcon(icon());
        panel.setWindowFlag(Qt::WindowStaysOnTopHint,prefs.value("top",true).toBool());
        panel.setMinimumWidth(250);
        tiles->addWidget(readout);
        readout->setHidden(TestProfile::interactive());
        tiles->addWidget(panelState);
        tiles->addLayout(metricGrid);
        panelCosts->setTextFormat(Qt::RichText);
        panelCosts->hide();
        tiles->addWidget(panelCosts);
        tiles->setSizeConstraint(QLayout::SetFixedSize);
        popup.addAction(TestProfile::interactive() ? "Open AgentMeter test profile" : "Open AgentMeter",this,&Window::reveal);
        if (!TestProfile::interactive()) popup.addAction(securityBar->trayAction);
        popup.addSeparator();
        for (int i=0;i<4;++i) {
            auto label = new QLabel;
            label->setMinimumWidth(238);
            label->setObjectName("tile");

            widgets.append(label);
            auto line = popup.addAction("…");
            line->setEnabled(false);
            lines.append(line);
        }
        auto open = new QPushButton("Open dashboard");
        connect(open,&QPushButton::clicked,this,&Window::reveal);
        auto *controls=new QHBoxLayout;
        controls->addWidget(open,1);
        if (!TestProfile::interactive()) {
            auto *options=new QPushButton(tr("Options"));
            options->setAccessibleName(tr("Widget and tray options"));
            options->setMenu(&glanceMenu);
            controls->addWidget(options);
        }
        tiles->addLayout(controls);
        appearance();
        setupGlance();
        popup.addSeparator();
        if (!TestProfile::interactive()) popup.addMenu(&glanceMenu);
        popup.addAction("Show / hide widget",this,&Window::toggleWidget);
        if (!TestProfile::interactive()) popup.addAction("Customize…",this,&Window::customize);
        popup.addAction(TestProfile::interactive() ? "Quit test profile" : "Quit",qApp,&QApplication::quit);
        connect(&tray,&QSystemTrayIcon::activated,this,[this](auto reason){
            if (reason==QSystemTrayIcon::Trigger || reason==QSystemTrayIcon::DoubleClick) reveal();
        });
        if (testing) return;
        if (!serve(server,data,meterSocket(),[this]{reveal();})) status->setToolTip("Another dashboard owns the CLI connection or local IPC is unavailable.");
        if (!TestProfile::interactive()) {
            pollTimer.start(60000);
            pollFleet();
        } else {
            tray.setToolTip("AgentMeter  ·  Test profile");
        }
        tray.setContextMenu(&popup);
        tray.show();
        if (!testing && !TestProfile::active()) {
            securityBar->reveal=[this]{reveal();};
            securityNotices.announce=[this](bool sound) {
                if (testing || TestProfile::active() || !tray.isVisible() || !Dashboard::Watchdogs::canNotify()) return false;
                tray.showMessage(tr("AgentMeter · Security"),tr("A security notice needs your attention. Open AgentMeter to review."),
                                 QSystemTrayIcon::Warning);
                if (sound) QApplication::beep();
                return true;
            };
            securityNotices.changed=[this] {
                securityBar->display();
                security->syncNotices();
                if (machineChecks) machineChecks->syncNotices();
            };
            securityNotices.start(prefs);
            security->monitor(&securityNotices);
        }
        connect(qApp,&QCoreApplication::aboutToQuit,this,[this]{
            securityBar->closeReview();
            securityNotices.stop();
            glanceReady=false;
            glanceReader.stop();
            mirrors.clear();
            planSchedule.stop();
            prefs.setValue("geometry",saveGeometry());
            prefs.setValue("widgetGeometry",panel.saveGeometry());
            prefs.setValue("shown",panel.isVisible());
            prefs.setValue("columns",table->horizontalHeader()->saveState());
            watcher.waitForFinished();
        });
        restoreGeometry(prefs.value("geometry").toByteArray());
        if (screen() && !isMaximized()) resize(size().boundedTo(screen()->availableGeometry().size()-QSize(24,50)));
        panel.restoreGeometry(prefs.value("widgetGeometry").toByteArray());
        table->horizontalHeader()->restoreState(prefs.value("columns").toByteArray());
        if (prefs.value("shown",false).toBool()) panel.show();
        syncGlance();
        timer.setSingleShot(true);
        connect(&timer,&QTimer::timeout,this,&Window::scan);
        connect(&watcher,&QFutureWatcher<Snapshot>::finished,this,[this]{
            auto sample=watcher.result();
            const auto alert=Dashboard::Watchdogs::notification(sample.timerEvents);
            sample.timerEvents={};
            display(sample,true);
            schedule();
            if (!alert.isEmpty() && !TestProfile::interactive() && prefs.value("notifyTimers",false).toBool() &&
                tray.isVisible() && Dashboard::Watchdogs::canNotify())
                tray.showMessage(tr("AgentMeter · Timers"),presenting ? tr("Open AgentMeter to review timers.") : alert,QSystemTrayIcon::Information);
        });
        status->setText(TestProfile::interactive() ? "Reading test profile…" : "Reading local logs…");
        scan();
    }
    void display(const Snapshot &snapshot,bool passive=false) {
        const bool stable=data.partial==snapshot.partial && data.collectionError==snapshot.collectionError;
        const bool redraw=cadence.display(snapshot.now,passive && stable && localPage());
        const auto previousQuotas=data.quotas;
        data = snapshot;
        data.timerEvents={};
        showTimerBadge();
        if (timerWindow) timerWindow->reading(data.timers);
        const auto windows = Limits::merge(data.quotas,cliLimits,QDateTime::currentSecsSinceEpoch());
        if (data.quotas != windows) {
            data.quotas = windows;
            data.preparedFindings = QJsonValue::Undefined;
        }
        scheduleQuotaExpiry();
        if (localPage() && currentPage==Page::Costs && QuotaPace::updated(previousQuotas,data.quotas))
            details->allowancesChanged();
        if (!data.preparedFindings.isArray()) data.preparedFindings = data.diagnostics();
        checkLimits();
        insights->reading(data,redraw);
        if (data.now && (recentCPU.isEmpty() || recentCPU.last().first<data.now)) {
            recentCPU.append({data.now,data.impact.value("cpuPct").toDouble(-1)});
            if (recentCPU.size()>60) recentCPU.removeFirst();
        }
        const auto now=QDateTime::currentSecsSinceEpoch();
        if (!testing && !server.isListening() && data.now && !data.partial &&
            (data.now-lastSummary>=30 || data.now<lastSummary)) {
            lastSummary = data.now;
            if (!saveSummary(data)) status->setToolTip("Local CLI snapshot unavailable. Use --scan.");
        }
        if (!redraw) return;
        if (!recentCPU.isEmpty()) {
            cpu->set(recentCPU,"%","AI processes");
            double high = -1;
            for (const auto &point : std::as_const(recentCPU)) high = (std::max)(high,point.second);
            cpuHeading->setText(high < 0 ? QString("AI CPU") : "AI CPU   ·   Peak " +
                                QLocale().toString(high,'f',1)+"%");
        }
        refreshFleet();
        if (!localPage() && (now<lastInventory || now-lastInventory>=30)) refreshMachines();
        if (currentPage==Page::Machines) machineOverview();
        updateSources();
        const auto reason = data.coverageMessage();
        const auto state = !data.now ? QString("Starting…") : !data.collectionError.isEmpty() ? QString("Unavailable") :
                           !reason.isEmpty() ? reason : QDateTime::fromSecsSinceEpoch(data.now).toString("hh:mm:ss");
        const auto description = TestProfile::interactive()
            ? (data.files==1 ? QString("Test profile · 1 file") : QString("Test profile · %1 files").arg(data.files))
            : data.files==1 ? QString("1 local file")
            : data.files ? QString("%1 local files").arg(data.files) : QString("No logs today · see Settings");
        status->setToolTip(!reason.isEmpty() ? reason : !server.isListening() && !testing
                           ? QString("Live dashboard IPC is unavailable. Reading cached counts.") : QString());
        const bool live = data.now && reason.isEmpty() && data.collectionError.isEmpty();
        const auto descriptionText = state + "   ·   " + description;
        const auto statusColor = live ? accentColor : Dashboard::warning.name();
        const auto message = live ? (Dashboard::accessibility.quietLiveUpdates ? tr("As of") : tr("Live"))
                                  : status->fontMetrics().elidedText(state,Qt::ElideRight,210);
        const auto time = live ? QLocale().toString(QDateTime::fromSecsSinceEpoch(data.now).time(), QLocale::ShortFormat) : QString();
        status->setText("<span style='color:" + statusColor + "'>●  " + message.toHtmlEscaped() +
                        "</span>  " + time.toHtmlEscaped());
        status->setAccessibleName("Collection status. " + descriptionText);
        if (status->toolTip().isEmpty()) status->setToolTip(Qt::convertFromPlainText(descriptionText));
        if (TestProfile::interactive()) setProperty("profileReady",data.now && data.collectionError.isEmpty());
        int flags=0;
        for (QJsonValue note:data.diagnostics()) if (note["severity"]=="warning") ++flags;
        warningCount = flags;
        diagnosticsBadge();
        localState=state;
        syncGlance();
        const auto impact = data.impact;
        updateCards();
        if (glanceSettings.legacy() && !presenting) noteCoverage(impact);
        fill();
    }
    void updateCards() {
        if (!localPage()) return;
        const bool quotas = currentPage == Page::Quotas;
        if (currentPage != Page::Agents && !quotas) return;
        for (int i = 0; i < cards.size(); ++i) {
            static const QStringList notes{"Including cache reads","Fresh input and output","Share of input","15 complete minutes",
                "Share of CPU capacity","AI processes","AI processes","AI processes"};
            static constexpr int quotaFields[] = {0,31,3,26};
            const int k = quotas ? quotaFields[i] : slotId("dashboard",i);
            if (k < 0) { cards.at(i)->hide(); continue; }
            auto note=notes.value(k,k>=16 && k<=19 ? "Remaining" : "Current sample");
            if (k==25) {
                const auto jobs = reading(27,data);
                const auto children = reading(28,data);
                note = reading(20,data)+" busy · "+jobs+(jobs=="1" ? " job · " : " jobs · ")+
                       children+(children=="1" ? " subagent" : " subagents");
            }
            if (k==0) note=reading(1,data)+" excluding reads";
            if (k==4 && data.impact.value("cpuPct").isDouble()) {
                const int cores=sampledCores(data.impact);
                const auto share=data.impact.value("cpuPctRaw").toDouble(data.impact.value("cpuPct").toDouble());
                note=QString("%1 of %2 cores").arg(share*cores/100,0,'f',2).arg(cores);
            }
            if (k==5) note=reading(8,data)+(reading(8,data)=="1" ? " linked process" : " linked processes");
            if (k==31) note="60 complete minutes";
            if (k==26) note=QString("%1 / %2 priced").arg(data.all.priced).arg(data.all.records);
            if (k==12 || k==13) note="Reported records only";
            if (k==6 || k==7) {
                const int sampled = data.impact.value(k==6 ? "readSamples" : "writeSamples").toInt();
                note = QString("%1 / %2 measured").arg(sampled).arg(reading(8,data));
            }
            setReading(i, fields.at(k), reading(k,data), note);
        }
        arrangeReadings();
    }
    void noteCoverage(const QJsonObject &v) {
        const auto info = QString("Linked processes: %1. Measured CPU %2, memory %3, reads %4, writes %5.")
            .arg(v["linkedProcesses"].toInt()).arg(v["cpuSamples"].toInt()).arg(v["memorySamples"].toInt())
            .arg(v["readSamples"].toInt()).arg(v["writeSamples"].toInt());
        for (int i=0;i<4;++i) {
            const auto k = slotId("widget",i);
            const auto tip = k==3 ? "Previous 15 complete clock minutes" : k>=4 && k<=8 ? info : "";
            widgets[i]->setToolTip(tip);

        }
    }
    bool failure(int line) {
        auto path=qEnvironmentVariable("AGENTMETER_TEST_VIEW");
        if (!path.isEmpty()) {
            QFile report(path+"-failure.txt");
            if (report.open(QIODevice::WriteOnly)) report.write("Dashboard assertion failed at main.cpp line "+QByteArray::number(line));
        }
        return false;
    }
    bool exerciseMachines(const Snapshot &snapshot,const Snapshot &resource);
    bool exercise(const Snapshot &s, QWidget &wideSurface, qint64 eventMinute) {
        if (s.all.minutes.isEmpty() || s.all.minutes.lastKey()!=eventMinute) return failure(__LINE__);
        if (!qEnvironmentVariableIsEmpty("AGENTMETER_TEST_VIEW")) recentCPU = ActivityPreview::cpu(s.now);
        // The desktop fixture runs busy non-AI workloads alongside a complete
        // survey with no linked AI processes. Keep the source counters null.
        Snapshot resource=s;
        for (int i=23;i>=0;--i) {
            resource.now=s.now-i*5;
            resource.impact={{"systemCPUPercent",27.1+(i*7)%19},{"physicalBytes",qint64(16000000000)},
                {"availableBytes",qint64(6720000000)+(i%7)*31000000},
                {"diskReadBps",24000000+(i%4)*4500000},{"diskWriteBps",9000000+(i%5)*1250000},
                {"sampleSeconds",5},{"linkedProcesses",0},{"visibleProcesses",23},{"cpuSamples",0},
                {"processScopeComplete",true},{"noAIDetected",true},{"processes",QJsonArray{}}};
            resource.impact["power"]=QJsonObject{{"systemW",41+(i*7)%13},{"source","modeled"},
                {"localW",0},{"clientW",0},{"localChildW",0},{"clientChildW",0},
                {"serviceOnly",false},{"gpuActive",false},{"gpuLinked",false},{"partial",false},{"coverage",1.0}};
            insights->reading(resource);
        }
        display(s);
        if (panelCosts->isHidden() || !panelCosts->text().contains("Month") ||
            !panelCosts->text().contains("Opus")) return failure(__LINE__);
        show();
        if (currentPage != Page::Agents || group->currentIndex()!=3) return failure(__LINE__);
        if (dayHistory->isHidden() || timerBadge->isHidden()) return failure(__LINE__);
        Snapshot due=s;
        due.timers={{"active",0},{"expired",2},{"asOf",QDateTime::currentSecsSinceEpoch()}};
        due.timerEvents={QJsonObject{{"state","expired"},{"alert",true},{"id",QString(32,'a')}}};
        display(due);
        if (!timerBadge->text().contains("2 expired") || !data.timerEvents.isEmpty()) return failure(__LINE__);
        display(s);
        const auto render=qEnvironmentVariable("AGENTMETER_TEST_VIEW");
        if (!render.isEmpty()) {
            qApp->processEvents(); grab().save(render+"-screen.png");
            resize(1024,650); qApp->processEvents(); grab().save(render+"-compact.png");
            resize(690,540); qApp->processEvents(); grab().save(render+"-narrow.png");
            if (tileColumns!=2 || table->columnWidth(0)<215 || rail->width()>200) return failure(__LINE__);
            if (scopeTabs->count()!=5 || view->count()!=5 ||
                scopeTabs->isHidden()==view->isHidden() || !collapsed || rail->width()>100)
                return failure(__LINE__);
            view->setCurrentIndex(view->findData("waiting"));
            if (scopeTabs->currentIndex()!=view->currentIndex() || table->rowCount()!=s.agents("waiting").size())
                return failure(__LINE__);
            view->setCurrentIndex(0);
            resize(490,600); qApp->processEvents();
            if (render.size()) {
                QFile sizes(render+"-dimensions.txt");
                if (sizes.open(QIODevice::WriteOnly)) {
                    QTextStream log(&sizes);
                    log << width() << " card " << cards.first()->width() << " horizontal " << workspace->horizontalScrollBar()->maximum();
                }
            }
            if (width()<660 || cards.first()->width()<174 || workspace->horizontalScrollBar()->maximum()>0) return failure(__LINE__);
            resize(1260,810);
        }
        if (providers.isEmpty() || icon().pixmap(32,32).isNull() || !cards.first()->text().contains("Est. active agents")) return failure(__LINE__);
        resize(1360,850);
        qApp->processEvents();
        // Windows can clamp a top-level window to a small remote desktop
        // (e.g. 1024 physical pixels at 150%). First exercise that real
        // layout, then check the wide layout at its exact logical size using
        // a child surface. Keep the same native style, display scale and DPI.
        if (!render.isEmpty() || width()!=1360 || height()!=850) {
            if (scopeTabs->isHidden()==view->isHidden() ||
                (width()<Dashboard::typeSize(960) && (!collapsed || rail->width()>100)))
                return failure(__LINE__);
            wideSurface.setAttribute(Qt::WA_DontShowOnScreen);
            wideSurface.resize(1360,850);
            setParent(&wideSurface,Qt::Widget);
            setGeometry(0,0,1360,850);
            wideSurface.show();
            show();
            qApp->processEvents();
        }
        if (size()!=QSize(1360,850) || workspace->horizontalScrollBar()->maximum())
            return failure(__LINE__);
        if (scopeTabs->count()!=5 || scopeTabs->isHidden() || !view->isHidden()) return failure(__LINE__);
        if (!render.isEmpty() && !grab().save(render+"-agents.png")) return failure(__LINE__);
        collapseAction->click();
        if (!collapsed || rail->width()>100 || links.first()->accessibleName()!="Activity") return failure(__LINE__);
        collapseAction->click();
        if (collapsed || rail->width()<150) return failure(__LINE__);
        scopeTabs->setCurrentIndex(view->findData("waiting"));
        if (view->currentData()!="waiting" || table->rowCount()!=s.agents("waiting").size()) return failure(__LINE__);
        agentSearch->setText("unmatched-zzzz");
        if (emptyState->isHidden() || showAll->isHidden()) return failure(__LINE__);
        showAll->click();
        if (!agentSearch->text().isEmpty() || view->currentData()!="today" ||
            scopeTabs->currentIndex()!=view->currentIndex() || !emptyState->isHidden()) return failure(__LINE__);
        scopeTabs->setCurrentIndex(0);
        resize(1260,810);
        const auto shortcuts=findChildren<QShortcut*>();
        for (int page : {1,0,4,7,0}) {
            const auto key=QKeySequence("Ctrl+"+QString::number(page+1));
            for (auto shortcut : shortcuts) if (shortcut->key()==key)
                QMetaObject::invokeMethod(shortcut,"activated",Qt::DirectConnection);
            if (currentPage != Dashboard::sections().at(page).tabs.first().page) return failure(__LINE__);
        }
        for (auto button : providers) if (button->accessibleName().isEmpty()) return failure(__LINE__);
        providers.first()->click();
        if (source!=providers.first()->text() || currentPage!=Page::History) return failure(__LINE__);
        links.first()->click();
        if (!source.isEmpty() || currentPage!=Page::Agents) return failure(__LINE__);
        for (int i=0;i<columns->count();++i) {
            columns->setCurrentIndex(i);
            if (table->isColumnHidden(0) || table->isColumnHidden(1)) return failure(__LINE__);
            if (i==2 || i==3) {
                for (const auto &key : detailNames()) {
                    const bool timing=key.endsWith("-ms") || key.endsWith("-tps");
                    const bool outcome=key=="tool-calls" || outcomes().contains(key);
                    if (table->isColumnHidden(15+int(detailNames().indexOf(key))) == (i==2 ? timing : outcome))
                        return failure(__LINE__);
                }
            }
        }
        columns->setCurrentIndex(0);
        for (const Page selected : {Page::Agents, Page::Performance, Page::IO, Page::Local, Page::Diagnostics, Page::Security,
                                    Page::Quotas, Page::Machines, Page::History}) {
            navigate(selected);
            qApp->processEvents();
            const auto section = Dashboard::sectionOf(selected);
            if (insights->checks->isVisible()!=(selected==Page::Diagnostics)) return failure(__LINE__);
            if (security->isVisible()!=(selected==Page::Security)) return failure(__LINE__);
            if (selected==Page::Security) {
                const QDeadlineTimer ready(5000);
                while (security->actions.busy && !ready.hasExpired()) QCoreApplication::processEvents(QEventLoop::AllEvents,10);
                if (security->actions.busy || !security->actions.privacy || !security->actions.readable() ||
                    !security->findChild<QWidget *>("privacyReport") || workspace->horizontalScrollBar()->maximum()>0 ||
                    !sectionTabs->isHidden()) return failure(__LINE__);
            }
            if (selected==Page::Diagnostics) {
                auto *picker=sectionTabs->findChild<QComboBox *>("dashboardChooser");
                if (!picker || picker->count()!=4 || picker->currentIndex()!=0 || picker->itemText(1)!="Update Center")
                    return failure(__LINE__);
                const QDeadlineTimer ready(5000);
                while (insights->checks->actions.busy && !ready.hasExpired())
                    QCoreApplication::processEvents(QEventLoop::AllEvents,10);
                if (insights->checks->actions.busy || !insights->checks->actions.readable()) return failure(__LINE__);
                for (int viewID : {1,2,0}) {
                    picker->setCurrentIndex(viewID);
                    qApp->processEvents();
                    qApp->processEvents();
                    if (currentPage!=Page::Diagnostics || diagnosticView!=viewID || !insights->checks->isVisible() ||
                        workspace->horizontalScrollBar()->maximum()>0) return failure(__LINE__);
                    if (!render.isEmpty() && !grab().save(render+"-diagnostic-page-"+QString::number(viewID)+".png"))
                        return failure(__LINE__);
                }
            }
            if (heading->text()!=Dashboard::sections().at(section).name || !links.at(section)->isChecked()) return failure(__LINE__);
            if (selected==Page::Performance || selected==Page::IO) {
                if (metrics->isHidden() || cards[0]->value()=="—" || cards[1]->value()=="—" ||
                    resourceCards[0]->isHidden() || !resourceCards[0]->value().startsWith("0") ||
                    insights->findChildren<QWidget *>("localHostPlot").size()!=4) return failure(__LINE__);
            } else if (!resourceCards.first()->isHidden()) return failure(__LINE__);
            if (selected==Page::Machines) {
                if (dayHistory->isHidden()) return failure(__LINE__);
                if (allMachines->isHidden() || !fleetPage->isHidden() || !metrics->isHidden()) return failure(__LINE__);
                advancedFleet->click();
                fleetReader.waitForFinished();
                qApp->processEvents();
                if (!cards[0]->text().contains("No live remotes") || !metrics->isHidden()) return failure(__LINE__);
                if (costHost->count()!=2 || hosts->topLevelItemCount()!=1) return failure(__LINE__);
                const auto complete=fleetReader.result();
                auto failed=complete;
                failed.inventory={{"error","Synthetic inventory failure"}};
                renderFleet(failed);
                if (!fleetBanner->text().contains("Synthetic inventory failure") ||
                    !cards[0]->text().contains("Unavailable") || hosts->topLevelItemCount()!=1)
                    return failure(__LINE__);
                failed.inventory={{"hosts",0},{"machines",QJsonArray{}},{"incomplete",true}};
                renderFleet(failed);
                if (!fleetBanner->text().contains("inventory unavailable") ||
                    cards[0]->text().contains("No live remotes")) return failure(__LINE__);
                renderFleet(complete);
                QJsonArray peers;
                for (int i=0;i<16;++i)
                    peers.append(QJsonObject{{"host","fixture-"+QString::number(i)},{"paused",i==1}});
                // Exercise the real worker and completion path with fixture
                // rows. Never read personal registrations or run SSH here.
                const auto completed=std::make_shared<std::atomic<bool>>(false);
                const auto owner=QThread::currentThread();
                fleetTask([peers,owner]{
                    return QThread::currentThread()==owner ? QJsonObject{} : QJsonObject{{"connections",peers}};
                },[this,completed,owner](const QJsonObject &reply){
                    if (QThread::currentThread()==owner) showRegistrations(reply);
                    completed->store(true);
                });
                const QDeadlineTimer timeout(std::chrono::seconds(5));
                while (!completed->load() && !timeout.hasExpired()) {
                    QCoreApplication::processEvents(QEventLoop::AllEvents,20);
                    QThread::msleep(1);
                }
                if (connections->count()!=16) return failure(__LINE__);
                connections->setCurrentIndex(1);
                if (pausePolling->text()!="Resume" || retryPolling->isEnabled()) return failure(__LINE__);
                pending.insert("fixture-2");
                connections->setCurrentIndex(2);
                describeHost();
                if (retryPolling->isEnabled() || !connectionState->text().contains("Refreshing…")) return failure(__LINE__);
                pending.clear();
                describeHost();
                if (!retryPolling->isEnabled() || connections->count()!=16) return failure(__LINE__);
                notices["fixture-2"] = Hub::PollResult::from({{"status","CLI unavailable"},{"cliMissing",true}});
                describeHost();
                if (!setupConnection->isVisible() || !reporterState->text().contains("could not find") ||
                    !ReporterSetupPanels::handoff(setupConnection,"fixture-2")) return failure(__LINE__);
                showRegistrations({{"connections",QJsonArray{}}});
                if (setupConnection->isVisible() || !ReporterSetupPanels::handoff(addConnection)) return failure(__LINE__);
                costHost->setCurrentIndex(1);
                if (costTable->isHidden() || costTable->rowCount()!=12) return failure(__LINE__);
                advancedFleet->click();
                qApp->processEvents();
            }
            // Preserve the established preview file names used by packaging.
            const auto previewNumber = QList<Page>{Page::Agents,Page::Performance,Page::IO,Page::Local,
                                                   Page::Diagnostics,Page::History,Page::Quotas,Page::Machines,Page::Security}.indexOf(selected);
            if (!render.isEmpty()) grab().save(render+"-page"+QString::number(previewNumber)+".png");
        }
        panel.show();
        qApp->processEvents();
        if (table->rowCount()!=s.providers.size()) return failure(__LINE__);
        table->selectRow(0);
        if (chosen.isEmpty()) return failure(__LINE__);
        if (sources->count()<2 || sources->itemData(1,Qt::ToolTipRole).toString().isEmpty()) return failure(__LINE__);
        navigate(Page::Quotas);
        if (!QuotaPacePanels::quotaTable(insights)) return failure(__LINE__);
        const auto preview = qEnvironmentVariable("AGENTMETER_TEST_VIEW");
        if (!preview.isEmpty()) { qApp->processEvents(); grab().save(preview+"-quota.png"); }
        navigate(Page::Performance);
        if (!insights->checkSelection()) return failure(__LINE__);
        navigate(Page::Quotas);
        insights->openProvider("Grok");
        if (allowance->isVisible()) return failure(__LINE__);
        if (!preview.isEmpty()) { qApp->processEvents(); grab().save(preview+"-provider.png"); }
        if (cards[0]->value() != "9" || !cards[1]->text().contains("Fresh input")) return failure(__LINE__);
        if (source!="Grok" || sources->currentIndex()<=0 || sourceTotal.total()!=9) return failure(__LINE__);
        navigate(Page::Quotas);
        insights->compareAll();
        if (currentPage!=Page::History || sourceTotal.total()!=s.all.total()) return failure(__LINE__);
        for (int i=1;i<sources->count();++i) if (sources->itemData(i).toString()=="Claude Code") sources->setCurrentIndex(i);
        if (source!="Claude Code" || group->isHidden() || sourceTotal.total()!=s.providers.value(source).total()) return failure(__LINE__);
        if (!QuotaPacePanels::current(allowance) || !providerTip(source).contains("Lasts to reset")) return failure(__LINE__);
        if (!preview.isEmpty()) { qApp->processEvents(); grab().save(preview+"-provider-plan.png"); }
        period->setCurrentIndex(1);
        past = s;
        past.quotas = {};
        resetSlice();
        if (!historic() || !QuotaPacePanels::current(allowance)) return failure(__LINE__);
        period->setCurrentIndex(0);
        for (int index : {1,2,0,3}) {
            group->setCurrentIndex(index);
            if (!index && table->horizontalHeaderItem(0)->text()!="Day") return failure(__LINE__);
            qint64 sum = 0;
            for (const auto &item : std::as_const(scoped)) sum+=item.total();
            if (index!=3 && sum!=sourceTotal.total()) return failure(__LINE__);
        }
        sources->setCurrentIndex(0);
        if (!source.isEmpty() || sourceTotal.total()!=s.all.total() || allowance->isVisible()) return failure(__LINE__);
        group->setCurrentIndex(1);
        range->setCurrentIndex(1);
        if (table->rowCount()!=s.models.size() || metric->count()!=13+detailNames().size()) return failure(__LINE__);
        table->selectRow(0);
        if (profile->isHidden()) return failure(__LINE__);
        if (!preview.isEmpty()) { qApp->processEvents(); grab().save(preview+"-model.png"); }
        auto compare=profile->findChild<QComboBox*>("modelCompare");
        if (!compare || compare->count()!=s.models.size() || compare->findData(chosen)>=0) return failure(__LINE__);
        compare->setCurrentIndex(1);
        const auto baseline=compare->currentData().toString();
        fill();
        if (!profile->comparing() || baseline.isEmpty() || baseline!=compare->currentData().toString()) return failure(__LINE__);
        if (!preview.isEmpty()) { qApp->processEvents(); grab().save(preview+"-compare.png"); }
        compare->setCurrentIndex(0);
        if (profile->comparing() || bars->isHidden()) return failure(__LINE__);
        // A scan can finish in the quiet minute following the last record.
        // Check both slices, including recovery of the selected model.
        const auto selectedModel=chosen;
        bars->inspect(eventMinute+1,eventMinute+2);
        if (!profile->isHidden() || table->rowCount()!=0) return failure(__LINE__);
        bars->inspect(eventMinute,eventMinute+1);
        if (profile->isHidden() || chosen.isEmpty() || chosen!=selectedModel ||
            table->rowCount()!=s.models.size()) return failure(__LINE__);
        resetSlice();
        group->setCurrentIndex(3);
        if (table->rowCount()!=s.agents().size()) return failure(__LINE__);
        view->setCurrentIndex(1);
        if (table->rowCount()!=s.busy.size()) return failure(__LINE__);
        agentSearch->setText("unmatched-zzzz");
        if (table->rowCount()) return failure(__LINE__);
        agentSearch->clear();
        view->setCurrentIndex(view->findData("waiting"));
        if (table->rowCount()!=s.agents("waiting").size()) return failure(__LINE__);
        view->setCurrentIndex(view->findData("attention"));
        if (table->rowCount()!=s.agents("attention").size()) return failure(__LINE__);
        view->setCurrentIndex(0);
        group->setCurrentIndex(0);
        metric->setCurrentIndex(3);
        bars->inspect(eventMinute,eventMinute+1);
        if (table->rowCount()!=s.providers.size()) return failure(__LINE__);
        resetSlice();
        metric->setCurrentIndex(0);
        // An unavailable range is not a successful empty result. A bounded
        // projection remains visible with the reason it is incomplete.
        period->setCurrentIndex(1);
        past.now=s.now;
        past.collectionError="Synthetic archive failure";
        resetSlice();
        if (!bars->isHidden() || !legend->isHidden() || !profile->isHidden() ||
            table->rowCount() || !summary->text().contains(past.collectionError) ||
            !selection->toolTip().contains(past.collectionError)) return failure(__LINE__);
        past=s;
        past.partial=true;
        past.coverage.insert("truncated",true);
        resetSlice();
        if (bars->isHidden() || legend->isHidden() || table->rowCount()!=s.providers.size() ||
            !summary->text().contains("Display limit reached") || !selection->toolTip().contains("Partial"))
            return failure(__LINE__);
        period->setCurrentIndex(0);
        navigate(Page::Quotas);
        if (!cards[1]->text().contains("Previous hour") || !cards[1]->text().contains("60 complete minutes") ||
            !cards[3]->text().contains("API estimate")) return failure(__LINE__);
        navigate(Page::Agents);
        if (!exerciseMachines(s,resource)) return failure(__LINE__);
        customize();
        if (!previewTilesFit) return failure(__LINE__);
        if (!dense || accentColor!=tint(2) || !cpuBox->isHidden() || panelLayout!=2 ||
            !cards[0]->text().contains("API estimate") || !widgets[1]->text().contains("Cache reads") ||
            tray.icon().isNull()) return failure(__LINE__);
        if (!render.isEmpty()) {
            panel.show();
            qApp->processEvents();
            panel.grab().save(render+"-widget.png");
            if (!tilesFit(widgets)) return failure(__LINE__);
            panel.hide();
        }
        prefs.setValue("tray0",9);
        prefs.setValue("widget3",-1);
        display(s);
        if (qEnvironmentVariableIsSet("AGENTMETER_TEST_RENDER"))
            grab().save(qEnvironmentVariable("AGENTMETER_TEST_RENDER"));
        return lines[0]->text().startsWith("Output") && widgets[3]->isHidden() && !grab().isNull();
    }
};

#include "../Tests/MachineSwitch.h"

int selfTest()
{
    if (!DayHistoryPanels::run()) return 62;
    if (!QuotaPacePanels::run()) return 58;
    if (!GlanceQtPanels::run()) return 73;
    if (!GlanceQtForecast::run()) return 74;
    if (am_usage_percentage("12")>=0 || am_usage_percentage("1%2")>=0 ||
        am_usage_percentage(" 4.5 % ")!=4.5 || am_usage_percentage("0%")!=0) return 48;
    QJsonArray processes{
        QJsonObject{{"pid",42},{"parentAI",41},{"cpuPct",8}},
        QJsonObject{{"pid",43},{"parentAI",41},{"cpuPct",12}},
        QJsonObject{{"pid",41},{"cpuPct",4}},
        QJsonObject{{"pid",44},{"parentAI",45}},
        QJsonObject{{"pid",45},{"parentAI",44}}};
    const auto branch=processTree(processes,"cpuPct",41);
    if (branch.size()!=3 || branch[1]["pid"].toInt()!=43 || branch[2]["depth"].toInt()!=1 ||
        processTree(processes).size()!=5 || !processTree(processes,"cpuPct",99).isEmpty()) return 47;
    Metrics sample;
    for (const auto &pair : QList<QPair<int,int>>{{61,9999},{120,60},{179,120},{240,30},{300,9999}}) {
        Bucket fixture;
        fixture.output=pair.second;
        fixture.records=1;
        fixture.shape.append(AMModelProfile{});
        am_observe(&fixture.shape[0],1,fixture.output);
        sample.minutes[pair.first/60].combine(fixture);
        sample.combine(fixture);
    }
    const auto pace=sample.observedOutput(61,310);
    if (pace["lastMinuteTPS"].toDouble()!=.5 || pace["peakMinuteTPS"].toDouble()!=3 ||
        qAbs(pace["averageTPS"].toDouble()-210./180.)>1e-8 || !sample.observedOutput(0,59).isEmpty()) return 41;
    const auto partial=sample.slice(2,5).distributions()["output"].toObject();
    if (partial["samples"].toInt()!=3 || partial["max"].toInt()!=120 ||
        partial["tokensByBin"].toArray().at(0).toInt()!=90) return 42;
    QTemporaryDir dir;
    if (!dir.isValid()) return 1;
    if (!ClaudeConnection::test(dir.path())) return 51;
    QSettings::setDefaultFormat(QSettings::IniFormat);
    QSettings::setPath(QSettings::IniFormat,QSettings::UserScope,dir.path());
    auto write = [&](QString name,QByteArray data) {
        QFile f(dir.filePath(name));
        return QDir().mkpath(QFileInfo(f).absolutePath()) && f.open(QIODevice::Append) && f.write(data)==data.size();
    };
    // Keep the synthetic events in one known minute, even if importing
    // the records and rendering all the previews spans a clock boundary.
    const auto fixtureTime = QDateTime::currentDateTimeUtc();
    const auto eventTime = fixtureTime.toSecsSinceEpoch();
    const auto ts = fixtureTime.toString(Qt::ISODate).toUtf8();
    QByteArray head = "{\"timestamp\":\""+ts+"\",";
    auto cc = head + R"("type":"assistant","message":{"id":"m","model":"opus","usage":{"input_tokens":1,"cache_creation_input_tokens":2,"cache_read_input_tokens":100,"output_tokens":5}}})" + "\n";
    auto cx = head + R"("type":"token_usage_record","payload":{"model":"gpt","turn_id":"t","response_id":"r","usage":{"input_tokens":20,"cached_input_tokens":10,"output_tokens":4,"reasoning_output_tokens":2}}})";
    if (!write(".claude/projects/a.jsonl",cc+cc) || !write(".codex/sessions/a.jsonl",cx)
        || !write("local/a.jsonl",head+R"("id":"l","model":"small","done":true,"prompt_eval_count":6,"eval_count":7})"+"\n")) return 2;
    auto r = Reader::usageFixture();
    auto scan = [&]{return r.scan(dir.path(),dir.filePath("local"));};
    if (scan().all.total()!=121 || !write(".codex/sessions/a.jsonl","\n")) return 3;
    auto s = scan();
    if (s.all.total()!=145 || scan().all.records!=3 || s.all.cached!=110 || s.all.thinking!=2
        || s.all.thinkingKnown!=1 || s.all.write!=2 || s.all.minutes.size()!=1) return 4;
    // Check the shared engine's SQLite archive using the same isolated
    // directory and account mapping as the reader that created it.
    const auto verified = Engine::query({"index","verify"}, {}, s.engineContext);
    if (verified.value("integrity") != "ok") return 40;
    if (!ReporterSetupPanels::run(s.engineContext)) return 61;
    QJsonArray points;
    s.engineImpact={}; // This usage-only fixture has no paired process sample.
    auto host=Fleet::report(s,"test-node",1.0);
    // The last hour can cross local midnight. Earlier resource samples
    // cannot carry a later day's allowance or token totals.
    auto earlier=host;
    for (const auto *key : {"usageDayStart","tokensSince","tokens","tools","models","localUsage"})
        earlier.remove(key);
    for (int i=61;i>0;--i) {
        earlier["timestamp"]=s.now-i*60;
        Fleet::includeHistory(earlier,points);
    }
    Fleet::includeHistory(host,points);
    Fleet::includeHistory(host,points);
    if (points.size()!=60 || points.first().toArray().at(0).toInteger()!=s.now-59*60 ||
        points.last().toArray().at(0).toInteger()!=s.now) return 66;
    if (!Fleet::write(dir.path(),host) ||
        Fleet::read(dir.path())["machines"].toArray().at(0)["history"].toArray().size()!=60 || Fleet::valid("../bad")) return 22;
    if (!DayHistoryPanels::bridge(s.engineContext,dir.path())) return 63;
    if (!WatchdogPanels::run()) return 64;
    if (!DeveloperChecksPanels::bridge(s.engineContext,dir.path()) || !DeveloperChecksPanels::run()) return 65;
    const auto extra = head + R"("id":"deep","model":"deepseek","usage":{"prompt_tokens":20,"prompt_cache_hit_tokens":15,"completion_tokens":5}})" + "\n";
    if (!write(".agentmeter/feeds/DeepSeek/usage.jsonl",extra+extra)) return 8;
    const auto grok = QByteArray("{\"timestamp\":")+QByteArray::number(eventTime)+R"(,"params":{"update":{"sessionUpdate":"turn_completed","usage":{"inputTokens":5,"outputTokens":4}}}})"+"\n";
    if (!QDir().mkpath(dir.filePath(".agentmeter/feeds/Waiting")) ||
        !QDir().mkpath(dir.filePath(".grok/sessions"))) return 26;
    const auto detected = scan().detected;
    if (!detected.contains("API / Waiting") || !detected.contains("Grok")) return 27;
    if (!write(".grok/sessions/test/updates.jsonl",grok)) return 9;
    if (!write(".codex/sessions/a.jsonl",head+R"("type":"event_msg","payload":{"type":"task_started","turn_id":"older"}})"+"\n"
        +head+R"("type":"event_msg","payload":{"type":"task_started","turn_id":"t"}})"+"\n"
        +head+R"("type":"event_msg","payload":{"type":"task_complete","turn_id":"older"}})"+"\n")) return 10;
    s = scan();
    if (s.all.total()!=179 || s.busy.size()!=1 || s.models.size()!=5 || s.all.cached!=125) {
        // Only synthetic counters. Never log profile paths, sessions or error text.
        QJsonObject counters{{"exit",11},{"total",s.all.total()},{"cached",s.all.cached},
            {"records",s.all.records},{"models",int(s.models.size())},{"busy",int(s.busy.size())},
            {"files",s.files},{"unreadable",s.unreadable},{"partial",s.partial},
            {"collectionFailed",!s.collectionError.isEmpty()},
            {"grokTokens",s.providers.value("Grok").total()},
            {"codexTokens",s.providers.value("Codex").total()},
            {"feedTokens",s.providers.value("API / DeepSeek").total()}};
        for (const auto *field : {"bytes","events","offline","unfinished","oversized"})
            counters.insert(field,s.coverage.value(field));
        for (const auto *field : {"busy","budgetExhausted","truncated","cacheError"})
            counters.insert(QString("index-")+field,s.coverage.value(field));
        const auto bytes=QJsonDocument(counters).toJson(QJsonDocument::Compact);
        qWarning().noquote() << bytes;
        const auto preview=qEnvironmentVariable("AGENTMETER_TEST_VIEW");
        if (!preview.isEmpty()) {
            QFile report(preview+"-collection.txt");
            if (report.open(QIODevice::WriteOnly)) report.write(bytes);
        }
        return 11;
    }
    if (!write(".codex/sessions/a.jsonl",head+R"("type":"event_msg","payload":{"type":"task_complete","turn_id":"t","duration_ms":550}})"+"\n")) return 12;
    s = scan();
    if (!s.busy.isEmpty() || s.all.metric(16)!=550) return 13;
    const auto estimates=s.estimates();
    if (estimates.contains("Codex") || estimates.contains("Local AI") || estimates.contains("API / DeepSeek")) return 31;
    if (nestedRunner("ChatGPT","Codex",0) || !nestedRunner("Claude","Codex",0) || !nestedRunner("ChatGPT","Codex",1)) return 51;
    if (byteLabel(3240000000.)!="3.24 GB" || byteLabel(1500000000.,true)!="1.50 GB/s" ||
        byteLabel(QJsonValue::Null)!="—" || compact(3240000000LL)!="3.24B") return 52;
    if (!s.detected.contains("Codex") || s.agents("today").size()<s.sessions.size()) return 53;
    auto helper = cc;
    helper.replace("\"id\":\"m\"", "\"id\":\"child\"");
    if (!write(".claude/projects/a/subagents/worker.jsonl",helper)) return 32;
    const auto child=scan();
    if (child.estimates()["Claude"].toInt()!=1 || child.helpers.size()!=2) return 32;
    Metrics history;
    history.minutes[100].output=120;
    if (history.observedOutput(0,6125)["averageTPS"].toDouble()!=1) return 33;
    Processes a{{1,{"codex",11,0,1278000000,90,3}}}, b{{1,{"codex",11,14,1350000000,100,15}}};
    auto impact = rates(a,b,2,16);
    if (impact["cpuPct"].toDouble()!=43.75 || impact["writeBps"].toDouble()!=6) return 5;
    b[1].born = 12;
    if (!rates(a,b,2,16)["cpuPct"].isNull()) return 6;
    AMGPUStats gpu{};
    if (am_client("python").provider || am_client("not-ollama").provider) return 23;
    am_gpu_add(&gpu,am_client("Codex (Aperitif)").role,33.5);
    am_gpu_add(&gpu,am_client("Claude Helper").role,0.5);
    am_gpu_add(&gpu,am_client("LM Studio Helper (GPU)").role,10);
    if (gpu.workerCount || gpu.measuredWorkers || gpu.linked!=44) return 24;
    am_gpu_add(&gpu,am_client("llama-server.EXE").role,-1);
    am_gpu_add(&gpu,am_client("ollama-runner").role,0);
    am_gpu_add(&gpu,am_client("mlx_lm.generate").role,15);
    if (gpu.workerCount!=3 || gpu.measuredWorkers!=2 || gpu.workers!=15 || gpu.linked!=59) return 25;
    // Fixture scans don't wait for a sampling interval. Supply the exact
    // two-second interval used by the synthetic rates above.
    s.sampleSeconds = 2;
    s.impact = impact;
    s.impact["cores"]=16;
    s.engineImpact={}; // Discard the usage reader's unpaired baseline.
    const auto now = s.now;
    QJsonObject limits;
    Limits::observe(limits,1,10080,20,now+9000,now,"test","Ultra");
    Limits::observe(limits,2,10080,25,now+9000,now,"test","Ultra");
    const auto feed = QJsonObject{{"primary",QJsonObject{{"windowDurationMins",10080},{"usedPercent",23},{"resetsAt",now+9000}}},
        {"secondary",QJsonValue::Null},{"planType","promax"}};
    Limits::codex(limits,feed,now,true);
    const auto valid = Limits::fresh(limits,now);
    if (!valid["1/300"]["uncapped"].toBool() || valid["0/300"]["plan"]!="Pro Max" || valid.contains("2/300")) return 18;
    if (!Limits::fresh(limits,now+1800).isEmpty()) return 19;
    Limits::observe(limits,1,300,82,now+3600,now,"test");
    s.quotas = Limits::fresh(limits,now);
    if (reading(17,s)!="18.0% 5h") return 20;
    const auto observed = QuotaPacePanels::observations(now);
    s.quotas = Limits::merge(s.quotas,observed,now);
    const auto updated = Limits::fresh(s.quotas,now+60);
    if (QuotaPace::headline(updated.value("1/10080").toObject(),now+60)!="Lasts to reset" ||
        !QuotaPace::headline(updated.value("1/300").toObject(),now+60).startsWith("About ")) return 59;
    auto replacement = observed.value("1/300").toObject();
    replacement["observed"] = now+60;
    const auto changed = Limits::merge(s.quotas,{{"1/300",replacement}},now+60);
    if (changed.value("1/300").toObject().contains("pace") ||
        !changed.value("1/10080").toObject().contains("pace")) return 60;
    const auto prev = QDate::currentDate().addDays(-1);
    const auto prior = prev.startOfDay().toUTC().toString(Qt::ISODate).toUtf8();
    auto old = cc;
    old.replace(ts,prior).replace("\"m\"","\"older\"");
    if (!write(".claude/projects/a.jsonl",old)) return 21;
    // The GUI reads only saved events. It must not steal a pending line or
    // a backfill cursor from the live collector when changing dates.
    const auto beforeImport = Reader::history(dir.path(),dir.filePath("local"),prev,prev);
    if (!beforeImport.collectionError.isEmpty() || beforeImport.all.records ||
        !beforeImport.coverage.value("archiveOnly").toBool()) return 54;
    const auto archive = Reader::usageFixture(prev,prev).scan(dir.path(),dir.filePath("local"),true);
    if (archive.all.total()!=108 || archive.models.size()!=1) return 22;
    const auto afterImport = Reader::history(dir.path(),dir.filePath("local"),prev,prev);
    if (afterImport.all.total()!=108 || !afterImport.coverage.value("archiveOnly").toBool() ||
        !afterImport.impact.value("processes").toArray().isEmpty()) return 55;
    const auto fallback = dir.filePath("test-summary.json");
    if (!saveSummary(s,fallback)) return 16;
    const auto cache = readSummary("models","deepseek",fallback);
    if (cache.contains("sessions") || cache["models"].toObject().size()!=1 ||
        cache["models"]["API / DeepSeek · deepseek"]["total"].toInt()!=25) return 17;
    if (!qEnvironmentVariableIsEmpty("AGENTMETER_TEST_VIEW")) {
        if (!ActivityPreview::seed(eventTime,write)) return 56;
        auto populated = r.scan(dir.path(),dir.filePath("local"),true);
        if (!populated.collectionError.isEmpty() || populated.all.records <= s.all.records ||
            populated.sessions.size() < s.sessions.size()+4) return 57;
        populated.sampleSeconds = s.sampleSeconds;
        populated.impact = s.impact;
        populated.engineImpact = s.engineImpact;
        populated.quotas = s.quotas;
        s = std::move(populated);
    }
    QWidget wideSurface;
    Window w(true);
    if (!w.exercise(s,wideSurface,eventTime/60)) return 7;
    qInfo("PASS: snapshot query, model selection, provider details, incremental reads, deduplication, partial lines, CPU normalization, PID reuse, widgets and filters");
    return 0;
}

int ipcTest()
{
    Snapshot s;
    s.now = QDateTime::currentSecsSinceEpoch();
    s.sampleSeconds=10;
    auto &demo = s.models["API / DeepSeek · deepseek"];
    demo.fresh=5;
    demo.cached=15;
    demo.output=5;
    demo.records=1;
    demo.last=s.now;
    demo.minutes.insert(s.now/60,static_cast<const Bucket &>(demo));
    QLocalServer server;
    const auto socketName = "am-test-"+QUuid::createUuid().toString(QUuid::WithoutBraces).left(12);
    bool revealed=false;
    if (!serve(server,s,socketName,[&revealed]{revealed=true;})) {
        qWarning() << "Local socket unavailable" << server.errorString();
        return 14;
    }
    auto request = QtConcurrent::run([socketName]{ return liveQuery("models","deepseek",15,socketName); });
    while (!request.isFinished()) {
        QCoreApplication::processEvents(QEventLoop::AllEvents,20);
        QThread::msleep(1);
    }
    const auto report = request.result();
    if (!report["liveDashboard"].toBool() || report["models"].toObject().size()!=1 ||
        report["models"]["API / DeepSeek · deepseek"]["total"].toInt()!=25) return 15;
    auto remote = QtConcurrent::run([socketName]{return liveQuery("fleet","lab",0,socketName);});
    while (!remote.isFinished()) {
        QCoreApplication::processEvents(QEventLoop::AllEvents,20);
        QThread::msleep(1);
    }
    auto r=remote.result();
    if (r["id"]!="lab" || r["sampleSeconds"].toInt()!=10 || r.contains("models") ||
        r.contains("sessions") || r.contains("quotas") || r.contains("impact")) return 16;
    auto reopen=QtConcurrent::run([socketName]{return liveQuery("showDashboard",{},0,socketName);});
    while (!reopen.isFinished()) { QCoreApplication::processEvents(QEventLoop::AllEvents,20); QThread::msleep(1); }
    if (!reopen.result()["shown"].toBool() || !revealed) return 17;
    qInfo("PASS: live dashboard query, private fleet snapshot and second launch activation");
    return 0;
}
} // namespace

int main(int argc, char **argv)
{
    QCoreApplication::setOrganizationName("AgentMeter");
    QCoreApplication::setApplicationName("AgentMeterDesktop");
    const bool exercise = argc == 2 && QByteArray(argv[1]) == "--test-dashboard";
    const auto startupFailure = [exercise](const char *stage) {
        if (exercise) QTextStream(stderr) << "Isolated dashboard startup failed at " << stage << Qt::endl;
        return 2;
    };
    const bool ipc=argc==2 && QByteArray(argv[1])=="--ipc-test";
    if (argc > 1 && !exercise && !ipc && QByteArray(argv[1]) != "--self-test")
        return runQuery(argc,argv);
    // Live socket requests check the local data-access policy. Keep the
    // fixture independent of installed settings, even if the user has
    // enabled access recording. Swift sees the marker from process startup.
    if (ipc && !qEnvironmentVariableIsSet("AGENTMETER_TEST_HOME")) {
        QCoreApplication app(argc,argv);
        QTemporaryDir home;
        if (!home.isValid()) return 2;
        QFile marker(home.filePath(".agentmeter-test"));
        if (!marker.open(QIODevice::NewOnly|QIODevice::WriteOnly)) return 2;
        marker.close();
        auto env=QProcessEnvironment::systemEnvironment();
        for (const auto *key:{"HOME","CFFIXED_USER_HOME","XDG_CONFIG_HOME","XDG_DATA_HOME","AGENTMETER_TEST_HOME"})
            env.insert(key,home.path());
        env.remove("CODEX_HOME");
        env.remove("CLAUDE_CONFIG_DIR");
        QProcess child;
        child.setProcessEnvironment(env);
        child.setProcessChannelMode(QProcess::ForwardedChannels);
        child.start(QCoreApplication::applicationFilePath(),{"--ipc-test"});
        if (!child.waitForFinished(30000) || child.exitStatus()!=QProcess::NormalExit) return 2;
        return child.exitCode();
    }
    if (!TestProfile::initialize(!ipc)) return startupFailure("profile-validation");
    if (exercise && (!TestProfile::interactive() || qEnvironmentVariable("QT_QPA_PLATFORM") != "offscreen"))
        return startupFailure("offscreen-request");
    if (TestProfile::interactive() && argc > 1 && !exercise) return 2;
    if (ipc) {
        if (!TestProfile::active()) return 2;
        QCoreApplication app(argc,argv);
        return ipcTest();
    }
#ifdef Q_OS_WIN
    // The Windows offscreen plugin needs an explicit font directory. Limit
    // this override to the disposable test process.
    if (argc > 1 && QByteArray(argv[1]) == "--self-test" &&
        qEnvironmentVariable("QT_QPA_PLATFORM") == "offscreen")
        qputenv("QT_QPA_FONTDIR", QDir(qEnvironmentVariable("SystemRoot")).filePath("Fonts").toUtf8());
#endif
    QApplication app(argc,argv);
    if (exercise && app.platformName() != "offscreen") return startupFailure("offscreen-plugin");
    if (TestProfile::interactive() && !Engine::query({"index","status"}).value("testProfile").toBool())
        return startupFailure("engine-profile");
    if (!app.arguments().contains("--self-test")) {
        QSettings prefs(TestProfile::interactive() ? QSettings::IniFormat : QSettings::NativeFormat,
                        QSettings::UserScope,QCoreApplication::organizationName(),QCoreApplication::applicationName());
        if (TestProfile::interactive()) prefs.setFallbacksEnabled(false);
        Dashboard::setAccessibility(Dashboard::Accessibility::read(prefs));
    }
    app.setStyle(new DashboardStyle);
    app.setStyleSheet(dashboardTheme());
    if (app.arguments().contains("--self-test")) {
        auto path=qEnvironmentVariable("AGENTMETER_TEST_VIEW");
        int code = 0;
        if (!path.isEmpty()) {
            const auto glyphs = QRawFont::fromFont(app.font(),QFontDatabase::Latin).glyphIndexesForString(QStringLiteral("Wi"));
            if (glyphs.size()!=2 || !glyphs[0] || !glyphs[1] || glyphs[0]==glyphs[1]) code = 97;
        }
        if (!code) code=selfTest();
        if (code && !path.isEmpty()) {
            QFile report(path+"-result.txt");
            if (report.open(QIODevice::WriteOnly)) report.write("Desktop test exit "+QByteArray::number(code));
        }
        return code;
    }
    // Serialize simultaneous launches. Keep the lock for the GUI lifetime only.
    const auto dir=TestProfile::data();
    QLockFile instance(dir+"/dashboard.lock");
    instance.setStaleLockTime(0);
    if (!dir.isEmpty() && QDir().mkpath(dir) && !instance.tryLock(0) &&
        instance.error()==QLockFile::LockFailedError) {
        for (int i=0;i<15;++i) {
            if (liveQuery("showDashboard",{},0)["shown"].toBool()) return 0;
            if (instance.tryLock(100)) break;
        }
        if (!instance.isLocked()) {
            if (TestProfile::interactive()) return startupFailure("instance-reopen");
            QMessageBox::information(nullptr,"AgentMeter","AgentMeter is already open. Use its tray icon to restore the dashboard.");
            return 0;
        }
    }
    if (TestProfile::interactive() && !instance.isLocked()) return startupFailure("instance-lock");
    Window window;
    window.show();
    if (exercise) new DesktopExercise(&window);
    return app.exec();
}
