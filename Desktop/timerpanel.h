#pragma once
#include "timereditor.h"
#include "engine.h"
#include <QtConcurrent/QtConcurrentRun>
#include <functional>

namespace Dashboard::Watchdogs {
inline QString timeLabel(qint64 stamp,bool exact=false) {
    if (stamp<=0) return {};
    const auto date=QDateTime::fromSecsSinceEpoch(stamp);
    if (exact) {
        const auto day=date.date()==QDate::currentDate() ? QString() : QLocale().toString(date.date(),QLocale::ShortFormat)+" ";
        return day+QLocale().toString(date.time(),QStringLiteral("HH:mm:ss"));
    }
    return date.date()==QDate::currentDate() ? QLocale().toString(date.time(),QLocale::ShortFormat) :
        QLocale().toString(date,QLocale::ShortFormat);
}

inline QString span(qint64 seconds) {
    if (seconds<=0) return {};
    const auto days=seconds/86400;
    const auto time=QTime(0,0).addSecs(int(seconds%86400));
    return (days ? QObject::tr("%1d ").arg(days) : QString())+time.toString(seconds>=3600 ? "HH:mm:ss":"mm:ss");
}

inline bool validID(const QString &id) {
    static const QRegularExpression pattern("\\A[0-9a-f]{32}\\z");
    return pattern.match(id).hasMatch();
}

inline QString notification(const QJsonArray &events) {
    QSet<QString> due;
    for (const QJsonValue event : events) {
        const auto id=event["id"].toString();
        if (validID(id) && event["state"]=="expired" && event["alert"].toBool()) due.insert(id);
    }
    if (due.isEmpty()) return {};
    return due.size()==1 ? QObject::tr("One timer expired on this computer. Open Timers to review it.") :
        QObject::tr("%1 timers expired on this computer. Open Timers to review them.").arg(due.size());
}

inline bool canNotify() {
    return QSystemTrayIcon::isSystemTrayAvailable() && QSystemTrayIcon::supportsMessages();
}

// Passive glances never consume timer events. A fresh empty reading arms a
// transition. An already-waiting first sample, old host or coverage gap
// cannot produce an immediate notification. No task or host text leaves Qt.
class WaitingReminder {
    qint64 observed=0,sent=0;
    int previous=-1;
    bool announced=false;
public:
    static constexpr int cooldown=15*60, reminder=30*60;
    void reset() {observed=0;previous=-1;announced=false;}
    QString update(int waiting,qint64 time,bool repeat) {
        if (waiting<0 || time<=0) {reset();return {};}
        if (previous<0 || time<observed || time-observed>150) {
            announced=false;
            previous=waiting;
            observed=time;
            return {};
        }
        const bool newWait=previous==0 && waiting>0;
        const bool again=repeat && announced && previous>0 && waiting>0 && time-sent>=reminder;
        observed=time;
        previous=waiting;
        if (waiting==0) announced=false;
        if ((!newWait && !again) || (sent && time-sent<cooldown)) return {};
        sent=time;
        announced=true;
        return QObject::tr("Input may be needed. Open AgentMeter to review.");
    }
};

inline QCheckBox *notifications(bool enabled) {
    auto *box=new QCheckBox(QObject::tr("Show desktop notifications for expired timers"));
    box->setObjectName("notifyTimers");
    box->setChecked(enabled);
    box->setEnabled(canNotify());
    box->setToolTip(box->isEnabled() ?
        QObject::tr("Use this computer’s notification settings while AgentMeter runs. The alert contains only a count.") :
        QObject::tr("Desktop notifications are unavailable. Expired timers stay visible in the dashboard."));
    return box;
}

inline bool current(const QJsonObject &report,qint64 now) {
    const auto meta=report.value("fleet").toObject();
    if (meta.isEmpty()) return true;
    const auto at=meta.value("sampledAt").toInteger();
    const auto cutoff=report.value("summary").toObject().value("nextDeadline").toInteger();
    return !meta.value("stale").toBool() && meta.value("freshUntil").toInteger()>now &&
           meta.value("expiresAt").toInteger()>now && at>0 && at<=now+5 && now-at<=150 &&
           (!cutoff || cutoff>now);
}

inline bool permitted(const QJsonObject &row,const QString &op,qint64 now) {
    if (op=="timer-set") return true;
    if (!validID(row.value("id").toString())) return false;
    const auto state=row.value("state").toString();
    if (op=="timer-acknowledge") return state=="expired" && row.value("alert").toBool();
    const auto deadline=row.value("deadline").toInteger();
    return (op=="timer-check-in" || op=="timer-cancel") && state=="active" &&
        (deadline>now || (!deadline && row.value("mode")=="condition"));
}

struct Summary {
    int active=0, expired=0;
    qint64 next=0, observed=0;
    bool available=false, historical=false;
    explicit Summary(const QJsonObject &info,bool past=false,qint64 now=QDateTime::currentSecsSinceEpoch()) {
        active=info.value("active").toInt(-1);
        expired=info.value("expired").toInt(-1);
        next=info.value("nextDeadline").toInteger();
        observed=info.value("asOf").toInteger();
        available=active>=0 && expired>=0 && observed>0 && observed<=now+10;
        historical=past || (next>0 && next<=now);
    }
    bool due() const { return available && !historical && expired>0; }
    QString text() const {
        if (!available) return QObject::tr("Timer status unavailable");
        QStringList parts;
        if (historical) parts<<QObject::tr("At last report");
        parts<<QObject::tr("%1 active").arg(active);
        if (expired) parts<<QObject::tr("%1 expired").arg(expired);
        if (!historical && next>0) parts<<QObject::tr("Next deadline %1").arg(timeLabel(next));
        return parts.join(" · ");
    }
};

class Panel final : public QWidget {
    Q_DISABLE_COPY_MOVE(Panel)
    Q_DECLARE_TR_FUNCTIONS(Panel)
    const bool managed;
    QJsonObject report;
    QJsonArray entries;
    QSet<QString> allowed;
    QLabel *summary=note({}), *scope=note({}), *detail=note({});
    QTableWidget *table=new QTableWidget;
    QMap<QString,QPushButton *> buttons;
    QTimer clock;
    bool busy=false;
    bool online=true;
    bool freshAt(qint64 now) const {
        return (!managed || (online && !report.value("fleet").toObject().isEmpty())) && current(report,now);
    }
    QString metricText(const QJsonObject &row,bool evidence=false) const {
        const auto watch=row.value("watch").toObject();
        const auto id=watch.value("metric").toString();
        QString name=id, unit;
        for (const QJsonValue item : report.value("metrics").toArray()) {
            if (item["metric"]!=id) continue;
            name=item["title"].toString();
            unit=item["unit"].toString();
            break;
        }
        const auto provider=watch.value("provider").toString();
        if (!provider.isEmpty()) name+=" · "+providerName(provider);
        if (planMetric(id)) name+=tr(" (default plan)");
        const auto number=[unit](double n){return QLocale().toString(n,'g',15)+(unit.isEmpty() ? "" : " "+unit);};
        if (watch.value("above").isDouble()) name+=(watch.value("atLeast").toBool() ? " ≥ " : " > ")+number(watch.value("above").toDouble());
        const auto observed=row.value("observation").toObject();
        if (!evidence || observed.isEmpty()) return name;
        QStringList facts{name,observed.value("state").toString(),observed.value("source").toString()};
        if (observed.value("value").isDouble()) facts<<number(observed.value("value").toDouble());
        if (observed.value("through").isDouble()) facts<<tr("Observed %1").arg(timeLabel(observed.value("through").toInteger()));
        facts.removeAll(QString());
        return facts.join(" · ");
    }
    QJsonObject selected() const {
        const int row=table->currentRow();
        return row>=0 && row<entries.size() ? entries.at(row).toObject() : QJsonObject{};
    }
    QString label(const QJsonObject &row) const {
        const auto name=managed ? QString() : row.value("name").toString();
        return name.isEmpty() ? tr("Timer %1").arg(row.value("id").toString().left(8).toUpper()) : name;
    }
    bool available(const QString &op) const {
        const auto now=QDateTime::currentSecsSinceEpoch();
        return !busy && !report.isEmpty() && allowed.contains(op) && freshAt(now) && permitted(selected(),op,now);
    }
    void updateSelection() {
        const auto row=selected();
        QStringList notes;
        if (!row.isEmpty()) {
            notes<<label(row);
            if (row.value("mode")=="condition") notes<<metricText(row,true);
            const auto seconds=row.value("durationSeconds").toInteger();
            notes<<(seconds>0 ? tr("Duration %1").arg(span(seconds)) : tr("First qualifying measurement"));
            notes<<tr("Last set %1").arg(timeLabel(row.value("checkedAt").toInteger()));
        }
        detail->setText(notes.join(" · "));
        detail->setVisible(!notes.isEmpty());
        for (auto it=buttons.constBegin();it!=buttons.constEnd();++it) {
            const auto &op=it.key();
            auto *button=it.value();
            const bool relevant=op=="timer-set" || (op=="timer-acknowledge" ?
                row.value("state")=="expired" : row.value("state")=="active");
            button->setVisible(relevant && allowed.contains(op));
            button->setEnabled(available(op));
        }
    }
    void updateClock() {
        const auto now=QDateTime::currentSecsSinceEpoch();
        const bool fresh=freshAt(now);
        // Keep the absolute deadline and all expiration checks. Quiet mode
        // suppresses only the changing seconds in the visible countdown.
        const bool quiet=Dashboard::accessibility.quietLiveUpdates;
        if (table->isColumnHidden(3)!=quiet) table->setColumnHidden(3,quiet);
        const auto counts=report.value("summary").toObject(report);
        const Summary digest(counts,!fresh,now);
        const auto count=report.value("matches").toInteger(entries.size());
        QString heading=!count && fresh ? tr("No timers in this report.") : digest.text();
        if (count>entries.size()) heading+=tr(" · Showing %1 of %2 timers").arg(entries.size()).arg(count);
        summary->setText(heading);
        const auto css=digest.due() ? QStringLiteral("color:%1;font-weight:600;").arg(warning.name()) : QString();
        if (summary->styleSheet()!=css) summary->setStyleSheet(css);
        bool reload=false;
        for (int i=0;i<entries.size();++i) {
            const auto row=entries.at(i).toObject();
            const auto state=row.value("state").toString();
            const auto deadline=row.value("deadline").toInteger();
            const bool crossed=state=="active" && deadline>0 && deadline<=now;
            reload=reload || crossed;
            const bool past=!fresh || crossed;
            const auto text=state=="active" ? tr("Active") : state=="expired" ? tr("Expired") :
                state=="acknowledged" ? tr("Acknowledged") : state=="canceled" ? tr("Canceled") : tr("Unknown");
            auto *cell=table->item(i,2);
            cell->setText(past ? tr("%1 at capture").arg(text) : text);
            cell->setForeground(!past && state=="expired" ? warning : Dashboard::text);
            table->item(i,3)->setText(!quiet && !past && state=="active" && deadline>now ?
                                      span(deadline-now) : QStringLiteral("—"));
        }
        updateSelection();
        if (!managed && reload && !busy && refresh) refresh();
    }
    void add(QBoxLayout *line,const QString &op,const QString &caption) {
        auto *button=new QPushButton(caption);
        button->setObjectName(op);
        line->addWidget(button);
        buttons.insert(op,button);
        connect(button,&QPushButton::clicked,this,[this,op] {
            if (action && available(op)) action(op,op=="timer-set" ? QJsonObject{} : selected());
        });
    }
    void showEvent(QShowEvent *event) override {
        QWidget::showEvent(event);
        if (!report.isEmpty()) { updateClock(); clock.start(); }
    }
    void hideEvent(QHideEvent *event) override {
        clock.stop();
        QWidget::hideEvent(event);
    }
public:
    std::function<void(QString,QJsonObject)> action;
    std::function<void()> refresh;
    explicit Panel(QWidget *parent,bool remote) : QWidget(parent),managed(remote) {
        setObjectName("timerPanel");
        auto *layout=new QVBoxLayout(this);
        layout->setContentsMargins(0,0,0,0);
        auto *head=new QHBoxLayout;
        summary->setObjectName("timerCounts");
        head->addWidget(summary,1);
        add(head,"timer-set",tr("New timer…"));
        buttons.value("timer-set")->setToolTip(tr("Set a countdown, heartbeat or alert for a measured condition."));
        layout->addLayout(head);
        layout->addWidget(scope);
        table->setObjectName("timerRows");
        table->setAccessibleName(tr("Timers and conditions"));
        table->setColumnCount(5);
        table->setHorizontalHeaderLabels({tr("Timer"),tr("Mode"),tr("State"),tr("Time left"),tr("Deadline")});
        table->setEditTriggers(QAbstractItemView::NoEditTriggers);
        table->setSelectionBehavior(QAbstractItemView::SelectRows);
        table->setSelectionMode(QAbstractItemView::SingleSelection);
        table->setHorizontalScrollMode(QAbstractItemView::ScrollPerPixel);
        table->setShowGrid(false);
        table->setAlternatingRowColors(true);
        table->verticalHeader()->hide();
        table->verticalHeader()->setDefaultSectionSize(typeSize(34));
        table->horizontalHeader()->setMinimumSectionSize(typeSize(95));
        table->horizontalHeader()->setSectionResizeMode(QHeaderView::ResizeToContents);
        table->horizontalHeader()->setStretchLastSection(true);
        table->setMinimumHeight(typeSize(145));
        layout->addWidget(table,1);
        layout->addWidget(detail);
        auto *actions=new QHBoxLayout;
        add(actions,"timer-check-in",tr("Check in…"));
        add(actions,"timer-cancel",tr("Cancel timer…"));
        add(actions,"timer-acknowledge",tr("Acknowledge…"));
        actions->addStretch();
        layout->addLayout(actions);
        connect(table,&QTableWidget::currentCellChanged,this,&Panel::updateSelection);
        clock.setInterval(1000);
        connect(&clock,&QTimer::timeout,this,&Panel::updateClock);
        updateSelection();
    }
    void setBusy(bool value) { busy=value; updateSelection(); }
    void setOnline(bool value) {
        if (online==value) return;
        online=value;
        updateClock();
    }
    void setAllowed(const QSet<QString> &ops) { allowed=ops; updateSelection(); }
    void display(const QJsonObject &value) {
        const auto id=selected().value("id").toString();
        report=value;
        entries=report.value("rows").toArray();
        const auto hint=report.value("scopeNote").toString();
        scope->setText(hint);
        scope->setVisible(!hint.isEmpty());
        const QSignalBlocker block(table);
        table->setRowCount(int(entries.size()));
        int focus=0;
        for (int i=0;i<entries.size();++i) {
            const auto row=entries.at(i).toObject();
            const auto mode=row.value("mode").toString();
            if (!id.isEmpty() && row.value("id")==id) focus=i;
            const QStringList values{label(row),mode=="condition" ? tr("Condition") :
                mode=="heartbeat" ? tr("Heartbeat") : tr("Countdown"),{}, {},timeLabel(row.value("deadline").toInteger(),true)};
            for (int j=0;j<values.size();++j) {
                auto *item=new QTableWidgetItem(values.at(j));
                if (j==1 && mode=="condition") item->setToolTip(Qt::convertFromPlainText(metricText(row)));
                table->setItem(i,j,item);
            }
        }
        if (!entries.isEmpty()) table->setCurrentCell(focus,0);
        updateClock();
        if (isVisible()) clock.start();
    }
};

class LocalDialog final : public QDialog {
    Q_DISABLE_COPY_MOVE(LocalDialog)
    Q_DECLARE_TR_FUNCTIONS(LocalDialog)
public:
    using Query=std::function<QJsonObject(const QStringList &)>;
    std::function<void(const QJsonObject &)> updated;
    std::function<void(bool)> notify;
private:
    Query query;
    Panel *panel=new Panel(this,false);
    QLabel *message=note({});
    QPushButton *reload=new QPushButton(tr("Refresh"));
    QPointer<QDialog> review;
    QJsonArray catalog;
    bool working=false;
    qint64 lastRead=0;

