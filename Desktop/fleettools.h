#pragma once

#include "engine.h"
#include "fleetsaved.h"
#include "testprofile.h"
#include "storagepanel.h"
#include "workspace.h"
#include "machineview.h"
#include "machineactivity.h"
#include "machineusage.h"
#include "machineextras.h"
#include <QtConcurrent/QtConcurrentRun>
#include <QtWidgets>
#include <functional>
#include <utility>

// One controller-created report at a time. The selected installation and the
// exact query survive a live review. Remote values never become commands.
class FleetToolsPanel final : public QWidget {
    Q_DISABLE_COPY_MOVE(FleetToolsPanel)
    Q_DECLARE_TR_FUNCTIONS(FleetToolsPanel)
public:
    using Query = std::function<QJsonObject(const QStringList &)>;
    using Return = std::function<void(bool)>;
    using ChooseFile = std::function<QString(QWidget *,const QString &)>;
private:
    struct Selection {
        QString name, since = "7d", until, group, metric, month, filterBy, filter;
        QString before, after;
        FleetFiltersDialog::Selections filters;
        bool modelComparison() const { return filters.value("--vary")=="model"; }
        void clearPair() { filters.remove("--left"); filters.remove("--right"); }
        int limit = 20;
        static Selection initial(const QString &tool) {
            Selection value;
            value.name = tool;
            if (tool == "tree") value.since = "1h";
            return value;
        }
        QString interval() const {
            if (until.isEmpty()) return since;
            return moment(since.toLongLong()) + " – " + moment(until.toLongLong()-1);
        }
    };
    Query query;
    Return leave;
    ChooseFile destination;
    QString initialHost, area, page, host, identity, reason;
    bool direct = false, running = false, checking = false;
    quint64 revision = 0;
    qint64 nextCheck = 0;
    QJsonObject report;
    FleetToolAction handoff;
    FleetSavedRoute saved;
    QJsonArray choices;
    QJsonArray actions;
    Selection selected;
    QList<Selection> previous;
    QComboBox *machines = new QComboBox;
    QComboBox *sections = new QComboBox;
    QComboBox *tools = new QComboBox;
    QComboBox *period = new QComboBox;
    QComboBox *group = new QComboBox;
    QComboBox *metric = new QComboBox;
    QComboBox *month = new QComboBox;
    QComboBox *limit = new QComboBox;
    QLineEdit *before = new QLineEdit;
    QLineEdit *after = new QLineEdit;
    QLabel *heading = new QLabel(tr("Fleet tools"));
    QPushButton *here = new QPushButton(tr("← This computer"));
    bool wideGlyphs = false;
    QPushButton *back = new QPushButton(tr("Back"));
    QPushButton *cache = new QPushButton(tr("Read cache"));
    QPushButton *contact = new QPushButton(tr("Review live…"));
    QPushButton *refresh = new QPushButton(tr("Refresh"));
    QPushButton *accessButton = new QPushButton(tr("Access"));
    QPushButton *views = new QPushButton(tr("Saved views…"));
    QPushButton *filters = new QPushButton(tr("Filters…"));
    QPushButton *reviewAction = new QPushButton(tr("Actions"));
    QPushButton *exitView = new QPushButton(tr("Exit view"));
    QLabel *savedName = new QLabel;
    QLabel *context = new QLabel;
    QLabel *notice = new QLabel;
    QLabel *age = new QLabel;
    QPushButton *exportFile = new QPushButton(tr("CSV…"));
    QScrollArea *body = new QScrollArea;
    QPointer<Dashboard::MachineActivityPanel> activityPanel;
    QPointer<QWidget> runtimePower;
    QPointer<StoragePanel> storagePage;
    QPointer<Dashboard::Watchdogs::Panel> timerPage;
    QPointer<Dashboard::DeveloperChecksPanel> diagnosticPage;
    int pendingFinding=-1;
    QPointer<QWidget> findingFocus;
    QPointer<QMessageBox> review;
    QPointer<QDialog> filterSheet;
    QTimer clock;
    Dashboard::MachineVisit *visit = nullptr;
    QJsonObject dashboard;
    std::function<void()> refreshDashboard;
    QLabel *machineLine = new QLabel;
    QPushButton *optionsButton = new QPushButton(tr("Report options"));
    QWidget *reportSelector = new QWidget, *reportFilters = new QWidget;
    QPushButton *visitButton = new QPushButton(tr("Live reports…"));
    QCheckBox *cacheMode = new QCheckBox(tr("Use cached reports only"));
    qint64 lastLive = 0;
    bool sharedVisible = false;
    bool sharedOnly = false;
    bool waitingRequested = false;
    bool timersRequested = false;
    bool expanded() const { return !visit || optionsButton->isChecked(); }
    bool readableRoute() const {
        if (!visit) return true;
        const auto until=dashboard.value("freshUntil");
        const auto state=dashboard.value("state").toString();
        return (!dashboard.contains("connection") || dashboard.value("connection")=="ssh") &&
               (state.isEmpty() || state=="fresh" || state=="partial") &&
               dashboard.value("readRoute").toBool(dashboard.value("controlRoute").toBool()) &&
               (!until.isDouble() || until.toInteger()>QDateTime::currentSecsSinceEpoch());
    }
    void displaySource() {
        if (!visit) return;
        const auto detail=Dashboard::machineName(dashboard)+"   ·   "+Dashboard::machineDetail(dashboard);
        const bool showAge=!report.isEmpty() && !age->text().isEmpty();
        machineLine->setText(showAge ? age->text()+"   ·   "+dashboard.value("platform").toString() : detail);
        machineLine->setToolTip(Qt::convertFromPlainText(showAge ? detail+"\n"+age->toolTip() : detail));
        const auto style=showAge ? age->styleSheet() : QString();
        if (machineLine->styleSheet()!=style) machineLine->setStyleSheet(style);
        machineLine->setAccessibleName(machineLine->text());
        age->hide();
    }

    QJsonObject machinePage() const {
        return dashboard.value("pages").toObject().value(area+"/"+page).toObject();
    }
    bool scopeUnavailable() const {
        const auto scope=choice().value("permission");
        if (!visit || !scope.isString()) return false;
        // A secondary report can use a different scope from this page's
        // primary report. Check the selected report's scope across the catalog.
        const auto pages=dashboard.value("pages").toObject();
        for (auto it=pages.constBegin();it!=pages.constEnd();++it) {
            const auto row=it.value().toObject();
            const auto access=row.value("access");
            if ((row.value("permission")==scope || (timerDetails() && row.value("permission")=="insights")) &&
                (access=="blocked" || access=="denied" || access=="expired"))
                return true;
        }
        return false;
    }
    bool matchesPage(const QJsonObject &item) const {
        if (!visit) return true;
        if (item.value("area")!=area) return false;
        if (item.value("page")==page) return true;
        return area=="Usage" && page=="History" && item.value("page")=="Analytics" &&
               (item.value("name")=="query" || item.value("name")=="query costs");
    }
    QJsonArray available(const QJsonObject &catalog) const {
        if (!visit) return entries(catalog);
        QJsonArray items;
        for (const auto &row : entries(catalog))
            if (matchesPage(row.toObject())) items.append(row);
        return items;
    }
    // Interpret the controller's initial selection using the same typed
    // fields and validation as a manual change. Never forward raw tokens.
    Selection initialChoice(const QString &name) const {
        auto result=Selection::initial(name);
        const auto pageInfo=machinePage();
        const auto item=find(name);
        if (visit && (name=="impact" || name=="disk") && item.value("switches").toArray().contains("--details") &&
            !item.value("unavailableSwitches").toObject().contains("--details")) result.filters["--details"]=QString();
        if (!visit || pageInfo.value("tool")!=name || pageInfo.value("permission")!=item.value("permission"))
            return result;
        const auto args=strings(pageInfo.value("arguments"));
        const auto base=strings(item.value("arguments"));
        if (base.isEmpty() || args.mid(0,base.size())!=base) return result;
        for (qsizetype i=base.size();i<args.size();++i) {
            const auto key=args.at(i);
            if (((key=="--details" && name!="timers") || key=="--latest" || (name=="storage writers" && key=="--whole-samples")) &&
                item.value("switches").toArray().contains(key))
                result.filters[key]=QString();
            else if (i+1<args.size() && key=="--since" && item.value("range").toBool() &&
                     QStringList{"1h","6h","24h","7d","30d","90d"}.contains(args.at(i+1)))
                result.since=args.at(++i);
            else if (i+1<args.size() && key=="--by" && item.value("groups").toArray().contains(args.at(i+1)))
                result.group=args.at(++i);
            else if (i+1<args.size() && key=="--metric" && item.value("metrics").toArray().contains(args.at(i+1)))
                result.metric=args.at(++i);
            else return Selection::initial(name);
        }
        return result;
    }

    bool autoRead() const {
        if (!visit || visit->cachedOnly || !direct || !readableRoute() || saved.active() || liveOnly() ||
            selected.name=="@shared" || scopeUnavailable() ||
            selected.name=="lab devices" || selected.name=="index verify" || identity.isEmpty() ||
            dashboard.value("machineID")!=identity) return false;
        const auto item=choice();
        // Timers are a secondary report with an independent grant. A
        // dashboard visit alone never authorizes a timer read.
        if (selected.name=="timers")
            return !timerDetails() && matchesPage(item) && item.value("permission")=="timers" &&
                   item.value("access")=="authorized" && !item.contains("unsupportedReason") &&
                   item.value("expiresAt").toInteger()>QDateTime::currentSecsSinceEpoch();
        const auto pages=dashboard.value("pages").toObject();
        bool validScope=false;
        for (auto it=pages.constBegin();it!=pages.constEnd();++it) {
            const auto row=it.value().toObject();
            if (row.value("permission")==item.value("permission") && row.value("automatic").toBool()) {
                validScope=true;
                break;
            }
        }
        if (!validScope || !matchesPage(item)) return false;
        const auto allowed=item.value("access").toString();
        return (allowed=="authorized" && item.value("expiresAt").toInteger()>QDateTime::currentSecsSinceEpoch()) ||
               (allowed=="unknown" && visit->active());
    }
    void visitControls() {
        if (!visit) return;
        const auto access=choice().value("access").toString();
        visitButton->setVisible(direct && !identity.isEmpty() && readableRoute() && !scopeUnavailable() &&
                                (visit->active() || (!liveOnly() && !saved.active() &&
                                 (access=="authorized" || access=="unknown") && (expanded() || (report.isEmpty() && !running)))));
        visitButton->setEnabled(!running && !review);
        visitButton->setText(visit->active() ? tr("End live visit") : tr("Live reports…"));
        visitButton->setToolTip(visit->active() ? tr("Stop live reads for unconfirmed scopes on this machine.") :
            tr("Review live reads for this machine during a 15-minute visit."));
        const QSignalBlocker quiet(cacheMode);
        cacheMode->setChecked(visit->cachedOnly);
        cacheMode->setEnabled(!running && !review);
        cacheMode->setVisible(expanded() && !identity.isEmpty());
    }
    void reviewVisit() {
        if (!visit || !direct || !readableRoute() || running || review || !isVisible()) return;
        if (visit->active()) { visit->stop(); visitControls(); return; }
        const auto ticket=revision;
        auto *box=new QMessageBox(QMessageBox::Question,tr("Use live reports for %1?").arg(host),{},
                                   QMessageBox::Cancel|QMessageBox::Yes,this);
        review=box;
        box->setObjectName("machineVisitReview");
        box->setTextFormat(Qt::PlainText);
        box->setText(tr("Machine · %1\nInstallation · %2\n\nFor up to 15 minutes, opening a view or changing filters can request its report directly from this machine. This includes activity, usage, costs, storage and diagnostics. The active resource view can refresh once a minute.\n\nThe reporter checks existing grants on each request. Replies may be cached until access expires. One-time samples and changes still require separate review. Switching machines or hiding the dashboard ends the visit.").arg(host,identity));
        box->button(QMessageBox::Yes)->setText(tr("Use live reports"));
        box->setDefaultButton(QMessageBox::Cancel);
        box->setEscapeButton(QMessageBox::Cancel);
        box->setAttribute(Qt::WA_DeleteOnClose);
        const QDeadlineTimer expiry(120000);
        connect(box,&QDialog::finished,this,[this,box,ticket,expiry](int code) {
            if (review!=box) return;
            review.clear();
            if (code==QMessageBox::Yes && revision==ticket && !expiry.hasExpired() && isVisible() &&
                direct && readableRoute() && !running && dashboard.value("machineID")==identity) {
                visit->start();
                if (selected.name=="@shared") selected=initialChoice(machinePage().value("tool").toString());
                if (autoRead()) read();
            }
            visitControls();
        });
        QTimer::singleShot(120000,box,&QDialog::reject);
        box->open();
    }

