#pragma once

#include "engine.h"
#include "dashboardtheme.h"
#include "testprofile.h"
#include "timerpanel.h"
#include <QtConcurrent/QtConcurrentRun>
#include <QtWidgets>
#include <algorithm>
#include <chrono>
#include <functional>
#include <utility>

class FleetMinuteChart final : public QWidget {
    Q_DISABLE_COPY_MOVE(FleetMinuteChart)
    QJsonArray values;
    qint64 from = 0;
    QString overview;
    int selected=-1;
    QString reading(int i) const {
        if (i<0 || i>=values.size()) return {};
        const auto stamp=QDateTime::fromSecsSinceEpoch(from+i*60).toString("hh:mm");
        const auto value=values.at(i);
        const auto label=value.isDouble() ? QString::number(value.toDouble(),'f',1)+"%" : tr("No reading");
        return stamp+"  ·  "+label;
    }
    void describe() {
        const auto current=reading(selected<0 ? int(values.size())-1 : selected);
        setAccessibleDescription(overview.isEmpty() ? current : current + "  ·  " + overview);
        update();
    }
    void keyPressEvent(QKeyEvent *event) override {
        if (values.isEmpty()) return QWidget::keyPressEvent(event);
        const auto last=int(values.size())-1;
        switch (event->key()) {
        case Qt::Key_Left: selected=selected<0 ? last : qMax(0,selected-1); break;
        case Qt::Key_Right: selected=qMin(last,selected+1); break;
        case Qt::Key_Home: selected=0; break;
        case Qt::Key_End: selected=last; break;
        case Qt::Key_Escape: selected=-1; break;
        default: return QWidget::keyPressEvent(event);
        }
        describe();
    }

    void paintEvent(QPaintEvent *) override {
        if (values.isEmpty()) return;
        QPainter painter(this);
        const double unit=double(width())/values.size();
        const bool label=Dashboard::accessibility.showChartValues || selected>=0;
        const int plot=height()-(label ? fontMetrics().height()+4 : 0);
        if (label) {
            painter.setPen(Dashboard::text);
            painter.drawText(rect().adjusted(3,0,-3,-2),Qt::AlignBottom|Qt::AlignLeft,
                             reading(selected<0 ? int(values.size())-1 : selected));
        }
        painter.setPen(Qt::NoPen);
        for (int i=0;i<values.size();++i) {
            const auto sample=values.at(i);
            const double ratio=std::clamp(sample.toDouble()/100,0.0,1.0);
            const double h=sample.isDouble() ? (std::max)(3.,plot*ratio) : 1.;
            const QRectF bar(i*unit,plot-h,(std::max)(1.,unit-2.),h);
            painter.fillRect(bar,sample.isDouble() ? QColor("#4bc9b4") : QColor("#727b89"));
            if (i==selected) painter.fillRect(QRectF(i*unit,0,unit,3),Dashboard::text);
        }
        if (hasFocus()) {
            painter.setPen(QPen(Dashboard::text,2));
            painter.drawRect(rect().adjusted(1,1,-1,-1));
        }
    }
    bool event(QEvent *event) override {
        if (event->type()==QEvent::ToolTip && width()>0 && !values.isEmpty()) {
            const auto *hover=static_cast<QHelpEvent *>(event);
            const int i=std::clamp(int(hover->x()*values.size()/width()),0,int(values.size())-1);
            if (!Dashboard::accessibility.quietLiveUpdates)
                QToolTip::showText(hover->globalPos(),reading(i),this);
            return true;
        }
        return QWidget::event(event);
    }
public:
    FleetMinuteChart() {
        setFixedHeight(Dashboard::typeSize(72));
        setFocusPolicy(Qt::StrongFocus);
    }
    void showSeries(const QJsonObject &series) {
        from=series.value("from").toInteger();
        values=series.value("values").toArray();
        setVisible(values.size()==60);
        setAccessibleName(series.value("label").toString());
        overview=series.value("tooltip").toString();
        selected=-1;
        describe();
    }
};

