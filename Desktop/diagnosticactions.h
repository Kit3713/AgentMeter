#pragma once

#include "engine.h"
#include "fleet.h"
#include <QtConcurrent/QtConcurrentRun>
#include <QtWidgets>
#include <functional>

namespace Dashboard::Diagnostics {

// One controller per selected installation. It never infers version ordering
// or a permitted download from the labels used to draw a row.
class Actions final : public QObject {
    Q_DISABLE_COPY_MOVE(Actions)
    Q_DECLARE_TR_FUNCTIONS(Actions)
public:
    using Query=std::function<QJsonObject(const QStringList &)>;
    std::function<void()> changed, progress;
    std::function<bool(const QUrl &)> openGuide=[](const QUrl &address){return QDesktopServices::openUrl(address);};
    std::function<void(const QString &)> copy=[](const QString &text){QApplication::clipboard()->setText(text);};
    const bool remote;
    const QString host,identity,name;
    Query query;
    QJsonObject report, receipt;
    QString status;
    bool busy=false, error=false, expired=false, past=false, cacheOnly=false, enabled=true, privacy=false;
    QJsonObject center() const {return report.value("updateCenter").toObject();}
    QJsonObject display() const {return report.value("display").toObject();}
    QJsonObject privacyReport() const {return report.value("privacy").toObject();}
    QString support() const {return (privacy ? privacyReport() : center()).value("support").toString();}
    bool historical() const {
        const auto cutoff=report.value("freshUntil").toInteger();
        const auto observed=report.value("asOf").toInteger();
        return past || expired || center().value("historical").toBool() || report.value("fresh")==false ||
               (cutoff>0 && cutoff<=now()) ||
               (remote && report.value("source")=="shared" && observed>0 && now()-observed>150);
    }
    bool readable() const {
        return !expired && !report.isEmpty() && (!report.value("expiresAt").isDouble() ||
               report.value("expiresAt").toInteger()>now());
    }
    bool canCheck(const QJsonObject &item={}) const {
        return enabled && !cacheOnly && readable() && !historical() && center().value("canCheck").toBool() &&
               (item.isEmpty() || (item.value("canCheck").toBool() && tool(item.value("id").toString())));
    }
    bool canInspect() const {
        return enabled && (!remote || (!cacheOnly && (expired || report.isEmpty() ||
            (privacy ? privacyReport() : center()).value("canInspect").toBool())));
    }
    static bool package(const QJsonObject &value) {
        static const QRegularExpression digest("\\A[0-9a-f]{64}\\z");
        for (const auto *key : {"title","detail","action","asset","version"})
            if (value.value(key).toString().trimmed().isEmpty()) return false;
        return digest.match(value.value("sha256").toString()).hasMatch();
    }
    static bool guide(const QJsonObject &item) {
        static const QMap<QString,QString> sites{
            {"agentmeter","github.com"},{"codex","developers.openai.com"},{"claude","code.claude.com"},
            {"gemini","geminicli.com"},{"ollama","ollama.com"},{"llama.cpp","github.com"},
            {"lmstudio","lmstudio.ai"},{"vllm","docs.vllm.ai"},{"mlx-lm","github.com"}};
        const auto id=item.value("id").toString();
        const QUrl url(item.value("guideURL").toString(),QUrl::StrictMode);
        if (url.scheme()!="https" || !url.isValid() || !url.userInfo().isEmpty() || url.port()!=-1 ||
            url.hasQuery() || url.hasFragment() || !sites.contains(id) || sites.value(id)!=url.host()) return false;
        if (id=="agentmeter")
            return url.path()=="/Kit3713/AgentMeter/releases/latest" ||
                QRegularExpression("\\A/Kit3713/AgentMeter/releases/tag/v[0-9]+\\.[0-9]+\\.[0-9]+\\z").match(url.path()).hasMatch();
        return (id!="llama.cpp" || url.path()=="/ggml-org/llama.cpp/releases") &&
               (id!="mlx-lm" || url.path()=="/ml-explore/mlx-lm");
    }
private:
    QWidget *owner;
    QPointer<QMessageBox> review;
    QTimer timer;
    qint64 nextCheck=0;
    quint64 generation=0;
    bool validating=false;
    static qint64 now() {return QDateTime::currentSecsSinceEpoch();}
    static bool tool(const QString &id) {
        static const QSet<QString> tools{"agentmeter","codex","claude","gemini","ollama","llama.cpp","lmstudio","vllm","mlx-lm"};
        return tools.contains(id);
    }
    bool idle() const {return enabled && !busy && !review && owner->isVisible();}
    void notify() {if (changed) changed();}
    void message(const QString &text,bool failed=false) {
        status=text;
        error=failed;
        if (progress) progress();
    }
    QStringList doctor(const QStringList &flags={}) const {
        auto args=QStringList{"doctor"}+flags;
        args<<"--json";
        if (remote) args<<"--machine"<<(identity.isEmpty() ? host : identity);
        return args;
    }
    bool matches(const QJsonObject &result) const {
        if (result.value("display").toObject().isEmpty() || result.contains("error")) return false;
        const auto source=result.value("host").toString();
        if (!remote) return !result.contains("fleet") && (source=="This computer" || source=="@local" || source.isEmpty());
        if (!Fleet::valid(source)) return false;
        if (identity.isEmpty() ? source!=host || !result.value("machineID").toString().isEmpty() :
                               result.value("machineID")!=identity) return false;
        if (!result.value("expiresAt").isDouble())
            return result.value("source")=="shared" || result.value("source").toString().isEmpty();
        const auto observed=result.value("asOf").toInteger();
        return observed>0 && observed<=now()+10 && !identity.isEmpty() && result.value("expiresAt").toInteger()>now();
    }
    bool sameItem(const QJsonObject &item) const {
        return readable() && tool(item.value("id").toString()) && center().value("items").toArray().contains(item);
    }
    void ask(const QString &heading,const QString &body,const QString &approve,std::function<void()> proceed) {
        if (!idle()) return;
        auto *box=new QMessageBox(QMessageBox::Question,heading,{},QMessageBox::Yes|QMessageBox::Cancel,owner);
        review=box;
        box->setObjectName("developerReview");
        box->setAttribute(Qt::WA_DeleteOnClose);
        box->setTextFormat(Qt::PlainText);
        box->setTextInteractionFlags(Qt::TextSelectableByMouse);
        box->setText(body);
        box->button(QMessageBox::Yes)->setText(approve);
        box->setDefaultButton(QMessageBox::Cancel);
        box->setEscapeButton(QMessageBox::Cancel);
        connect(box,&QDialog::finished,this,[this,box,ticket=generation,proceed=std::move(proceed)](int answer) {
            if (review!=box) return;
            review.clear();
            if (ticket==generation && answer==QMessageBox::Yes && idle()) proceed();
        });
        box->open();
    }
    using Reply=std::function<void(const QJsonObject &)>;
    void run(const QStringList &args,const QString &task,Reply reply) {
        if (busy || !query || (remote && !Fleet::valid(host))) return;
        busy=true;
        const auto ticket=++generation;
        message(task);
        auto *request=new QFutureWatcher<QJsonObject>(this);
        connect(request,&QFutureWatcher<QJsonObject>::finished,this,[this,ticket,request,reply=std::move(reply)] {
            const auto response=request->result();
            request->deleteLater();
            if (generation!=ticket) return;
            busy=false;
            status.clear();
            error=false;
            reply(response);
            if (progress) progress();
        });
        request->setFuture(QtConcurrent::run([run=query,args]{return run(args);}));
    }
    void accept(const QJsonObject &result) {
        if (!matches(result)) {
            report={};
            expired=remote;
            message(result.value("error").toString(tr("The report no longer matches this computer or its access.")),true);
        } else {
            report=result;
            expired=false;
            past=false;
            past=historical();
            nextCheck=now()+15;
        }
        notify();
    }
    void poll() {
        if (!owner->isVisible() || report.isEmpty()) return;
        if (!readable()) { revoke(); return; }
        if (historical() && !past) {
            past=true;
            if (review) review->reject();
            notify();
        }
        if (!remote || validating || now()<nextCheck || !report.value("expiresAt").isDouble()) return;
        // Recheck the precise, installation-bound receipt in the local
        // cache only. This never contacts a publisher or a reporter.
        nextCheck=now()+15;
        validating=true;
        auto *request=new QFutureWatcher<QJsonObject>(this);
        connect(request,&QFutureWatcher<QJsonObject>::finished,this,[this,request,ticket=generation] {
            validating=false;
            const auto result=request->result();
            request->deleteLater();
            if (ticket!=generation || busy || !owner->isVisible()) return;
            const auto meta=result.value("fleet").toObject();
            const bool privateReview=report.contains("privacyPermissions");
            if ((privateReview && (meta.value("permissions")!=report.value("privacyPermissions") ||
                meta.value("expiresAt")!=report.value("expiresAt"))) ||
                result.value("tool")!="doctor" || meta.value("permission")!="insights" || meta.value("source")!="cached" ||
                meta.value("host")!=host || meta.value("machineID")!=identity ||
                meta.value("expiresAt").toInteger()<report.value("expiresAt").toInteger() ||
                result.value("asOf")!=report.value("asOf")) { revoke(); return; }
            if (!past && meta.value("stale").toBool()) {past=true; notify();}
        });
        request->setFuture(QtConcurrent::run([run=query,alias=host,id=identity]{
            return run({"manage","inspect",alias,"doctor","--expected-id",id,"--source","cached","--json"});
        }));
    }
    static bool samePackage(const QJsonObject &a,const QJsonObject &b,bool history) {
        if (a.value("asset")!=b.value("asset") || a.value("version")!=b.value("version")) return false;
        if (a.contains("sha256") && a.value("sha256")!=b.value("sha256")) return false;
        return !history || (a.value("id")==b.value("id") && a.value("sha256")==b.value("sha256"));
    }
    void packageReview(const QJsonObject &offer,const QString &op,QStringList args) {
        if (remote || !package(offer)) return;
        const auto details=tr("%1\n\nVersion · %2\nFile · %3\nSHA-256 · %4")
            .arg(offer.value("detail").toString(),offer.value("version").toString(),
                 offer.value("asset").toString(),offer.value("sha256").toString());
        ask(offer.value("title").toString(),details,offer.value("action").toString(),[this,offer,op,args] {
            if (remote || !readable() || (op.isEmpty() && offer!=report.value("update").toObject())) return;
            auto applied=args;
            applied<<"--apply";
            const bool remove=op=="discard";
            receipt={};
            run(applied,remove ? tr("Discarding the verified download…") : op=="resume" ?
                tr("Rechecking the saved package…") : tr("Checking the release and download…"),
                [this,offer,op,remove](const QJsonObject &result) {
                    if (result.contains("error") || !samePackage(result,offer,!op.isEmpty()) ||
                        result.value("state")!=(remove ? "discarded":"verified") ||
                        (!remove && op.isEmpty() && !result.value("verified").toBool())) {
                        message(result.value("error").toString(tr("Could not verify the result. Check local update history.")),true);
                        return;
                    }
                    receipt=result;
                    run(doctor(),tr("Refreshing update history…"),[this](const auto &result){accept(result);});
                });
        });
    }
public:
    explicit Actions(QWidget *parent,const QJsonObject &machine={},Query request={})
        : QObject(parent),remote(!machine.isEmpty()),host(machine.value("host").toString()),
          identity(machine.value("machineID").toString()),name(remote ? machine.value("label").toString(host) :
                                                       tr("This computer")),query(std::move(request)),owner(parent) {
        if (!query) query=[](const auto &args){return Engine::query(args);};
        timer.setInterval(1000);
        connect(&timer,&QTimer::timeout,this,&Actions::poll);
    }
    void start() {
        timer.start();
        if (!busy && enabled) run(doctor(),tr("Reading saved checks for %1…").arg(name),[this](const auto &result){accept(result);});
    }
    void stop() {
        timer.stop();
        if (review) review->reject();
        if (privacy) leavePrivacy();
        if (remote) { ++generation; report={}; busy=false; }
    }
    bool openPrivacy() {
        if (!idle() || !readable() || privacy) return false;
        privacy=true;
        run(doctor({"--privacy"}),tr("Reading permission evidence for %1…").arg(name),[this](const auto &result){accept(result);});
        return true;
    }
    void leavePrivacy() {
        if (!privacy) return;
        ++generation;
        if (review) review->reject();
        privacy=false;
        busy=false;
        status.clear();
        auto summary=privacyReport();
        summary.remove("apps");
        summary.remove("support");
        summary["detailed"]=false;
        report["privacy"]=summary;
    }
    void revoke() {
        ++generation;
        busy=false;
        report={};
        expired=true;
        if (review) review->reject();
        message(tr("Access changed or expired. Recheck this computer to request a current report."),true);
        notify();
    }
    void inspect() {
        if (!idle()) return;
        const auto request=[this] {
            const bool inspect=canInspect();
            QStringList flags;
            if (privacy) flags<<"--privacy";
            if (inspect) flags<<"--inspect";
            run(doctor(flags),
                inspect ? tr("Rechecking %1…").arg(name) : tr("Reading the saved report…"),
                [this](const auto &result){accept(result);});
        };
        if (remote && canInspect()) {
            const auto detail=privacy ? tr("Use Insights and AI privacy access to review saved AI settings, current connections and request counts from the past 24 hours. "
                                           "This does not contact publishers.") :
                                        tr("Request the available inventory with Insights access. This does not contact publishers.");
            ask(tr("Recheck %1?").arg(name),detail,tr("Recheck"),request);
        } else request();
    }
    void check(const QJsonObject &item={}) {
        if (!idle() || !canCheck(item) || (!item.isEmpty() && !sameItem(item))) return;
        const auto tool=item.value("name").toString();
        QString detail=item.isEmpty() ? tr("Check the official release sources on GitHub, npm, PyPI and LM Studio.") :
            tr("Contact the official release source for %1.").arg(tool);
        detail+=" "+tr("No machine identifiers or installed version list are sent to publishers.");
        if (remote) detail+="\n\n"+tr("Request current inventory from %1 when Insights access is available.").arg(name);
        ask(item.isEmpty()?tr("Check all releases?"):tr("Check %1?").arg(tool),detail,
            item.isEmpty()?tr("Check all"):tr("Check"),[this,item,tool] {
            if (!canCheck(item) || (!item.isEmpty() && !sameItem(item))) return;
            QStringList flags{"--refresh"};
            if (!item.isEmpty()) flags<<"--tool"<<item.value("id").toString();
            run(doctor(flags),item.isEmpty() ? tr("Checking release sources…") : tr("Checking %1…").arg(tool),
                [this](const auto &result){accept(result);});
        });
    }
    void defer(const QJsonObject &item) {
        if (!idle() || !sameItem(item) || historical()) return;
        const auto version=item.value("latest").toString();
        if (version.isEmpty()) return;
        const bool restore=item.value("deferredUntil").toInteger()>now();
        if (!restore && !item.value("canDefer").toBool()) return;
        QStringList args{"doctor"};
        if (remote) args<<"--machine"<<(identity.isEmpty() ? host : identity);
        args<<(restore ? "--restore":"--defer")<<item.value("id").toString()<<"--version"<<version<<"--apply"<<"--json";
        run(args,tr("Saving this version preference…"),[this](const auto &result){accept(result);});
    }
    void visit(const QJsonObject &item) {
        if (!idle() || !sameItem(item) || !guide(item) || historical()) return;
        if (!openGuide(QUrl(item.value("guideURL").toString(),QUrl::StrictMode)))
            message(tr("The official guide could not be opened in this computer’s browser."),true);
    }
    void copySummary() {
        const auto summary=support();
        if (!idle() || !readable() || summary.isEmpty()) return;
        if (historical() && !(privacy ? privacyReport() : center()).value("historical").toBool()) {
            message(tr("The report has aged. Recheck it before copying a summary."),true);
            return;
        }
        copy(summary);
        message(tr("Redacted summary copied."));
    }
    void download() {
        const auto offer=report.value("update").toObject();
        if (remote || !idle() || !readable() || historical() || !package(offer)) return;
        packageReview(offer,{},{"update","--version",offer.value("version").toString(),
                               "--sha256",offer.value("sha256").toString(),"--json"});
    }
    void history(const QJsonObject &entry,const QString &op) {
        if (remote || !idle() || !readable() || (op!="resume" && op!="discard") ||
            !entry.value(op=="resume" ? "canResume" : "canDiscard").toBool() ||
            !center().value("history").toArray().contains(entry)) return;
        const auto id=entry.value("id").toString();
        if (id.size()!=36 || QUuid(id).isNull()) return;
        const QStringList args{"update","--"+op,id,"--json"};
        run(args,tr("Verifying the selection…"),[this,entry,op,args](const QJsonObject &offer){
            if (offer.value("state")!="preview" || offer.value("operation")!=op || !package(offer) ||
                !samePackage(offer,entry,true)) {
                message(offer.value("error").toString(tr("That download is no longer available. Recheck its history.")),true);
                return;
            }
            packageReview(offer,op,args);
        });
    }
};
} // namespace Dashboard::Diagnostics