    static QString moment(qint64 stamp) {
        return QLocale().toString(QDateTime::fromSecsSinceEpoch(stamp),QLocale::ShortFormat);
    }
    static QStringList strings(const QJsonValue &raw) {
        QStringList list;
        for (const auto &value : raw.toArray()) if (value.isString()) list << value.toString();
        return list;
    }
    static bool validName(const QString &name) {
        static const QRegularExpression allowed("\\A[A-Za-z0-9][A-Za-z0-9_-]{0,31}\\z");
        return allowed.match(name).hasMatch();
    }
    static bool validID(const QString &id, int length) {
        static const QRegularExpression hex("\\A[0-9a-f]+\\z");
        return id.size() == length && hex.match(id).hasMatch();
    }
    static bool pairReady(const Selection &s) {
        if (s.modelComparison()) return s.before!=s.after && validID(s.before,32) && validID(s.after,32);
        static const QRegularExpression version("\\A[0-9]{1,5}(\\.[0-9]{1,5}){1,3}\\z");
        static const QRegularExpression build("\\Ab[1-9][0-9]{0,8}-[A-Fa-f0-9]{6,40}\\z");
        const auto runtime = s.filters.value("--runtime");
        const auto valid = [&](const QString &v) {
            return version.match(v).hasMatch() ||
                ((runtime.isEmpty() || runtime=="llama.cpp") && build.match(v).hasMatch());
        };
        return s.before!=s.after && valid(s.before) && valid(s.after);
    }
    static QString key(const QJsonObject &entry) {
        return (entry.contains("reason") ? "local/" : "") + entry.value("name").toString();
    }
    static QJsonArray entries(const QJsonObject &catalog) {
        QJsonArray out = catalog.value("tools").toArray();
        for (const auto &entry : catalog.value("unsupported").toArray()) out.append(entry);
        return out;
    }
    QJsonObject find(const QString &name) const {
        for (const auto &value : choices) if (key(value.toObject()) == name) return value.toObject();
        return {};
    }
    QJsonObject choice() const { return find(selected.name); }

    bool liveOnly() const {
        if (saved.active()) return saved.liveOnly;
        for (const auto &flag : choice().value("liveOnlySwitches").toArray())
            if (selected.filters.contains(flag.toString())) return true;
        return false;
    }
    bool planWindows() const { return selected.name=="finance" && liveOnly(); }
    bool timerDetails() const {
        return selected.name=="timers" && (saved.active() ? saved.timerFilters.contains("--details") :
                                           selected.filters.contains("--details"));
    }
    bool canManage() const {
        const auto role = machines->currentData(Qt::UserRole+2).toString();
        return direct && (!visit || (readableRoute() && dashboard.value("controlRoute").toBool())) &&
               !identity.isEmpty() && !running && (role=="operator" || role=="administrator");
    }
    bool canManage(const QString &operation) const {
        const auto role = machines->currentData(Qt::UserRole+2).toString();
        if (FleetToolAction::energyOperation(operation)) return canManage() && FleetToolAction::energyEligible(operation,actions);
        if (FleetToolAction::timerOperation(operation)) return canManage() && FleetToolAction::timerEligible(operation,actions);
        return canManage() && (!FleetToolAction::adminOperation(operation) ||
               FleetToolAction::adminEligible(operation,role,actions));
    }
    bool canReviewFolderScan() const {
        const auto meta = report.value("fleet").toObject();
        if (selected.name!="storage" || !canManage("folder-scan") || meta.value("host")!=host ||
            meta.value("machineID")!=identity || FleetToolAction::overviewScanUntil(report)<=QDateTime::currentSecsSinceEpoch())
            return false;
        for (const auto &raw : actions) {
            const auto entry = raw.toObject();
            if (entry.value("name")!="folder-scan") continue;
            const auto scopes = entry.value("requiresAll").toArray();
            return entry.value("eligibleRole").toBool() && entry.value("requiresPreview").toBool() &&
                entry.value("required")=="storage-control" && scopes.size()==2 &&
                scopes.contains("storage") && scopes.contains("storage-control");
        }
        return false;
    }
    void updateRestoreButtons(qint64 now) {
        if ((selected.name!="index status" && selected.name!="finance backups") || !body->widget()) return;
        const bool permitted = canManage(selected.name=="finance backups" ? "restore-finance" : "restore-index");
        const auto buttons = body->widget()->findChildren<QPushButton *>("fleetToolRestore");
        for (auto *button : buttons) {
            const bool current = button->property("backupUntil").toLongLong()>now;
            button->setEnabled(permitted && current);
        }
    }
    void populateActions(QMenu *menu,bool energyOnly=false) {
        menu->clear();
        if (!canManage()) menu->addAction(tr("Requires an operator role and fresh connection."))->setEnabled(false);
        QMap<QString,QMenu *> groups;
        const auto &labels = FleetToolAction::shortcuts();
        for (const auto &v : std::as_const(actions)) {
            const auto entry = v.toObject();
            const auto name = entry.value("name").toString(), scope = entry.value("required").toString();
            if (energyOnly && !FleetToolAction::energyOperation(name)) continue;
            if (!labels.contains(name) || !entry.value("requiresPreview").toBool() || scope.isEmpty() ||
                (name=="activate" && machines->currentData(Qt::UserRole+3)!="Linux")) continue;
            if (!energyOnly && !groups.contains(scope)) groups[scope] = menu->addMenu(scope);
            auto *item = (energyOnly ? menu : groups.value(scope))->addAction(labels.value(name)+"…");
            item->setObjectName("fleetShortcut-"+name);
            item->setEnabled(canManage(name) && entry.value("eligibleRole").toBool());
            item->setToolTip(FleetToolAction::adminOperation(name) ? FleetToolAction::adminHelp(name) :
                             entry.value("description").toString());
            connect(item,&QAction::triggered,this,[this,name,ticket=revision] {
                if (ticket!=revision || !isVisible() || !canManage(name)) return;
                handoff = {host,identity,{},name,FleetToolAction::shortcuts().value(name),
                           QDateTime::currentSecsSinceEpoch()+120};
                leave(true);
            });
        }
    }
    void energyMenu(QWidget *screen) {
        if (saved.active() || (selected.name!="finance" && selected.name!="finance settings") ||
            screen->objectName()!="machineUsage" || !canManage()) return;
        auto *box=qobject_cast<QVBoxLayout *>(screen->layout());
        if (!box) return;
        auto *edit=new QPushButton(tr("Energy budgets and calibration…"),screen);
        edit->setObjectName("fleetEnergyBudgets");
        edit->setToolTip(tr("Review a change for %1. Requires costs and costs-control access.").arg(host));
        auto *menu=new QMenu(edit);
        connect(menu,&QMenu::aboutToShow,this,[this,menu]{ populateActions(menu,true); });
        edit->setMenu(menu);
        box->insertWidget(1,edit,0,Qt::AlignLeft);
        edit->setVisible(std::any_of(actions.constBegin(),actions.constEnd(),[this](const auto &entry){
            const auto op=entry.toObject().value("name").toString();
            return FleetToolAction::energyOperation(op) && canManage(op);
        }));
    }

    QString pairHint() const {
        return selected.modelComparison() ? tr("Enter two different 32-character revision IDs from Model lab.") :
                    tr("Enter two distinct runtime versions or llama.cpp build IDs from Model lab.");
    }
    void editFilters() {
        if (!filters->isEnabled() || !isVisible() || saved.active() || filterSheet) return;
        const auto rows = report.value("display").toObject().value("rows").toArray();
        auto *dialog = new FleetFiltersDialog(this,host,choice(),rows,selected.filters,selected.group,
                                               selected.metric,selected.since,selected.until,visit && !visit->cachedOnly);
        filterSheet = dialog;
        dialog->setAttribute(Qt::WA_DeleteOnClose);
        connect(dialog,&QDialog::finished,this,[this,dialog,ticket=revision](int code) {
            if (filterSheet!=dialog) return;
            filterSheet.clear();
            if (code!=QDialog::Accepted || ticket!=revision || !isVisible()) return;
            const auto model = selected.modelComparison();
            const bool explain = selected.name=="quotas" && !selected.filters.contains("--explain") &&
                                 dialog->selection().contains("--explain");
            selected.filters = dialog->selection();
            selected.since = dialog->from();
            selected.until = dialog->to();
            if (model!=selected.modelComparison()) { selected.before.clear(); selected.after.clear(); }
            previous.clear();
            read({},false,{},explain);
        });
        dialog->open();
    }

    QStringList operation() const {
        if (saved.active()) {
            if (saved.host!=host || saved.target!=identity || saved.tool!=selected.name ||
                !choice().contains("arguments")) return {};
            return {"open-view",saved.name,"--revision",saved.revision};
        }
        const auto args = arguments(selected);
        if (args.isEmpty()) return {};
        return QStringList{"inspect",host} + args;
    }

    void savedViews() {
        if (!views->isEnabled() || !isVisible() || saved.active()) return;
        auto *dialog = new FleetSavedDialog(this,query,host,identity,selected.name,arguments(selected));
        dialog->setAttribute(Qt::WA_DeleteOnClose);
        connect(dialog,&QDialog::accepted,this,[this,dialog,ticket=revision] {
            const auto view = dialog->selection();
            if (ticket!=revision || !isVisible() || !view.active() || view.target!=identity || view.host!=host ||
                !find(view.tool).contains("arguments")) return;
            previous.clear();
            saved = view;
            selected = Selection::initial(view.tool);
            read();
        });
        dialog->open();
    }

    QStringList arguments(const Selection &s) const {
        const auto entry = find(s.name);
        auto args = strings(entry.value("arguments"));
        if (args.isEmpty() || args.join(' ') != s.name) return {};
        if (!FleetFiltersDialog::issue(entry,s.filters,s.group,s.metric,s.since,s.until).isEmpty()) return {};
        if (entry.value("range").toBool() && !s.filters.contains("--at")) {
            args << "--since" << s.since;
            if (!s.until.isEmpty()) args << "--until" << s.until;
        } else if (!s.until.isEmpty()) return {};
        const auto groups = strings(entry.value("groups"));
        if (!s.group.isEmpty()) {
            if (!groups.contains(s.group)) return {};
            args << "--by" << s.group;
        }
        if (!s.metric.isEmpty()) {
            if (!strings(entry.value("metrics")).contains(s.metric)) return {};
            args << "--metric" << s.metric;
        }
        if (!s.month.isEmpty() && s.name=="finance") args << "--month" << s.month;
        if (entry.value("pairs").toBool()) {
            if (!pairReady(s)) return {};
            args << "--before" << s.before << "--after" << s.after;
        }
        if (entry.value("limited").toBool() && s.limit!=20) {
            if (s.limit!=50 && s.limit!=100) return {};
            args << "--limit" << QString::number(s.limit);
        }
        if (s.name=="storage writers") {
            if (!s.filter.isEmpty()) {
                if (!validID(s.filter,16) || !groups.contains(s.filterBy)) return {};
                args << "--filter-by" << s.filterBy << "--filter" << s.filter;
            }
        }
        for (auto it=s.filters.cbegin(); it!=s.filters.cend(); ++it) {
            args << it.key();
            if (!it.value().isEmpty()) args << it.value();
        }
        return args;
    }

