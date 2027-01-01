#pragma once

#include "engine.h"
#include "fleet.h"
#include <QtConcurrent/QtConcurrentRun>
#include <QtWidgets>
#include <algorithm>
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
    QMap<QString,QJsonObject> toolOutcomes;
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
               (item.isEmpty() || (item.value("canCheck").toBool() && currentItem(item)));
    }
    bool canInspect() const {
        return enabled && (!remote || (!cacheOnly && (expired || report.isEmpty() ||
            (privacy ? privacyReport() : center()).value("canInspect").toBool())));
    }
    bool canGuide(const QJsonObject &item) const {
        return currentItem(item) && guide(item);
    }
    static bool waiting(const QJsonObject &feedback) {
        const auto state=feedback.value("state");
        return state=="started" || state=="uncertain" || state=="blocked";
    }
    qint64 retryAt(const QJsonObject &item) const {
        const auto outcome=toolOutcomes.value(item.value("id").toString());
        const auto valid=[](const QJsonObject &row) {
            const auto time=row.value("retryAt").toInteger();
            return time>0 && time<=4'102'444'800 ? time:qint64(0);
        };
        const auto until=qMax(valid(outcome),valid(item));
        return until>now() ? until:0;
    }
    bool canStart(const QJsonObject &item) const {
        const auto state=item.value("state");
        const auto deadline=item.value("retryAt").toInteger();
        const bool ready=item.value("canStart").toBool() ||
            (item.value("canStartAfterRetry").toBool() && deadline>0 && deadline<=now());
        if (!currentItem(item) || retryAt(item)>0 || item.value("id")=="agentmeter" ||
            state=="current" || state=="ahead" || state=="failed" ||
            waiting(toolOutcomes.value(item.value("id").toString())) ||
            item.value("deferredUntil").toInteger()>now() ||
            !item.value("detected").toBool() || !ready ||
            item.value("installed").toString().isEmpty() ||
            item.value("startLabel").toString().trimmed().isEmpty()) return false;
        const auto source=report.value("source");
        if (!remote) return source=="local" && report.value("host")=="This computer";
        return (source=="live" || source=="cached") && report.value("expiresAt").toInteger()>now() &&
               report.value("machineID")==identity && validId(identity);
    }
    QList<QJsonObject> toolHistory() const {
        QList<QJsonObject> records;
        if (remote || !readable() || report.value("host")!="This computer" ||
            report.value("source")!="local") return records;
        QSet<QString> seen;
        const auto current=now();
        const auto add=[&](const QJsonObject &row) {
            const auto issued=row.value("at").toInteger();
            const auto key=row.value("id").toString(),kind=row.value("tool").toString();
            const auto state=row.value("state").toString();
            const auto version=row.value("installed").toString();
            if (issued<=current-7*86400 || issued>current || seen.contains(key) ||
                !tool(kind) || kind=="agentmeter" || version.isEmpty() || version.size()>44 ||
                (state!="started" && state!="uncertain" && state!="blocked") ||
                !matchesTool({{"id",kind},{"installed",version}},row)) return;
            seen.insert(key);
            records.append(row);
        };
        // A just-approved update can arrive before the next inventory.
        // Use the version from the review, which may since have changed.
        for (const auto &row:toolOutcomes) add(row);
        for (const QJsonValue row:center().value("toolHistory").toArray()) add(row.toObject());
        std::stable_sort(records.begin(),records.end(),[](const auto &lhs,const auto &rhs) {
            return lhs.value("at").toInteger()>rhs.value("at").toInteger();
        });
        return records.mid(0,12);
    }
    static bool package(const QJsonObject &value) {
        static const QRegularExpression digest("\\A[0-9a-f]{64}\\z");
        for (const auto *key : {"title","detail","action","asset","version"})
            if (value.value(key).toString().trimmed().isEmpty()) return false;
        return digest.match(value.value("sha256").toString()).hasMatch();
    }
    static bool guide(const QJsonObject &item) {
        const auto id=item.value("id").toString(), address=item.value("guideURL").toString();
        if (!tool(id)) return false;
        if (guides().value(id)==address) return true;
        static const QRegularExpression release(
            "\\Ahttps://github\\.com/Kit3713/AgentMeter/releases/tag/v[0-9]+\\.[0-9]+\\.[0-9]+\\z");
        return id=="agentmeter" && release.match(address).hasMatch();
    }
