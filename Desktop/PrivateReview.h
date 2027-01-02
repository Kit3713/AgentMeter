#pragma once

#include "diagnosticwidgets.h"
#include "accesspolicy.h"
#include <optional>
#include "engine.h"
#include "fleet.h"
#include "GuardRecipient.h"
#include <LiveGuard.h>
#include <QCryptographicHash>
#include <QtConcurrent/QtConcurrentRun>
#include <atomic>
#include <memory>
#ifdef Q_OS_WIN
#include "PrivateReviewWindows.h"
#elif defined(Q_OS_LINUX)
#include <unistd.h>
#endif

// A private, in-process desktop surface. Never put notices, sessions or
// plaintext in a dashboard model, a clipboard, a command line or a log.
namespace Dashboard::PrivateReview {
inline qint64 now() { return QDateTime::currentSecsSinceEpoch(); }
// Include the viewing computer's offset and the full date. Even the
// 15-minute review period can cross midnight or a daylight-saving change.
inline QString reviewTime(qint64 stamp) {
    if (stamp<=0) return {};
    return QDateTime::fromSecsSinceEpoch(stamp).toString(QStringLiteral("yyyy-MM-dd HH:mm:ss ttt"));
}
inline bool validID(const QString &id) {
    static const QRegularExpression pattern(QStringLiteral("\\A[0-9a-f]{32}\\z"));
    return pattern.match(id).hasMatch();
}
// Leave the wire and clipboard values intact. Spaces give the label safe
// wrap positions even on narrow screens or with larger accessibility text.
inline QString verificationText(const QString &value) {
    QString output;
    for (qsizetype offset=0;offset<value.size();offset+=8) {
        if (offset) output+=offset%32 ? ' ' : '\n';
        output+=value.mid(offset,8);
    }
    return output;
}
// Only offer an exact preview rebuilt from the verified local public key
// and the current installation IDs. No shell fragments, apply flag or PIN.
inline bool validSetup(const QJsonObject &setup,const QByteArray &modulus,const QString &reporter) {
    const auto controller=setup["controller"].toString();
    if (modulus.size()!=384 || !(modulus.front() & 0x80) || !(modulus.back() & 1) ||
        !validID(controller) || !validID(reporter) || controller==reporter ||
        setup["reporter"].toString()!=reporter) return false;
    const auto key=QStringLiteral("am1_")+QString::fromLatin1(modulus.toBase64(QByteArray::Base64UrlEncoding));
    const auto pin=QString::fromLatin1(QCryptographicHash::hash(modulus,QCryptographicHash::Sha256).toHex());
    const auto preview=QStringLiteral("agentmeter manage approve-alerts %1 --expected-id %2 --recipient %3 --hours 1 --notifications")
        .arg(controller,reporter,key);
    return setup["key"].toString()==key && setup["pin"].toString()==pin &&
           setup["preview"].toString()==preview;
}
struct Target {
    bool remote=false;
    QString host, identity, selection;
    qint64 until=0;
    bool managed=false,manual=false,notifications=false;
    explicit Target(const QJsonObject &machine) : remote(!machine.isEmpty()),
        host(machine["host"].toString()), identity(machine["machineID"].toString()),
        selection(machine["selectionKey"].toString()), until(machine["freshUntil"].toInteger()) {
        // Missing controller hints must never opt an older reporter into
        // a feature whose approval syntax and signal route it cannot handle.
        manual=!remote || (!machine["version"].toString().isEmpty() && machine["privateAlertsSupported"].toBool());
        notifications=manual && (!remote || machine["backgroundAlertsSupported"].toBool());
        managed=Fleet::valid(host) && validID(identity) && !selection.isEmpty() &&
            machine["mode"]=="managed" && machine["role"]=="administrator" &&
            machine["connection"]=="ssh" && machine["enrolled"].toBool() &&
            machine["readRoute"].toBool() && machine["fresh"].toBool() && !machine["paused"].toBool();
    }
    bool available() const {return !remote || (managed && manual && now()<until);}
    bool matches(const Target &other) const {
        return remote==other.remote && host==other.host && identity==other.identity && selection==other.selection;
    }
};

// These parsers are also exercised by synthetic platform-independent tests.
inline QString subject(const QByteArray &stat,qint64 pid,quint32 uid) {
    // /proc/pid/stat field 22 is the start tick. The command in field 2
    // can contain whitespace and closing parentheses.
    const auto end=stat.lastIndexOf(") ");
    if (!uid || pid<=0 || end<0 || !stat.startsWith(QByteArray::number(pid)+" (")) return {};
    const auto raw=stat.mid(end+2).simplified().split(' ').value(19);
    bool ok=false;
    const auto start=raw.toULongLong(&ok);
    if (!ok || !start || raw!=QByteArray::number(start)) return {};
    return QString("%1,%2,%3").arg(pid).arg(start).arg(uid);
}
inline QByteArray localSession(const QByteArray &output,quint32 uid) {
    if (!uid || output.size()>4096) return {};
    QMap<QByteArray,QByteArray> values;
    for (const auto &line:output.split('\n')) {
        if (line.isEmpty()) continue;
        const auto equal=line.indexOf('=');
        if (equal<=0 || values.contains(line.left(equal))) return {};
        values.insert(line.left(equal),line.mid(equal+1));
    }
    return values["User"]==QByteArray::number(uid) && values["Class"]=="user" &&
        values["Remote"]=="no" && values["LockedHint"]=="no" && values["Active"]=="yes" &&
        !values["Seat"].isEmpty() && (values["Type"]=="x11" || values["Type"]=="wayland") ?
        values["Id"] : QByteArray();
}
inline bool policyMatches(const QByteArray &xml) {
    QXmlStreamReader reader(xml);
    bool found=false;
    while (!reader.atEnd()) {
        reader.readNext();
        if (!reader.isStartElement() || reader.name()!=u"action" ||
            reader.attributes().value("id")!=u"io.github.kit3713.AgentMeter.review") continue;
        if (found) return false;
        found=true;
        QMap<QString,QString> defaults;
        while (reader.readNextStartElement()) {
            if (reader.name()!=u"defaults") { reader.skipCurrentElement(); continue; }
            while (reader.readNextStartElement()) {
                const auto name=reader.name().toString();
                if (defaults.contains(name)) return false;
                defaults[name]=reader.readElementText().trimmed();
            }
        }
        if (defaults["allow_any"]!="no" || defaults["allow_inactive"]!="no" ||
            defaults["allow_active"]!="auth_admin") return false;
    }
    return found && !reader.hasError();
}
#ifdef Q_OS_LINUX
inline bool systemFile(const QString &path) {
    const QFileInfo f(path);
    return f.isFile() && f.ownerId()==0 &&
        !(f.permissions() & (QFileDevice::WriteGroup|QFileDevice::WriteOther));
}
inline bool linuxPolicy() {
    const auto platform=QGuiApplication::platformName();
    if ((platform!="xcb" && platform!="wayland" && platform!="wayland-egl") ||
        !getuid() || getuid()!=geteuid()) return false;
    QFile policy("/usr/share/polkit-1/actions/io.github.kit3713.AgentMeter.review.policy");
    return systemFile("/usr/bin/pkcheck") && systemFile("/usr/bin/loginctl") && systemFile(policy.fileName()) &&
        policy.open(QIODevice::ReadOnly) && policy.size()<=32768 && policyMatches(policy.readAll());
}
inline void processSetup(QProcess &process) {
    QProcessEnvironment clean;
    clean.insert("PATH","/usr/bin:/bin");
    clean.insert("LC_ALL","C");
    process.setProcessEnvironment(clean);
    process.setWorkingDirectory("/");
    process.setStandardInputFile(QProcess::nullDevice());
    process.setStandardErrorFile(QProcess::nullDevice());
}
inline QByteArray loginSession() {
    QProcess p;
    processSetup(p);
    p.start("/usr/bin/loginctl",{"--no-pager","show-session","self","--property=Id","--property=User",
        "--property=Class","--property=Type","--property=Seat","--property=Active",
        "--property=Remote","--property=LockedHint"});
    if (!p.waitForFinished(2500) || p.exitStatus()!=QProcess::NormalExit || p.exitCode()!=0) return {};
    return localSession(p.readAllStandardOutput(),getuid());
}
#endif

struct Approval {
    std::atomic_bool valid{true}, used{false};
    QDeadlineTimer deadline{12000,Qt::PreciseTimer};
    bool live() const { return valid.load() && !deadline.hasExpired(); }
    bool take() {return live() && !used.exchange(true);}
};

inline QThreadPool *queue() {
    static QThreadPool pool;
    static const bool serial=[] { pool.setMaxThreadCount(1); return true; }();
    Q_UNUSED(serial);
    return &pool;
}

struct Request {
    QString operation,host,identity,session;
    QByteArray recipient,bytes;
};
inline QJsonObject bridge(const Request &request) {
    if (qEnvironmentVariableIsSet("AGENTMETER_TEST_HOME")) return {};
    QJsonObject body{{"operation",request.operation},
        {"context",Engine::context(QDir::homePath(),QSettings().value("local").toString())}};
    if (!request.host.isEmpty()) body["host"]=request.host;
    if (!request.identity.isEmpty()) body["identity"]=request.identity;
    if (!request.session.isEmpty()) body["session"]=request.session;
    if (!request.recipient.isEmpty()) body["recipient"]=QString::fromLatin1(request.recipient.toBase64());
    if (!request.bytes.isEmpty()) body["bytes"]=QString::fromLatin1(request.bytes.toBase64());
    auto input=QJsonDocument(body).toJson(QJsonDocument::Compact);
    QByteArray output(32768,0);
    const auto n=am_guard_desktop_v1(reinterpret_cast<const uint8_t *>(input.constData()),input.size(),
        reinterpret_cast<uint8_t *>(output.data()),output.size());
    input.fill(0);
    if (n<=0 || n>output.size()) return {};
    output.resize(n);
    const auto result=QJsonDocument::fromJson(output).object();
    output.fill(0);
    return result;
}

// Key provider calls and the private bridge run in the same serial queue.
// A caller cannot pass a free-form request, endpoint or arbitrary command.
using Invoke=std::function<QJsonObject(const Request &)>;
using Authorize=std::function<void(bool)>;
struct Backend {
    Invoke invoke=bridge;
    ProgramAccess::Query access=ProgramAccess::query;
    std::function<QByteArray()> lookup=GuardRecipient::existingPublicKey;
    std::function<GuardRecipient::Result(quintptr,const GuardRecipient::Approval &)> pair=GuardRecipient::pair;
    std::function<GuardRecipient::Result(quintptr,const QByteArray &,const QByteArray &,
                                         const GuardRecipient::Approval &)> open=GuardRecipient::open;
    std::function<void()> forget=GuardRecipient::forget;
#ifdef AGENTMETER_PRIVATE_TESTS
    std::function<void(Authorize)> fakeAuth;
    std::function<qint64()> fakeNow;
#endif
};
inline QString barrier(bool remote) {
#if defined(Q_OS_WIN)
    if (!PrivateReviewWindows::localConsole()) return QObject::tr("Use the unlocked local Windows console with Windows Hello.");
#elif defined(Q_OS_LINUX)
    if (!linuxPolicy()) return QObject::tr("Use a local graphical session with the AgentMeter administrator policy installed.");
#else
    return QObject::tr("Use the native Mac app to review private alerts.");
#endif
    if (remote && !GuardRecipient::supported())
        return QObject::tr("No supported operator key provider on this computer.");
    return {};
}
inline void release(const Invoke &invoke,const QString &session) {
    if (!validID(session)) return;
    queue()->start([invoke,session]{invoke({"stop",{},{},session,{},{}});});
}

} // namespace Dashboard::PrivateReview
#include "PrivateNotices.h"