    // Reconstruct a typed interval or masked writer selection. It uses the
    // same cache and live-read rules as the report that opened it.
    void drill(const QStringList &args) {
        if (saved.active() || report.isEmpty() || args.value(0)!="storage") return;
        const bool writers = args.value(1)=="writers";
        QMap<QString,QString> fields;
        const QStringList valid{"--since","--until","--by","--filter-by","--filter","--limit"};
        for (int i = writers ? 2:1; i < args.size(); ++i) {
            const auto flag = args.at(i);
            if (flag == "--json") continue;
            if (writers && flag=="--whole-samples" && !fields.contains(flag)) {
                fields.insert(flag,QString());
                continue;
            }
            if (!valid.contains(flag) || fields.contains(flag) || ++i >= args.size()) return;
            const auto value = args.at(i);
            if (value.isEmpty() || value.startsWith('-') || value.size()>128 || value.contains(QChar::Null)) return;
            fields[flag] = value;
        }
        bool fromOK = false, endOK = false;
        const auto from = fields.value("--since").toLongLong(&fromOK);
        const auto until = fields.value("--until").toLongLong(&endOK);
        if (!fromOK || !endOK || from < report.value("from").toInteger() || until <= from ||
            until > report.value("until").toInteger() || (!writers && fields.size()!=2) ||
            fields.contains("--filter") != fields.contains("--filter-by") ||
            !QStringList{"20","50","100"}.contains(fields.value("--limit","20")))
            return;
        auto next = Selection::initial(writers ? "storage writers":"storage");
        next.limit = fields.value("--limit","20").toInt();
        next.since = QString::number(from);
        next.until = QString::number(until);
        next.group = fields.value("--by");
        next.filterBy = fields.value("--filter-by");
        next.filter = fields.value("--filter");
        if (fields.contains("--whole-samples")) next.filters.insert("--whole-samples",QString());
        for (const auto &key : {"--bucket","--timezone"})
            if (selected.filters.contains(key)) next.filters[key] = selected.filters.value(key);
        const auto nextArgs = arguments(next);
        if (nextArgs.isEmpty() || nextArgs == arguments(selected)) return;
        previous.append(selected);
        if (previous.size() > 12) previous.removeFirst();
        selected = next;
        read();
    }

    void reset() {
        ++revision;
        sharedVisible=false;
        storagePage.clear();
        timerPage.clear();
        diagnosticPage.clear();
        if (review) review->reject();
        if (filterSheet) filterSheet->reject();
        report = {};
        age->hide();
        if (visit) { age->clear(); displaySource(); }
        exportFile->hide();
        notice->hide();
        body->hide();
        if (auto *old = body->takeWidget()) { old->hide(); old->deleteLater(); }
        running = checking = false;
    }

    void status(const QString &text) {
        notice->setText(text);
        notice->setVisible(!text.isEmpty());
        if (visit && !running && report.isEmpty() && !sharedVisible && isVisible()) showShared();
    }

    void enable() {
        const auto current = choice();
        const bool allowed = !running && !identity.isEmpty() && !operation().isEmpty();
        const bool editable = !saved.active();
        cache->setEnabled(allowed && !liveOnly());
        exportFile->setVisible(!report.isEmpty() && current.value("csv").toBool() && !liveOnly());
        exportFile->setEnabled(allowed);
        contact->setEnabled(allowed && direct && readableRoute() && current.value("access")!="blocked" &&
                            !current.contains("unsupportedReason"));
        refresh->setEnabled(!running);
        views->setEnabled(editable && !running && !identity.isEmpty());
        reviewAction->setVisible(!sharedOnly && !actions.isEmpty() && !identity.isEmpty());
        filters->setVisible(editable && (current.value("range").toBool() || !FleetFiltersDialog::fields(current).isEmpty()));
        filters->setEnabled(!running && !identity.isEmpty());
        filterLabel();
        exitView->setVisible(!editable);
        savedName->setVisible(!editable);
        savedName->setText(tr("%1 · %2").arg(saved.name,current.value("title").toString()));
        savedName->setToolTip(savedName->text());
        back->setVisible(!previous.isEmpty());
        sections->setVisible(!visit && editable && !choices.isEmpty());
        tools->setVisible(editable && !choices.isEmpty());
        cache->setVisible(current.contains("arguments"));
        contact->setVisible(current.contains("arguments"));
        group->setVisible(editable && !current.value("groups").toArray().isEmpty() &&
                          (selected.name!="storage writers" || report.isEmpty()));
        metric->setVisible(editable && !current.value("metrics").toArray().isEmpty());
        limit->setVisible(editable && current.value("limited").toBool());
        before->setVisible(editable && current.value("pairs").toBool());
        after->setVisible(editable && current.value("pairs").toBool());
        month->setVisible(editable && selected.name=="finance" && !current.isEmpty());
        period->setVisible(editable && current.value("range").toBool() && !selected.filters.contains("--at") &&
                           !(visit && selected.name=="storage" && !report.isEmpty()));
        QStringList lines;
        if (current.contains("arguments")) {
            auto scope = current.value("permission").toString();
            if (!scope.isEmpty()) scope[0]=scope.at(0).toUpper();
            if (planWindows()) scope = tr("Costs + insights");
            if (timerDetails()) scope = tr("Timers + insights");
            const auto state = planWindows() ? tr("checked on read") : current.value("access").toString();
            lines << tr("%1 access · %2").arg(scope,report.isEmpty() ? state:tr("authorized"));
            const auto description = current.value("description").toString();
            if (!description.isEmpty() && report.isEmpty() && !visit) lines << description;
        } else if (!current.isEmpty()) lines << current.value("reason").toString();
        if (saved.active()) {
            if (saved.liveOnly) lines << tr("Live only");
            if (!saved.detail.isEmpty()) lines << saved.detail;
            lines << tr("Exit this view to change filters or drill into a chart.");
        }
        if (!reason.isEmpty()) lines << reason;
        context->setText(lines.join("   ·   "));
        context->setVisible(!lines.isEmpty());
        if (visit) {
            const bool needsChoice=report.isEmpty() && !choices.isEmpty() && !running && selected.name!="@shared";
            reportSelector->setVisible(expanded() || needsChoice || !previous.isEmpty() || saved.active());
            reportFilters->setVisible(expanded() || needsChoice);
            optionsButton->setVisible(!identity.isEmpty());
            views->setVisible(expanded() && !identity.isEmpty() && !sharedOnly);
            accessButton->setVisible(expanded() && !identity.isEmpty());
            exportFile->setVisible(expanded() && !report.isEmpty() && current.value("csv").toBool() && !liveOnly());
            const bool inlineChecks=openDiagnosticTarget && area=="Diagnostics" && page=="Overview" &&
                                    (selected.name=="diagnose" || selected.name=="@shared");
            refresh->setVisible(expanded() || (!inlineChecks && (selected.name!="storage" || report.isEmpty())));
            visitControls();
            if (!expanded() && !needsChoice && !saved.active()) context->hide();
            displaySource();
        }
        updateStorageAccess();
        updateTimerAccess();
    }

    using Reply = std::function<void(const QJsonObject &)>;
    void ask(const QStringList &args, const QString &message, Reply done, std::function<void(QString)> failed = {}) {
        if (!isVisible()) return;
        const bool validation = message.isEmpty();
        if (!validation) { running = true; status(message); enable(); }
        auto *job = new QFutureWatcher<QJsonObject>(this);
        connect(job,&QFutureWatcher<QJsonObject>::finished,this,[this,job,ticket=revision,validation,done=std::move(done),failed=std::move(failed)] {
            const auto value = job->result();
            job->deleteLater();
            if (!isVisible() || ticket != revision) return;
            if (!validation) {
                running = false;
                notice->hide();
                enable();
                if (value.contains("error")) {
                    if (failed) failed(value.value("error").toString());
                    else status(value.value("error").toString());
                    return;
                }
            }
            done(value);
        });
        job->setFuture(QtConcurrent::run([run=query,args] { return run(args); }));
    }

    void reload() {
        const auto wanted = host.isEmpty() ? initialHost : host;
        // Only a dashboard pinned to this installation can keep its filters.
        // A temporary route change must never turn a drill into a default query.
        const bool retain=visit && dashboard.value("mode")=="managed" && dashboard.value("enrolled").toBool() &&
            host==dashboard.value("host").toString() && !selected.name.isEmpty() &&
            validID(machines->currentData(Qt::UserRole+1).toString(),32) &&
            machines->currentData(Qt::UserRole+1).toString()==dashboard.value("machineID").toString();
        const auto expected=retain ? operation() : QStringList{};
        reset();
        direct = false;
        identity.clear();
        choices = {};
        actions = {};
        if (!retain) {
            previous.clear();
            if (visit) saved={};
        }
        reason.clear();
        const QSignalBlocker quiet(machines);
        machines->clear();
        machines->addItem(tr("Choose a machine…"),"");
        if (visit) {
            host=dashboard.value("host").toString();
            if (dashboard.value("mode")!="managed" || !dashboard.value("enrolled").toBool() || !validName(host) ||
                !validID(dashboard.value("machineID").toString(),32)) {
                selected=Selection::initial("@shared");
                controls();
                status({});
                return;
            }
            machines->addItem(host,host);
            machines->setItemData(1,dashboard.value("machineID").toString(),Qt::UserRole+1);
            machines->setItemData(1,dashboard.value("role").toString(),Qt::UserRole+2);
            machines->setItemData(1,dashboard.value("platform").toString(),Qt::UserRole+3);
            machines->setCurrentIndex(1);
            selectMachine(retain,expected);
            return;
        }
        ask({"manage","list","--json"},tr("Reading cached inventory…"),[this,wanted](const auto &result) {
            const QSignalBlocker quiet(machines);
            for (const auto &v : result.value("rows").toArray()) {
                const auto row = v.toObject();
                const auto name = row.value("host").toString();
                if (!validName(name)) continue;
                const auto caption = QStringList{name,row.value("platform").toString(),row.value("state").toString()}.join(" · ");
                machines->addItem(caption,name);
                machines->setItemData(machines->count()-1,row.value("machineID").toString(),Qt::UserRole+1);
                machines->setItemData(machines->count()-1,row.value("role").toString(),Qt::UserRole+2);
                machines->setItemData(machines->count()-1,row.value("platform").toString(),Qt::UserRole+3);
            }
            const int i = machines->findData(wanted);
            if (i>0) { machines->setCurrentIndex(i); selectMachine(); }
            else {
                host.clear();
                status(machines->count()>1 ? tr("Choose a machine to read cached reports. Only a confirmed live request contacts a machine.")
                                          : tr("Connect a reporter in Fleet → Machines, then enroll it in Management."));
            }
        });
    }

    void selectMachine(bool retain=false, const QStringList &expected={}) {
        const auto name = machines->currentData().toString();
        const auto id = machines->currentData(Qt::UserRole+1).toString();
        if (!validName(name)) { reload(); return; }
        reset();
        if (saved.host!=name) saved = {};
        host = name;
        machines->setToolTip(machines->currentText());
        direct = false;
        identity.clear();
        choices = {};
        actions = {};
        reason.clear();
        if (!retain) previous.clear();
        ask({"manage","tools",name,"--json"},tr("Checking local permissions…"),[this,id,retain,expected](const auto &catalog) {
            choices = available(catalog);
            QString first, exact;
            for (const auto &raw : std::as_const(choices)) {
                const auto item = raw.toObject();
                const auto name = key(item);
                const bool active = item.contains("arguments");
                const auto section = item.value("area").toString();
                if (active && section==area) {
                    if (first.isEmpty()) first = name;
                    if (exact.isEmpty() && item.value("page")==page) exact = name;
                }
            }
            if (choices.isEmpty()) { status(tr("No report catalog is available.")); return; }
            if (visit && sharedOnly) {
                selected=Selection::initial("@shared");
            } else if (visit && !retain) {
                const auto preferred=machinePage().value("tool").toString();
                const auto item=find(preferred);
                selected=initialChoice(item.contains("arguments") ? preferred : exact);
                if (timersRequested) {
                    const auto timers=find("timers");
                    if (timers.value("permission")=="timers" && timers.contains("arguments"))
                        selected=Selection::initial("timers");
                    else {
                        sharedOnly=true;
                        selected=Selection::initial("@shared");
                    }
                } else if (waitingRequested) {
                    if (selected.name=="agents" && item.value("groups").toArray().contains("waiting") &&
                        item.value("switches").toArray().contains("--details") &&
                        !item.value("unavailableSwitches").toObject().contains("--details")) {
                        selected.group="waiting";
                        selected.filters["--details"]=QString();
                    } else {
                        sharedOnly=true;
                        selected=Selection::initial("@shared");
                    }
                }
            } else if (!visit && find(selected.name).isEmpty()) {
                if (first.isEmpty()) first = !find("storage").isEmpty() ? QStringLiteral("storage") : key(choices.first().toObject());
                selected = Selection::initial(exact.isEmpty() ? first:exact);
            } else if (!visit) selected = Selection::initial(selected.name); // Never carry private group IDs to another machine.
            if (catalog.value("host")==host && catalog.value("enrolled").toBool() &&
                validID(id,32) && catalog.value("machineID")==id) {
                identity = id;
                actions = catalog.value("actions").toArray();
                direct = catalog.value("controlRoute").toBool() && readableRoute();
            } else if (visit) {
                visit->stop();
                choices={};
                previous.clear();
                saved={};
                selected=Selection::initial("@shared");
                controls();
                status(tr("Access changed. Refresh the machine list to check this installation."));
                return;
            }
            if (retain && selected.name!="@shared" &&
                (choice().isEmpty() || (!expected.isEmpty() && operation()!=expected))) {
                previous.clear();
                saved={};
                selected=Selection::initial("@shared");
                controls();
                status(tr("The selected report or its filters are unavailable. Choose another report."));
                return;
            }
            if (!direct) reason = catalog.value("reason").toString(tr("Check enrollment and the machine identity in Fleet management."));
            read();
        });
    }

