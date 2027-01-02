#pragma once

#include "engine.h"
#include "fleet.h"
#include "glancemark.h"
#include "timerpanel.h"
#include <GlanceActivity.h>
#include <QtConcurrent/QtConcurrentRun>
#include <functional>

namespace Dashboard::Glance {
inline const QStringList presets{"attention","quota","build","local","fleet","custom"};
inline const QStringList presetTitles{"Attention","Plan limits","Build activity","Local AI","Fleet overview","Custom slots"};
inline const QStringList scopes{"local","dashboard","fleet","pinned"};
inline const QStringList scopeTitles{"This computer","Follow dashboard","All machines","Pinned computer"};
inline bool installationID(const QString &id) {
    static const QRegularExpression hex(QStringLiteral("\\A[0-9a-f]{32}\\z"));
    return hex.match(id).hasMatch();
}
inline void showSource(QComboBox *picker,const QString &scope) {
    if (scope=="pinned" && picker->count()==3) picker->addItem(scopeTitles.last());
    else if (scope!="pinned" && picker->count()==4) picker->removeItem(3);
    picker->setCurrentIndex(int(scopes.indexOf(scope)));
}
inline qint64 now() { return QDateTime::currentSecsSinceEpoch(); }

struct Settings {
    QString preset="attention",scope="local",pin;
    Style marks;
    bool copies=false,notify=false,repeat=false,quiet=false,hideActive=false;
    qint64 snoozeUntil=0;
    int badge=0;
    bool ringOnly=false;
    bool legacy() const { return preset=="custom"; }
    void chooseView(QString value) {
        preset=presets.contains(value) ? value : "attention";
        if (legacy()) scope="local";
        if (preset=="fleet") scope="fleet";
    }
    void chooseScope(QString value) {
        scope=scopes.contains(value) ? value : "local";
        if ((scope!="local" && legacy()) || (scope!="fleet" && preset=="fleet")) preset="attention";
    }
    static Settings read(const QSettings &prefs) {
        Settings result;
        // Keep an existing four-slot layout on upgrade. The numbered slot,
        // badge and layout codes remain independent of the new presets.
        const bool configured=prefs.contains("panelLayout") || prefs.contains("shown") ||
            prefs.contains("widget0") || prefs.contains("tray0") || prefs.contains("badge");
        result.chooseView(prefs.value("glancePreset",configured ? "custom":"attention").toString());
        result.chooseScope(prefs.value("glanceScope",result.scope).toString());
        if (result.scope=="pinned") result.pin=prefs.value("glancePin").toString();
        result.marks=Style::read(prefs);
        result.copies=prefs.value("glanceCopies",false).toBool();
        result.notify=prefs.value("glanceNotify",false).toBool();
        result.repeat=prefs.value("glanceRepeat",false).toBool();
        result.quiet=prefs.value("glanceQuiet",false).toBool();
        result.hideActive=prefs.value("glanceHideActive",false).toBool();
        const auto until=prefs.value("glanceSnoozeUntil",0).toLongLong();
        if (until>now() && until<=now()+3600) result.snoozeUntil=until;
        result.badge=qBound(0,prefs.value("badge",0).toInt(),int(trayChoices.size())-1);
        result.ringOnly=prefs.value("ringOnly",false).toBool();
        return result;
    }
    void save(QSettings &prefs) const {
        prefs.setValue("glancePreset",preset);
        prefs.setValue("glanceScope",scope);
        if (scope=="pinned" && installationID(pin)) prefs.setValue("glancePin",pin);
        else prefs.remove("glancePin");
        prefs.setValue("glanceCopies",copies);
        prefs.setValue("glanceNotify",notify);
        prefs.setValue("glanceRepeat",repeat);
        prefs.setValue("glanceQuiet",quiet);
        prefs.setValue("glanceHideActive",hideActive);
        prefs.setValue("glanceSnoozeUntil",snoozeUntil);
        prefs.setValue("badge",badge);
        prefs.setValue("ringOnly",ringOnly);
        marks.save(prefs);
    }
};

struct Selection {
    QString scope="local",host="@local",id,key,preset="attention";
    bool valid=true;
    bool operator==(const Selection &s) const {
        return scope==s.scope && host==s.host && id==s.id && key==s.key && preset==s.preset && valid==s.valid;
    }
    QString title() const {
        if (scope=="local") return QObject::tr("This computer");
        if (scope=="fleet") return QObject::tr("All machines");
        if (!valid) return QObject::tr("Machine unavailable");
        return host.isEmpty() ? QObject::tr("Pinned computer") : host;
    }
    QStringList arguments() const {
        if (!valid || !presets.contains(preset) || preset=="custom") return {};
        QStringList args{"glance","--preset",preset,"--json"};
        if (scope=="fleet") args<<"--fleet";
        else if (scope=="machine") args<<"--machine"<<(id.isEmpty() ? host : "id:"+id);
        return args;
    }
    static Selection forView(const Settings &settings,const QJsonObject &machine,bool missing,bool fleet) {
        Selection selection;
        selection.preset=settings.legacy() ? "attention" : settings.preset;
        if (settings.scope=="pinned") {
            selection.scope="machine";
            selection.id=settings.pin;
            selection.host.clear();
            selection.key="pinned:"+settings.pin;
            selection.valid=installationID(settings.pin);
        } else if (settings.scope=="fleet" || (settings.scope=="dashboard" && fleet)) {
            selection.scope="fleet";
            selection.host="@fleet";
        } else if (settings.scope=="dashboard" && (!machine.isEmpty() || missing)) {
            selection.scope="machine";
            selection.host=machine["host"].toString();
            selection.id=machine["machineID"].toString();
            selection.key=machine["selectionKey"].toString();
            selection.valid=!missing && Fleet::valid(selection.host) && !installationID(selection.host.toLower()) &&
                !selection.key.isEmpty() && (machine["machineID"].isNull() || installationID(selection.id));
            // A changed route or freshness classification invalidates an
            // outstanding read, even if the dashboard alias did not change.
            selection.key+="|"+machine["state"].toString()+"|"+machine["connection"].toString()+
                           (machine["readRoute"].toBool() ? "|read":"|summary");
        }
        return selection;
    }
};

struct Limit {
    int provider=-1,minutes=0;
    double left=-1;
    qint64 reset=0;
    QString label,forecast;
    QString period() const { return minutes==300 ? QObject::tr("5h") : QObject::tr("7d"); }
};
struct Metric {QString id,label,text; double value=-1;};

struct Report {
    Selection target;
    QString state="unavailable",source,title,detail,compact;
    qint64 at=0,until=0;
    int waiting=-1,busy=-1;
    qint64 activityAt=0;
    bool waitingComplete=false;
    QList<Metric> metrics;
    QList<Limit> quotas;
    bool current(qint64 time) const {
        return (state=="fresh" || state=="partial") && until>time && (!at || at<=time+10);
    }
    bool stale(qint64 time) const {
        return state=="stale" || ((state=="fresh" || state=="partial") && !current(time));
    }
    QString status(qint64 time) const {
        if (state=="loading") return QObject::tr("Reading…");
        if (state=="denied") return QObject::tr("Access needed");
        if (stale(time)) return QObject::tr("Stale");
        if (!current(time)) return QObject::tr("Unavailable");
        return state=="partial" ? QObject::tr("Partial") : QObject::tr("Current");
    }
    QString evidence(qint64 time) const {
        QStringList parts{status(time)};
        if (!source.isEmpty()) parts<<source;
        if (at>0 && at<=time+10) {
            const auto seconds=qMax<qint64>(0,time-at);
            parts<<(seconds<60 ? QObject::tr("%1s ago").arg(seconds) :
                    seconds<3600 ? QObject::tr("%1m ago").arg(seconds/60) :
                    QLocale().toString(QDateTime::fromSecsSinceEpoch(at),QLocale::ShortFormat));
        } else if (current(time)) parts<<QObject::tr("Age unknown");
        return parts.join(" · ");
    }
    Limit tightest(int provider,qint64 time) const {
        Limit result;
        result.provider=provider;
        if (!current(time)) { if (stale(time)) result.left=-2; return result; }
        for (const auto &limit:quotas)
            if ((provider<0 || provider==limit.provider) && limit.left>=0 &&
                (!limit.reset || limit.reset>time) && (result.left<0 || limit.left<result.left)) result=limit;
        return result;
    }
    QString headline(qint64 time) const {
        if (current(time)) return compact.isEmpty() ? title : compact;
        if (state=="denied") return QObject::tr("Check Fleet access");
        if (stale(time)) return QObject::tr("Waiting for a current report");
        return state=="loading" ? QObject::tr("Reading saved data…") : QObject::tr("No current reading");
    }
    static Report parse(const Selection &selection,const QJsonObject &raw,qint64 time) {
        Report result;
        result.target=selection;
        if (!selection.valid || raw.value("schema")!=1 || raw.contains("error") ||
            raw["scope"]!=selection.scope || raw["preset"]!=selection.preset) return result;
        if (selection.scope=="machine" && selection.host.isEmpty() && installationID(selection.id)) {
            // The engine resolves an exact registered installation ID. A
            // renamed alias may be displayed, never reused as a selector.
            const auto alias=raw["host"].toString();
            if (!Fleet::valid(alias) || installationID(alias.toLower())) return result;
            if (alias!="Machine") result.target.host=alias;
        } else if (raw["host"]!=selection.host) {
            // A blocked ID query intentionally withholds the nickname.
            if (!selection.id.isEmpty() && raw["state"]=="denied" && raw["host"]=="Machine")
                result.state="denied";
            return result;
        }
        result.state=raw["state"].toString();
        result.source=raw["source"].toString().left(40);
        result.at=raw["observedAt"].toInteger();
        // A reporter that does not provide a deadline can only be displayed
        // within the existing Fleet freshness window.
        result.until=raw["validUntil"].toInteger(result.at>0 && result.at<=time+10 ? result.at+150 : 0);
        if (result.at<0 || result.until>4102444800LL) {
            result.state="unavailable";
            result.at=result.until=0;
            return result;
        }
        if (!result.current(time)) return result;
        result.title=raw["title"].toString().left(160);
        result.detail=raw["detail"].toString().left(240);
        result.compact=raw["compact"].toString().left(160);
        result.waiting=raw["waiting"].toInt(-1);
        result.busy=raw["busy"].toInt(-1);
        result.activityAt=raw["activityAt"].toInteger();
        result.waitingComplete=result.waiting>=0 && (raw.contains("waitingComplete")
            ? raw["waitingComplete"].toBool() : result.state=="fresh");
        for (const QJsonValue row:raw["metrics"].toArray()) {
            const auto name=row["label"].toString().left(64),text=row["text"].toString().left(96);
            if (!name.isEmpty() && !text.isEmpty())
                result.metrics.append({row["id"].toString(),name,text,row["value"].toDouble(-1)});
            if (result.metrics.size()==8) break;
        }
        for (const QJsonValue row:raw["quotas"].toArray()) {
            const auto kind=row["provider"].toInt(-1), minutes=row["minutes"].toInt();
            const auto reset=row["reset"].toInteger();
            const auto number=row["leftPct"].toDouble(-1);
            if (kind<0 || kind>4 || (minutes!=300 && minutes!=10080) || (reset && reset<=time) ||
                !qIsFinite(number) || number>100 || number<0) continue;
            const auto deadline=row["forecastUntil"].toInteger();
            auto forecast=row["forecast"].toString().trimmed();
            if (deadline<=time || (reset && deadline>reset) || forecast.size()>64 ||
                std::any_of(forecast.cbegin(),forecast.cend(),[](QChar ch){return !ch.isPrint();})) forecast.clear();
            if (!forecast.isEmpty()) result.until=qMin(result.until,deadline);
            result.quotas.append({kind,minutes,number,reset,row["label"].toString().left(60),forecast});
            if (reset) result.until=qMin(result.until,reset);
            if (result.quotas.size()==64) break;
        }
        return result;
    }
};

// Routine notices have no access to timer delivery, security reminders,
// host aliases or private report data. Never replay an alert after a pause.
class Routine {
    AMGlanceActivity activity{};
    Watchdogs::WaitingReminder waits;
    Selection source;
public:
    enum Result {NoNotice,Waiting,Quiet};
    void reset() {activity={};waits.reset();}
    Result observe(const Settings &settings,const Report &report,qint64 time,bool active,bool presenting) {
        if (!(source==report.target)) {reset();waits={};source=report.target;}
        if (presenting || (active && settings.hideActive) || time<settings.snoozeUntil ||
            !report.current(time) || !report.waitingComplete) {reset();return NoNotice;}
        if (!settings.quiet) activity={};
        const bool finished=settings.quiet && am_glance_activity_observe(&activity,report.activityAt,
            report.until,time,report.busy,report.waiting);
        if (!settings.notify) waits.reset();
        else if (!waits.update(report.waiting,time,settings.repeat,report.until).isEmpty()) return Waiting;
        return finished ? Quiet : NoNotice;
    }
};

// One read drives the tray and all displays. Session changes retire in-flight
// replies immediately. Nothing in this reader contacts or refreshes a host.
class Reader final : public QObject {
    Q_DISABLE_COPY_MOVE(Reader)
public:
    using Query=std::function<QJsonObject(const QStringList &)>;
    std::function<void(const Report &)> changed;
    Query query=[](const QStringList &args){return Engine::query(args);};
    Report report;
private:
    QFutureWatcher<QJsonObject> worker;
    QTimer cadence,expiry;
    Selection selected,started;
    bool enabled=false,busy=false,again=false;
    quint64 revision=0,ticket=0;
    void present() {
        expiry.stop();
        if (report.current(now())) {
            const auto ms=report.until*1000-QDateTime::currentMSecsSinceEpoch();
            expiry.start(int(qBound(qint64(1),ms,qint64(86400000))));
        }
        if (changed) changed(report);
    }
public:
    Reader() {
        cadence.setInterval(30000);
        expiry.setSingleShot(true);
        expiry.setTimerType(Qt::PreciseTimer);
        connect(&cadence,&QTimer::timeout,this,&Reader::refresh);
        connect(&expiry,&QTimer::timeout,this,[this] {
            present();
            refresh();
        });
        connect(&worker,&QFutureWatcher<QJsonObject>::finished,this,[this] {
            busy=false;
            if (enabled && ticket==revision && started==selected) {
                report=Report::parse(selected,worker.result(),now());
                present();
            }
            if (again) {again=false;refresh();}
        });
    }
    void select(const Selection &target,bool active) {
        if (target==selected && active==enabled) return;
        enabled=active;
        selected=target;
        ++revision;
        again=false;
        cadence.stop();
        report=Report{};
        report.target=selected;
        if (active && target.valid) report.state="loading";
        present();
        if (active && target.valid) {cadence.start();refresh();}
    }
    void refresh() {
        if (!enabled || !selected.valid) return;
        if (busy) {again=true;return;}
        const auto args=selected.arguments();
        if (args.isEmpty()) return;
        started=selected;
        ticket=revision;
        busy=true;
        worker.setFuture(QtConcurrent::run([call=query,args]{return call(args);}));
    }
    void stop() {changed={};select({},false);worker.waitForFinished();}
};
} // namespace Dashboard::Glance