// A managed report selects an existing action on the controller. The row
// must still have that action on the same machine and the opaque ID remains
// read-only. This handoff never submits a request.
struct FleetToolAction {
    QString host, machineID, record, operation, title;
    qint64 expires = 0;
    bool cost = false;
    bool resume = false;
    qint64 timerGeneration = 0;
    static const QMap<QString,QString> &shortcuts() {
        static const QMap<QString,QString> labels{
            {"disk-audit","Check disk activity"},{"health-refresh","Check drive health"},
            {"health-schedule","Schedule drive checks"},{"footprint-scan","Measure AI tool files"},
            {"footprint-schedule","Schedule AI folder scans"},{"folders-scan","Measure registered folders"},
            {"write-budget","Set weekly write warning"},{"api-budget","Set API budget"},{"power-rate","Set electricity price"},
            {"kwh-budget","Set monthly energy limit"},{"electricity-budget","Set monthly electricity cost limit"},
            {"local-budget","Set monthly local AI cost limit"},
            {"power-calibration","Calibrate power estimates"},
            {"timer-set","Set a timer"},
            {"hardware-cost","Set hardware cost"},
            {"index-retention","Change archive retention"},
            {"update-index","Index new usage"},{"backup-index","Back up the archive"},{"poll-incidents","Poll incidents"},
            {"load","Load model in LM Studio"},{"unload","Unload LM Studio instance"},
            {"interval","Change polling interval"},{"suspend","Suspend polling"},{"resume","Resume polling"},
            {"activate","Switch staged Linux version"}};
        return labels;
    }
    static bool id(const QString &value) {
        static const QRegularExpression key("\\A[0-9a-f]{32}\\z");
        return key.match(value).hasMatch();
    }
    static bool energyOperation(const QString &op) {
        return op=="kwh-budget" || op=="electricity-budget" || op=="local-budget" || op=="power-rate" ||
               op=="power-calibration";
    }
    static bool timerOperation(const QString &op) {
        return op=="timer-set" || op=="timer-check-in" || op=="timer-cancel" || op=="timer-acknowledge";
    }
    static bool timerEligible(const QString &op,const QJsonArray &catalog) {
        if (!timerOperation(op)) return false;
        for (const QJsonValue row : catalog) {
            if (row["name"]!=op) continue;
            const auto scopes=row["requiresAll"].toArray();
            return row["eligibleRole"].toBool() && row["requiresPreview"].toBool() &&
                row["required"]=="timer-control" && scopes.size()==2 &&
                scopes.contains("timers") && scopes.contains("timer-control");
        }
        return false;
    }
    static FleetToolAction timer(const QString &op,const QJsonObject &row,const QJsonObject &report) {
        const auto now=QDateTime::currentSecsSinceEpoch();
        const auto meta=report.value("fleet").toObject();
        if (!timerOperation(op) || report.value("tool")!="timers" || meta.value("permission")!="timers" ||
            meta.value("host").toString().isEmpty() || !id(meta.value("machineID").toString()) ||
            !Dashboard::Watchdogs::current(report,now) || !Dashboard::Watchdogs::permitted(row,op,now)) return {};
        FleetToolAction value;
        value.host=meta.value("host").toString();
        value.machineID=meta.value("machineID").toString();
        value.operation=op;
        value.expires=qMin(meta.value("expiresAt").toInteger(),meta.value("freshUntil").toInteger());
        if (op!="timer-set") {
            if (!report.value("rows").toArray().contains(row) || row.value("generation").toInteger()<1) return {};
            if (row.value("mode")=="condition" && (!report.value("includesConditions").toBool() ||
                !meta.value("permissions").toArray().contains("insights"))) return {};
            value.record=row.value("id").toString();
            value.timerGeneration=row.value("generation").toInteger();
            if (row.value("state")=="active" && row.value("deadline").isDouble())
                value.expires=qMin(value.expires,row.value("deadline").toInteger());
        }
        return value;
    }
    static bool energyEligible(const QString &op,const QJsonArray &catalog) {
        if (!energyOperation(op)) return false;
        for (const QJsonValue entry : catalog) {
            if (entry["name"]!=op) continue;
            const auto scopes=entry["requiresAll"].toArray();
            return entry["eligibleRole"].toBool() && entry["requiresPreview"].toBool() &&
                entry["required"]=="costs-control" && scopes.size()==2 && scopes.contains("costs") &&
                scopes.contains("costs-control");
        }
        return false;
    }
    static bool adminOperation(const QString &name) {
        return name=="restore-index" || name=="index-retention" || name=="restore-finance";
    }
    static QString adminHelp(const QString &name) {
        if (name=="restore-finance")
            return QStringLiteral("Requires an administrator with costs, costs-control and finance-restore access.");
        return QStringLiteral("Requires an administrator with insights, index-control and archive-control access.");
    }
    static QString adminScope(const QString &name) {
        return name=="restore-finance" ? QStringLiteral("finance-restore") : QStringLiteral("archive-control");
    }
    static bool adminEligible(const QString &name,const QString &role,const QJsonArray &catalog) {
        if (!adminOperation(name) || role!="administrator") return false;
        for (const auto &item : catalog) {
            const auto entry = item.toObject();
            if (entry.value("name")!=name) continue;
            const auto grants = entry.value("requiresAll").toArray();
            const bool finance = name=="restore-finance";
            return entry.value("eligibleRole").toBool() && entry.value("requiresPreview").toBool() &&
                entry.value("required")==adminScope(name) && grants.size()==3 &&
                grants.contains(finance ? "costs":"insights") && grants.contains(finance ? "costs-control":"index-control") &&
                grants.contains(adminScope(name));
        }
        return false;
    }
    static qint64 overviewScanUntil(const QJsonObject &report) {
        const auto meta = report.value("fleet").toObject();
        const auto sampled = meta.value("sampledAt").toInteger();
        const auto observed = meta.value("observedAt").toInteger(sampled);
        if (report.value("tool")!="storage" || meta.value("permission")!="storage" ||
            sampled<=0 || sampled>QDateTime::currentSecsSinceEpoch()+5 ||
            observed<=0 || observed>QDateTime::currentSecsSinceEpoch()+5 || meta.value("stale").toBool()) return 0;
        return qMin(meta.value("expiresAt").toInteger(),qMin(sampled+151,meta.value("freshUntil").toInteger(sampled+151)));
    }
    static FleetToolAction from(const QJsonObject &item,const QJsonObject &report,bool scan = false) {
        FleetToolAction value;
        const auto meta = report.value("fleet").toObject();
        value.host = meta.value("host").toString();
        value.machineID = meta.value("machineID").toString();
        value.record = item.value("actionID").toString();
        const auto now = QDateTime::currentSecsSinceEpoch();
        value.expires = meta.value("expiresAt").toInteger();
        if (value.host.isEmpty() || !id(value.machineID) || !id(value.record) || value.expires<=now) return {};
        const bool archive = report.value("tool")=="index status" && item.value("actionKind")=="backup" &&
                             meta.value("permission")=="insights";
        const bool finance = report.value("tool")=="finance backups" && item.value("actionKind")=="finance-backup" &&
                             meta.value("permission")=="costs";
        if (!scan && (archive || finance)) {
            const auto captured = meta.value("sampledAt").toInteger();
            if (captured<=0 || captured>4102444800LL) return {};
            value.operation = finance ? "restore-finance" : "restore-index";
            value.title = finance ? "Restore cost data…" : "Restore archive…";
            const auto cutoff = meta.value("freshUntil").toInteger(captured+151);
            value.expires = meta.value("stale").toBool() || captured>now+5 ? 0 :
                qMin(value.expires,qMin(cutoff,captured+151));
        } else if (scan && report.value("tool")=="storage" && item.value("actionKind")=="folder") {
            // Only use a registered, masked ID in the exact displayed
            // snapshot. The reporter resolves it again for preview.
            value.expires = overviewScanUntil(report);
            if (value.expires<=now) return {};
            for (const auto &raw : report.value("folders").toObject().value("folders").toArray()) {
                const auto folder = raw.toObject();
                if (folder.value("id")!=value.record) continue;
                const auto analysis = folder.value("analysis").toObject();
                value.operation = "folder-scan";
                value.resume = analysis.value("state")=="in-progress" && analysis.value("resumable").toBool();
                value.title = value.resume ? "Continue scan…" : "Scan…";
                break;
            }
            if (value.operation.isEmpty()) return {};
        } else if (report.value("tool")=="storage folders" && item.value("actionKind")=="folder") {
            value.operation = scan ? "folder-scan" : "folder-schedule";
            value.resume = scan && item.value("resumable").toBool();
            value.title = scan ? (value.resume ? "Continue scan…" : "Scan…") : "Schedule…";
        } else if (!scan && (report.value("tool")=="incidents" || report.value("tool")=="incidents costs") &&
                   item.value("actionKind")=="incident") {
            value.cost = report.value("tool")=="incidents costs";
            const auto state = item.value("state").toString();
            if (state=="acknowledged") { value.operation = "incident-unack"; value.title = "Resume…"; }
            else if (state=="recovered") { value.operation = "incident-clear"; value.title = "Dismiss…"; }
            else if (state=="open" || state=="active" || state=="cooldown") {
                value.operation = "incident-ack"; value.title = "Acknowledge…";
            }
        }
        return value;
    }
    QJsonObject prefill(const QJsonObject &row) const {
        if (expires<=QDateTime::currentSecsSinceEpoch() || row.value("id")!=host ||
            !id(machineID) || row.value("machineID")!=machineID) return {};
        if (adminOperation(operation) && row.value("role")!="administrator") return {};
        if ((energyOperation(operation) || timerOperation(operation)) &&
            row.value("role")!="operator" && row.value("role")!="administrator") return {};
        if (record.isEmpty()) {
            if (!shortcuts().contains(operation)) return {};
        } else if (!id(record) ||
            !QStringList{"folder-scan","folder-schedule","incident-ack","incident-unack","incident-clear","restore-index","restore-finance",
                         "timer-check-in","timer-cancel","timer-acknowledge"}.contains(operation))
            return {};
        for (const auto &entry : row.value("actions").toArray()) {
            auto form = entry.toObject();
            if (form.value("arguments").toArray()!=QJsonArray{"preview",host,operation}) continue;
            if (!record.isEmpty()) {
                auto fields = form.value("fields").toArray();
                const bool extra = operation=="incident-ack" || operation=="folder-scan";
                if (fields.size()!=(operation=="folder-schedule"?2:1) && !(extra && fields.size()==2)) return {};
                auto field = fields.at(0).toObject();
                if (!field.value("choices").toArray().isEmpty() || !field.value("flag").toString().isEmpty()) return {};
                field["value"] = record;
                field["locked"] = true;
                fields[0] = field;
                if (resume && operation=="folder-scan" && fields.size()==2) {
                    auto budget = fields.at(1).toObject();
                    if (budget.value("value")=="5000") budget["value"] = "30000";
                    fields[1] = budget;
                }
                form["fields"] = fields;
            }
            form["expectedTarget"] = machineID;
            if (timerGeneration>0) form["timerGeneration"]=timerGeneration;
            form["selectedUntil"] = qMin(expires,QDateTime::currentSecsSinceEpoch()+120);
            QString warning = cost ? "Cost incidents require insights, incident-control, costs and costs-control.\n":"";
            if (adminOperation(operation)) warning += adminHelp(operation)+"\n";
            form["effect"] = "Machine · "+host+"\nInstallation · "+machineID+"\n"+warning+form.value("effect").toString();
            return form;
        }
        return {};
    }
    static bool matchesPreview(const QJsonObject &response,const QStringList &args,qint64 timerGeneration=0) {
        const auto operation = args.value(2);
        if (args.value(0)!="preview" || !args.contains("--expected-id")) return true;
        if (args.size()<5 || args.at(args.size()-2)!="--expected-id" || !id(args.last()) ||
            !id(response.value("request").toString()) || response.value("target")!=args.last() ||
            response.value("host")!=args.at(1) || response.value("operation")!=operation) return false;
        if (energyOperation(operation)) {
            const bool pair=operation=="power-calibration" && args.value(3)!="off";
            return args.size()==(pair ? 7 : 6) && response.value("required")=="costs-control";
        }
        if (timerOperation(operation)) {
            const auto timer=response.value("timer").toObject();
            const auto scopes=response.value("requiresAll").toArray();
            const bool condition=timer.value("mode")=="condition";
            if (response.value("required")!="timer-control" || !id(timer.value("id").toString()) ||
                !scopes.contains("timers") || !scopes.contains("timer-control") ||
                scopes.size()!=(condition ? 3:2) || scopes.contains("insights")!=condition) return false;
            if (operation=="timer-set")
                return timer.value("beforeState")=="new" && timer.value("afterState")=="active" &&
                    args.contains("--watch")==condition;
            return args.size()==6 && timer.value("id")==args.at(3) && response.value("value")==args.at(3) &&
                (!timerGeneration || timer.value("beforeGeneration").toInteger()==timerGeneration);
        }
        if (!adminOperation(operation)) return true;
        if (args.size()!=6 || response.value("required")!=adminScope(operation) ||
            response.value("value")!=args.at(3)) return false;
        if (operation=="restore-finance")
            return !response.contains("archive") &&
                   response.value("financeRestore").toObject().value("backupID")==args.at(3);
        return response.value("archive").isObject() && !response.contains("financeRestore");
    }
};