    void controls() {
        const QSignalBlocker a(tools), b(period), c(group), d(metric), e(month), f(limit), g(sections);
        const auto current = choice().value("area").toString();
        QStringList areas;
        for (const auto &entry : Dashboard::sections()) areas << QString::fromLatin1(entry.name);
        QStringList categories;
        tools->clear();
        sections->clear();
        if (visit) tools->addItem(tr("Shared report"),"@shared");
        for (const auto &raw : std::as_const(choices)) {
            const auto item = raw.toObject();
            const auto section = item.value("area").toString();
            if (!categories.contains(section)) categories << section;
            if (!visit && section!=current) continue;
            const auto title = item.value("title").toString(item.value("name").toString());
            const auto label = !item.contains("arguments") ? tr("Restricted · %1").arg(title) :
                section==title ? item.value("page").toString(title) : title;
            tools->addItem(label,key(item));
        }
        for (const auto &name : std::as_const(areas)) if (categories.contains(name)) sections->addItem(name);
        for (const auto &name : std::as_const(categories)) if (!areas.contains(name)) sections->addItem(name);
        sections->setCurrentText(current);
        tools->setCurrentIndex(tools->findData(selected.name));
        tools->setToolTip(tools->currentText());
        period->clear();
        for (const auto &item : QStringList{"1h","6h","24h","7d","30d","90d"}) period->addItem(item,item);
        if (!selected.until.isEmpty()) { period->addItem(tr("Selection"),QString()); period->setCurrentIndex(period->count()-1); }
        else period->setCurrentIndex(period->findData(selected.since));
        period->setToolTip(selected.interval());
        const auto entry = choice();
        group->clear(); metric->clear();
        group->addItems(strings(entry.value("groups")));
        metric->addItems(strings(entry.value("metrics")));
        if (!selected.group.isEmpty()) group->setCurrentText(selected.group);
        if (!selected.metric.isEmpty()) metric->setCurrentText(selected.metric);
        month->setCurrentIndex((std::max)(0,month->findData(selected.month)));
        limit->setCurrentIndex(limit->findData(selected.limit));
        before->setPlaceholderText(selected.modelComparison() ? tr("Before ID") : tr("Before · 1.0"));
        after->setPlaceholderText(selected.modelComparison() ? tr("After ID") : tr("After · 1.1"));
        before->setAccessibleName(selected.modelComparison() ? tr("Earlier revision ID") : tr("Earlier runtime version"));
        after->setAccessibleName(selected.modelComparison() ? tr("Later revision ID") : tr("Later runtime version"));
        before->setText(selected.before);
        after->setText(selected.after);
        enable();
    }

    QString quotaFocus() const {
        if (!body->widget()) return {};
        const auto *table=body->widget()->findChild<QTableWidget *>("machineUsageTable");
        const auto *cell=table ? table->item(table->currentRow(),2) : nullptr;
        return cell ? cell->data(Qt::UserRole).toString() : QString();
    }
    void restoreQuotaFocus(const QString &key) {
        if (key.isEmpty() || !body->widget()) return;
        auto *table=body->widget()->findChild<QTableWidget *>("machineUsageTable");
        if (!table) return;
        for (int i=0;i<table->rowCount();++i)
            if (const auto *item=table->item(i,2); item && item->data(Qt::UserRole)==key) {
                table->setCurrentCell(i,0);
                return;
            }
    }
    bool renewAllowances(const QString &next,const QString &previousRevision={}) {
        if (next.isEmpty() || sharedVisible || (selected.name!="quotas" && selected.name!="accounts" && !planWindows()))
            return false;
        const auto prior=report.value("fleet").toObject().value("quotaRevision").toString(previousRevision);
        if (prior.isEmpty() || prior==next) return false;
        // Keep the selected account but never repeat an explanation or a
        // dual-scope finance request automatically. read() retires the old
        // widgets and pending replies before consulting the current route.
        if (!saved.active()) selected.filters.remove("--explain");
        read({},next=="offline",{},false,quotaFocus(),next);
        return true;
    }
    void read(const QStringList &approved = {}, bool cacheOnly = false, const QString &fallback = {},
              bool explainRequested = false,QString focus={},QString quotaRevision={}) {
        reset();
        controls();
        if (visit && selected.name=="@shared") { status({}); return; }
        const auto problem = FleetFiltersDialog::issue(choice(),selected.filters,selected.group,selected.metric,
                                                       selected.since,selected.until);
        if (!problem.isEmpty()) { status(problem); return; }
        if (!saved.active() && choice().value("pairs").toBool() && !pairReady(selected)) {
            status(pairHint());
            return;
        }
        const auto args = operation();
        if (saved.active() && args.isEmpty()) {
            status(tr("This view belongs to a different installation or report. Exit the view to choose a report."));
            return;
        }
        if (identity.isEmpty() || args.isEmpty()) { if (visit) status({}); return; }
        if (selected.name=="timers" && choice().value("access")=="blocked" && choice().contains("unsupportedReason")) {
            status(choice().value("unsupportedReason").toString());
            return;
        }
        if (liveOnly() && approved.isEmpty()) {
            status(planWindows() ? tr("Plan windows require costs and insights access. Review a live read to see them.") :
                   tr("This selection requires a new system sample. Review a live read to request it."));
            return;
        }
        if (!approved.isEmpty() && (!direct || !readableRoute() || args != approved)) {
            if (visit) status(tr("The active report or its route has changed. Refresh before reviewing a live read."));
            return;
        }
        // An investigation needs a deliberate selection, even during a live visit.
        const bool automatic=!cacheOnly && approved.isEmpty() && !timerDetails() && autoRead() &&
            (explainRequested || !selected.filters.contains("--explain"));
        const QString source = approved.isEmpty() && !automatic ? "cached":"live";
        auto request = QStringList{"manage"} + args;
        request << "--expected-id" << identity << "--source" << source << "--json";
        const auto prompt = source=="cached" ? tr("Reading local cache…") : tr("Reading %1 over restricted SSH…").arg(host);
        if (source=="live") lastLive=QDateTime::currentSecsSinceEpoch();
        ask(request,prompt,[this,source,fallback,focus,quotaRevision](const auto &value) {
            const auto info = value.value("fleet").toObject();
            const auto now = QDateTime::currentSecsSinceEpoch();
            const auto stamp = info.value("sampledAt").toInteger();
            if (!saved.matches(value) || info.value("host")!=host || info.value("machineID")!=identity ||
                info.value("source")!=source || info.value("expiresAt").toInteger()<=now ||
                (planWindows() && (source!="live" || info.value("permissions").toArray()!=QJsonArray{"costs","insights"})) ||
                info.value("permission")!=choice().value("permission") ||
                stamp<=0 || stamp>now+10 || value.value("tool")!=selected.name) {
                if (visit) visit->stop();
                status(tr("Report expired or did not match this machine and tool. Check access and try again."));
                return;
            }
            if (!quotaRevision.isEmpty() && info.value("quotaRevision")!=quotaRevision) {
                status(tr("This report predates the current allowance. Refresh for a matching reading."));
                return;
            }
            const bool whole = saved.active() ? saved.wholeSamples : selected.filters.contains("--whole-samples");
            if (selected.name=="storage writers" && !DiskWidgets::WriterRoute::matchesSampling(value,whole)) {
                status(tr("The writer report used a different sampling mode. Refresh with a compatible reporter."));
                return;
            }
            if (selected.name=="quotas") {
                auto expected=saved.explanationFilters;
                if (!saved.active() && selected.filters.contains("--explain"))
                    for (auto it=selected.filters.cbegin();it!=selected.filters.cend();++it) expected[it.key()]=it.value();
                const auto actual=value.value("selections").toObject();
                if ((!expected.isEmpty() || actual.contains("--explain")) &&
                    (actual!=expected || info.value("permission")!="insights")) {
                    status(tr("This explanation did not match the selected allowance and access scope."));
                    return;
                }
            }
            if (selected.name=="timers") {
                auto expected=saved.timerFilters;
                if (!saved.active()) for (auto it=selected.filters.cbegin();it!=selected.filters.cend();++it)
                    expected[it.key()]=it.value();
                const bool conditions=timerDetails();
                const auto scopes=info.value("permissions").toArray();
                bool valid=info.value("permission")=="timers" && value.value("rows").isArray() &&
                    value.value("selections").toObject()==expected && value.value("includesConditions")==conditions &&
                    (!conditions || (scopes.size()==2 && scopes.contains("timers") && scopes.contains("insights")));
                for (const QJsonValue row : value.value("rows").toArray()) {
                    if (!validID(row["id"].toString(),32) || row.toObject().contains("name") ||
                        (expected.contains("--timer") && row["id"]!=expected.value("--timer")) ||
                        (!conditions && (row["mode"]=="condition" || row["watch"].isObject() || row["observation"].isObject())))
                        valid=false;
                }
                if (!valid) {
                    status(tr("The timer report did not match the requested access or timer."));
                    return;
                }
            }
            report = value;
            if (!selected.filter.isEmpty() || !saved.filter.isEmpty()) {
                report["filter"] = saved.active() ? saved.filter : selected.filter;
                report["filterBy"] = saved.active() ? saved.filterBy : selected.filterBy;
            }
            nextCheck = now + 15;
            enable();
            render();
            restoreQuotaFocus(focus);
            tick();
            if (info.value("quotaSuperseded").toBool()) status(tr("A newer allowance was reported. Refresh for a current estimate."));
            else if (!fallback.isEmpty()) status(fallback);
        },[this,automatic,fallback,focus,quotaRevision](const QString &error) {
            if (automatic) {
                visit->stop();
                // A failed request may be a withdrawn grant. Do not retry a
                // live request using the receipt that preceded the failure.
                const auto scope=choice().value("permission");
                for (qsizetype i=0;i<choices.size();++i) {
                    auto item=choices.at(i).toObject();
                    if (item.value("permission")==scope && item.value("access")=="authorized") {
                        item["access"]="unknown";
                        choices.replace(i,item);
                    }
                }
                read({},true,tr("Live read unavailable. %1").arg(error),false,focus,quotaRevision);
                return;
            }
            status(fallback.isEmpty() ? error : fallback);
        });
    }