    void read(const QStringList &change={}) {
        if (working || review || !isVisible()) return;
        working=true;
        panel->setBusy(true);
        reload->setEnabled(false);
        message->setText(change.isEmpty() ? tr("Reading timers…") : tr("Updating timer…"));
        auto *request=new QFutureWatcher<QJsonObject>(this);
        connect(request,&QFutureWatcher<QJsonObject>::finished,this,[this,request] {
            const auto result=request->result();
            request->deleteLater();
            working=false;
            panel->setBusy(false);
            reload->setEnabled(true);
            lastRead=QDateTime::currentSecsSinceEpoch();
            if (result.contains("error") || !result.value("rows").isArray()) {
                panel->setAllowed({});
                message->setText(result.value("error").toString(tr("Could not verify the timer list. Refresh to try again.")));
                return;
            }
            message->setText(tr("Alerts are shown here while AgentMeter runs. Expired timers remain until acknowledged."));
            catalog=result.value("metrics").toArray();
            panel->display(result);
            panel->setAllowed({"timer-set","timer-check-in","timer-cancel","timer-acknowledge"});
            QJsonObject counts;
            for (const auto *key : {"asOf","active","expired","nextDeadline","earliestExpired"})
                if (result.contains(key)) counts[key]=result.value(key);
            if (updated) updated(counts);
        });
        request->setFuture(QtConcurrent::run([run=query,change] {
            if (!change.isEmpty()) {
                const auto result=run(QStringList{"timer"}+change);
                if (result.contains("error")) return result;
            }
            return run({"timer","list"});
        }));
    }
    void edit(const QString &operation,const QJsonObject &row) {
        if (working || review) return;
        if (operation=="timer-set") {
            auto *editor=new Editor(this,catalog,false);
            review=editor;
            editor->setAttribute(Qt::WA_DeleteOnClose);
            connect(editor,&QDialog::finished,this,[this,editor](int answer) {
                if (review!=editor) return;
                review.clear();
                const auto args=editor->arguments();
                if (answer==QDialog::Accepted && !args.isEmpty()) read(QStringList{"set"}+args);
            });
            editor->open();
            return;
        }
        if (!permitted(row,operation,QDateTime::currentSecsSinceEpoch())) return;
        const auto id=row.value("id").toString();
        const auto name=row.value("name").toString(tr("timer %1").arg(id.left(8).toUpper()));
        const auto effect=operation=="timer-check-in" ? tr("Check in for %1? This restarts its interval or observation.").arg(name) :
            operation=="timer-cancel" ? tr("Cancel %1? Monitoring for this timer will stop.").arg(name) :
            tr("Acknowledge %1 and dismiss its alert?").arg(name);
        auto *confirm=new QMessageBox(QMessageBox::Question,tr("Timers on this computer"),{},
                                    QMessageBox::Yes|QMessageBox::Cancel,this);
        review=confirm;
        confirm->setAttribute(Qt::WA_DeleteOnClose);
        confirm->setTextFormat(Qt::PlainText);
        confirm->setText(effect);
        confirm->setDefaultButton(QMessageBox::Cancel);
        connect(confirm,&QDialog::finished,this,[this,confirm,operation,row,id](int answer) {
            if (review!=confirm) return;
            review.clear();
            if (answer!=QMessageBox::Yes) return;
            if (permitted(row,operation,QDateTime::currentSecsSinceEpoch())) read({operation.mid(6),id});
            else read();
        });
        confirm->open();
    }
    void showEvent(QShowEvent *event) override {
        QDialog::showEvent(event);
        read();
    }
public:
    LocalDialog(QWidget *parent,bool notificationsEnabled,Query request={})
        : QDialog(parent),query(std::move(request)) {
        if (!query) query=[](const auto &args){return Engine::query(args);};
        setWindowTitle(tr("Timers · This computer"));
        setObjectName("localTimers");
        auto *layout=new QVBoxLayout(this);
        layout->addWidget(panel,1);
        layout->addWidget(message);
        auto *notices=notifications(notificationsEnabled);
        layout->addWidget(notices);
        if (!notices->isEnabled()) layout->addWidget(note(notices->toolTip()));
        connect(notices,&QCheckBox::toggled,this,[this](bool on){ if (notify) notify(on); });
        auto *buttons=new QDialogButtonBox(QDialogButtonBox::Close);
        buttons->addButton(reload,QDialogButtonBox::ActionRole);
        layout->addWidget(buttons);
        connect(buttons,&QDialogButtonBox::rejected,this,&QDialog::reject);
        connect(reload,&QPushButton::clicked,this,[this]{read();});
        panel->action=[this](const QString &op,const QJsonObject &row){edit(op,row);};
        panel->refresh=[this]{if (lastRead<QDateTime::currentSecsSinceEpoch()-1) read();};
        resize(QSize(typeSize(710),typeSize(425)).boundedTo(screen()->availableGeometry().size()-QSize(30,60)));
    }
    void reading(const QJsonObject &summary) {
        if (isVisible() && summary.value("asOf").toInteger()>lastRead && !QApplication::activePopupWidget()) read();
    }
};
} // namespace Dashboard::Watchdogs