namespace Dashboard::PrivateReview {
class Dialog final : public QDialog {
    Q_DISABLE_COPY_MOVE(Dialog)
    Q_DECLARE_TR_FUNCTIONS(Dialog)
    Target target;
    Backend backend;
    std::optional<ProgramAccess::Action> accessAction;
    QLabel *heading=nullptr;
    QStringList history;
    int historyPage=0;
    QPushButton *previousPage=nullptr,*nextPage=nullptr;
    QPointer<Notices> observer;
    QString reviewedToken;
    bool background=false,quick=false,manualQuick=false;
    QCheckBox *includeNotifications=nullptr;
    QLabel *notificationHint=nullptr;
    QWidget *intro=new QWidget;
    QScrollArea *scroll=new QScrollArea;
    QWidget *copyRow=nullptr;
    QPushButton *guide=nullptr;
    QLabel *notice=Diagnostics::label({},"alertStatus");
    QLabel *scope=Diagnostics::label({},"alertScope");
    QLabel *fingerprint=Diagnostics::label({},"alertFingerprint");
    QLabel *evidence=Diagnostics::label({},"privateEvidence");
    QPushButton *arm=Diagnostics::action("privateStart",tr("Start 30-minute watch"),true);
    QCheckBox *fileAccess=nullptr;
    QCheckBox *network=nullptr;
    QCheckBox *followOption=nullptr;
    QPushButton *stopFollow=nullptr;
    QLabel *followStatus=nullptr;
    QLabel *followHint=nullptr;
    QPushButton *pair=Diagnostics::action("privatePair",tr("Set up operator key…"),true);
    QPushButton *copy=Diagnostics::action("privateCopy",tr("Copy public key"));
    QPushButton *copyPreview=Diagnostics::action("privateCopyPreview",tr("Copy preview command"));
    QPushButton *fetch=Diagnostics::action("privateFetch",tr("Check reporter"),true);
    QPushButton *review=Diagnostics::action("privateReview",tr("Verify and review…"),true);
    QPushButton *discard=Diagnostics::action("privateDiscard",tr("Discard report"));
    QPushButton *stop=Diagnostics::action("privateStop",tr("Stop"));
    QPushButton *conceal=Diagnostics::action("privateConceal",tr("Hide details"));
    QTimer heartbeat,reviewDeadline;
    QElapsedTimer idle;
    QDeadlineTimer reveal;
    qint64 detailsUntil=0,expires=0,nextPoll=0;
    quint64 generation=0;
    bool busy=false,authenticating=false,pending=false,retired=false;
    QString session,publicKey,previewCommand;
    // The original packet and any follow-up authority have independent
    // lifetimes. A positive follow-up never renews or opens private details.
    QString followID;
    qint64 followUntil=0,nextFollow=0;
    QDeadlineTimer followDeadline;
    bool followRequested=false;
    QByteArray recipient,sealed;
    std::shared_ptr<Approval> permit;
#ifdef Q_OS_LINUX
    QPointer<QProcess> prompt;
    QByteArray login;
    qint64 nextLoginCheck=0;
#endif
    bool test() const {
#ifdef AGENTMETER_PRIVATE_TESTS
        return bool(backend.fakeAuth);
#else
        return false;
#endif
    }
    bool foreground() const {
        return isVisible() && !retired && !isMinimized() && target.available() &&
            (test() || (QApplication::activeWindow()==this && QGuiApplication::applicationState()==Qt::ApplicationActive));
    }
    qint64 clockTime() const {
#ifdef AGENTMETER_PRIVATE_TESTS
        if (test() && backend.fakeNow) return backend.fakeNow();
#endif
        return now();
    }
    bool current() const {return !expires || clockTime()<expires;}
    static bool fetching(const QString &op) {return op=="fetch" || op=="fetch-follow" || op=="quick-fetch";}
    static bool startsWatch(const QString &op) {
        return op=="start" || op=="start-access" || op=="start-network" || op=="start-both";
    }
    QString startOperation() const {
        const bool access=fileAccess && fileAccess->isChecked();
        if (network && network->isChecked()) return access ? "start-both" : "start-network";
        return access ? "start-access" : "start";
    }
    void message(const QString &text,bool warningState=false) {
        notice->setText(text);
        notice->setStyleSheet("color:"+(warningState ? warning : detailColor()).name()+";");
    }
    void controls() {
        const bool show=!evidence->text().isEmpty();
        if (accessAction) {
            intro->hide();
            copyRow->hide();
            scope->hide();
            fingerprint->hide();
            for (auto *button:{arm,pair,fetch,discard,stop}) button->hide();
            conceal->setVisible(show);
            evidence->setVisible(show);
            review->setVisible(!show);
            review->setEnabled(!busy && !retired);
            previousPage->setVisible(show && history.size()>1);
            nextPage->setVisible(show && history.size()>1);
            previousPage->setEnabled(historyPage>0);
            nextPage->setEnabled(historyPage+1<history.size());
            return;
        }
        const bool registered=!publicKey.isEmpty();
        const bool setup=registered && !show && session.isEmpty() && followID.isEmpty();
        intro->setVisible(!background && !quick && !registered && session.isEmpty() && !show);
        if (guide) guide->setVisible(!show && !quick && session.isEmpty() && followID.isEmpty());
        scope->setVisible(!show && !scope->text().isEmpty());
        arm->setVisible(!background && !target.remote && session.isEmpty() && !show);
        for (auto *option:{fileAccess,network})
            if (option) option->setEnabled(!busy && !retired && session.isEmpty());
        pair->setVisible(target.remote && !quick && !registered && !show && session.isEmpty());
        if (includeNotifications) includeNotifications->setVisible(setup);
        if (notificationHint) notificationHint->setVisible(setup);
        copyRow->setVisible(setup);
        fingerprint->setVisible(setup);
        fetch->setVisible(registered && !show && session.isEmpty());
        if (followOption) {
            followOption->setVisible(setup);
            followHint->setVisible(setup);
            followOption->setEnabled(!busy && !retired && session.isEmpty() && followID.isEmpty());
            followStatus->setVisible(registered && !followStatus->text().isEmpty());
            stopFollow->setVisible(!followID.isEmpty());
        }
        review->setVisible(!show && (background || (!session.isEmpty() && (!target.remote || !sealed.isEmpty()))));
        discard->setVisible(target.remote && !session.isEmpty() && !show && !sealed.isEmpty());
        stop->setVisible(!session.isEmpty() || registered);
        stop->setText(target.remote ? tr("End review") : tr("Stop watch"));
        conceal->setVisible(show);
        evidence->setVisible(show);
        for (auto *button:{arm,pair,copy,copyPreview,fetch,review,discard}) button->setEnabled(!busy && !retired && target.available());
    }
    void redact() {
        reviewDeadline.stop();
        evidence->clear();
        history.clear();
        historyPage=0;
        detailsUntil=0;
        controls();
    }
    void retireSession() {
        release(backend.invoke,session);
        session.clear();
        expires=0;
        sealed.fill(0);
        sealed.clear();
        pending=false;
    }
    void cancel() {
        ++generation;
        if (permit) permit->valid=false;
        permit.reset();
#ifdef Q_OS_WIN
        if (authenticating && !test()) PrivateReviewWindows::cancel(this);
#elif defined(Q_OS_LINUX)
        if (prompt) {
            prompt->disconnect(this);
            prompt->kill();
            prompt->deleteLater();
            prompt.clear();
        }
#endif
        busy=false;
        authenticating=false;
    }
    void finishFollow(const QString &reason={}) {
        if (!followOption) return;
        if (!followID.isEmpty()) {
            if (busy) cancel();
            release(backend.invoke,followID);
            followID.clear();
        }
        followRequested=false;
        followUntil=nextFollow=0;
        followOption->setChecked(false);
        followStatus->setText(reason);
        controls();
    }
    void end(const QString &reason={}) {
        cancel();
        finishFollow();
        retireSession();
        for (auto *option:{fileAccess,network}) if (option) option->setChecked(false);
        quick=false;
        if (target.remote && (!observer || !observer->reporters())) backend.forget();
        recipient.clear();
        publicKey.clear();
        previewCommand.clear();
        copyPreview->setText(tr("Copy preview command"));
        fingerprint->clear();
        scope->clear();
        redact();
        message(reason.isEmpty() ? tr("Review ended. No details retained here.") : reason);
    }
    void retire() {
        if (retired) return;
        retired=true;
        heartbeat.stop();
        end();
    }
    void deny() {
        cancel();
        if (followRequested) {
            retireSession();
            scope->clear();
        }
        finishFollow();
        redact();
        message(tr("Verification unavailable or cancelled. No details shown."),true);
    }