    void liveReview() {
        if (!contact->isEnabled() || !isVisible() || review) return;
        const auto ticket = revision;
        const auto args = operation();
        if (args.isEmpty()) return;
        const auto item = choice();
        QStringList lines{tr("Machine · %1").arg(host),tr("Installation · %1").arg(identity),
                          item.value("description").toString()};
        if (planWindows()) lines << tr("Includes 5-hour and 7-day windows from the reporter’s recorded readings.");
        else if (timerDetails()) lines << tr("Includes watched conditions and observations. Timer labels stay on the reporter.");
        else if (liveOnly()) lines << tr("Takes a new one-time system sample. This report is available only by live read.");
        if (saved.active()) {
            lines << tr("Saved view · %1").arg(saved.name);
            if (!saved.detail.isEmpty()) lines << saved.detail;
        } else if (item.value("range").toBool() && !selected.filters.contains("--at"))
            lines << tr("Period · %1").arg(selected.interval());
        if (!selected.group.isEmpty()) lines << tr("Group · %1").arg(selected.group);
        if (!selected.month.isEmpty()) lines << tr("Month · %1").arg(selected.month);
        if (!selected.metric.isEmpty()) lines << tr("Metric · %1").arg(selected.metric);
        if (!selected.before.isEmpty()) lines << (selected.modelComparison() ? tr("Model revision · %1 to %2") :
                                                tr("Runtime · %1 to %2")).arg(selected.before,selected.after);
        for (auto it=selected.filters.cbegin(); it!=selected.filters.cend(); ++it)
            lines << it.key().mid(2) + (it.value().isEmpty() ? QString() : " · " + it.value());
        if (!saved.active() && item.value("limited").toBool()) lines << tr("Limit · %1").arg(selected.limit);
        if (!selected.filter.isEmpty()) lines << tr("Includes the selected private group ID.");
        const auto permission = planWindows() ? tr("costs and insights") : timerDetails() ? tr("timers and insights") :
                                item.value("permission").toString();
        const auto purpose = planWindows() ? tr("costs and masked subscription quotas") :
            selected.name=="timers" ? tr("recorded timers and expiration status") :
            permission=="storage" ? tr("drive readings, folder sizes and masked write activity") :
            permission=="costs" ? tr("cost estimates, bills, prices and budgets") : tr("activity, usage, quotas and diagnostics");
        lines << tr("The owner must explicitly grant this controller %1 access on %2 for %3. History sharing alone does not grant it. "
                    "Confirm to read this report once over restricted SSH.").arg(permission,host,purpose);
        lines << (planWindows() ? tr("The request is audited. The reply is not cached and no provider is contacted.") :
                  liveOnly() ? tr("The sample is excluded from the cache. The request is audited.") :
                  tr("This computer caches the reply with expiring access. This read cannot change settings or start a folder scan."));
        auto *box = new QMessageBox(QMessageBox::Question,tr("Read %1 from %2?").arg(item.value("title").toString(),host),
                                    {},QMessageBox::Cancel|QMessageBox::Yes,this);
        review = box;
        box->setAttribute(Qt::WA_DeleteOnClose);
        box->setTextFormat(Qt::PlainText);
        box->setText(lines.join('\n'));
        box->button(QMessageBox::Yes)->setText(tr("Read from %1").arg(host));
        box->setDefaultButton(QMessageBox::Cancel);
        box->setEscapeButton(QMessageBox::Cancel);
        const auto end = QDateTime::currentSecsSinceEpoch()+120;
        connect(box,&QDialog::finished,this,[this,box,ticket,args,end](int code) {
            if (box!=review) return;
            review.clear();
            if (code==QMessageBox::Yes && ticket==revision && isVisible() && contact->isEnabled()
                && QDateTime::currentSecsSinceEpoch()<end) read(args);
        });
        QTimer::singleShot(120000,box,&QDialog::reject);
        box->open();
    }

    // Destination paths stay in the controller. Revalidate the exact cache
    // record after the file chooser closes, including the saved revision.
    void exportCSV() {
        if (!isVisible() || !exportFile->isEnabled() || !choice().value("csv").toBool() ||
            liveOnly() || report.isEmpty() || running) return;
        const auto ticket = revision;
        const auto args = operation();
        const auto observed = report.value("fleet").toObject();
        if (args.isEmpty() || observed.value("expiresAt").toInteger()<=QDateTime::currentSecsSinceEpoch()) return;
        const auto filename = "AgentMeter-" + QString(selected.name).replace(' ','-') + ".csv";
        const auto path = destination ? destination(this,filename) :
            QFileDialog::getSaveFileName(this,tr("Export cached report with machine alias and installation ID"),
                                         filename,tr("CSV files (*.csv)"));
        if (path.isEmpty() || ticket!=revision || !isVisible() || args!=operation()) return;
        const auto command = QStringList{"manage"} + args + QStringList{"--expected-id",identity,"--source","cached","--csv"};
        ask(command,tr("Checking the cached report…"),[this,observed,path](const auto &result) {
            const auto latest = result.value("fleet").toObject();
            const auto bytes = result.value("csv").toString().toUtf8();
            if (bytes.isEmpty() || !saved.matches(result) || result.value("tool")!=selected.name ||
                latest.value("host")!=host || latest.value("machineID")!=identity || latest.value("source")!="cached" ||
                latest.value("permission")!=choice().value("permission") ||
                latest.value("sampledAt")!=observed.value("sampledAt") ||
                latest.value("expiresAt")!=observed.value("expiresAt") ||
                latest.value("expiresAt").toInteger()<=QDateTime::currentSecsSinceEpoch()) {
                status(tr("The cached report changed or expired. Read the cache again before exporting."));
                return;
            }
            QSaveFile file(path);
            if (!file.open(QIODevice::WriteOnly) || file.write(bytes)!=bytes.size() || !file.commit()) {
                status(tr("The CSV could not be saved. Check the destination and available space."));
                return;
            }
            status(tr("Saved the displayed report as CSV."));
        });
    }

    void tick() {
        if (visit) {
            if (direct && !readableRoute()) {
                direct=false;
                visit->stop();
                enable();
            }
            visitControls();
        }
        if (report.isEmpty()) return;
        const auto meta = report.value("fleet").toObject();
        const auto expires = meta.value("expiresAt").toInteger();
        const auto now = QDateTime::currentSecsSinceEpoch();
        const auto sampled = meta.value("sampledAt").toInteger();
        if (now>=expires || now+10<sampled) {
            if (visit) visit->stop();
            reset();
            enable();
            status(tr("Report access expired. Check the grant before reading again."));
            return;
        }
        // A new reply can contain a process measurement already near its
        // freshness cutoff. Grant expiry still governs display access.
        const auto observed = meta.value("observedAt").toInteger(sampled);
        const auto cutoff = meta.value("freshUntil").toInteger(sampled+151);
        const auto seconds = qMax<qint64>(0,now-observed);
        const auto stale = meta.value("stale").toBool() || now>=cutoff || observed>now+5 || now-sampled>150;
        const auto text = seconds>=60 ? tr("%1 min ago").arg(seconds/60) :
                          Dashboard::accessibility.quietLiveUpdates ? tr("Less than a minute ago") : tr("%1 s ago").arg(seconds);
        QStringList parts{meta.value("source")=="live" ? tr("Live read"):tr("Cache"),host,
                          stale ? tr("Stale · %1").arg(text) : text};
        const auto partial = report.value("display").toObject().value("partial").toBool();
        if (partial) parts << tr("Partial coverage");
        const auto end = QDateTime::fromSecsSinceEpoch(expires);
        const auto expiry = end.date()==QDate::currentDate() ? QLocale().toString(end.time(),QLocale::ShortFormat) : moment(expires);
        parts << tr("Expires %1").arg(expiry);
        age->setText(parts.join(" · "));
        const auto style = "font-weight:600;color:" + (stale || partial ? Dashboard::warning : Dashboard::activeColor()).name();
        if (age->styleSheet()!=style) age->setStyleSheet(style);
        auto detail = tr("Captured %1 · %2 · AgentMeter %3").arg(moment(sampled),
                            meta.value("platform").toString(),meta.value("version").toString());
        if (meta.contains("observedAt")) detail.prepend(tr("Observed %1 · ").arg(moment(observed)));
        age->setToolTip(detail);
        if (visit) displaySource(); else age->show();
        updateRestoreButtons(now);
        updateStorageAccess();
        if (now<nextCheck || checking) return;
        nextCheck = now + 15;
        checking = true;
        // Revalidate local policy before any opted-in resource refresh.
        // This check never renews a grant.
        ask({"manage","tools",host,"--json"},{},[this,expires](const auto &latest) {
            checking = false;
            QJsonObject access;
            bool detailsGrant=!timerDetails();
            for (const auto &raw : latest.value("tools").toArray()) {
                const auto entry = raw.toObject();
                if (entry.value("name")==selected.name) access=entry;
                if (entry.value("permission")=="insights" && entry.value("access")=="authorized" &&
                    entry.value("expiresAt").toInteger()>=expires) detailsGrant=true;
            }
            const bool cachedGrant = access.value("access")=="authorized" && access.value("expiresAt").toInteger()>=expires;
            const bool ephemeral = liveOnly() && access.value("access")=="unknown" &&
                                   report.value("fleet").toObject().value("source")=="live";
            if (latest.value("host")!=host || !latest.value("enrolled").toBool() ||
                latest.value("machineID")!=identity || !detailsGrant || (!cachedGrant && !ephemeral)) {
                if (visit) visit->stop();
                reset();
                direct = false;
                enable();
                status(tr("Report access changed. Refresh the machine list to check permissions."));
                return;
            }
            direct = latest.value("controlRoute").toBool() && readableRoute();
            if (visit && !direct) visit->stop();
            actions = latest.value("actions").toArray();
            updateRestoreButtons(QDateTime::currentSecsSinceEpoch());
            reason = direct ? QString() : latest.value("reason").toString(tr("Cached reads only."));
            choices = available(latest);
            enable();
            if (renewAllowances(latest.value("quotaRevision").toString())) return;
            if (visit && visit->active() && !review && !filterSheet && !running && lastLive>0 &&
                choice().value("access")=="authorized" &&
                (selected.name=="impact live" || selected.name=="disk live") &&
                QDateTime::currentSecsSinceEpoch()-lastLive>=60 && autoRead()) read();
        });
    }

    static QLabel *label(const QString &value) {
        auto *line = new QLabel;
        line->setTextFormat(Qt::PlainText);
        line->setWordWrap(true);
        line->setSizePolicy(QSizePolicy::Ignored,QSizePolicy::Preferred);
        line->setTextInteractionFlags(Qt::TextSelectableByMouse|Qt::TextSelectableByKeyboard);
        line->setText(value);
        return line;
    }

    QWidget *table(const QJsonObject &display, bool shared=false) {
        auto *page = new QWidget;
        page->setObjectName("fleetToolTable");
        auto *layout = new QVBoxLayout(page);
        layout->setSpacing(10);
        auto *title = label(display.value("title").toString(tr("Report")));
        title->setObjectName("heading");
        layout->addWidget(title);
        const auto subtitle = display.value("subtitle").toString();
        if (!subtitle.isEmpty()) layout->addWidget(label(subtitle));
        for (const auto &n : display.value("notes").toArray()) {
            auto *note = label(n.toString());
            note->setObjectName("subtle");
            layout->addWidget(note);
        }
        const auto rows = display.value("rows").toArray();
        const bool allowed = canManage();
        bool explanation = false;
        if (rows.isEmpty()) layout->addWidget(label(tr("No measurements in this report.")));
        else {
            auto *grid = new QGridLayout;
            grid->setHorizontalSpacing(18);
            grid->setVerticalSpacing(12);
            grid->setColumnStretch(0,3);
            grid->setColumnStretch(1,2);
            grid->setColumnStretch(2,5);
            const QStringList titles{tr("Measurement"),tr("Value"),tr("Evidence")};
            for (int i=0; i<titles.size(); ++i) {
                auto *caption = label(titles.at(i));
                caption->setObjectName("subtle");
                grid->addWidget(caption,0,i);
            }
            int line = 1;
            for (const auto &raw : rows) {
                const auto row = raw.toObject();
                auto *name = label(row.value("title").toString(tr("—")));
                auto *number = label(row.value("value").toString(tr("—")));
                auto *detail = label(row.value("note").toString());
                number->setStyleSheet("font-weight:600;color:"+Dashboard::activeColor().name());
                detail->setObjectName("subtle");
                number->setAccessibleName(name->text()+" · "+number->text());
                grid->addWidget(name,line,0);
                grid->addWidget(number,line,1);
                grid->addWidget(detail,line,2);
                ++line;
                if (shared) continue;
                for (bool scan : {false,true}) {
                    const auto action = FleetToolAction::from(row,report,scan);
                    if (action.operation.isEmpty()) continue;
                    const bool backup = action.operation=="restore-index" || action.operation=="restore-finance";
                    if ((backup || !allowed) && !explanation) {
                        const auto title = action.operation=="restore-finance" ? tr("Cost backups") : tr("Archive status");
                        auto *warning = label(backup ? tr("Restore uses a fresh %1 report. ").arg(title) +
                            FleetToolAction::adminHelp(action.operation) :
                            tr("Actions require an operator enrollment, a fresh connection and separate permission."));
                        warning->setObjectName("subtle");
                        layout->addWidget(warning);
                        explanation = true;
                    }
                    auto *button = new QPushButton(action.title);
                    button->setObjectName(backup ? "fleetToolRestore" : scan ? "fleetToolFolderScan":"fleetToolPrefill");
                    if (backup) button->setProperty("backupUntil",action.expires);
                    button->setEnabled(canManage(action.operation) && action.expires>QDateTime::currentSecsSinceEpoch());
                    if (action.cost) detail->setText(detail->text()+tr("\nRequires insights, incident-control, costs and costs-control."));
                    button->setToolTip(tr("Open a prefilled Fleet action for review. No request is sent yet."));
                    grid->addWidget(button,line++,2,Qt::AlignLeft);
                    connect(button,&QPushButton::clicked,this,[this,action,ticket=revision] {
                        if (ticket==revision && isVisible() && canManage(action.operation) && identity==action.machineID && host==action.host &&
                            action.expires>QDateTime::currentSecsSinceEpoch()) {
                            handoff = action;
                            leave(true);
                        }
                    });
                }
            }
            layout->addLayout(grid);
        }
        layout->addStretch();
        return page;
    }