private:
    QWidget *owner;
    QPointer<QMessageBox> review;
    QTimer timer;
    QString watchID;
    QTimer *watchTimer=new QTimer(this);
    void forget() {
        watchTimer->stop();
        // The engine synchronously forgets this view's in-memory baseline.
        // It also rejects a late snapshot for a retired session.
        if (watching()) {
            const auto id=watchID;
            watchID.clear();
            query({"privacy","--forget",id,"--json"});
        }
        if (report.contains("privacy")) {
            auto data=privacyReport();
            data.remove("monitor");
            report["privacy"]=data;
        }
    }
    void readPrivacy() {
        run(doctor({"--privacy"}),tr("Reading AI access for %1…").arg(name),
            [this](const auto &result){accept(result);});
    }
    qint64 nextCheck=0,nextRetry=0;
    quint64 generation=0;
    bool validating=false, preparingTool=false;
    static qint64 now() {return QDateTime::currentSecsSinceEpoch();}
    static bool validId(const QString &id) {
        static const QRegularExpression pattern("\\A[0-9a-f]{32}\\z");
        return pattern.match(id).hasMatch();
    }
    // Only exact publisher handoffs from UpdateCenter.swift may open on
    // this viewer. A reporter or arbitrary URL cannot choose the destination.
    static const QMap<QString,QString> &guides() {
        static const QMap<QString,QString> links{
            {"agentmeter","https://github.com/Kit3713/AgentMeter/releases/latest"},
            {"claude","https://code.claude.com/docs/en/setup"},
            {"codex","https://developers.openai.com/codex/cli/"},
            {"gemini","https://geminicli.com/docs/get-started/installation/"},
            {"ollama","https://ollama.com/download"},
            {"llama.cpp","https://github.com/ggml-org/llama.cpp/releases"},
            {"lmstudio","https://lmstudio.ai/download"},
            {"vllm","https://docs.vllm.ai/en/stable/getting_started/installation/"},
            {"mlx-lm","https://github.com/ml-explore/mlx-lm"},
            {"agy","https://antigravity.google/docs/cli/reference/"},
            {"grok","https://docs.grok.com/build/overview"},
            {"antigravity","https://antigravity.google/download"},
            {"antigravity-ide","https://antigravity.google/download"},
            {"chatgpt","https://chatgpt.com/download/"},
            {"codex-desktop","https://developers.openai.com/codex/app/"},
            {"claude-desktop","https://claude.com/download"},
            {"gemini-desktop","https://gemini.google/desktop/"},
            {"cursor","https://cursor.com/download"},
            {"windsurf","https://windsurf.com/download"},
            {"zed","https://zed.dev/download"},
            {"vscode","https://code.visualstudio.com/download"},
            {"gpt4all","https://github.com/nomic-ai/gpt4all/releases"},
            {"opencode","https://opencode.ai/download"},
            {"copilot","https://docs.github.com/en/copilot/how-tos/set-up/install-copilot-cli"}
        };
        return links;
    }
    static bool tool(const QString &id) { return guides().contains(id); }
    bool idle() const {return enabled && !busy && !review && owner->isVisible();}
    void notify() {
        nextRetry=0;
        for (const QJsonValue raw:center().value("items").toArray()) {
            const auto until=retryAt(raw.toObject());
            if (until>0 && (!nextRetry || until<nextRetry)) nextRetry=until;
        }
        if (changed) changed();
    }
    void message(const QString &text,bool failed=false) {
        status=text;
        error=failed;
        if (progress) progress();
    }
    QStringList doctor(const QStringList &flags={}) const {
        auto args=QStringList{"doctor"}+flags;
        if (watching() && flags.contains("--privacy")) args<<"--monitor"<<watchID;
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
    bool currentItem(const QJsonObject &item) const {
        if (!enabled || cacheOnly || privacy || historical() || item.value("state")=="historical" ||
            !sameItem(item)) return false;
        if (!remote) return true;
        const auto source=report.value("source");
        if (source=="shared") return item.value("id")=="agentmeter";
        return (source=="live" || source=="cached") && report.value("expiresAt").toInteger()>now() &&
               report.value("machineID")==identity && validId(identity);
    }
    bool matchesTool(const QJsonObject &item,const QJsonObject &result) const {
        static const QRegularExpression method("\\A(?:brew-cask|brew-formula|winget|agy-update|claude-update|grok-update)\\z");
        return !result.contains("error") && result.value("schema")==1 &&
               result.value("host")==report.value("host") && result.value("tool")==item.value("id") &&
               result.value("installed")==item.value("installed") &&
               (remote ? result.value("machineID")==identity : result.value("machineID").toString().isEmpty()) &&
               validId(result.value("id").toString()) && method.match(result.value("method").toString()).hasMatch() &&
               !result.value("title").toString().trimmed().isEmpty() &&
               !result.value("detail").toString().trimmed().isEmpty();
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
    void observeVersions(bool inspected) {
        const auto captured=report.value("asOf").toInteger();
        for (const QJsonValue entry:center().value("items").toArray()) {
            const auto id=entry["id"].toString();
            auto prior=toolOutcomes.find(id);
            if (prior==toolOutcomes.end() || captured<=0 || captured<prior->value("at").toInteger()-5) continue;
            // A refreshed report can retire an older observation. It
            // cannot turn the dispatch receipt into an installed version.
            if (!inspected && prior->value("state")!="observed") continue;
            const auto before=prior->value("before").toString(prior->value("installed").toString());
            const auto version=entry["installed"].toString();
            const bool missing=version.isEmpty() || version=="Unknown";
            const auto title=missing ? tr("Version unverified") :
                version==before ? tr("Version unchanged · %1").arg(version) : tr("Installed version · %1").arg(version);
            const auto detail=missing ? tr("Check %1 on %2 before requesting another update.").arg(entry["name"].toString(),name) :
                version==before ? tr("If the updater is still running, recheck after it finishes.") :
                before.isEmpty() || before=="Unknown" ? tr("Observed on %1.").arg(name) :
                tr("Previously observed %1 on %2.").arg(before,name);
            // A new inventory describes the version only. A running
            // reservation can still prevent another update request.
            *prior={{"state","observed"},{"installed",version},{"before",before},{"at",captured},
                    {"title",title},{"detail",detail},{"retryAt",retryAt(entry.toObject())}};
        }
    }
    void accept(const QJsonObject &result,bool inspected=false) {
        if (!matches(result)) {
            forget();
            report={};
            toolOutcomes.clear();
            expired=remote;
            message(result.value("error").toString(tr("The report no longer matches this computer or its access.")),true);
        } else {
            const bool lostScope=watching() && report.contains("privacyPermissions") &&
                report.value("privacyPermissions")!=result.value("privacyPermissions");
            report=result;
            if (lostScope) forget();
            expired=false;
            past=false;
            past=historical();
            if (past || (remote && !result.contains("expiresAt"))) toolOutcomes.clear();
            else if (!privacy && result.value("source")==(remote ? "live":"local")) observeVersions(inspected);
            nextCheck=now()+15;
        }
        notify();
    }
    // An updater can finish, decline or be started elsewhere while a row
    // is open. Read the local ledger once. Never replay the launch or
    // extend a retry time from the clock of a rejected request.
    void localStatus(const QJsonObject &item,const QJsonObject &offer={}) {
        run(doctor(),tr("Reading recent update activity…"),[this,item,offer](const auto &saved) {
            if (!matches(saved) || saved.value("source")!="local" || saved.value("host")!=report.value("host")) {
                notify();
                return;
            }
            report=saved;
            if (!offer.isEmpty()) {
                for (const auto &record:toolHistory()) {
                    if (matchesTool(item,record) && record.value("id")==offer.value("id") &&
                        record.value("method")==offer.value("method")) {
                        toolOutcomes[item.value("id").toString()]=record;
                        break;
                    }
                }
            }
            accept(saved);
        });
    }
    void poll() {
        if (!owner->isVisible() || report.isEmpty()) return;
        if (!readable()) { revoke(); return; }
        if (review && review->property("toolReviewUntil").isValid() &&
            review->property("toolReviewUntil").toLongLong()<=now()) {
            review->reject();
            message(tr("This review expired. Review the update again to continue."),true);
        }
        if (historical() && !past) {
            past=true;
            if (review) review->reject();
            notify();
        }
        if (nextRetry && now()>=nextRetry && !busy && !review) notify();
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
            if (!past && meta.value("stale").toBool()) {
                past=true;
                if (review) review->reject();
                notify();
            }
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
        watchTimer->setObjectName("privacyWatchTimer");
        watchTimer->setTimerType(Qt::PreciseTimer);
        watchTimer->setInterval(30000);
        connect(watchTimer,&QTimer::timeout,this,[this] {
            if (!watching() || !privacy || !idle()) return;
            if (!readable()) { revoke(); return; }
            // No --inspect, --refresh or remote pull on a watch tick.
            readPrivacy();
        });
    }
    void start(bool security=false) {
        timer.start();
        privacy=security;
        if (security) {
            if (!busy && enabled) readPrivacy();
            return;
        }
        if (!busy && enabled) run(doctor(),tr("Reading saved checks for %1…").arg(name),[this](const auto &result){accept(result);});
    }
    void stop() {
        timer.stop();
        cancelToolReview();
        if (review) review->reject();
        if (privacy || remote) {
            ++generation;
            forget();
            report={};
            toolOutcomes.clear();
            busy=false;
            privacy=false;
            status.clear();
        }
    }
    ~Actions() override { if (watching()) forget(); }
    bool watching() const { return !watchID.isEmpty(); }
    void setWatching(bool active) {
        if (!privacy || active==watching()) return;
        if (active) {
            if (!idle() || !query || !readable()) return;
            watchID=QUuid::createUuid().toString(QUuid::WithoutBraces);
            watchTimer->start();
            readPrivacy();
        } else {
            ++generation;
            busy=false;
            status.clear();
            forget();
        }
        notify();
    }
    void revoke() {
        ++generation;
        forget();
        busy=preparingTool=false;
        report={};
        toolOutcomes.clear();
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
                [this,inspect](const auto &result) {accept(result,inspect);});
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
        QString detail=(item.isEmpty() ? center():item).value("checkHint").toString().trimmed();
        if (detail.isEmpty()) {
            if (item.isEmpty()) detail=tr("Check public versions on GitHub, npm, PyPI, Homebrew, Microsoft, Cursor and LM Studio.");
            else if (item.value("id")=="grok") detail=tr("Check the public Grok CLI releases for the legacy and unified channels.");
            else detail=tr("Check the public version listed for %1.").arg(tool);
        }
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
    void cancelToolReview() {
        if (preparingTool) {
            ++generation;
            busy=preparingTool=false;
            status.clear();
        }
        if (review && review->property("toolReviewUntil").isValid()) review->reject();
    }
    void startTool(const QJsonObject &item) {
        if (!idle() || !canStart(item)) return;
        const auto title=item.value("name").toString();
        QStringList args{"update","--start",item.value("id").toString(),"--json"};
        if (remote) args<<"--machine"<<identity;
        preparingTool=true;
        run(args,tr("Preparing %1 update review…").arg(title),[this,args,item,title](const auto &offer) {
            preparingTool=false;
            const auto until=offer.value("expiresAt").toInteger();
            const auto confirm=offer.value("confirm").toString();
            if (!canStart(item) || !matchesTool(item,offer) || offer.value("state")!="preview" ||
                until<=now() || confirm.trimmed().isEmpty()) {
                if (offer.contains("error") && canStart(item)) {
                    toolOutcomes[item.value("id").toString()]={{"state","blocked"},{"title",tr("Update review unavailable")},
                        {"installed",item.value("installed")},{"at",now()},
                        {"detail",offer.value("error").toString(tr("Recheck the installed version before trying again."))}};
                    if (!remote) localStatus(item);
                    else notify();
                    return;
                }
                message(offer.value("error").toString(tr("This update could not be verified. Recheck the installation.")),true);
                return;
            }
            const auto body=tr("Computer · %1\nTool · %2\nInstalled · %3\n\n%4")
                .arg(offer.value("host").toString(),title,item.value("installed").toString(),offer.value("detail").toString());
            ask(offer.value("title").toString(),body,confirm,[this,args,item,title,offer] {
                if (!canStart(item) || !matchesTool(item,offer) || offer.value("expiresAt").toInteger()<=now()) {
                    message(tr("The selection or review changed. Review the update again."),true);
                    return;
                }
                auto apply=args;
                apply<<"--review"<<offer.value("id").toString()<<"--apply";
                run(apply,tr("Starting %1 update…").arg(title),[this,item,offer](const auto &result) {
                    const auto state=result.value("state");
                    const auto id=item.value("id").toString();
                    if (!matchesTool(item,result) || result.value("id")!=offer.value("id") ||
                        result.value("method")!=offer.value("method") || result.value("expiresAt")!=offer.value("expiresAt") ||
                        (state!="started" && state!="uncertain" && state!="blocked")) {
                        toolOutcomes[id]={{"state","uncertain"},{"title",tr("Could not confirm whether the update started.")},
                            {"installed",item.value("installed")},{"at",now()},
                            {"detail",result.value("error").toString(tr("Check the installed version manually before trying again."))}};
                    } else toolOutcomes[id]=result;
                    // Starting an updater does not verify a new version.
                    // Keep the action gated until a deliberate new inspection.
                    if (remote) notify();
                    else localStatus(item,offer);
                });
            });
            if (review) review->setProperty("toolReviewUntil",until);
        });
    }
    void defer(const QJsonObject &item) {
        if (!idle() || !currentItem(item)) return;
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
        if (!idle() || !canGuide(item)) return;
        if (!openGuide(QUrl(item.value("guideURL").toString(),QUrl::StrictMode))) {
            message(tr("The official guide could not be opened in this computer’s browser."),true);
            return;
        }
        const auto id=item.value("id").toString();
        if (id!="agentmeter" && item.value("detected").toBool() && !waiting(toolOutcomes.value(id))) {
            toolOutcomes[id]={{"state","guided"},{"title",tr("Publisher page opened here")},{"at",now()},
                {"installed",item.value("installed")},{"retryAt",retryAt(item)},
                {"detail",tr("Finish the update on %1, then recheck the installed version.").arg(name)}};
            notify();
        }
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