// All commands are explicit. Showing the panel performs a cached query only.
class FleetControlPanel final : public QWidget {
    Q_DISABLE_COPY_MOVE(FleetControlPanel)
public:
    using Query = std::function<QJsonObject(const QStringList &)>;
    using Inspect = std::function<void(QString)>;
private:
    Query query;
    Inspect onInspect;
    QPushButton *inspect = new QPushButton("Tools…");
    QLabel *summary = new QLabel;
    QLabel *note = new QLabel;
    QLabel *detail = new QLabel;
    QLabel *coverage = new QLabel;
    FleetMinuteChart *minutes = new FleetMinuteChart;
    QLabel *message = new QLabel;
    QTableWidget *table = new QTableWidget;
    QTabBar *tabs = new QTabBar;
    QComboBox *actions = new QComboBox;
    QPushButton *refresh = new QPushButton("Refresh");
    QPushButton *review = new QPushButton("Review…");
    QJsonArray sections;
    QString preferredMachine;
    // Undefined means there was no selection. Null pins a legacy reporter
    // without an ID, so a new installation at its alias requires a new choice.
    QJsonValue preferredInstallation = QJsonValue::Undefined;
    FleetToolAction pendingAction;
    QJsonArray forms;
    bool busy = false;
    quint64 revision = 0;