    Dashboard::Usage::Explain explainQuota() {
        const auto item=choice();
        if (selected.name!="quotas" || saved.active() || selected.filters.contains("--explain") ||
            !item.value("switches").toArray().contains("--explain") ||
            item.value("unavailableSwitches").toObject().contains("--explain") ||
            item.value("permission")!="insights" || item.value("access")=="blocked") return {};
        return [this,ticket=revision](const QString &account,int minutes) {
            const auto now=QDateTime::currentSecsSinceEpoch();
            const auto meta=report.value("fleet").toObject();
            if (ticket!=revision || !isVisible() || running || saved.active() || !validID(account,32) ||
                selected.name!="quotas" || meta.value("host")!=host || meta.value("machineID")!=identity ||
                meta.value("permission")!="insights" || meta.value("expiresAt").toInteger()<=now ||
                meta.value("freshUntil").toInteger()<=now || meta.value("stale").toBool()) return;
            bool match=false;
            const auto parts=report.value("display")["usage"]["sections"].toArray();
            for (const QJsonValue part : parts) for (const QJsonValue row : part["paceRows"].toArray())
                if (row["account"]==account && row["minutes"].toInt()==minutes) {
                    const auto end=QuotaPace::validUntil(row.toObject());
                    if (!end || end>now) match=true;
                }
            if (!match) return;
            auto scoped=selected;
            scoped.group=minutes==300 ? "5h":"7d";
            scoped.filters["--account"]=account;
            scoped.filters["--explain"]=QString();
            if (arguments(scoped).isEmpty()) return;
            previous.append(selected);
            if (previous.size()>12) previous.removeFirst();
            selected=scoped;
            read({},false,{},true);
        };
    }
    QWidget *machineView(bool shared) {
        const auto pageData=machinePage();
        auto payload=shared ? QJsonObject{{"display",pageData},{"sharedReport",true}} : report;
        payload["hostReport"]=dashboard.value("sharedReport");
        payload["machinePage"]=pageData;
        payload["summaryHost"]=dashboard.value("host");
        payload["summaryMachineID"]=dashboard.value("machineID");
        const auto choose=[this,ticket=revision,shared](const QString &name,const QString &by) {
            if (shared || revision!=ticket || !isVisible() || saved.active() || running) return;
            const auto item=find(name);
            if (!item.contains("arguments") || !matchesPage(item) ||
                (!by.isEmpty() && !item.value("groups").toArray().contains(by))) return;
            previous.clear();
            selected=selected.name==name ? selected : initialChoice(name);
            if (!by.isEmpty()) { selected.clearPair(); selected.group=by; }
            read();
        };
        if (area=="Activity" || area=="Performance" || area=="Storage") {
            const auto focus=[this,ticket=revision,shared](const QString &token) {
                if (shared || ticket!=revision || !isVisible() || running || saved.active() || !validID(token,32) ||
                    report.value("fleet").toObject().value("expiresAt").toInteger()<=QDateTime::currentSecsSinceEpoch()) return;
                const auto rows=report.value("display").toObject().value("activity").toObject().value("rows").toArray();
                bool match=false;
                for (const auto &row : rows) if (row.toObject().value("selector")==token) { match=true; break; }
                if (!match) return;
                auto scoped=selected;
                if (scoped.name=="tree") {
                    scoped.filters.remove("--state");
                    scoped.filters.remove("--offset");
                    scoped.filters["--root"]=token;
                } else if (scoped.name=="agents") scoped.filters["--session"]=token;
                else if (scoped.name=="impact live" || scoped.name=="disk live") scoped.filters["--pid"]=token;
                else return;
                if (arguments(scoped).isEmpty() || arguments(scoped)==arguments(selected)) return;
                previous.append(selected);
                if (previous.size()>12) previous.removeFirst();
                selected=scoped;
                read();
            };
            const auto at=[this,ticket=revision,shared](qint64 stamp) {
                if (shared || ticket!=revision || !isVisible() || running || saved.active() || stamp<=0 ||
                    (selected.name!="impact" && selected.name!="disk") ||
                    report.value("fleet").toObject().value("expiresAt").toInteger()<=QDateTime::currentSecsSinceEpoch()) return;
                bool match=false;
                for (const auto &row : report.value("series").toArray())
                    if (row.toObject().value("sampleEnd").toInteger()==stamp) { match=true; break; }
                if (!match) return;
                auto scoped=initialChoice(selected.name);
                scoped.filters["--at"]=QString::number(stamp);
                if (arguments(scoped).isEmpty() || arguments(scoped)==arguments(selected)) return;
                previous.append(selected);
                if (previous.size()>12) previous.removeFirst();
                selected=scoped;
                read();
            };
            activityPanel=Dashboard::machineActivity(body,area,page,payload,choose,focus,at);
            return activityPanel;
        }
        if (area=="Usage") return Dashboard::machineUsage(body,area,page,payload,choose,explainQuota());
        if (visit && openDiagnosticTarget && area=="Diagnostics" && page=="Overview" &&
            (shared || selected.name=="diagnose")) {
            auto *panel=Dashboard::machineDiagnostics(body,dashboard,payload,diagnosticQuery);
            if (!panel) return nullptr;
            diagnosticPage=panel;
            panel->actions.cacheOnly=visit->cachedOnly;
            if (!shared && !saved.active()) panel->chooseReport=choose;
            panel->openTarget=[this,ticket=revision](const QString &target) {
                if (ticket==revision && isVisible() && openDiagnosticTarget) openDiagnosticTarget(target);
            };
            panel->viewAccess=[this,ticket=revision] {
                if (ticket==revision && isVisible() && openDiagnosticTarget) openDiagnosticTarget("access");
            };
            return panel;
        }
        if (!shared && selected.name=="accounts" &&
            Dashboard::Usage::paceSection(payload.value("display")["usage"]["sections"].toArray())>=0)
            return Dashboard::machineUsage(body,"Usage","Quotas",payload,{});
        auto *extra=Dashboard::machineExtras(body,area,page,payload,choose);
        if (extra && area=="Local AI" && page=="Overview" && openPerformance) {
            auto *layout=static_cast<QVBoxLayout *>(extra->layout());
            auto *box=new QWidget(extra);
            runtimePower=box;
            auto *stack=new QVBoxLayout(box);
            stack->setContentsMargins(0,0,0,0);
            layout->insertWidget(0,box);
            updateRuntimePower();
        }
        return extra;
    }
    void updateRuntimePower() {
        if (!runtimePower || !openPerformance) return;
        const auto panel=dashboard.value("pages")["Performance/Performance"]["activity"].toObject();
        auto *layout=runtimePower->layout();
        while (auto *item=layout->takeAt(0)) {
            if (auto *widget=item->widget()) { widget->hide(); widget->deleteLater(); }
            delete item;
        }
        const bool available=!panel.value("power").toObject().isEmpty();
        if (available) layout->addWidget(new Dashboard::MachinePowerPanel(runtimePower,panel,openPerformance));
        runtimePower->setVisible(available);
    }
    void focusFinding() {
        if (pendingFinding<0 || !visit || !isVisible() || !body->widget()) return;
        const int index=std::exchange(pendingFinding,-1);
        if (QApplication::focusWidget() && QApplication::focusWidget()!=findingFocus) return;
        QWidget *reading=nullptr;
        for (auto *tile : body->widget()->findChildren<QWidget *>()) {
            if (!tile->isVisible() || !tile->property("performance").toBool() ||
                tile->property("metricIndex").toInt()!=index || tile->focusPolicy()==Qt::NoFocus) continue;
            const auto scope=tile->property("scope").toString();
            if (scope=="host") {reading=tile; break;}
            // Older or partial reports may include AI readings only.
            if (scope=="ai") reading=tile;
        }
        if (!reading) return;
        reading->setFocus(Qt::OtherFocusReason);
        body->ensureWidgetVisible(reading);
    }
    void showShared() {
        if (!visit || !isVisible() || !report.isEmpty()) return;
        const auto info=machinePage();
        auto *screen=info.isEmpty() ? nullptr : machineView(true);
        if (!screen) screen=info.isEmpty() ? static_cast<QWidget *>(label(
            tr("No shared measurements are available for this view. Check the selected machine and Fleet access."))) :
            table(info,true);
        screen->setProperty("machineSharedReport",true);
        body->setWidget(screen);
        body->show();
        screen->show();
        sharedVisible=true;
        focusFinding();
    }
    QSet<QString> storageActions() const {
        QSet<QString> allowed;
        if (!visit || !canManage() || report.value("fleet").toObject().value("host")!=host ||
            report.value("fleet").toObject().value("machineID")!=identity ||
            FleetToolAction::overviewScanUntil(report)<=QDateTime::currentSecsSinceEpoch()) return allowed;
        for (const auto &raw : actions) {
            const auto item=raw.toObject();
            const auto name=item.value("name").toString();
            const auto scopes=item.value("requiresAll").toArray();
            if (item.value("required")=="storage-control" && item.value("eligibleRole").toBool() &&
                item.value("requiresPreview").toBool() && scopes.size()==2 &&
                scopes.contains("storage") && scopes.contains("storage-control") &&
                (FleetToolAction::shortcuts().contains(name) || name=="folder-schedule")) allowed.insert(name);
        }
        return allowed;
    }
    void updateStorageAccess() {
        if (!storagePage) return;
        storagePage->setScanReviewAvailable(canReviewFolderScan());
        if (visit) storagePage->setManagedActions(storageActions());
    }
    void storageControls() {
        const auto ticket=revision;
        const auto update=[this,ticket](QString start,QString end) {
            if (ticket!=revision || !isVisible() || saved.active() || running) return;
            if (end.isEmpty() && !QStringList{"24h","7d","30d","90d","1h","6h"}.contains(start)) return;
            if (!end.isEmpty() && (QString::number(start.toLongLong())!=start || QString::number(end.toLongLong())!=end)) return;
            auto next=selected;
            next.since=start;
            next.until=end;
            if (next.filters.value("--bucket")=="hour" && (start=="90d" ||
                (!end.isEmpty() && end.toLongLong()-start.toLongLong()>31*86400))) next.filters.remove("--bucket");
            if (arguments(next).isEmpty()) { status(tr("Choose a past period of up to 90 days.")); return; }
            previous.clear();
            selected=next;
            read();
        };
        const auto prefill=[this,ticket](QString op,QString id) {
            if (ticket!=revision || !isVisible() || !storageActions().contains(op)) return;
            QString title=FleetToolAction::shortcuts().value(op);
            if (op=="folder-schedule") {
                const auto row=FleetToolAction::from({{"actionKind","folder"},{"actionID",id}},report,true);
                if (row.operation!="folder-scan" || row.host!=host || row.machineID!=identity) return;
                title=tr("Schedule folder scan");
            } else if (!id.isEmpty()) return;
            handoff={host,identity,id,op,title,FleetToolAction::overviewScanUntil(report)};
            leave(true);
        };
        storagePage->setManagedControls(selected.since,selected.until,update,prefill);
        if (!previous.isEmpty() && previous.last().name=="storage")
            storagePage->setManagedBack([this,ticket] {
                if (ticket!=revision || !isVisible() || previous.isEmpty()) return;
                selected=previous.takeLast();
                read();
            });
    }
    void updateTimerAccess() {
        if (!timerPage) return;
        timerPage->setOnline(direct && readableRoute());
        QSet<QString> enabled;
        if (!saved.active() && report.value("fleet").toObject().value("machineID")==identity)
            for (const auto *op : {"timer-set","timer-check-in","timer-cancel","timer-acknowledge"})
                if (canManage(op)) enabled.insert(op);
        timerPage->setAllowed(enabled);
    }
    QWidget *timers() {
        auto *container=new QWidget;
        auto *layout=new QVBoxLayout(container);
        layout->setContentsMargins(0,0,0,0);
        timerPage=new Dashboard::Watchdogs::Panel(container,true);
        timerPage->display(report);
        timerPage->action=[this,ticket=revision](const QString &op,const QJsonObject &row) {
            if (ticket!=revision || saved.active() || !isVisible() || !canManage(op)) return;
            const auto action=FleetToolAction::timer(op,row,report);
            if (action.host!=host || action.machineID!=identity || action.operation!=op) return;
            handoff=action;
            leave(true);
        };
        layout->addWidget(timerPage,1);
        updateTimerAccess();
        if (!saved.active() && !timerDetails() && choice().value("switches").toArray().contains("--details") &&
            !choice().contains("unsupportedReason") &&
            !choice().value("unavailableSwitches").toObject().contains("--details")) {
            auto *include=new QPushButton(tr("Include condition timers…"));
            include->setObjectName("includeConditionTimers");
            include->setToolTip(tr("Requires timers and insights access on the selected machine."));
            layout->addWidget(include,0,Qt::AlignLeft);
            connect(include,&QPushButton::clicked,this,[this,ticket=revision] {
                if (ticket!=revision || !isVisible() || running || review || filterSheet) return;
                auto next=selected;
                next.filters["--details"]=QString();
                if (arguments(next).isEmpty()) return;
                previous.append(selected);
                selected=next;
                if (direct && readableRoute() && (!visit || !visit->cachedOnly)) {
                    reset();
                    controls();
                    liveReview();
                } else read({},true);
            });
        }
        return container;
    }
    void render() {
        const auto ticket = revision;
        const auto follow = [this,ticket](const QStringList &next) {
            if (ticket==revision && isVisible()) drill(next);
        };
        const auto type = choice().value("displayType").toString();
        QWidget *screen;
        if (selected.name=="timers") screen=timers();
        else if (type=="storage") {
            storagePage = new StoragePanel(this,report,follow,[this,ticket](const QString &id) {
                if (ticket!=revision || !isVisible() || !canReviewFolderScan()) return;
                const auto action = FleetToolAction::from({{"actionKind","folder"},{"actionID",id}},report,true);
                if (action.operation!="folder-scan" || action.host!=host || action.machineID!=identity) return;
                handoff = action;
                leave(true);
            });
            if (visit && !saved.active()) storageControls();
            updateStorageAccess();
            screen = storagePage;
        }
        else if (type=="writers") screen = new StorageWriterDialog(this,report,follow);
        else {
            screen=visit ? machineView(false) : nullptr;
            if (!visit && (selected.name=="quotas" || selected.name=="accounts" || planWindows()) &&
                (Dashboard::Usage::paceSection(report.value("display")["usage"]["sections"].toArray())>=0 ||
                 (selected.name=="quotas" && report.value("days").isObject()))) {
                const auto page=selected.name=="accounts" ? QStringLiteral("Quotas") : choice().value("page").toString();
                screen=Dashboard::machineUsage(body,"Usage",page,report,{},explainQuota());
            }
            if (!screen) screen=table(report.value("display").toObject());
            else {
                energyMenu(screen);
                // Keep the original typed action previews accessible even
                // when a specialized report supplies its own visual table.
                QJsonArray applicable;
                for (const auto &v : report.value("display").toObject().value("rows").toArray()) {
                    const auto row=v.toObject();
                    if (!FleetToolAction::from(row,report).operation.isEmpty() ||
                        !FleetToolAction::from(row,report,true).operation.isEmpty()) applicable.append(row);
                }
                if (!applicable.isEmpty()) {
                    auto *container=new QWidget;
                    auto *layout=new QVBoxLayout(container);
                    layout->setContentsMargins(0,0,0,0);
                    layout->addWidget(screen,1);
                    auto *button=new QPushButton(tr("Review actions for these rows"));
                    button->setCheckable(true);
                    auto *rows=table({{"title",tr("Actions")},{"rows",applicable}});
                    rows->hide();
                    connect(button,&QPushButton::toggled,rows,&QWidget::setVisible);
                    layout->addWidget(button,0,Qt::AlignLeft);
                    layout->addWidget(rows);
                    screen=container;
                }
            }
        }
        body->setWidget(screen);
        body->show();
        screen->show();
        focusFinding();
    }
    void filterLabel() {
        const auto text = selected.filters.isEmpty() ? tr("Filters…") : tr("Filters (%1)…").arg(selected.filters.size());
        filters->setText(wideGlyphs ? tr("Filter…") : text);
        filters->setAccessibleName(text);
        filters->setToolTip(text);
    }
    void toolbar() {
        // Some system fonts use much wider glyphs at the same pixel size.
        // Keep even the wide layout's intrinsic minimum below laptop width
        // so Windows can resize it before it delivers the compact event.
        cache->ensurePolished();
        const auto metrics = cache->fontMetrics();
        const auto headerText = tr("← This computer")+tr("Refresh")+tr("Saved views…")+tr("Access");
        const auto reportText = tr("Back")+tr("Read cache")+tr("Review live…");
        const bool broad = metrics.horizontalAdvance(headerText)>390 || metrics.horizontalAdvance(reportText)>246;
        const bool narrow = broad || width() < Dashboard::typeSize(820);
        heading->setVisible(!visit && !narrow);
        views->setText(narrow ? tr("Views…"):tr("Saved views…"));
        cache->setText(narrow ? tr("Cache"):tr("Read cache"));
        if (broad == wideGlyphs) return;
        wideGlyphs = broad;
        here->setText(broad ? tr("This computer"):tr("← This computer"));
        refresh->setIcon(broad ? style()->standardIcon(QStyle::SP_BrowserReload) : QIcon());
        refresh->setText(broad ? QString() : tr("Refresh"));
        contact->setText(broad ? tr("Live…") : tr("Review live…"));
        limit->setMinimumWidth(broad ? 70:103);
        for (int i=0; i<limit->count(); ++i) {
            const auto rows = limit->itemData(i).toString();
            limit->setItemText(i,broad ? rows : tr("%1 rows").arg(rows));
        }
        filterLabel();
    }
protected:
    void resizeEvent(QResizeEvent *event) override {
        QWidget::resizeEvent(event);
        toolbar();
    }
    void showEvent(QShowEvent *event) override {
        QWidget::showEvent(event);
        toolbar();
        clock.start(1000);
        reload();
    }
    void hideEvent(QHideEvent *event) override {
        clock.stop();
        reset();
        identity.clear();
        direct = false;
        QWidget::hideEvent(event);
    }
public:
    std::function<void()> openPerformance;
    std::function<void(const QString &)> openDiagnosticTarget;
    Dashboard::DeveloperChecksPanel::Query diagnosticQuery;
    void focusDiagnosticMetric(int index) {
        if (!visit || area!="Performance" || page!="Performance" || (index!=0 && index!=1)) return;
        findingFocus=QApplication::focusWidget();
        pendingFinding=index;
        focusFinding();
    }
    void pinDashboard(const QJsonObject &row, Dashboard::MachineVisit *session, std::function<void()> reloadList,
                      bool waiting=false,bool timers=false) {
        waitingRequested=waiting && area=="Activity" && page=="Agents";
        timersRequested=timers && area=="Activity" && page=="Agents";
        visit=session;
        dashboard=row;
        refreshDashboard=std::move(reloadList);
        refresh->setAccessibleName(tr("Refresh this machine’s report"));
        refresh->setToolTip(tr("Refresh this view. Authorized reports can read directly from the selected machine."));
        here->hide();
        machines->hide();
        sections->hide();
        heading->hide();
        machineLine->show();
        displaySource();
        reportSelector->hide();
        reportFilters->hide();
        layout()->setContentsMargins(0,0,0,0);
        layout()->setSpacing(6);
        setSizePolicy(QSizePolicy::Ignored,QSizePolicy::Expanding);
    }
    void updateDashboard(const QJsonObject &row) {
        if (!visit || !Dashboard::sameMachine(dashboard,row)) return;
        const bool changed=!Dashboard::sameRoute(dashboard,row);
        const auto previousPage=machinePage();
        const auto previousReport=dashboard.value("sharedReport");
        const auto previousQuota=dashboard.value("quotaRevision").toString();
        const auto previousPower=dashboard.value("pages")["Performance/Performance"]["activity"]["power"];
        dashboard=row;
        displaySource();
        if (changed) {
            visit->stop();
            reload();
            return;
        }
        if (scopeUnavailable() && (!report.isEmpty() || running || review || filterSheet)) {
            visit->stop();
            reset();
            enable();
            status(tr("Report access changed. Check Fleet permissions before reading again."));
            return;
        }
        if (renewAllowances(row.value("quotaRevision").toString(),previousQuota)) return;
        if (diagnosticPage && body->isAncestorOf(diagnosticPage)) {
            diagnosticPage->actions.cacheOnly=visit->cachedOnly;
            if (scopeUnavailable() && diagnosticPage->actions.report.value("expiresAt").isDouble())
                diagnosticPage->actions.revoke();
            if (sharedVisible && !running && (previousPage!=machinePage() || previousReport!=dashboard.value("sharedReport"))) {
                const QJsonObject payload{{"display",machinePage()},{"sharedReport",true},
                    {"hostReport",dashboard.value("sharedReport")}};
                diagnosticPage->setReadings(Dashboard::Diagnostics::Readings::selected(payload,Dashboard::MachineSystem::content(payload)));
                return;
            }
        }
        if (sharedVisible && !running && (previousPage!=machinePage() || previousReport!=dashboard.value("sharedReport"))) {
            const auto focus=quotaFocus();
            showShared();
            restoreQuotaFocus(focus);
        } else if (!sharedVisible && activityPanel && body->isAncestorOf(activityPanel) && previousPage!=machinePage())
            activityPanel->updateHistory(machinePage());
        if (runtimePower && body->isAncestorOf(runtimePower) &&
            previousPower!=dashboard.value("pages")["Performance/Performance"]["activity"]["power"])
            updateRuntimePower();
    }
    QString selectedMachine() const { return host; }
    QJsonValue selectedInstallation() const {
        const auto id=machines->currentData(Qt::UserRole+1).toString();
        return id.isEmpty() ? QJsonValue(QJsonValue::Null) : QJsonValue(id);
    }
    FleetToolAction selectedAction() const { return handoff; }
    FleetToolsPanel(QWidget *parent, QString machine, QString initialArea, QString initialPage,
                    Return close, Query request = {}, ChooseFile exportDestination = {})
        : QWidget(parent), query(std::move(request)), leave(std::move(close)),
          destination(std::move(exportDestination)),
          initialHost(std::move(machine)), area(std::move(initialArea)), page(std::move(initialPage)) {
        if (!query) query = [](const auto &args) {
            if (TestProfile::active() && args.value(args.size()-3)=="--source" && args.value(args.size()-2)=="live")
                return QJsonObject{{"error","Live reads are disabled in a test profile."}};
            return Engine::query(args);
        };
        setObjectName("fleetToolsPanel");
        auto *root = new QVBoxLayout(this);
        // The Windows plugin consults the wide layout's minimum *before*
        // delivering a resize event. Keep the wide layout compressible too.
        root->setSizeConstraint(QLayout::SetNoConstraint);
        root->setContentsMargins(16,14,16,14);
        root->setSpacing(9);
        const auto combo = [](QComboBox *widget,const char *name,const QString &label) {
            widget->setObjectName(name);
            widget->setAccessibleName(label);
            widget->setSizeAdjustPolicy(QComboBox::AdjustToMinimumContentsLengthWithIcon);
            widget->setSizePolicy(QSizePolicy::Ignored,QSizePolicy::Fixed);
            widget->setMinimumContentsLength(3);
            widget->setMinimumWidth(68);
        };
        combo(machines,"fleetToolMachine",tr("Managed machine"));
        combo(sections,"fleetToolSection",tr("Dashboard section"));
        sections->setMinimumWidth(115);
        sections->setMaximumWidth(165);
        combo(tools,"fleetToolSelector",tr("Report"));
        combo(period,"fleetToolPeriod",tr("Report period"));
        combo(group,"fleetToolGroup",tr("Group by"));
        combo(metric,"fleetToolMetric",tr("Metric"));
        combo(month,"fleetToolMonth",tr("Report month"));
        combo(limit,"fleetToolLimit",tr("Maximum rows"));
        limit->setMinimumWidth(103);
        limit->setMaximumWidth(115);
        for (int rows : {20,50,100}) limit->addItem(tr("%1 rows").arg(rows),rows);
        before->setObjectName("fleetToolBefore");
        after->setObjectName("fleetToolAfter");
        before->setPlaceholderText(tr("Before · 1.0"));
        after->setPlaceholderText(tr("After · 1.1"));
        before->setAccessibleName(tr("Earlier runtime version"));
        after->setAccessibleName(tr("Later runtime version"));
        for (auto *input : {before,after}) {
            input->setMaximumWidth(155);
            input->setSizePolicy(QSizePolicy::Ignored,QSizePolicy::Fixed);
            input->setMinimumWidth(72);
            // Leave room for an overlong paste so it fails validation instead
            // of silently turning into a valid 51-character llama.cpp build.
            input->setMaxLength(52);
            connect(input,&QLineEdit::textEdited,this,[this] {
                reset();
                selected.before = before->text();
                selected.after = after->text();
                enable();
                status(pairReady(selected) ? tr("Read the cache for these versions or review a live read.") : pairHint());
            });
        }
        tools->setMinimumWidth(130);
        period->setMaximumWidth(185);
        group->setMaximumWidth(165);
        metric->setMaximumWidth(205);
        month->setMaximumWidth(200);
        month->addItem(tr("Current month"),"");
        for (int i=0; i<24; ++i) {
            const auto date = QDate::currentDate().addMonths(-i);
            month->addItem(QLocale().toString(date,"MMMM yyyy"),date.toString("yyyy-MM"));
        }
        auto *header = new QHBoxLayout;
        header->setSpacing(6);
        here->setObjectName("fleetToolLocal");
        here->setAccessibleName(tr("Return to this computer"));
        heading->setObjectName("heading");
        // This decorative title disappears in the compact toolbar. It
        // cannot contribute a fixed minimum in the expanded toolbar, either.
        heading->setSizePolicy(QSizePolicy::Ignored,QSizePolicy::Preferred);
        heading->setMaximumWidth(Dashboard::typeSize(144));
        accessButton->setObjectName("fleetToolAccess");
        accessButton->setAccessibleName(tr("Fleet access"));
        accessButton->setToolTip(tr("Return to Fleet management on this computer."));
        refresh->setObjectName("fleetToolReload");
        refresh->setAccessibleName(tr("Refresh cached machine list"));
        refresh->setToolTip(tr("Refresh cached inventory without contacting any machine."));
        views->setObjectName("fleetToolViews");
        views->setAccessibleName(tr("Saved views"));
        views->setToolTip(tr("Open or save local report selections for this installation."));
        header->addWidget(here);
        header->addWidget(heading,1);
        header->addWidget(machines,2);
        machineLine->setTextFormat(Qt::PlainText);
        machineLine->setWordWrap(true);
        machineLine->setSizePolicy(QSizePolicy::Ignored,QSizePolicy::Preferred);
        machineLine->setObjectName("machineSource");
        machineLine->hide();
        header->addWidget(machineLine,1);
        optionsButton->setObjectName("machineOptions");
        optionsButton->setCheckable(true);
        optionsButton->hide();
        connect(optionsButton,&QPushButton::toggled,this,[this](bool open) {
            optionsButton->setText(open ? tr("Less") : tr("Report options"));
            enable();
        });
        header->addWidget(optionsButton);
        visitButton->setObjectName("machineVisit");
        visitButton->hide();
        header->addWidget(visitButton);
        connect(visitButton,&QPushButton::clicked,this,&FleetToolsPanel::reviewVisit);
        header->addWidget(refresh);
        header->addWidget(views);
        header->addWidget(accessButton);
        root->addLayout(header);
        auto *selection = new QHBoxLayout(reportSelector);
        selection->setContentsMargins(0,0,0,0);
        selection->setSpacing(6);
        back->setObjectName("fleetToolBack");
        back->setToolTip(tr("Previous selection"));
        cache->setObjectName("fleetToolCached");
        cache->setAccessibleName(tr("Read cache"));
        cache->setToolTip(tr("Read this exact query from the local cache."));
        contact->setObjectName("fleetToolLive");
        contact->setAccessibleName(tr("Review live read"));
        contact->setToolTip(tr("Review one read from the selected machine. Requires an expiring grant."));
        selection->addWidget(back);
        savedName->setTextFormat(Qt::PlainText);
        savedName->setSizePolicy(QSizePolicy::Ignored,QSizePolicy::Preferred);
        savedName->setWordWrap(true);
        savedName->setObjectName("fleetToolSavedName");
        exitView->setObjectName("fleetToolExitView");
        selection->addWidget(savedName,5);
        selection->addWidget(exitView);
        selection->addWidget(sections,2);
        selection->addWidget(tools,4);
        selection->addWidget(cache);
        selection->addWidget(contact);
        root->addWidget(reportSelector);
        cacheMode->setObjectName("machineCachedOnly");
        cacheMode->setToolTip(tr("Pause automatic live reads for this machine until you switch machines or turn this off."));
        cacheMode->hide();
        root->addWidget(cacheMode);
        connect(cacheMode,&QCheckBox::toggled,this,[this](bool checked) {
            if (!visit || running || review) return;
            visit->stop();
            visit->cachedOnly=checked;
            visitControls();
            if (!liveOnly() && !saved.active()) read({},checked);
        });
        auto *options = new QHBoxLayout(reportFilters);
        options->setContentsMargins(0,0,0,0);
        options->setSpacing(6);
        options->addWidget(period,1);
        options->addWidget(group,1);
        options->addWidget(metric,1);
        options->addWidget(month,1);
        options->addWidget(before,1);
        options->addWidget(after,1);
        options->addWidget(limit,1);
        filters->setObjectName("fleetToolFilters");
        options->addWidget(filters);
        options->addStretch(1);
        auto *menu = new QMenu(reviewAction);
        reviewAction->setObjectName("fleetToolActions");
        reviewAction->setToolTip(tr("Review a managed action. No request is sent until Review."));
        reviewAction->setMenu(menu);
        connect(menu,&QMenu::aboutToShow,this,[this,menu] { populateActions(menu); });
        options->addWidget(reviewAction);
        root->addWidget(reportFilters);
        context->setObjectName("subtle");
        notice->setObjectName("fleetToolMessage");
        age->setObjectName("fleetToolAge");
        age->setStyleSheet("font-weight:600;color:"+Dashboard::activeColor().name());
        for (auto *text : {context,notice,age}) {
            text->setTextFormat(Qt::PlainText);
            text->setWordWrap(true);
            text->setSizePolicy(QSizePolicy::Ignored,QSizePolicy::Preferred);
            text->setTextInteractionFlags(Qt::TextSelectableByMouse|Qt::TextSelectableByKeyboard);
            if (text!=age) root->addWidget(text);
        }
        auto *evidence = new QHBoxLayout;
        exportFile->setObjectName("fleetToolCSV");
        exportFile->setAccessibleName(tr("Export displayed report as CSV"));
        exportFile->setToolTip(tr("Export a checked copy from the local cache. Includes the machine alias and installation ID."));
        evidence->addWidget(age,1);
        evidence->addWidget(exportFile);
        root->addLayout(evidence);
        body->setObjectName("fleetToolBody");
        body->setWidgetResizable(true);
        body->setFrameShape(QFrame::NoFrame);
        root->addWidget(body,1);
        root->setAlignment(Qt::AlignTop);
        connect(&clock,&QTimer::timeout,this,&FleetToolsPanel::tick);
        connect(machines,&QComboBox::currentIndexChanged,this,[this](int index) {
            if (index>0) selectMachine();
            else if (index==0) { host.clear(); initialHost.clear(); reload(); }
        });
        connect(tools,&QComboBox::currentIndexChanged,this,[this](int index) {
            if (index<0) return;
            previous.clear();
            selected = initialChoice(tools->currentData().toString());
            sharedOnly=visit && selected.name=="@shared";
            if (sharedOnly) visit->stop();
            read();
        });
        connect(sections,&QComboBox::currentTextChanged,this,[this](const QString &name) {
            for (const auto &entry : std::as_const(choices)) {
                const auto item = entry.toObject();
                if (item.value("area")!=name) continue;
                previous.clear();
                selected = Selection::initial(key(item));
                read();
                break;
            }
        });
        connect(period,&QComboBox::currentIndexChanged,this,[this](int index) {
            if (index<0 || period->currentData().toString().isEmpty()) return;
            previous.clear();
            selected.since = period->currentData().toString();
            if (selected.filters.value("--bucket")=="hour" && selected.since.endsWith('d') &&
                selected.since.chopped(1).toInt()>31) selected.filters.remove("--bucket");
            selected.until.clear();
            selected.filter.clear();
            selected.filterBy.clear();
            read();
        });
        connect(group,&QComboBox::currentTextChanged,this,[this](const auto &value) {
            selected.clearPair(); selected.group = value; read();
        });
        connect(metric,&QComboBox::currentTextChanged,this,[this](const auto &value) {
            selected.clearPair(); selected.metric = value; read();
        });
        connect(month,&QComboBox::currentIndexChanged,this,[this] { selected.month = month->currentData().toString(); read(); });
        connect(limit,&QComboBox::currentIndexChanged,this,[this] { selected.limit = limit->currentData().toInt(); read(); });
        connect(back,&QPushButton::clicked,this,[this] {
            if (previous.isEmpty()) return;
            selected = previous.takeLast();
            read();
        });
        connect(refresh,&QPushButton::clicked,this,[this] {
            if (refreshDashboard) refreshDashboard();
            if (visit && !identity.isEmpty() && !selected.name.isEmpty()) read();
            else reload();
        });
        connect(views,&QPushButton::clicked,this,&FleetToolsPanel::savedViews);
        connect(filters,&QPushButton::clicked,this,&FleetToolsPanel::editFilters);
        connect(exitView,&QPushButton::clicked,this,[this] {
            saved = {};
            selected = Selection::initial(selected.name);
            read();
        });
        connect(cache,&QPushButton::clicked,this,[this]{ read({},true); });
        connect(contact,&QPushButton::clicked,this,&FleetToolsPanel::liveReview);
        connect(exportFile,&QPushButton::clicked,this,&FleetToolsPanel::exportCSV);
        connect(here,&QPushButton::clicked,this,[this]{ leave(false); });
        connect(accessButton,&QPushButton::clicked,this,[this]{ leave(true); });
        auto *escape = new QShortcut(QKeySequence(Qt::Key_Escape),this);
        connect(escape,&QShortcut::activated,this,[this]{ if (!review) leave(false); });
        reset();
        enable();
    }
};