    static QJsonObject perform(const Backend &backend,Request req,const QByteArray &ciphertext,
                              const std::shared_ptr<Approval> &grant,quintptr window) {
        const auto consume=[grant] {return grant && grant->take();};
        if (req.operation=="quick-fetch") {
            req.recipient=backend.lookup();
            if (req.recipient.size()!=384) return {};
            req.operation="fetch";
            auto value=backend.invoke(req);
            value["modulus"]=QString::fromLatin1(req.recipient.toBase64());
            return value;
        }
        if (req.operation=="recipient") {
            const auto key=backend.pair(window,consume);
            if (!key.ok() || key.data.size()!=384 || !grant->used || !grant->live()) return {};
            req.recipient=key.data;
            auto result=backend.invoke(req);
            result["modulus"]=QString::fromLatin1(key.data.toBase64());
            return result;
        }
        if (req.operation=="open") {
            auto frame=backend.open(window,req.recipient,ciphertext,consume);
            if (!frame.ok() || frame.data.size()>300 || !grant->used || !grant->live()) {
                frame.data.fill(0);
                return {};
            }
            req.bytes=std::move(frame.data);
            const auto result=backend.invoke(req);
            req.bytes.fill(0);
            return result;
        }
        if ((req.operation=="review" || req.operation=="monitor-open") && !consume()) return {};
        return backend.invoke(req);
    }
    void send(const QString &operation) {
        const bool follow=operation=="follow";
        const bool remote=fetching(operation) || operation=="open" || follow || operation=="recipient";
        if (follow && (!foreground() || busy || followID.isEmpty() || clockTime()>=followUntil ||
                       followDeadline.hasExpired() || recipient.size()!=384)) {
            finishFollow(tr("Automatic checks stopped."));
            return;
        }
        const bool needsAuth=operation=="access" || operation=="review" || operation=="monitor-open" || operation=="open" || operation=="recipient";
        if (!current() || !target.available() || retired || !isVisible()) {end();return;}
        if (needsAuth && (!foreground() || !permit || !permit->live())) {deny();return;}
        const Request req{operation,remote ? target.host : QString(),remote ? target.identity : QString(),
                          follow ? followID : session,remote ? recipient : QByteArray(),{}};
        const auto ticket=++generation;
        busy=true;
        controls();
        auto *worker=new QFutureWatcher<QJsonObject>(qApp);
        const auto done=[guard=QPointer<Dialog>(this),ticket,worker,operation,invoke=backend.invoke,needsAuth] {
            const auto response=worker->result();
            worker->deleteLater();
            const bool created=fetching(operation) || startsWatch(operation);
            if (!guard || guard->retired || ticket!=guard->generation || !guard->isVisible() ||
                !guard->current() || !guard->target.available()) {
                if (created) release(invoke,response["session"].toString());
                if (operation=="open") release(invoke,response["followSession"].toString());
                if (guard && ticket==guard->generation) guard->end();
                return;
            }
            if (needsAuth && (!guard->foreground() || !guard->permit || !guard->permit->live() ||
                              !guard->permit->used)) {
                if (operation=="open") release(invoke,response["followSession"].toString());
                guard->end(tr("Review closed. Verify again."));
                return;
            }
            guard->busy=false;
            guard->permit.reset();
            guard->acceptReply(operation,response);
        };
        connect(worker,&QFutureWatcher<QJsonObject>::finished,worker,done);
        worker->setFuture(QtConcurrent::run(queue(),[backend=backend,req,ciphertext=sealed,grant=permit,
                                                        action=accessAction,handle=quintptr(winId())] {
            if (action) {
                if (req.operation!="access" || !grant || !grant->take()) return QJsonObject{};
                return action->run(backend.access,true);
            }
            return perform(backend,req,ciphertext,grant,handle);
        }));
    }
    static QByteArray decode(const QJsonValue &raw) {
        const auto value=raw.toString().toLatin1();
        if (value.size()!=512) return {};
        const auto bytes=QByteArray::fromBase64(value,QByteArray::AbortOnBase64DecodingErrors);
        return bytes.size()==384 && bytes.toBase64()==value ? bytes : QByteArray();
    }
    void beginFollow(const QJsonObject &result) {
        const auto id=result["followSession"].toString();
        const auto until=result["followUntil"].toInteger();
        const auto time=clockTime();
        if (!followRequested || !validID(id) || id==session || !foreground() || !result["fresh"].toBool() ||
            until<=time || until>time+300) {
            if (id!=session) release(backend.invoke,id);
            finishFollow(followRequested ? tr("Automatic checks unavailable for this report.") : QString());
            return;
        }
        followRequested=false;
        followID=id;
        followUntil=until;
        followDeadline=QDeadlineTimer((until-time)*1000,Qt::PreciseTimer);
        nextFollow=time+30;
        followStatus->setText(tr("Checking every 30 seconds until %1. No details will open automatically.")
                              .arg(reviewTime(until)));
    }
    void followReply(const QJsonObject &result) {
        const auto time=clockTime();
        const auto at=result["asOf"].toInteger();
        const auto until=result["expiresAt"].toInteger();
        if (!foreground() || followID.isEmpty() || followDeadline.hasExpired() || time>=followUntil ||
            result.contains("error") || result["session"]!=followID || !result["fresh"].toBool() ||
            !result["pending"].isBool() || at<time-150 || at>time+10 || until<=time || until>followUntil) {
            finishFollow(tr("Automatic checks stopped. Check the reporter and its access again."));
            return;
        }
        if (result["pending"].toBool()) {
            finishFollow(tr("New private activity. Check the reporter and verify again to review."));
            return;
        }
        followUntil=until;
        nextFollow=time+30;
        controls();
    }
    void showHistory(int index) {
        if (index<0 || index>=history.size() || !foreground() || reveal.hasExpired() || clockTime()>=detailsUntil) return;
        historyPage=index;
        evidence->setText(history.at(index));
        message(tr("Access history · Page %1 of %2 · Hides after 20 seconds idle or 45 seconds total.")
                 .arg(index+1).arg(history.size()));
        controls();
        scroll->verticalScrollBar()->setValue(0);
    }
    void acceptReply(const QString &op,const QJsonObject &result) {
        if (accessAction) {
            if (op!="access") return;
            if (!accessAction->history()) {
                if (accessAction->applied(result,clockTime())) accept();
                else {message(tr("Change not confirmed. Close and refresh the current setting."),true);controls();}
                return;
            }
            history=ProgramAccess::historyPages(result,clockTime());
            if (history.isEmpty()) {message(tr("History unavailable. No details shown."),true);controls();return;}
            detailsUntil=clockTime()+45;
            reveal=QDeadlineTimer(45000,Qt::PreciseTimer);
            reviewDeadline.start(45000);
            idle.restart();
            showHistory(0);
            conceal->setFocus(Qt::OtherFocusReason);
            return;
        }
        if (op=="follow") {followReply(result);return;}
        const auto refuse=[&] {
            if ((startsWatch(op) || fetching(op)) && result["session"]!=session)
                release(backend.invoke,result["session"].toString());
            if (op=="open" && result["followSession"]!=session) release(backend.invoke,result["followSession"].toString());
            if (op=="quick-fetch") {
                end(tr("Review unavailable. Check this reporter’s approval and operator key. Use setup if this desktop no longer has the approved key."));
            } else if (op=="fetch-follow" && !result.contains("session") && !result.contains("fresh")) {
                // An older reporter can still support a one-time request.
                // Do not silently fall back or discard the public pairing.
                finishFollow();
                message(tr("Automatic checks unavailable. Try a one-time reporter check."),true);
            } else {
                end(tr("Private review unavailable. Check the selected computer, alert access and session, then retry."));
            }
        };
        if (result.isEmpty() || result.contains("error") ||
            (result.contains("fresh") && !result["fresh"].toBool())) {refuse();return;}
        if (op=="recipient") {
            const auto pin=result["pin"].toString();
            const auto key=result["key"].toString();
            const auto modulus=decode(result["modulus"]);
            if (!validSetup(result,modulus,target.identity)) {refuse();return;}
            recipient=modulus;
            publicKey=key;
            previewCommand=result["preview"].toString();
            fingerprint->setText(tr("Controller\n%1\nReporter\n%2\nPublic key fingerprint\n%3")
                .arg(verificationText(result["controller"].toString()),verificationText(target.identity),
                     verificationText(pin)));
            message(tr("Run the preview on the reporter. Compare both IDs and the public key fingerprint before approving. Ignore spaces and line breaks."));
            controls();
            return;
        }
        const auto at=result["asOf"].toInteger();
        const auto until=result["expiresAt"].toInteger();
        const auto time=clockTime();
        if (at<time-150 || at>time+10 || until<=time) {refuse();return;}
        if (op=="review" || op=="open" || op=="monitor-open") {
            const auto rows=result["rows"].toArray();
            if (!result["title"].isString() || !result["summary"].isString() || !result["note"].isString() ||
                !result["rows"].isArray() || rows.size()>32 ||
                (op=="monitor-open" ? (!background || target.remote || result["host"]!="This computer" ||
                 !result["fresh"].toBool() || !canReadBackground()) : !validID(session)) ||
                (target.remote && (result["host"]!=target.host ||
                 (publicKey.isEmpty() && !canReadBackground())))) {refuse();return;}
            QStringList lines{tr("Checked %1").arg(reviewTime(at)),result["summary"].toString(),result["note"].toString()};
            for (const QJsonValue row:rows) {
                if (!row["title"].isString() || !row["value"].isString() || !row["note"].isString()) {refuse();return;}
                auto line=row["title"].toString()+" · "+row["value"].toString();
                if (row["state"]=="review") line=tr("Review · %1").arg(line);
                if (row["at"].toInteger()>0) line+=" · "+reviewTime(row["at"].toInteger());
                lines<<QString()<<line<<row["note"].toString();
            }
            detailsUntil=qMin(until,time+45);
            if (expires) detailsUntil=qMin(detailsUntil,expires);
            if (target.remote) detailsUntil=qMin(detailsUntil,target.until);
            const auto remaining=detailsUntil*1000-(test() ? time*1000 : QDateTime::currentMSecsSinceEpoch());
            if (remaining<=0 || remaining>45000) {refuse();return;}
            reveal=QDeadlineTimer(remaining,Qt::PreciseTimer);
            reviewDeadline.start(int(remaining));
            idle.restart();
            if (target.remote) {
                beginFollow(result);
                retireSession();
                scope->clear();
            }
            evidence->setText(lines.join("\n"));
            message(tr("Private review · Hidden after 20 seconds without interaction or 45 seconds total."));
            controls();
            scroll->verticalScrollBar()->setValue(0);
            conceal->setFocus(Qt::OtherFocusReason);
            if (observer && !reviewedToken.isEmpty())
                observer->dismiss(Notices::key(target),reviewedToken);
            return;
        }
        const auto id=result["session"].toString();
        auto packet=decode(result["sealed"]);
        if (!validID(id) || (op=="status" && id!=session) || !result["pending"].isBool() ||
            (target.remote && (result.contains("sealed") || result["pending"].toBool()) && packet.isEmpty())) {
            refuse();return;
        }
        if (op=="quick-fetch") {
            recipient=decode(result["modulus"]);
            if (!foreground() || !result["fresh"].toBool() || packet.isEmpty() ||
                recipient.size()!=384 || !quick || !canReadBackground()) {refuse();return;}
        }
        session=id;
        sealed=packet;
        pending=result["pending"].toBool();
        expires=qMin(until,expires ? expires : time+1800);
        nextPoll=time+2;
        if (target.remote) message(tr("Sealed report ready. Verify to check for notices."));
        else message(pending ? tr("A private notice is waiting.") : tr("No pending notices in this sample."),pending);
        QStringList facts{tr("Checked %1\nExpires %2").arg(reviewTime(at),reviewTime(expires))};
        const auto active=result["active"].toInteger(-1),total=result["total"].toInteger(-1);
        if (total>0 && total<=17 && active>=0 && active<=total)
            facts<<tr("%1 of %2 checks armed or sampled").arg(active).arg(total);
        if (!result["note"].toString().isEmpty()) facts<<result["note"].toString();
        scope->setText(facts.join(" · "));
        controls();
        if (op=="quick-fetch") {
            quick=false;
            request("open");
        }
    }

#ifdef Q_OS_LINUX
    // Bind both sides of the prompt to this existing local login. Only a
    // desktop polkit agent handles the authentication dialogue.
    void checkLogin(std::function<void(bool)> reply) {
        auto *worker=new QFutureWatcher<QByteArray>(this);
        connect(worker,&QFutureWatcher<QByteArray>::finished,this,[this,worker,ticket=generation,reply=std::move(reply)] {
            const auto id=worker->result();
            worker->deleteLater();
            if (retired || ticket!=generation) return;
            if (login.isEmpty()) login=id;
            reply(!id.isEmpty() && login==id);
        });
        worker->setFuture(QtConcurrent::run(queue(),loginSession));
    }
    void pkcheck(Authorize complete,bool interactive=false) {
        QFile stat("/proc/self/stat");
        if (!linuxPolicy() || !foreground() || !stat.open(QIODevice::ReadOnly)) {complete(false);return;}
        const auto caller=subject(stat.read(4096),QCoreApplication::applicationPid(),getuid());
        if (caller.isEmpty()) {complete(false);return;}
        auto *child=new QProcess(this);
        processSetup(*child);
        child->setStandardOutputFile(QProcess::nullDevice());
        prompt=child;
        auto done=[this,child,complete,interactive](int code) {
            if (child!=prompt) return;
            prompt.clear();
            child->deleteLater();
            // pkcheck returns 2 when an authentication challenge is needed.
            // Reject silent authorizations and cached policy overrides.
            if (!interactive && code==2) {pkcheck(complete,true);return;}
            if (!interactive || code!=0) {complete(false);return;}
            checkLogin(complete);
        };
        connect(child,&QProcess::finished,this,[done](int code,QProcess::ExitStatus status){
            done(status==QProcess::NormalExit ? code : -1);
        });
        connect(child,&QProcess::errorOccurred,this,[done](QProcess::ProcessError error){
            if (error==QProcess::FailedToStart) done(-1);
        });
        QTimer::singleShot(60000,this,[this,p=QPointer<QProcess>(child)]{if (p && prompt==p) deny();});
        QStringList arguments{"--action-id","io.github.kit3713.AgentMeter.review","--process",caller};
        if (interactive) arguments<<"--allow-user-interaction";
        child->start("/usr/bin/pkcheck",arguments);
    }
#endif
    void request(const QString &op) {
        if (!foreground() || busy || !current()) return;
        if ((op=="access")!=bool(accessAction) || (accessAction && (target.remote || detailsUntil))) return;
        if ((startsWatch(op) || op=="recipient") && (!session.isEmpty() || background)) return;
        if (op=="monitor-open" && (!background || target.remote || detailsUntil || !canReadBackground())) return;
        if ((op=="quick-fetch" || (op=="open" && observer && publicKey.isEmpty())) && !canReadBackground()) return;
        if (startsWatch(op) && (target.remote || op!=startOperation())) return;
        if ((op=="review" || op=="open") && (session.isEmpty() || !evidence->text().isEmpty())) return;
        if (fetching(op)) {
            if (!target.remote || (recipient.isEmpty() && op!="quick-fetch")) return;
            finishFollow();
            followRequested=op=="fetch-follow";
            followOption->setChecked(followRequested);
            retireSession();
            scope->clear();
        }
        busy=true;
        const auto ticket=++generation;
        const bool check=op=="access" || op=="recipient" || op=="review" || op=="open" || op=="monitor-open";
        authenticating=check;
        message(check ? tr("Waiting for system verification…") : tr("Checking access…"));
        controls();
        const auto complete=[guard=QPointer<Dialog>(this),ticket,op,check](bool approved) {
            if (!guard || guard->generation!=ticket || guard->retired) return;
            guard->authenticating=false;
            if (!approved || !guard->foreground() || !guard->current()) {guard->deny();return;}
            if (check) guard->permit=std::make_shared<Approval>();
            guard->send(op);
        };
#ifdef AGENTMETER_PRIVATE_TESTS
        if (test()) {
            if (check) backend.fakeAuth(complete);
            else complete(true);
            return;
        }
#endif
        if (!barrier(target.remote).isEmpty()) {complete(false);return;}
#ifdef Q_OS_WIN
        if (check) PrivateReviewWindows::request(this,complete);
        else complete(true);
#elif defined(Q_OS_LINUX)
        checkLogin([this,complete,check](bool local) {
            if (local && check) pkcheck(complete);
            else complete(local);
        });
#else
        complete(false);
#endif
    }
    void launch(quint64 ticket,int attempts) {
        QTimer::singleShot(attempts==8 ? 0 : 50,this,[this,ticket,attempts] {
            if (ticket!=generation || !isVisible() || retired || busy) return;
            if (!foreground() && attempts>0) {launch(ticket,attempts-1);return;}
            if (!foreground() || !canReadBackground()) {
                quick=false;
                message(tr("Select Review again from the active desktop."),true);
                controls();
                return;
            }
            request(target.remote ? "quick-fetch":"monitor-open");
        });
    }
    QString approvalPreview() const {
        auto text=previewCommand;
        if (!target.notifications || !includeNotifications || !includeNotifications->isChecked())
            text.remove(QStringLiteral(" --notifications"));
        return text;
    }
    void dismissDetails() {
        if (!detailsUntil) return;
        redact();
        message(target.remote ? tr("Details hidden. Check the reporter again for a new review.") : tr("Details hidden. Verify again to review."));
    }
    void deactivate() {
        dismissDetails();
        // The OS verification sheet temporarily owns focus. Its result is
        // accepted only once the verified review window is foreground again.
        if (authenticating) return;
        if (quick || (background && !busy)) {end(tr("Review closed. Verify again."));return;}
        if (followRequested || permit) {deny();return;}
        if (!followID.isEmpty()) finishFollow(tr("Automatic checks stopped when the window became inactive."));
        else if (followOption) followOption->setChecked(false);
    }
    void tick() {
        if (retired) return;
        if ((background || quick || (observer && target.remote && publicKey.isEmpty() && (detailsUntil || !session.isEmpty()))) &&
            !canReadBackground()) {reject();return;}
        if (!target.available() || !current()) {end(tr("Session expired. Start a new review."));return;}
        const auto time=clockTime();
        if (detailsUntil && (time>=detailsUntil || reveal.hasExpired() || idle.hasExpired(20000) || !foreground()))
            dismissDetails();
        if (!followID.isEmpty() && (!foreground() || time>=followUntil || followDeadline.hasExpired()))
            finishFollow(tr("Automatic checks ended."));
        if (busy) return;
#ifdef Q_OS_WIN
        if (!test() && !PrivateReviewWindows::localConsole()) {end(tr("Use the unlocked local Windows desktop."));return;}
#elif defined(Q_OS_LINUX)
        if (!test() && !followID.isEmpty() && time>=nextFollow) {
            // Validate the original unlocked local seat immediately before a
            // follow-up. No polkit challenge or key operation on this path.
            busy=true;
            controls();
            checkLogin([this](bool local) {
                busy=false;
                if (!local) end(tr("The local login is no longer active."));
                else send("follow");
            });
            return;
        }
        if (!test() && now()>=nextLoginCheck && (!session.isEmpty() || !recipient.isEmpty() || detailsUntil)) {
            nextLoginCheck=now()+10;
            checkLogin([this](bool local){if (!local) end(tr("The local login is no longer active."));});
            return;
        }
#endif
        if (!followID.isEmpty() && time>=nextFollow) send("follow");
        if (!test() && !target.remote && !session.isEmpty() && !detailsUntil && now()>=nextPoll) send("status");
    }
protected:
    void hideEvent(QHideEvent *event) override {
        retire();
        QDialog::hideEvent(event);
    }
    bool eventFilter(QObject *object,QEvent *event) override {
        if (object==this && event->type()==QEvent::WindowDeactivate) deactivate();
        if (detailsUntil) {
            const auto *widget=qobject_cast<QWidget *>(object);
            if (widget && (widget==this || isAncestorOf(widget)) &&
                (event->type()==QEvent::KeyPress || event->type()==QEvent::MouseButtonPress ||
                 event->type()==QEvent::Wheel || event->type()==QEvent::TouchBegin)) idle.restart();
        }
        return QDialog::eventFilter(object,event);
    }
    void changeEvent(QEvent *event) override {
        QDialog::changeEvent(event);
        if (event->type()==QEvent::ActivationChange && !isActiveWindow()) deactivate();
    }
public:
    Dialog(QWidget *owner,Target selected
#ifdef AGENTMETER_PRIVATE_TESTS
           , Backend hooks={}
#endif
           ) : QDialog(owner),target(std::move(selected)) {
#ifdef AGENTMETER_PRIVATE_TESTS
        backend=std::move(hooks);
#endif
        setObjectName("privateAlertDialog");
        setWindowTitle(tr("Private alerts · %1").arg(target.remote ? target.host : tr("This computer")));
        setWindowModality(Qt::WindowModal);
        auto *column=new QVBoxLayout(this);
        heading=Diagnostics::title(target.remote ? tr("Private alerts from %1").arg(target.host) :
                                   tr("Private alerts on this computer"),19);
        column->addWidget(heading);
        scroll->setWidgetResizable(true);
        scroll->setFrameShape(QFrame::NoFrame);
        auto *body=new QWidget;
        auto *layout=new QVBoxLayout(body);
        layout->setSpacing(10);
        layout->setAlignment(Qt::AlignTop);
        layout->addWidget(intro);
        auto *instructions=new QVBoxLayout(intro);
        instructions->setContentsMargins(0,0,0,0);
        instructions->setSpacing(8);
        instructions->addWidget(Diagnostics::label(target.remote ?
            tr("Set up a public operator key. Grant alert access on the reporter and start its single collector with --private-alerts PIN. Extra checks require explicit launch options on that reporter. Opening a sealed report requires fresh verification.") :
            tr("Watch AI settings, startup items, hosts, proxy, trust and AgentMeter policy for up to 30 minutes. Closing this window stops the watch. Verify your identity to see details.")));
        instructions->addWidget(Diagnostics::label(tr("Coverage is partial. Notices report no file contents or identities. Activity can come from software unrelated to AI.")));
#if defined(Q_OS_LINUX) || defined(Q_OS_WIN)
        if (!target.remote) {
            const auto option=[instructions](const QString &name,const QString &label,const QString &hint) {
                auto *box=new QCheckBox(label);
                box->setObjectName(name);
                box->setMinimumHeight(typeSize(36));
                box->setChecked(false);
                box->setAccessibleDescription(hint);
                instructions->addWidget(box);
                instructions->addWidget(Diagnostics::label(hint,name+"Hint"));
                return box;
            };
#ifdef Q_OS_LINUX
            const auto hint=tr("For this watch, also listen for Linux access events on a fixed set of SSH, cloud, environment and browser files.");
#else
            const auto hint=tr("Only new matching Windows security audit events can be reported. This requires existing auditing and read access. AgentMeter leaves audit settings unchanged.");
#endif
            fileAccess=option("privateFileAccess",tr("Include file access notices"),hint);
            network=option("privateNetwork",tr("Include AI connection checks"),
                tr("Check already linked AI processes at the start and every 30 seconds for non-loopback listeners and connections by child processes. No addresses, ports or connection contents are reported."));
        }
#endif
        if (target.remote) {
#ifdef Q_OS_LINUX
            instructions->addWidget(Diagnostics::label(tr("The Linux operator key stays in memory while this review or a background reporter subscription is active. After quitting, set up the key again.")));
#endif
            guide=Diagnostics::action("privateGuide",tr("Reporter setup guide ↗"));
            connect(guide,&QPushButton::clicked,this,[]{
                QDesktopServices::openUrl(QUrl("https://github.com/Kit3713/AgentMeter/blob/main/docs/private-alerts.md"));
            });
            layout->addWidget(guide,0,Qt::AlignLeading);
        }
        auto *card=Diagnostics::group(layout);
        card->setContentsMargins(14,12,14,12);
        card->setSpacing(10);
        card->addWidget(notice);
        card->addWidget(scope);
        fingerprint->setTextInteractionFlags(Qt::NoTextInteraction);
        fingerprint->setFont(QFontDatabase::systemFont(QFontDatabase::FixedFont));
        card->addWidget(fingerprint);
        if (target.remote && target.notifications) {
            includeNotifications=new QCheckBox(tr("Include generic notifications in the approval preview"));
            includeNotifications->setObjectName("privateIncludeNotifications");
            includeNotifications->setChecked(true);
            includeNotifications->setMinimumHeight(typeSize(36));
            includeNotifications->setToolTip(tr("Allows this controller to check for a pending notice without reading details. The reporter must approve it. Background checks on this desktop are a separate choice."));
            connect(includeNotifications,&QCheckBox::toggled,this,[this]{copyPreview->setText(tr("Copy preview command"));});
            card->addWidget(includeNotifications);
            notificationHint=Diagnostics::label(tr("Allows generic checks without opening a report. Uncheck to omit --notifications. Use the same option when approving. Background checks on this desktop remain a separate choice."));
            card->addWidget(notificationHint);
        } else if (target.remote) {
            notificationHint=Diagnostics::label(tr("This preview enables manual review only. Update the reporter to 0.9.7 or later for background alerts."));
            card->addWidget(notificationHint);
        }
        auto *copies=new Diagnostics::AdaptiveRow(410);
        copyRow=copies;
        for (auto *button:{copyPreview,copy}) {
            button->setMinimumHeight(typeSize(36));
            copies->row->addWidget(button,0,Qt::AlignLeading);
        }
        copies->row->addStretch();
        copyPreview->setAccessibleDescription(tr("Copy a one-hour proposal for this reporter. Contains the installation IDs and public key. No changes are applied."));
        card->addWidget(copies);
        if (target.remote) {
            followOption=new QCheckBox(tr("Check for new notices for 5 minutes"));
            followOption->setObjectName("privateFollow");
            followOption->setMinimumHeight(typeSize(36));
            followOption->setChecked(false);
            const auto hint=tr("After verification, check every 30 seconds while this window is active. These checks never reveal details.");
            followOption->setAccessibleDescription(hint);
            followStatus=Diagnostics::label({},"privateFollowStatus");
            stopFollow=Diagnostics::action("privateStopFollow",tr("Stop checks"));
            card->addWidget(followOption);
            followHint=Diagnostics::label(hint,"privateFollowHint");
            card->addWidget(followHint);
            card->addWidget(followStatus);
            card->addWidget(stopFollow,0,Qt::AlignLeading);
            connect(stopFollow,&QPushButton::clicked,this,[this]{finishFollow(tr("Automatic checks stopped."));});
        }
        evidence->setTextInteractionFlags(Qt::NoTextInteraction);
        evidence->setContextMenuPolicy(Qt::NoContextMenu);
        previousPage=Diagnostics::action("previousAccessPage",tr("Previous"));
        nextPage=Diagnostics::action("nextAccessPage",tr("Next"));
        previousPage->hide();nextPage->hide();
        auto *paging=new QHBoxLayout;
        paging->addWidget(previousPage);
        paging->addWidget(nextPage);
        card->addLayout(paging);
        connect(previousPage,&QPushButton::clicked,this,[this]{showHistory(historyPage-1);});
        connect(nextPage,&QPushButton::clicked,this,[this]{showHistory(historyPage+1);});
        card->addWidget(evidence);
        auto *bar=new Diagnostics::AdaptiveRow(490);
        for (auto *button:{arm,pair,fetch,review,discard}) {
            button->setMinimumHeight(typeSize(36));
            bar->row->addWidget(button,0,Qt::AlignLeading);
        }
        card->addWidget(bar);
        connect(arm,&QPushButton::clicked,this,[this]{request(startOperation());});
        connect(pair,&QPushButton::clicked,this,[this]{request("recipient");});
        connect(fetch,&QPushButton::clicked,this,[this] {
            request(followOption && followOption->isEnabled() && followOption->isChecked() ? "fetch-follow" : "fetch");
        });
        connect(review,&QPushButton::clicked,this,[this]{request(accessAction ? "access" : target.remote ? "open" : background ? "monitor-open" : "review");});
        connect(discard,&QPushButton::clicked,this,[this] {
            if (!foreground() || busy || !target.remote || session.isEmpty() || sealed.isEmpty() || detailsUntil) return;
            retireSession();
            scope->clear();
            finishFollow();
            message(tr("Report discarded. Check the reporter again for a fresh report."));
            controls();
            fetch->setFocus(Qt::OtherFocusReason);
        });
        connect(copy,&QPushButton::clicked,this,[this] {
            if (foreground() && !busy && !detailsUntil && !publicKey.isEmpty()) {
                copyPreview->setText(tr("Copy preview command"));
                QApplication::clipboard()->setText(publicKey);
            }
        });
        connect(copyPreview,&QPushButton::clicked,this,[this] {
            if (!foreground() || busy || detailsUntil || !session.isEmpty() || !followID.isEmpty() ||
                previewCommand.isEmpty()) return;
            QApplication::clipboard()->setText(approvalPreview());
            copyPreview->setText(tr("Copied preview command"));
        });
        connect(stop,&QPushButton::clicked,this,[this]{end();});
        connect(conceal,&QPushButton::clicked,this,&Dialog::dismissDetails);
        scroll->setWidget(body);
        column->addWidget(scroll);
        auto *buttons=new QDialogButtonBox(QDialogButtonBox::Close);
        conceal->setMinimumHeight(typeSize(36));
        buttons->addButton(conceal,QDialogButtonBox::ActionRole);
        buttons->addButton(stop,QDialogButtonBox::ActionRole);
        connect(buttons,&QDialogButtonBox::rejected,this,&QDialog::reject);
        column->addWidget(buttons);
        resize(QSize(typeSize(590),typeSize(fileAccess || target.remote ? 630 : 475)).boundedTo(screen()->availableGeometry().size()-QSize(40,80)));
        qApp->installEventFilter(this);
        connect(qApp,&QGuiApplication::applicationStateChanged,this,[this](Qt::ApplicationState state) {
            if (state!=Qt::ApplicationActive) deactivate();
            if (state==Qt::ApplicationHidden || state==Qt::ApplicationSuspended) reject();
        });
        message(target.remote ? tr("No private report requested.") : tr("Off · No active watch."));
        controls();
        reviewDeadline.setSingleShot(true);
        reviewDeadline.setTimerType(Qt::PreciseTimer);
        connect(&reviewDeadline,&QTimer::timeout,this,&Dialog::dismissDetails);
        connect(&heartbeat,&QTimer::timeout,this,&Dialog::tick);
#ifdef AGENTMETER_PRIVATE_TESTS
        if (test() && backend.fakeNow) return;
#endif
        heartbeat.start(500);
    }
    ~Dialog() override {retire();}
    void prepareAccess(const ProgramAccess::Action &action) {
        if (isVisible() || retired || target.remote || !action.valid() || !action.needsProof()) return;
        accessAction=action;
        setWindowTitle(tr("Program access · This computer"));
        heading->setText(action.history() ? tr("Access history") : tr("Confirm access change"));
        review->setText(action.history() ? tr("Verify and view…") :
            action.clear ? tr("Verify and erase…") : tr("Verify and apply…"));
        message(action.description(),action.clear);
        controls();
        if (!action.history()) resize(width(),Dashboard::typeSize(280));
    }
    void attach(Notices *owner) {observer=owner;}
    bool canReadBackground() const {
        if (manualQuick) return target.remote && target.available();
        const auto *item=observer ? observer->find(Notices::key(target)) : nullptr;
        return item && item->target.matches(target) && item->reviewable && item->live(observer->time());
    }
    // Only called from an explicit Review click. Do not manufacture a
    // verification prompt after focus returns from a different application.
    void beginReview(Notices *owner) {
        observer=owner;
        if (busy || !isVisible()) return;
        const auto *watch=observer ? observer->find(Notices::key(target)) : nullptr;
        manualQuick=target.remote && (!watch || !target.notifications);
        if (!canReadBackground()) {reject();return;}
        if (watch) reviewedToken=watch->token;
        background=!target.remote;
        quick=target.remote;
        controls();
        // Modal activation is asynchronous on several desktop shells. Wait
        // briefly for initial activation, but never resume a cancelled click.
        launch(generation,8);
    }
#ifdef AGENTMETER_PRIVATE_TESTS
    void testPulse() {if (test() && backend.fakeNow) tick();}
    bool testBusy() const {return busy;}
    QString testPreview() const {return test() ? approvalPreview() : QString();}
#endif
    void updateTarget(const Target &next) {
        if (!target.matches(next) || !target.available() || !next.available() ||
            target.notifications!=next.notifications) {reject();return;}
        target=next;
    }
};

// This bar belongs to the dashboard window, not to any page. Banners and
// tray actions carry no incident, rule, token, target or user text.
class NoticeBar final : public QFrame {
    Q_DISABLE_COPY_MOVE(NoticeBar)
    Q_DECLARE_TR_FUNCTIONS(NoticeBar)
    QPointer<Notices> observer;
    QPointer<Dialog> active;
    QString selected;
    QPushButton *review=Diagnostics::action("securityReview",tr("Review…"),true);
    QPushButton *mute=Diagnostics::action("securityDismiss",tr("Dismiss"));
    QLabel *caption=Diagnostics::label({},"securityPending");
public:
    QAction *trayAction=new QAction(tr("Review security notice…"),this);
    void closeReview() {if (active) active->reject();}
    void display() {
        const auto key=observer ? observer->firstPending() : QString();
        if (active && observer) {
            const auto *entry=observer->find(selected);
            if (!entry || !entry->live(observer->time()) || !entry->reviewable) active->reject();
            else active->updateTarget(entry->target);
        }
        const auto *entry=observer ? observer->find(key) : nullptr;
        setVisible(entry!=nullptr);
        trayAction->setVisible(entry!=nullptr);
        if (!entry) return;
        const bool current=entry->live(observer->time());
        const auto issue=current ? barrier(entry->target.remote) : tr("Check the collector and access in Security & Privacy.");
        const bool detail=current && entry->reviewable && issue.isEmpty();
        caption->setText(detail ? tr("A security notice needs review.") : !issue.isEmpty() ?
            tr("Security notice. %1").arg(issue) : tr("Security notice. This reporter shares notifications only."));
        review->setText(detail ? tr("Review…") : tr("Setup guide ↗"));
        trayAction->setText(detail ? tr("Review security notice…") : tr("Security notice · Open dashboard"));
        disconnect(mute,&QPushButton::clicked,this,nullptr);
        connect(mute,&QPushButton::clicked,this,[this,key,token=entry->token] {
            if (observer) observer->dismiss(key,token);
        });
    }
    std::function<void()> reveal;
    explicit NoticeBar(Notices *owner):observer(owner) {
        setObjectName("securityNoticeBar");
        setAccessibleName(tr("Pending security notice"));
        auto *row=new QHBoxLayout(this);
        row->setContentsMargins(14,9,14,9);
        row->addWidget(caption,1);
        row->addWidget(review);
        row->addWidget(mute);
        setStyleSheet("QFrame#securityNoticeBar {background:#32281c;border-bottom:1px solid #bc9152;}");
        caption->setStyleSheet("color:#ffe0a9;font-weight:600;");
        mute->setToolTip(tr("Dismiss only this reminder. Stored observations remain available for review."));
        const auto activate=[this](bool fromTray) {
            if (!observer || active) return;
            selected=observer->firstPending();
            const auto *entry=observer->find(selected);
            if (!entry) return;
            const auto target=entry->target;
            const bool permitted=entry->live(observer->time()) && entry->reviewable && barrier(target.remote).isEmpty();
            if (fromTray && reveal) reveal();
            if (!permitted) {
                if (!fromTray) QDesktopServices::openUrl(QUrl("https://github.com/Kit3713/AgentMeter/blob/main/docs/private-alerts.md"));
                return;
            }
            active=new Dialog(window(),target);
            active->setAttribute(Qt::WA_DeleteOnClose);
            active->open();
            active->beginReview(observer);
        };
        connect(review,&QPushButton::clicked,this,[activate]{activate(false);});
        connect(trayAction,&QAction::triggered,this,[activate]{activate(true);});
        display();
    }
};

class Card final : public QFrame {
    Q_DISABLE_COPY_MOVE(Card)
    Q_DECLARE_TR_FUNCTIONS(Card)
    Target target;
    QPointer<Dialog> dialog;
    QPointer<Notices> observer;
    QLabel *status=Diagnostics::label({},"privateAvailability");
    QPushButton *open=Diagnostics::action("privateAlerts",tr("Open review…"));
    QPushButton *configure=Diagnostics::action("privateConfigure",tr("Set up…"));
    QPushButton *dismiss=Diagnostics::action("privateDismiss",tr("Dismiss notice"));
    QPushButton *options=Diagnostics::action("privateOptions",tr("Options"));
    QCheckBox *enabled=new QCheckBox;
    QWidget *settings=new QWidget;
    QCheckBox *access=new QCheckBox(tr("Include sensitive file access"));
    QCheckBox *network=new QCheckBox(tr("Include AI connection checks"));
    QCheckBox *sound=new QCheckBox(tr("Request an extra system sound for important notices"));
    QPushButton *subscriptions=Diagnostics::action("privateSubscriptions",tr("Manage reporters"));
    QLabel *detail=Diagnostics::label({},"privateMonitorSummary");
    QWidget *controls=new QWidget;
    QPushButton *list=nullptr,*share=nullptr;
    QComboBox *controllers=nullptr;
    QLabel *sharing=nullptr;
    QTimer expiry;
    const Notice *subscription() const {return observer ? observer->find(Notices::key(target)) : nullptr;}
    void updateSharing(const Notice *watch) {
        if (!controllers || !observer) return;
        const auto current=observer->time();
        const bool active=watch && watch->sharedUntil>current;
        const bool available=watch && watch->live(current);
        list->setEnabled(!observer->sharingBusy && (active || available));
        list->setText(active ? tr("Stop sharing warnings") : tr("Send generic warnings to…"));
        auto text=observer->sharingMessage;
        if (active) text=tr("Sharing a generic signal until %1.").arg(reviewTime(watch->sharedUntil))+" "+text;
        else if (text.isEmpty()) text=watch ? tr("Offer a pending signal to one approved administrator. No report details. This choice does not restart with the app.") :
            tr("Enable monitoring before sharing warnings.");
        sharing->setText(text);
        const bool choosing=available && !active && !observer->controllers.isEmpty();
        controllers->setVisible(choosing);
        share->setVisible(choosing);
        controllers->setEnabled(!observer->sharingBusy);
        const auto before=controllers->currentData();
        if (!controllers->view()->isVisible()) {
            QSignalBlocker block(controllers);
            controllers->clear();
            controllers->addItem(tr("Choose administrator…"));
            if (choosing) for (const auto &option:std::as_const(observer->controllers))
                if (option.until>current) controllers->addItem(option.label+" · "+reviewTime(option.until),option.id);
            if (before.isValid()) controllers->setCurrentIndex(qMax(0,controllers->findData(before)));
        }
        share->setEnabled(choosing && !observer->sharingBusy && validID(controllers->currentData().toString()));
    }
    void refresh() {
        const bool ready=target.available();
        auto issue=ready ? barrier(target.remote) : target.remote && target.managed && !target.manual ?
            tr("Verify the reporter version. Protected reviews require AgentMeter 0.9.5 or later.") :
            tr("Select a current, directly enrolled administrator connection. Shared reports exclude private alerts.");
        if (qEnvironmentVariableIsSet("AGENTMETER_TEST_HOME")) issue=tr("Private review is off in a test profile.");
        const bool available=observer && observer->ready();
        const auto *watch=subscription();
        const bool live=watch && target.notifications && watch->target.matches(target) && watch->live(observer->time());
        const bool signalOnly=live && !watch->reviewable;
        const bool pending=watch && !watch->token.isEmpty();
        const bool supported=available && ((ready && target.notifications) || watch);
        updateSharing(watch);
        controls->setVisible(supported);
        enabled->setEnabled((ready && target.notifications) || watch);
        if (target.remote)
            enabled->setText(target.notifications ? tr("Check in background") : tr("Background checks paused"));
        options->setVisible(target.notifications);
        settings->setVisible(supported && target.notifications && options->isChecked());
        {QSignalBlocker block(enabled);enabled->setChecked(watch!=nullptr);}
        if (available) {
            QSignalBlocker block(sound);
            sound->setChecked(observer->sound);
            subscriptions->setVisible(observer->reporters());
            if (watch && !target.remote) {
                access->setChecked(observer->access);
                network->setChecked(observer->network);
            }
            access->setEnabled(!watch);
            network->setEnabled(!watch);
        }
        QString summary;
        if (watch) {
            if (!live) summary=watch->interrupted ? tr("Monitoring interrupted. Check the collector and permissions.") :
                tr("Checking notification access…");
            else {
                summary=tr("On · Checked %1").arg(Diagnostics::time(watch->checked));
                if (watch->partial) summary+=tr(" · Partial coverage");
                if (signalOnly) summary+=tr(" · Notifications only");
                if (!target.remote && watch->sharedUntil>observer->time())
                    summary+=tr(" · Sharing warnings until %1").arg(reviewTime(watch->sharedUntil));
            }
            if (pending) summary=tr("Notice waiting · ")+summary;
        } else if (available && ready)
            summary=target.remote ? tr("Off · Requires reporter approval for notification checks every 30 seconds.") :
                tr("Off · Monitor while AgentMeter runs. Only important notices trigger a banner.");
        else if (!available && ready && issue.isEmpty())
            summary=target.remote ? tr("Separate reporter approval and a verified operator key are required.") :
                tr("Start a temporary watch. Verify your identity to review notices.");
        if (ready && target.remote && !target.notifications)
            summary=tr("Manual review is available. Update the reporter to 0.9.7 or later for background alerts.");
        if (!issue.isEmpty()) summary+=(!summary.isEmpty() ? QString(" ") : QString())+issue;
        status->setText(summary);
        status->setStyleSheet("color:"+((pending || (watch && watch->interrupted)) ? warning : detailColor()).name()+";");
        open->setText(target.remote || watch ? tr("Review…") : tr("Temporary watch…"));
        open->setEnabled(issue.isEmpty() && (!watch || !target.notifications || (live && !signalOnly)));
        configure->setVisible(target.remote);
        configure->setEnabled(issue.isEmpty());
        dismiss->setVisible(pending);
        if (!ready && dialog) dialog->reject();
    }
    void showReview(bool setup) {
        refresh();
        if (dialog || !isVisible() || !(setup ? configure : open)->isEnabled()) return;
        const auto *watch=subscription();
        dialog=new Dialog(this,target);
        dialog->attach(observer);
        dialog->setAttribute(Qt::WA_DeleteOnClose);
        dialog->open();
        if (!setup && (watch || target.remote)) dialog->beginReview(observer);
    }
    void manage() {
        if (!observer) return;
        auto *menu=new QMenu(this);
        menu->setAttribute(Qt::WA_DeleteOnClose);
        int index=0;
        for (const auto &id:observer->remoteIDs()) {
            const auto *entry=observer->find(id);
            if (!entry) continue;
            const auto label=entry->target.host.isEmpty() ? tr("Unavailable reporter %1").arg(++index) : entry->target.host;
            menu->addAction(tr("Stop notifications · %1").arg(label),this,[this,id] {
                if (observer) observer->disable(id);
            });
        }
        menu->popup(subscriptions->mapToGlobal(subscriptions->rect().bottomLeft()));
    }
protected:
    void hideEvent(QHideEvent *event) override {
        if (dialog) dialog->reject();
        expiry.stop();
        QFrame::hideEvent(event);
    }
    void showEvent(QShowEvent *event) override {
        QFrame::showEvent(event);
        refresh();
        if (target.remote) expiry.start(1000);
    }
public:
    Card(QWidget *parent,const QJsonObject &machine): QFrame(parent),target(machine) {
        setObjectName("chartBox");
        setAccessibleName(tr("Private alerts"));
        auto *layout=new QVBoxLayout(this);
        auto *row=new Diagnostics::AdaptiveRow(620);
        auto *copy=new QVBoxLayout;
        copy->addWidget(Diagnostics::title(tr("Private alerts")));
        copy->addWidget(status);
        row->row->addLayout(copy,1);
        for (auto *button:{open,configure}) row->row->addWidget(button,0,Qt::AlignLeading|Qt::AlignVCenter);
        layout->addWidget(row);
        auto *toggles=new QHBoxLayout(controls);
        toggles->setContentsMargins(0,0,0,0);
        enabled->setObjectName("privateMonitor");
        enabled->setText(target.remote ? tr("Check in background") : tr("Monitor in background"));
        enabled->setMinimumHeight(typeSize(36));
        enabled->setToolTip(tr("Keep checking after closing this page. Resumes on app startup. No monitoring while AgentMeter is closed."));
        toggles->addWidget(enabled);
        toggles->addStretch();
        toggles->addWidget(dismiss);
        toggles->addWidget(options);
        options->setCheckable(true);
        layout->addWidget(controls);
        auto *choices=new QVBoxLayout(settings);
        choices->setContentsMargins(0,0,0,0);
        choices->addWidget(detail);
        if (target.remote) {
            detail->setText(tr("Checks only this enrolled reporter. A single running collector must opt in with --notify-controller for generic notices or --private-alerts for encrypted reviews. Review requires separate approval and identity verification."));
            access->setParent(settings);access->hide();
            network->setParent(settings);network->hide();
        } else {
            detail->setText(tr("Reviews up to 24 hours in memory while this app runs. Stopping clears this watch. Coverage is partial and activity may come from other software. Stop before changing these optional checks."));
            for (auto *choice:{access,network}) choices->addWidget(choice);
#ifdef Q_OS_WIN
            choices->addWidget(Diagnostics::label(tr("File access uses only existing Windows audit events. No audit settings change.")));
#else
            choices->addWidget(Diagnostics::label(tr("File access uses Linux access events for selected SSH, browser, cloud and environment files.")));
#endif
            choices->addWidget(Diagnostics::label(tr("Connection checks run at startup and every 30 seconds for linked AI listeners and child connections. No file contents, identities, addresses or ports are recorded.")));
            list=Diagnostics::action("privateControllerList",tr("Send generic warnings to…"));
            share=Diagnostics::action("privateShare",tr("Share warnings"),true);
            sharing=Diagnostics::label({},"privateSharing");
            controllers=new QComboBox;
            controllers->setObjectName("privateController");
            controllers->setAccessibleName(tr("Approved administrator and access deadline"));
            controllers->setSizeAdjustPolicy(QComboBox::AdjustToMinimumContentsLengthWithIcon);
            controllers->setSizePolicy(QSizePolicy::Ignored,QSizePolicy::Fixed);
            choices->addWidget(list,0,Qt::AlignLeading);
            choices->addWidget(sharing);
            choices->addWidget(controllers);
            choices->addWidget(share,0,Qt::AlignLeading);
            connect(list,&QPushButton::clicked,this,[this] {
                const auto *watch=subscription();
                if (!observer || !watch) return;
                if (watch->sharedUntil>observer->time()) observer->unshare();
                else observer->loadControllers();
            });
            connect(share,&QPushButton::clicked,this,[this] {
                if (observer) observer->share(controllers->currentData().toString());
            });
            connect(controllers,&QComboBox::currentIndexChanged,this,[this] {
                share->setEnabled(observer && !observer->sharingBusy && validID(controllers->currentData().toString()));
            });
        }
        choices->addWidget(sound);
        choices->addWidget(Diagnostics::label(tr("Sound applies to all watches on this desktop. System notification settings still apply. Review always requires verification.")));
        choices->addWidget(subscriptions,0,Qt::AlignLeading);
        layout->addWidget(settings);
        connect(open,&QPushButton::clicked,this,[this]{showReview(false);});
        connect(configure,&QPushButton::clicked,this,[this]{showReview(true);});
        connect(options,&QPushButton::toggled,this,[this]{refresh();});
        connect(subscriptions,&QPushButton::clicked,this,&Card::manage);
        connect(enabled,&QCheckBox::toggled,this,[this](bool value) {
            if (!observer || !observer->ready()) return;
            if (value) observer->enable(target,access->isChecked(),network->isChecked());
            else observer->disable(Notices::key(target));
            refresh();
        });
        connect(sound,&QCheckBox::toggled,this,[this](bool value){if (observer) observer->setSound(value);});
        connect(dismiss,&QPushButton::clicked,this,[this] {
            if (const auto *watch=subscription()) observer->dismiss(Notices::key(target),watch->token);
        });
        connect(&expiry,&QTimer::timeout,this,[this] {if (!target.available()) {expiry.stop();refresh();}});
        refresh();
    }
    void attach(Notices *owner) {
        observer=owner;
        if (owner && !target.remote) {access->setChecked(owner->access);network->setChecked(owner->network);}
        refresh();
    }
    void sync() {if (isVisible()) refresh();}
    void updateTarget(const QJsonObject &machine) {
        const Target next(machine);
        if (dialog) dialog->updateTarget(next);
        if (target.matches(next)) target=next;
        else target.managed=false;
        if (isVisible()) {
            refresh();
            if (target.remote && target.available()) expiry.start(1000);
        }
    }
};
} // namespace Dashboard::PrivateReview