    using Reply = std::function<void(const QJsonObject &)>;

    void ask(QStringList arguments, Reply reply = {}) {
        if (busy || !isVisible() || (TestProfile::interactive() && arguments != QStringList{"panel"})) return;
        const bool panel = arguments.value(0) == "panel";
        const bool writing = arguments.contains("--apply") || arguments.value(0) == "sync";
        const auto request = arguments.value(0) == "apply" ? arguments.value(2) : QString{};
        arguments.prepend("manage");
        busy = true;
        inspect->setEnabled(false);
        refresh->setEnabled(false);
        review->setEnabled(false);
        if (!panel && !writing) {
            // Keep a pending review associated with its selected machine and action.
            actions->setEnabled(false);
            tabs->setEnabled(false);
            table->setEnabled(false);
        }
        note->setText("Checking…");
        auto *job = new QFutureWatcher<QJsonObject>(this);
        const auto finish = [this,job,reply=std::move(reply),panel,writing,request,ticket=revision] {
            const auto result = job->result();
            job->deleteLater();
            busy = false;
            refresh->setEnabled(true);
            actions->setEnabled(true);
            tabs->setEnabled(true);
            table->setEnabled(true);
            note->setText("Cached inventory   ·   Only an explicit request contacts a selected machine");
            updateSelection();
            if (writing) {
                // An interrupted response can require manual reconciliation.
                // Keep the outcome separate from the following cache refresh.
                auto text = result.value("error").toString(result.value("description").toString());
                if (text.isEmpty()) text = "Could not verify the outcome. Check the audit before taking further action.";
                if (!request.isEmpty() && !text.contains(request)) text += "\nRequest  " + request;
                message->setText(text);
                message->show();
                if (isVisible()) reload();
                return;
            }
            if (!isVisible()) return;
            if (ticket != revision) { reload(); return; }
            if (result.contains("error")) {
                auto *target = panel ? note : message;
                target->setText(result.value("error").toString());
                target->show();
                return;
            }
            if (reply) reply(result);
        };
        connect(job,&QFutureWatcher<QJsonObject>::finished,this,finish);
        const auto run = [arguments,fetch=query] { return fetch(arguments); };
        job->setFuture(QtConcurrent::run(run));
    }
    void reload() {
        ask({"panel"}, [this](const QJsonObject &model) {
            sections = model.value("sections").toArray();
            summary->setText(model.value("summary").toString());
            note->setText(model.value("note").toString());
            if (TestProfile::interactive()) note->setText("Test profile  ·  Fleet management is disabled.");
            const QSignalBlocker quiet(tabs);
            const int selected = tabs->currentIndex();
            while (tabs->count()) tabs->removeTab(0);
            for (const auto &section : std::as_const(sections))
                tabs->addTab(section.toObject().value("title").toString());
            if (!sections.isEmpty()) tabs->setCurrentIndex(std::clamp(selected,0,tabs->count()-1));
            showSection();
        });
    }
    void showSection() {
        const int section = tabs->currentIndex();
        if (section < 0 || section >= sections.size()) return;
        const auto spec = sections.at(section).toObject();
        const auto headers = spec.value("headers").toArray().toVariantList();
        QStringList titles;
        for (const auto &entry : headers) titles << entry.toString();
        const auto rows = spec.value("rows").toArray();
        const auto *old = table->item(table->currentRow(),0);
        const auto id = section==0 && !preferredMachine.isEmpty() ? preferredMachine :
                        old ? old->data(Qt::UserRole).toString() : QString();
        const QSignalBlocker block(table);
        table->clear();
        table->setColumnCount(int(titles.size()));
        table->setHorizontalHeaderLabels(titles);
        table->setRowCount(int(rows.size()));
        const bool requested = section==0 && !preferredMachine.isEmpty();
        int chosen = requested ? -1 : 0;
        for (int i = 0; i < rows.size(); ++i) {
            const auto row = rows.at(i).toObject();
            const auto cells = row.value("cells").toArray();
            if (row.value("id").toString()==id &&
                (!requested || preferredInstallation.isUndefined() || row.value("machineID")==preferredInstallation))
                chosen = i;
            for (int j = 0; j < titles.size(); ++j) {
                const auto value = cells.at(j).toString();
                auto *item = new QTableWidgetItem(value);
                item->setToolTip(value.toHtmlEscaped());
                if (j == 0) item->setData(Qt::UserRole,row.value("id").toString());
                if (j == 1) {
                    if (value=="Fresh" || value=="Verified") item->setForeground(QColor("#60e4c7"));
                    if (value=="Stale" || value=="Missing" || value=="Revoked" || value=="Uncertain")
                        item->setForeground(QColor("#ffac76"));
                }
                table->setItem(i,j,item);
            }
        }
        auto *header = table->horizontalHeader();
        header->setSectionResizeMode(QHeaderView::Stretch);
        if (section == 0 && titles.size() == 5) {
            // Keep the machine selector legible even at laptop widths. The
            // status and role vocabularies are bounded, unlike host aliases.
            header->setSectionResizeMode(1,QHeaderView::ResizeToContents);
            header->setSectionResizeMode(4,QHeaderView::ResizeToContents);
        }
        if (!rows.isEmpty() && chosen>=0) table->setCurrentCell(chosen,0);
        else table->setCurrentCell(-1,-1);
        updateSelection();
        if (requested && chosen<0 && !busy) {
            message->setText("The selected machine is unavailable or its installation changed. Choose a machine to continue.");
            message->show();
        }
        if (section==0 && !busy && !pendingAction.operation.isEmpty()) {
            const auto action = std::exchange(pendingAction,FleetToolAction{});
            const auto form = action.prefill(chosen>=0 && chosen<rows.size() ? rows.at(chosen).toObject():QJsonObject{});
            if (form.isEmpty()) {
                message->setText("This selection expired or no longer matches the machine and permissions. Inspect the report again.");
                message->show();
            } else {
                QMetaObject::invokeMethod(this,[this,form,ticket=revision,action] {
                    const auto *current = table->item(table->currentRow(),0);
                    if (isVisible() && !busy && revision==ticket && tabs->currentIndex()==0 && current &&
                        current->data(Qt::UserRole).toString()==action.host) reviewForm(form);
                },Qt::QueuedConnection);
            }
        }
    }
    void updateSelection() {
        const int section = tabs->currentIndex();
        if (section < 0 || section >= sections.size()) return;
        const auto rows = sections.at(section).toObject().value("rows").toArray();
        const int index = table->currentRow();
        const auto row = index >= 0 && index < rows.size() ? rows.at(index).toObject() : QJsonObject{};
        if (section==0 && !row.isEmpty()) {
            preferredMachine=row.value("id").toString();
            preferredInstallation=row.value("machineID");
        }
        inspect->setVisible(onInspect && !TestProfile::interactive() && section==0);
        inspect->setEnabled(!busy && !row.isEmpty());
        const auto fallback = sections.at(section).toObject().value("empty").toString("No entries here yet.");
        detail->setText(row.value("detail").toString(fallback));
        const auto timeline = row.value("timeline").toObject();
        coverage->setVisible(!timeline.isEmpty());
        coverage->setText(timeline.value("label").toString());
        coverage->setToolTip(timeline.value("tooltip").toString());
        minutes->showSeries(timeline);
        forms = TestProfile::interactive() ? QJsonArray{} : row.value("actions").toArray();
        actions->clear();
        for (const auto &form : std::as_const(forms))
            actions->addItem(form.toObject().value("title").toString());
        actions->setVisible(!forms.isEmpty());
        review->setEnabled(!busy && !forms.isEmpty());
        review->setVisible(!forms.isEmpty());
    }
    static QPair<QString,QString> caution(const QStringList &args) {
        if (args.value(0)!="preview") return {};
        const auto operation = args.value(2);
        if (operation=="health-clear")
            return {"Remove imported readings","Removes imported drive health readings. Requires administrator access and storage-purge permission."};
        if (operation=="index-retention")
            return {"Apply retention","A shorter retention period can remove older measurements. Check the affected history and recovery copy. "
                    "Requires administrator access and archive-control permission."};
        if (operation=="restore-index")
            return {"Restore backup","Restoring replaces the selected machine’s archive. Verify the backup and check for newer measurements before applying. "
                    "Requires administrator access and archive-control permission."};
        if (operation=="restore-finance")
            return {"Restore cost data","Restoring replaces cost settings or price history on the selected machine. Verify the backup type, changes and restart instructions. "
                    "Requires administrator access and finance-restore permission."};
        return {};
    }
    bool acceptReview(const QString &title, const QString &description, qint64 expires = 0,
                      const QPair<QString,QString> &danger = {}) {
        const auto expired = [this,expires] {
            if (!expires || expires > QDateTime::currentSecsSinceEpoch()) return false;
            message->setText("The preview expired. Request a new review.");
            message->show();
            return true;
        };
        if (expired()) return false;
        QMessageBox box(danger.first.isEmpty() ? QMessageBox::Question : QMessageBox::Warning,title,QString(),
                        QMessageBox::Yes|QMessageBox::No,this);
        QTimer deadline;
        if (expires) {
            connect(&deadline, &QTimer::timeout, &box, [&box,expired] { if (expired()) box.reject(); });
            deadline.start(std::chrono::seconds(1));
        }
        box.setTextFormat(Qt::PlainText);
        box.setText(description);
        if (!danger.second.isEmpty()) box.setInformativeText(danger.second);
        box.setDefaultButton(QMessageBox::No);
        box.button(QMessageBox::Yes)->setText(danger.first.isEmpty() ? QStringLiteral("Apply") : danger.first);
        return box.exec()==QMessageBox::Yes && !expired();
    }
    bool collect(const QJsonObject &form, QStringList &args) {
        if (args.value(0)=="preview" && args.value(2)=="timer-set") {
            Dashboard::Watchdogs::Editor editor(this,form.value("metrics").toArray(),true,form.value("effect").toString());
            if (editor.exec()!=QDialog::Accepted || editor.arguments().isEmpty()) return false;
            args<<editor.arguments();
            return true;
        }
        const auto fields=form.value("fields").toArray();
        QDialog dialog(this);
        dialog.setWindowTitle(form.value("title").toString());
        QFormLayout body(&dialog);
        body.setRowWrapPolicy(QFormLayout::WrapLongRows);
        QLabel explanation(form.value("effect").toString());
        explanation.setTextFormat(Qt::PlainText);
        explanation.setTextInteractionFlags(Qt::TextSelectableByMouse);
        explanation.setWordWrap(true);
        explanation.setMinimumWidth(350);
        body.addRow(&explanation);
        const auto danger = caution(args);
        if (!danger.second.isEmpty()) {
            auto *warning = new QLabel(danger.second);
            warning->setWordWrap(true);
            warning->setStyleSheet("font-weight:600;color:"+Dashboard::warning.name());
            body.addRow(warning);
        }
        QList<std::function<QString()>> readers;
        for (const auto &entry : fields) {
            const auto field=entry.toObject();
            const auto name=field.value("label").toString();
            const auto choices=field.value("choices").toArray();
            const auto value=field.value("value").toString();
            if (choices.isEmpty()) {
                auto *input=new QLineEdit(value,&dialog);
                input->setReadOnly(field.value("locked").toBool());
                input->setMaxLength(256);
                if (input->isReadOnly() && FleetToolAction::id(value)) {
                    input->ensurePolished();
                    input->setMinimumWidth(input->fontMetrics().horizontalAdvance(value)+36);
                    input->setCursorPosition(0);
                }
                input->setAccessibleName(name);
                readers.append([input] { return input->text().trimmed(); });
                body.addRow(name,input);
            } else {
                auto *input=new QComboBox(&dialog);
                const auto labels=field.value("labels").toObject();
                for (const auto &choice : choices) {
                    const auto id=choice.toString();
                    input->addItem(labels.value(id).toString(id),id);
                }
                input->setCurrentIndex(input->findData(value));
                input->setAccessibleName(name);
                readers.append([input] { return input->currentData().toString(); });
                body.addRow(name,input);
            }
        }
        QDialogButtonBox buttons(QDialogButtonBox::Cancel|QDialogButtonBox::Ok);
        buttons.button(QDialogButtonBox::Ok)->setText(args.value(0)=="sync" ? "Synchronize" : "Review");
        connect(&buttons,&QDialogButtonBox::accepted,&dialog,&QDialog::accept);
        connect(&buttons,&QDialogButtonBox::rejected,&dialog,&QDialog::reject);
        body.addRow(&buttons);
        if (dialog.exec()!=QDialog::Accepted) return false;
        for (int i=0;i<fields.size();++i) {
            const auto field=fields.at(i).toObject();
            const auto value=readers.at(i)();
            if (value.isEmpty() && field.value("optional").toBool()) continue;
            if (value.isEmpty() || value.startsWith("--") || value.contains(QChar::Null)) {
                message->setText("Check the value for "+field.value("label").toString());
                message->show();
                return false;
            }
            const auto flag=field.value("flag").toString();
            if (!flag.isEmpty()) args<<flag;
            args<<value;
        }
        return true;
    }
    void reviewSelection() {
        const int index=actions->currentIndex();
        if (index<0 || index>=forms.size()) return;
        reviewForm(forms.at(index).toObject());
    }
    void reviewForm(const QJsonObject &form) {
        if (TestProfile::interactive() || busy || !isVisible()) return;
        const auto ticket = revision;
        const auto action=form.value("title").toString();
        QStringList args;
        for (const auto &entry : form.value("arguments").toArray()) args<<entry.toString();
        if (args.isEmpty()) return;
        const auto verb=args.first();
        message->hide();
        if (verb=="identity") {
            if (!acceptReview(action,form.value("effect").toString()) || ticket != revision) return;
            ask({"identity","--apply"});
            return;
        }
        if (verb!="history" && !collect(form,args)) return;
        if (ticket != revision) return;
        if (form.contains("expectedTarget")) {
            const auto target=form.value("expectedTarget").toString();
            if (verb!="preview" || !FleetToolAction::id(target) || preferredInstallation!=target ||
                preferredMachine!=args.value(1) || tabs->currentIndex()!=0 ||
                (form.contains("selectedUntil") && form.value("selectedUntil").toInteger()<=QDateTime::currentSecsSinceEpoch())) {
                message->setText("This selection expired or the machine changed. Choose the machine again before reviewing.");
                message->show();
                return;
            }
            args << "--expected-id" << target;
        }
        if (verb=="sync") { ask(args); return; }
        ask(args,[this,args,action,verb,ticket,generation=form.value("timerGeneration").toInteger()](const QJsonObject &result) {
            if (verb=="history" || verb=="status") {
                message->setText(result.value("description").toString());
                message->show();
                return;
            }
            auto description=result.value("description").toString();
            if (description.isEmpty()) return;
            QStringList next;
            qint64 expires = 0;
            if (verb=="preview" || verb=="recover") {
                const auto id=result.value("request").toString();
                expires = result.value("expires").toInteger();
                if (id.isEmpty() || result.value("phase")!="prepared" || expires <= 0) return;
                if (!FleetToolAction::matchesPreview(result,args,generation)) {
                    message->setText("The preview did not match the selected machine and operation. Refresh the report and review again.");
                    message->show();
                    return;
                }
                if (verb=="preview" && (args.value(2)=="restore-index" || args.value(2)=="restore-finance") &&
                    FleetToolAction::id(args.value(3)) && !description.contains(args.value(3)))
                    description.prepend("Selected backup ID · "+args.value(3)+"\n");
                next<<"apply"<<args.value(1)<<id<<"--apply";
            } else {
                const auto expected=result.value("revision").toString();
                if (expected.isEmpty()) return;
                next=args;
                next<<"--expected"<<expected<<"--apply";
                if (verb=="approve-update") next<<"--manifest"<<result.value("manifest").toString();
            }
            if (!acceptReview(action,description,expires,caution(args)) || ticket != revision) return;
            ask(next);
        });
    }
    void showEvent(QShowEvent *event) override {
        QWidget::showEvent(event);
        reload();
    }
    void hideEvent(QHideEvent *event) override {
        ++revision;
        pendingAction = {};
        const auto dialogs = findChildren<QDialog *>(Qt::FindDirectChildrenOnly);
        for (auto *dialog : dialogs) if (dialog->isVisible()) dialog->reject();
        QWidget::hideEvent(event);
    }
public:
    void selectMachine(const QString &machine,FleetToolAction action = {},
                       const QJsonValue &installation = QJsonValue::Undefined) {
        if (machine.isEmpty()) return;
        preferredMachine = machine;
        preferredInstallation = installation.isUndefined() && !action.machineID.isEmpty()
            ? QJsonValue(action.machineID) : installation;
        pendingAction = std::move(action);
        if (tabs->count()) {
            const QSignalBlocker quiet(tabs);
            tabs->setCurrentIndex(0);
            showSection();
        }
    }
    explicit FleetControlPanel(QWidget *parent = nullptr, Query request = {}, Inspect inspectReport = {})
        : QWidget(parent), query(std::move(request)), onInspect(std::move(inspectReport)) {
        if (!query) query = [](const QStringList &args) { return Engine::query(args,{{"display",true}}); };
        auto *body = new QVBoxLayout(this);
        body->setContentsMargins(12,12,12,12);
        auto *top = new QHBoxLayout;
        summary->setObjectName("fleetSummary");
        for (auto *label : {summary,note,coverage,detail,message}) {
            label->setTextFormat(Qt::PlainText);
            label->setSizePolicy(QSizePolicy::Ignored,QSizePolicy::Preferred);
            label->setWordWrap(true);
        }
        detail->setTextInteractionFlags(Qt::TextSelectableByMouse|Qt::TextSelectableByKeyboard);
        detail->setObjectName("tile");
        message->setObjectName("fleetOutcome");
        message->setTextInteractionFlags(Qt::TextSelectableByMouse|Qt::TextSelectableByKeyboard);
        actions->setObjectName("fleetActions");
        refresh->setObjectName("fleetRefresh");
        review->setObjectName("fleetReview");
        message->hide();
        top->addWidget(summary,1);
        inspect->setObjectName("fleetInspect");
        inspect->setToolTip("Inspect reports for this machine. Opening tools reads only the controller’s cache.");
        inspect->hide();
        top->addWidget(inspect);
        connect(inspect,&QPushButton::clicked,this,[this] {
            if (!onInspect || busy || tabs->currentIndex()!=0 || TestProfile::interactive()) return;
            const auto *item = table->item(table->currentRow(),0);
            if (!item) return;
            const auto alias = item->data(Qt::UserRole).toString();
            onInspect(alias=="@local" ? QString() : alias);
        });
        top->addWidget(refresh);
        body->addLayout(top);
        body->addWidget(note);
        body->addWidget(tabs);
        table->setAccessibleName("Fleet machines, permissions and action history");
        table->setObjectName("fleetControlRows");
        table->setSelectionBehavior(QAbstractItemView::SelectRows);
        table->setSelectionMode(QAbstractItemView::SingleSelection);
        table->setEditTriggers(QAbstractItemView::NoEditTriggers);
        table->setAlternatingRowColors(true);
        table->verticalHeader()->hide();
        body->addWidget(table,1);
        body->addWidget(coverage);
        body->addWidget(minutes);
        body->addWidget(detail);
        auto *controls = new QHBoxLayout;
        controls->addWidget(actions,1);
        actions->setAccessibleName("Available operations");
        controls->addWidget(review);
        if (TestProfile::interactive()) { actions->hide(); review->hide(); }
        body->addLayout(controls);
        body->addWidget(message);
        connect(refresh,&QPushButton::clicked,this,&FleetControlPanel::reload);
        connect(tabs,&QTabBar::currentChanged,this,[this] { showSection(); });
        connect(table,&QTableWidget::itemSelectionChanged,this,[this] { updateSelection(); });
        connect(review,&QPushButton::clicked,this,[this] { reviewSelection(); });
    }
    bool readyForTest() const { return !busy && table->rowCount() > 1; }
    bool selfTest() {
        if (!readyForTest() || table->columnCount() < 3) return false;
        table->setCurrentCell(1,0);
        return table->item(1,0)->text()=="demo" && detail->text().contains("Linux");
    }
};
