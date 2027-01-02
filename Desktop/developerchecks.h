#pragma once

#include "diagnosticactions.h"
#include "diagnosticreports.h"
#include "privacyreport.h"
#include "PrivateReview.h"
#include "accesspanel.h"

namespace Dashboard {

// The dashboard owns navigation. The same inline surface presents a local
// sample, an explicitly scoped machine report, or a historical shared report.
class DeveloperChecksPanel final : public QWidget, public AccessibilityView {
    Q_DISABLE_COPY_MOVE(DeveloperChecksPanel)
    Q_DECLARE_TR_FUNCTIONS(DeveloperChecksPanel)
public:
    static constexpr int Security=3;
    bool isSecurity() const {return view==Security;}
    using Query=Diagnostics::Actions::Query;
    Diagnostics::Actions actions;
    std::function<void(const QString &)> openTarget;
    std::function<void(const QString &,const QString &)> chooseReport;
    std::function<void()> capture,viewAccess;
private:
    Diagnostics::Readings readings;
    QVBoxLayout *stack=new QVBoxLayout(this);
    QLabel *task=Diagnostics::label({},"diagnosticTask");
    QProgressBar *activity=new QProgressBar;
    QTimer pending;
    bool showPending=false;
    QWidget *content=nullptr;
    QSet<QString> expanded;
    int view=0;
    QPointer<PrivacyReport> access;
    PrivateReview::Card *privateAlerts;
    ProgramAccess::Card *programAccess;
    void progress() {
        const bool waiting=actions.busy && actions.report.isEmpty();
        if (!waiting) {
            pending.stop();
            showPending=false;
        } else if (!showPending && !pending.isActive()) pending.start();
        const bool display=!waiting || showPending;
        task->setText(actions.status);
        task->setVisible(display && !actions.status.isEmpty());
        task->setStyleSheet("color:"+(actions.error ? warning : detailColor()).name()+";");
        activity->setVisible(display && actions.busy && !accessibility.reduceMotion);
        if (content) for (auto *button : content->findChildren<QPushButton *>())
            if (button->property("checkAction").toBool()) button->setEnabled(!actions.busy && actions.enabled);
    }
    QPushButton *button(const QString &id,const QString &caption,std::function<void()> run,bool primary=false) {
        auto *widget=Diagnostics::action(id,caption,primary);
        widget->setProperty("checkAction",true);
        connect(widget,&QPushButton::clicked,this,std::move(run));
        return widget;
    }
    QPushButton *recheck() {
        auto *widget=button("diagnosticRecheck",actions.remote && !actions.canInspect() ? tr("Reread report") : tr("Recheck"),[this] {
            if (capture && !actions.remote) capture();
            actions.inspect();
        });
        if (isSecurity()) widget->setToolTip(actions.remote ?
            tr("Review the selected computer’s AI privacy report with its current permissions.") :
            tr("Check local AI settings and observed connections now."));
        else widget->setToolTip(actions.remote ? tr("Read this computer’s inventory with its current permissions.") :
            tr("Recheck the local sample and installed tools without contacting publishers."));
        return widget;
    }
    void route(const QString &target) {
        if (openTarget) openTarget(target);
        else if (target=="updates" || target=="system") setView(target=="updates" ? 1:2);
    }
    static QString routeName(const QString &target) {
        static const QMap<QString,QString> targets{
            {"updates",tr("Update Center")},{"system",tr("System && drivers")},{"cpu",tr("Inspect CPU")},
            {"ram",tr("Inspect memory")},{"performance",tr("Performance")},{"settings",tr("Settings")},
            {"disk",tr("Inspect I/O")},{"storage",tr("Storage")},{"agents",tr("View agents")},
            {"history",tr("Usage history")},{"quotas",tr("View allowances")},{"incidents",tr("View incidents")}};
        return targets.value(target);
    }
    QPushButton *destination(const QString &target) {
        const auto title=routeName(target);
        if (title.isEmpty() || (!openTarget && target!="updates" && target!="system")) return nullptr;
        auto *action=Diagnostics::action("inspect-"+target,title);
        connect(action,&QPushButton::clicked,this,[this,target]{route(target);});
        return action;
    }
    void source(QVBoxLayout *layout,bool controls=true) {
        const auto display=actions.display();
        const auto raw=display.value("source").toString();
        QStringList parts{raw.isEmpty() ? actions.name : raw};
        if (actions.remote && !raw.contains(actions.name,Qt::CaseInsensitive) && !raw.isEmpty()) parts.prepend(actions.name);
        if (isSecurity() && actions.report.value("asOf").toInteger()>0) {
            const auto observed=Diagnostics::time(actions.report.value("asOf").toInteger());
            if (!raw.contains(observed)) parts<<tr("Observed %1").arg(observed);
        }
        if (actions.remote) {
            if (actions.historical()) parts<<tr("Historical");
            const auto source=actions.report.value("source").toString();
            const auto scope=isSecurity() && actions.report.value("privacyPermissions").toArray().contains("ai-privacy") ?
                tr("Insights + AI privacy") : tr("Insights");
            if (source=="live") parts<<scope<<tr("Live read");
            else if (source=="cached") parts<<scope<<tr("Cache");
            else if (source=="shared") parts<<tr("Shared report");
            if (actions.report.value("expiresAt").toInteger()>0)
                parts<<tr("Access until %1").arg(Diagnostics::time(actions.report.value("expiresAt").toInteger()));
        }
        auto *bar=new Diagnostics::AdaptiveRow(isSecurity() ? 660 : 490);
        bar->row->addWidget(Diagnostics::label(parts.join(" · "),isSecurity() ? "privacySource":"subtle"),1);
        if (controls) {
            if (!actions.support().isEmpty())
                bar->row->addWidget(button("copyCheckSummary",tr("Copy summary"),[this]{actions.copySummary();}),0,Qt::AlignLeading);
            bar->row->addWidget(recheck(),0,Qt::AlignLeading);
        }
        layout->addWidget(bar);
    }
    void finding(QVBoxLayout *parent,const QJsonObject &item) {
        auto *bar=new Diagnostics::AdaptiveRow(560);
        bar->row->setContentsMargins(10,8,10,8);
        auto *copy=new QVBoxLayout;
        copy->setSpacing(4);
        QStringList heading{item.value("check").toString(),item.value("reading").toString()};
        heading.removeAll(QString());
        copy->addWidget(Diagnostics::title(heading.join(" · "),16));
        const auto hint=item.value("hint").toString();
        if (!hint.isEmpty()) copy->addWidget(Diagnostics::label(hint));
        bar->row->addLayout(copy,1);
        if (auto *action=destination(item.value("target").toString())) bar->row->addWidget(action,0,Qt::AlignLeading|Qt::AlignVCenter);
        parent->addWidget(bar);
    }
    void overview(QVBoxLayout *layout) {
        using namespace Diagnostics;
        const auto health=actions.display().value("health").toObject();
        const auto center=actions.center();
        QJsonArray warnings,other;
        // Managed reports remove account and window labels. Two distinct
        // findings can legitimately have identical remaining text.
        for (const QJsonValue finding : readings.findings) {
            const auto item=finding.toObject();
            if (item.value("check").toString().isEmpty()) continue;
            (item.value("severity")=="warning" ? warnings : other).append(item);
        }
        for (const QJsonValue reading : actions.display().value("rows").toArray()) {
            if (reading["state"]!="warning" || reading["section"]=="AI tools" || reading["section"]=="AgentMeter") continue;
            warnings.append(QJsonObject{{"check",reading["title"]},{"reading",reading["value"]},
                {"hint",reading["next"].toString(reading["note"].toString())},{"target",reading["target"]}});
        }
        const bool past=readings.historical || actions.historical();
        const auto state=past ? QString("historical") : !warnings.isEmpty() ? QString("warning") :
            !readings.measured || readings.partial ? QString("unknown") : health.value("state").toString("unknown");
        QString heading=health.value("title").toString();
        QString detail=health.value("detail").toString();
        if (past) heading=tr("Historical health report");
        else if (!readings.issue.isEmpty()) {heading=tr("Collection needs attention"); detail=readings.issue;}
        else if (!warnings.isEmpty()) {
            heading=warnings.size()==1 ? tr("One warning to review") : tr("%1 warnings to review").arg(warnings.size());
            detail=readings.partial ? tr("Some sources could not be read.") : tr("From the latest activity and resource checks.");
        } else if (!readings.measured) heading=tr("Waiting for a current reading");
        else if (readings.partial) heading=tr("Coverage is partial");
        else if (heading.isEmpty()) heading=tr("No warnings in this sample");
        auto *updates=Diagnostics::action("openUpdateCenter",tr("Update Center"),true);
        connect(updates,&QPushButton::clicked,this,[this]{route("updates");});
        auto *top=hero(layout,state,heading,detail,updates);
        const auto summary=center.value("summary").toString();
        if (!summary.isEmpty()) top->addWidget(label(summary,"checksSummary"));
        if (!warnings.isEmpty()) {
            auto *priority=group(layout,past ? tr("At capture") : tr("Needs attention"));
            for (qsizetype i=0;i<qMin<qsizetype>(2,warnings.size());++i) finding(priority,warnings.at(i).toObject());
            if (warnings.size()>2) {
                auto *more=disclosure(priority,expanded,"moreWarnings",tr("%1 more warnings").arg(warnings.size()-2));
                for (qsizetype i=2;i<warnings.size();++i) finding(more,warnings.at(i).toObject());
            }
        }
        const auto privacyReport=actions.report.value("privacy").toObject();
        auto *links=group(layout);
        const bool older=actions.historical() || privacyReport.value("historical").toBool();
        const bool review=privacyReport.value("state")=="review";
        const auto privacyStatus=older ? tr("Historical") : review ? tr("Review") : QString();
        auto *permissions=new Disclosure("openPrivacy",tr("Security & Privacy"),
            privacyReport.value("summary").toString(tr("Review the access of monitored AI tools.")),privacyStatus,
            review && !older ? "warning":"unknown",false);
        permissions->setEnabled(bool(openTarget));
        const auto permissionHint=actions.remote ?
            tr("Review AI settings, connections and recorded requests from the selected computer’s permitted report.") :
            tr("Review AI settings, connections and recorded requests on this computer.");
        permissions->setToolTip(permissionHint);
        permissions->setAccessibleDescription(permissionHint);
        connect(permissions,&QAbstractButton::clicked,this,[this]{route("security");});
        links->addWidget(permissions);
        if (!other.isEmpty()) {
            auto *notes=disclosure(links,expanded,"otherChecks",tr("Other observations"),{},QString::number(other.size()));
            for (const QJsonValue item : other) finding(notes,item.toObject());
        }
        if (!readings.evidence.isEmpty() || !readings.links.isEmpty()) {
            auto *data=disclosure(links,expanded,"diagnosticEvidence",tr("Measurements and coverage"),
                readings.at>0 ? tr("Captured %1").arg(Diagnostics::time(readings.at)) : QString());
            for (const QJsonValue item : readings.evidence) {
                data->addWidget(title(item["title"].toString(),16));
                for (const QJsonValue line : item["lines"].toArray()) data->addWidget(label(line.toString()));
            }
            if (chooseReport) for (const QJsonValue link : readings.links) {
                auto *open=button("diagnosticRelated",link["title"].toString(),[this,link] {
                    chooseReport(link["tool"].toString(),link["group"].toString());
                });
                data->addWidget(open,0,Qt::AlignLeading);
            }
        }
        source(layout);
    }

    void system(QVBoxLayout *layout) {
        using namespace Diagnostics;
        const auto health=actions.display().value("health").toObject();
        const auto historical=actions.historical();
        const auto state=historical ? QStringLiteral("historical") : health.value("state").toString("unknown");
        const auto caption=historical ? tr("Historical system report") : health.value("title").toString(tr("System & drivers"));
        hero(layout,state,caption,health.value("detail").toString(),recheck());
        source(layout,false);
        QMap<QString,QVBoxLayout *> groups;
        for (const QJsonValue row : actions.display().value("rows").toArray()) {
            const auto section=row["section"].toString();
            if (section=="AI tools" || section=="AgentMeter") continue;
            if (!groups.contains(section)) groups[section]=group(layout,section);
            auto *rows=groups.value(section);
            const auto note=row["note"].toString(), next=row["next"].toString(), target=row["target"].toString();
            auto title=row["title"].toString(), value=row["value"].toString();
            const auto id="system-"+row["id"].toString(section+"-"+title);
            const auto state=row["state"].toString();
            const auto detail=state=="warning" ? tr("Review") :
                state=="unknown" && value!=tr("Unverified") ? tr("Unverified") : QString();
            if (note.isEmpty() && next.isEmpty() && routeName(target).isEmpty()) {
                auto *field=label(title+" · "+value,"systemReading");
                field->setContentsMargins(10,10,10,10);
                rows->addWidget(field);
                continue;
            }
            auto *body=disclosure(rows,expanded,id,title,value,detail,state);
            if (!note.isEmpty()) body->addWidget(label(note));
            if (!next.isEmpty() && note!=next) body->addWidget(label(next,"checkNext"));
            if (!target.isEmpty() && target!="system")
                if (auto *button=destination(target)) body->addWidget(button,0,Qt::AlignLeading);
        }
        if (groups.isEmpty()) layout->addWidget(label(tr("No system measurements were included in this report.")));
        notes(layout);
    }

    void notes(QVBoxLayout *layout) {
        const auto requirement=actions.report.value("requirement").toString();
        const auto note=actions.center().value("note").toString();
        if (!requirement.isEmpty()) layout->addWidget(Diagnostics::label(requirement,"checkNote"));
        if (!note.isEmpty() && note!=requirement) layout->addWidget(Diagnostics::label(note,"checkNote"));
        QStringList lines;
        for (const QJsonValue item : actions.display().value("notes").toArray()) {
            const auto text=item.toString();
            if (!text.isEmpty() && text!=requirement && text!=note && !lines.contains(text)) lines<<text;
        }
        if (!lines.isEmpty()) {
            auto *details=Diagnostics::disclosure(layout,expanded,"checkNotes",tr("Sources and limitations"));
            for (const auto &line : lines) details->addWidget(Diagnostics::label(line,"checkNote"));
        }
    }
    static bool deferred(const QJsonObject &entry) {
        return entry.value("deferredUntil").toInteger()>QDateTime::currentSecsSinceEpoch();
    }
    QPushButton *publisherGuide(const QJsonObject &item) {
        const auto id=item.value("id").toString(),name=item.value("name").toString();
        const auto caption=item.value("guideLabel").toString(tr("Publisher guide"));
        auto *guide=button("guide-"+id,caption,[this,item]{actions.visit(item);});
        const auto hint=actions.remote
            ? tr("Opens in this computer’s browser. Finish the update on %1.").arg(actions.name)
            : tr("Opens the publisher’s instructions in this computer’s browser.");
        guide->setToolTip(Qt::convertFromPlainText(hint+"\n"+item.value("guideURL").toString()));
        guide->setAccessibleDescription(hint);
        guide->setAccessibleName(tr("%1 · %2 · %3").arg(caption,name,actions.name));
        guide->setMinimumHeight(typeSize(44));
        return guide;
    }
    QPushButton *checkVersion(const QJsonObject &item) {
        const auto id=item.value("id").toString();
        const auto caption=item.value("state")=="unchecked" ? tr("Check release…") : tr("Check again");
        auto *check=button("check-"+id,caption,[this,item]{actions.check(item);});
        check->setMinimumHeight(typeSize(40));
        check->setAccessibleName(tr("Check for %1 updates · %2").arg(item.value("name").toString(),actions.name));
        check->setAccessibleDescription(item.value("checkHint").toString());
        return check;
    }
    QPushButton *recheckVersion(const QJsonObject &item) {
        auto *action=button("recheck-"+item.value("id").toString(),tr("Recheck version"),[this]{actions.inspect();});
        action->setAccessibleName(tr("Recheck version · %1 · %2").arg(item.value("name").toString(),actions.name));
        action->setAccessibleDescription(tr("Read the installed version on %1 without starting another update.").arg(actions.name));
        action->setMinimumHeight(typeSize(44));
        return action;
    }
    void toolActions(QVBoxLayout *layout,const QJsonObject &item,QPushButton *visibleAction=nullptr) {
        using namespace Diagnostics;
        const auto detail=item.value("detail").toString(), guidance=item.value("guidance").toString();
        if (!detail.isEmpty()) layout->addWidget(label(detail,"toolDetail"));
        if (!guidance.isEmpty() && detail!=guidance) layout->addWidget(label(guidance));
        const auto hint=item.value("startHint").toString();
        if (!hint.isEmpty() && !actions.historical() && hint!=guidance && hint!=detail &&
            hint!=item.value("updateReason").toString())
            layout->addWidget(label(hint,"toolStartHint"));
        const auto check=item.value("checkedAt").toInteger(), failed=item.value("failedAt").toInteger();
        QStringList evidence;
        if (check>0) evidence<<tr("Checked %1").arg(Diagnostics::time(check));
        if (failed>0 && failed>=check) evidence<<tr("Check failed %1").arg(Diagnostics::time(failed));
        if (deferred(item)) evidence<<tr("Deferred until %1").arg(Diagnostics::time(item.value("deferredUntil").toInteger()));
        if (!evidence.isEmpty()) layout->addWidget(label(evidence.join(" · ")));
        if (actions.historical() || item.value("state")=="historical") return;
        const auto id=item.value("id").toString();
        const auto visible=visibleAction ? visibleAction->objectName():QString();
        auto *bar=new AdaptiveRow(610);
        if (actions.canCheck(item) && visible!="check-"+id)
            bar->row->addWidget(checkVersion(item),0,Qt::AlignLeading);
        if (actions.canGuide(item) && visible!="guide-"+id)
            bar->row->addWidget(publisherGuide(item),0,Qt::AlignLeading);
        if (!actions.cacheOnly && (deferred(item) || item.value("canDefer").toBool())) {
            auto *later=button("defer-"+id,deferred(item) ? tr("Restore") : tr("Remind me later"),[this,item]{actions.defer(item);});
            later->setMinimumHeight(typeSize(40));
            later->setToolTip(tr("Move this release into Deferred for 24 hours, or restore it now. This changes only your view of %1.").arg(actions.name));
            later->setAccessibleName(item.value("name").toString()+" · "+later->text());
            bar->row->addWidget(later,0,Qt::AlignLeading);
        }
        if (!bar->row->count()) { delete bar; return; }
        bar->row->addStretch();
        layout->addWidget(bar);
    }
    void tool(QVBoxLayout *layout,const QJsonObject &item) {
        const auto installed=item.value("installed").toString(), latest=item.value("latest").toString();
        const auto state=item.value("state").toString();
        QStringList versions;
        if (installed=="Unknown" || item.value("installedUnknown").toBool()) versions<<tr("Version unknown");
        else if (!installed.isEmpty()) versions<<tr("Installed %1").arg(installed);
        if (!latest.isEmpty() && state!="current") versions<<tr("Latest %1").arg(latest);
        const auto id=item.value("id").toString(),name=item.value("name").toString();
        const bool historical=actions.historical() || state=="historical";
        const auto result=historical ? QJsonObject{}:actions.toolOutcomes.value(id);
        const auto retry=historical ? 0:actions.retryAt(item);
        const bool detected=item.value("detected").toBool() && !deferred(item);
        const bool eligible=detected && !historical &&
                            state!="current" && state!="ahead" && !actions.cacheOnly;
        const bool recent=retry>0 || Diagnostics::Actions::waiting(result);
        QString reason=eligible ? item.value("updateReason").toString().trimmed():QString();
        auto status=historical ? tr("At capture"):item.value("status").toString();
        if (recent) {
            const auto outcome=result.value("state");
            status=outcome=="started" ? tr("Updater started") : outcome=="uncertain" ? tr("Check manually") :
                   outcome=="blocked" ? tr("Recheck needed") : tr("Recent request");
            if (retry>0) {
                const auto local=QLocale().toString(QDateTime::fromSecsSinceEpoch(retry),"d MMM HH:mm:ss t");
                if (reason.isEmpty()) reason=tr("An update was requested recently.");
                reason+=" "+tr("Retry after %1.").arg(local);
            }
        }
        QPushButton *action=nullptr;
        if (detected && (recent || historical) && actions.canInspect()) {
            action=recheckVersion(item);
        } else if (!recent && actions.canStart(item)) {
            action=button("start-"+id,item.value("startLabel").toString(),[this,item]{actions.startTool(item);},true);
            const auto hint=item.value("startHint").toString();
            action->setAccessibleDescription(hint);
            action->setToolTip(Qt::convertFromPlainText(hint));
        } else if (!recent && eligible && actions.canGuide(item)) {
            action=publisherGuide(item);
            if (reason.isEmpty()) reason=item.value("startHint").toString();
            if (actions.remote) versions<<tr("Finish on %1").arg(actions.name);
        } else if (!recent && eligible && actions.canCheck(item)) {
            action=checkVersion(item);
        } else if (eligible && actions.canInspect()) {
            action=recheckVersion(item);
        }
        if (action) {
            action->setAccessibleName(tr("%1 · %2 · %3").arg(action->text(),name,actions.name));
            action->setMinimumHeight(typeSize(44));
        }
        QString subtitle=versions.join(" · ");
        if (!reason.isEmpty()) subtitle+=(subtitle.isEmpty()?QString():"\n")+reason;
        auto *body=Diagnostics::disclosure(layout,expanded,"tool-"+id,name,subtitle,status,
              historical ? "historical":recent ? "info":state,action);
        toolActions(body,item,action);
        if (!result.isEmpty()) {
            auto text=result.value("title").toString()+" · "+result.value("detail").toString();
            const auto phase=result.value("state");
            if (phase=="blocked") text+=" "+tr("Recheck the installed version before trying again.");
            auto *note=Diagnostics::label(text,(phase=="observed" ? "toolObserved-" : "toolOutcome-")+id);
            if (phase=="blocked" || phase=="uncertain") note->setStyleSheet("color:"+warning.name()+";");
            auto *followup=new Diagnostics::AdaptiveRow(520);
            followup->row->setContentsMargins(11,1,0,8);
            followup->row->addWidget(note,1);
            if (actions.canInspect() && (!action || action->objectName()!="recheck-"+id) &&
                (phase=="guided" || (phase=="observed" && result.value("before")==item.value("installed"))))
                followup->row->addWidget(recheckVersion(item),0,Qt::AlignLeading|Qt::AlignVCenter);
            layout->addWidget(followup);
        }
    }
    void history(QVBoxLayout *layout) {
        using namespace Diagnostics;
        if (actions.remote) return;
        const auto records=actions.center().value("history").toArray();
        if (records.isEmpty()) return;
        auto *items=disclosure(layout,expanded,"updateHistory",tr("Download history"),{},QString::number(records.size()));
        for (const QJsonValue raw : records) {
            const auto record=raw.toObject();
            const auto id=record.value("id").toString();
            const auto version=record.value("version").toString();
            auto *entry=disclosure(items,expanded,"download-"+id,record.value("title").toString(),
                Diagnostics::time(record.value("at").toInteger()),version,record.value("state").toString());
            entry->addWidget(label(record.value("detail").toString()));
            entry->addWidget(label(record.value("asset").toString(),"checkFile"));
            auto *bar=new AdaptiveRow(450);
            if (record.value("canResume").toBool())
                bar->row->addWidget(button("resume-"+id,tr("Resume…"),[this,record]{actions.history(record,"resume");}),0,Qt::AlignLeading);
            if (record.value("canDiscard").toBool())
                bar->row->addWidget(button("discard-"+id,tr("Discard…"),[this,record]{actions.history(record,"discard");}),0,Qt::AlignLeading);
            if (bar->row->count()) {bar->row->addStretch(); entry->addWidget(bar);}
            else delete bar;
        }
    }
    void updates(QVBoxLayout *layout) {
        using namespace Diagnostics;
        const auto center=actions.center();
        QJsonObject app;
        QJsonArray detected,missing,later;
        for (const QJsonValue raw : center.value("items").toArray()) {
            const auto item=raw.toObject();
            if (item.value("id")=="agentmeter") app=item;
            else if (deferred(item)) later.append(item);
            else (item.value("detected").toBool() ? detected : missing).append(item);
        }
        const auto installed=app.value("installed").toString();
        const auto latest=app.value("latest").toString();
        QStringList version;
        if (!installed.isEmpty()) version<<tr("Installed %1").arg(installed);
        if (!latest.isEmpty() && app.value("state")!="current") version<<tr("Latest %1").arg(latest);
        if (actions.historical()) version<<tr("At capture");
        else if (!app.value("status").toString().isEmpty()) version<<app.value("status").toString();
        const bool offer=!actions.remote && !actions.historical() && !deferred(app) &&
            Actions::package(actions.report.value("update").toObject());
        auto *primary=actions.canCheck()?button("checkReleases",tr("Check all…"),[this]{actions.check();},!offer):recheck();
        auto *card=hero(layout,app.value("state").toString(),tr("AgentMeter"),
            version.isEmpty()?tr("Release information unavailable"):version.join(" · "),primary,true);
        if (offer) {
            const auto plan=actions.report.value("update").toObject();
            const auto caption=plan.value("resumeID").isString() ? tr("Review saved download…") : tr("Review update…");
            auto *download=button("checkUpdate",caption,[this]{actions.download();},true);
            download->setAccessibleName(tr("Review AgentMeter %1 for this computer").arg(plan.value("version").toString()));
            card->addWidget(download,0,Qt::AlignLeading);
        }
        if (!app.isEmpty()) {
            const auto state=app.value("state");
            const bool external=!offer && !deferred(app) && actions.canGuide(app) &&
                                (state=="available" || state=="unsupported");
            auto *guide=external ? publisherGuide(app):nullptr;
            const auto location=external && actions.remote ? tr("Finish on %1").arg(actions.name):QString();
            auto *details=disclosure(card,expanded,"tool-agentmeter",tr("Release details"),
                deferred(app) ? tr("Deferred until %1").arg(Diagnostics::time(app.value("deferredUntil").toInteger())) : location,
                {},{},guide);
            toolActions(details,app,guide);
        }
        const auto receipt=actions.receipt;
        if (!actions.remote && !receipt.isEmpty()) {
            card->addWidget(label(receipt.value("title").toString(),"updateResult"));
            card->addWidget(label(receipt.value("detail").toString()));
            if (receipt.value("state")=="verified" && !receipt.value("path").toString().isEmpty()) {
                auto *file=label(receipt.value("path").toString(),"updatePath");
                file->setTextInteractionFlags(Qt::TextSelectableByMouse|Qt::TextSelectableByKeyboard);
                card->addWidget(file);
            }
        }
        const auto summary=center.value("summary").toString();
        QStringList checked;
        if (!summary.isEmpty()) checked<<summary;
        if (center.value("checkedAt").toInteger()>0)
            checked<<tr("Last checked %1").arg(Diagnostics::time(center.value("checkedAt").toInteger()));
        if (!checked.isEmpty()) layout->addWidget(label(checked.join(" · "),"checksSummary"));
        if (!detected.isEmpty()) {
            auto *rows=group(layout,tr("AI tools"));
            for (const QJsonValue item : detected) tool(rows,item.toObject());
        }
        const auto recent=actions.toolHistory();
        if (!later.isEmpty() || !missing.isEmpty() || !recent.isEmpty() ||
            (!actions.remote && !center.value("history").toArray().isEmpty())) {
            auto *quiet=group(layout);
            if (!later.isEmpty()) {
                auto *tools=disclosure(quiet,expanded,"deferredTools",tr("Deferred"),{},QString::number(later.size()));
                for (const QJsonValue item : later) tool(tools,item.toObject());
            }
            if (!missing.isEmpty()) {
                auto *tools=disclosure(quiet,expanded,"unverifiedTools",tr("Unverified tools"),{},QString::number(missing.size()));
                for (const QJsonValue item : missing) tool(tools,item.toObject());
            }
            if (!recent.isEmpty()) {
                auto *items=disclosure(quiet,expanded,"toolUpdateHistory",tr("Tool update history"),{},
                                       QString::number(recent.size()));
                for (const auto &row:recent) {
                    auto *event=label(row.value("title").toString(),"toolUpdateEvent");
                    if (row.value("state")!="started") event->setStyleSheet("color:"+warning.name()+";");
                    items->addWidget(event);
                    items->addWidget(label(tr("%1 · Version at review %2").arg(
                        Diagnostics::time(row.value("at").toInteger()),row.value("installed").toString())));
                    items->addWidget(label(row.value("detail").toString()));
                }
            }
            history(quiet);
        }
        notes(layout);
        source(layout,false);
    }


    void monitoringCoverage(QVBoxLayout *layout,const QJsonObject &coverage) {
        // Coverage belongs to the computer. Never interpret these rows as
        // per-app findings, permission controls or requests to collect data.
        QVBoxLayout *body=nullptr;
        for (const QJsonValue row : coverage.value("rows").toArray()) {
            const auto title=row["title"].toString();
            const auto value=row["value"].toString();
            if (title.isEmpty() || value.isEmpty()) continue;
            if (!body) body=Diagnostics::disclosure(Diagnostics::group(layout),expanded,
                "privacyMonitoringCoverage",tr("Monitoring coverage"));
            auto *reading=Diagnostics::title(title+" · "+value,14);
            reading->setObjectName("privacyCoverageReading");
            body->addWidget(reading);
            const auto note=row["note"].toString();
            if (!note.isEmpty()) {
                reading->setAccessibleDescription(note);
                body->addWidget(Diagnostics::label(note));
            }
        }
    }
    void watchChanges(QVBoxLayout *layout,const QJsonObject &data) {
        using namespace Diagnostics;
        auto *box=group(layout);
        auto *bar=new AdaptiveRow(480);
        const bool historical=actions.historical() || data.value("historical").toBool();
        const auto monitor=actions.watching() && !historical ? data.value("monitor").toObject() : QJsonObject{};
        const auto heading=monitor.value("title").toString();
        const auto summary=monitor.value("summary").toString();
        auto *info=new QVBoxLayout;
        info->addWidget(title(heading.isEmpty() ? tr("Compare snapshots") : heading));
        const auto hint=actions.remote ?
            tr("Every 30 seconds while open, compare saved reports without contacting the selected machine.") :
            tr("Compare local snapshots every 30 seconds while this view is open. Short activities can be missed.");
        auto *description=label(historical ? tr("Historical snapshot. Waiting for a current reading before comparing.") :
            !summary.isEmpty() ? summary :
            actions.watching() && !actions.busy ? tr("No comparison available for this report.") : hint,"privacyWatchSummary");
        info->addWidget(description);
        bar->row->addLayout(info,1);
        auto *toggle=new QCheckBox(tr("Watch changes"));
        toggle->setObjectName("privacyWatch");
        toggle->setAccessibleDescription(hint);
        toggle->setToolTip(hint);
        toggle->setMinimumHeight(typeSize(36));
        toggle->setCursor(Qt::PointingHandCursor);
        toggle->setChecked(actions.watching());
        toggle->setEnabled(actions.watching() || (actions.readable() && actions.enabled && !actions.busy));
        connect(toggle,&QCheckBox::clicked,this,[this](bool checked) {actions.setWatching(checked);});
        bar->row->addWidget(toggle,0,Qt::AlignLeading|Qt::AlignVCenter);
        box->addWidget(bar);
        const auto note=monitor.value("note").toString();
        if (!note.isEmpty()) box->addWidget(label(note));
        QVBoxLayout *details=nullptr;
        // Changes are redacted observations supplied by Swift. They cannot
        // request local actions or add content to the support summary.
        const auto rows=monitor.value("rows").toArray();
        for (qsizetype i=0; i<qMin<qsizetype>(24,rows.size()); ++i) {
            const auto row=rows.at(i).toObject();
            const auto name=row.value("title").toString();
            const auto value=row.value("value").toString();
            if (name.isEmpty() || value.isEmpty()) continue;
            if (!details) details=disclosure(box,expanded,"privacyChanges",tr("Review changes"));
            auto *item=title(name+" · "+value,14);
            item->setObjectName("privacyChangeRow");
            if (row.value("state")=="review") {
                item->setText(tr("Review · %1").arg(item->text()));
                item->setStyleSheet(item->styleSheet()+"color:"+warning.name()+";");
            }
            const auto hint=row.value("note").toString();
            item->setAccessibleDescription(hint);
            details->addWidget(item);
            if (!hint.isEmpty()) details->addWidget(label(hint));
        }
    }
    void permissions(QVBoxLayout *layout) {
        auto data=actions.readable() ? actions.privacyReport() : QJsonObject{};
        source(layout);
        if (actions.readable()) watchChanges(layout,data);
        if (actions.remote && viewAccess &&
            (actions.expired || actions.report.value("source")=="shared" || !data.value("detailed").toBool())) {
            layout->addWidget(button("diagnosticAccess",tr("View access…"),viewAccess),0,Qt::AlignLeading);
        }
        if (actions.readable()) {
            monitoringCoverage(layout,data.value("observerCoverage").toObject());
            const auto summary=data.value("summary").toString();
            if (!summary.isEmpty()) layout->addWidget(Diagnostics::label(summary,"privacySummary"));
        }
        if (!actions.readable() || !data.value("detailed").toBool()) {
            if (!actions.busy) layout->addWidget(Diagnostics::label(data.value("note").toString(
                tr("Detailed AI tool permissions are unavailable for this report.")),"privacyNotice"));
            return;
        }
        if (actions.historical()) data["historical"]=true;
        auto *previous=access.data();
        access=new PrivacyReport(nullptr,data,actions.remote);
        if (previous) access->restoreSelection(*previous);
        layout->addWidget(access);
    }
    void redraw() {
        const auto *focused=QApplication::focusWidget();
        const auto key=content && focused && content->isAncestorOf(focused) ? focused->objectName() : QString();
        auto *body=new QWidget;
        auto *layout=new QVBoxLayout(body);
        layout->setContentsMargins(0,0,0,0);
        layout->setSpacing(12);
        layout->setAlignment(Qt::AlignTop);
        if (isSecurity()) permissions(layout);
        else if (view==0) overview(layout);
        else if (actions.readable()) {
            if (view==1) updates(layout);
            else system(layout);
        } else if (!actions.busy) {
            layout->addWidget(Diagnostics::label(tr("No verified checks are available for this computer.")));
            layout->addWidget(recheck(),0,Qt::AlignLeading);
        }
        layout->addStretch();
        if (content) {
            stack->removeWidget(content);
            content->hide();
            content->setParent(nullptr);
            content->deleteLater();
        }
        content=body;
        stack->addWidget(content,1);
        content->show();
        progress();
        stack->activate();
        if (!key.isEmpty()) {
            auto *restore=content->findChild<QWidget *>(key);
            if (restore && restore->isVisible() && restore->isEnabled()) restore->setFocus(Qt::OtherFocusReason);
        }
    }
protected:
    void showEvent(QShowEvent *event) override {
        QWidget::showEvent(event);
        actions.start(isSecurity());
        redraw();
    }
    void hideEvent(QHideEvent *event) override {
        actions.stop();
        if (isSecurity()) {
            access.clear();
            expanded.clear();
            redraw();
        }
        QWidget::hideEvent(event);
    }
public:
    DeveloperChecksPanel(QWidget *parent,const QJsonObject &machine={},Query query={})
        : QWidget(parent),actions(this,machine,std::move(query)) {
        setObjectName("developerChecks");
        setAccessibleName(tr("Diagnostics for %1").arg(actions.name));
        stack->setContentsMargins(0,0,0,0);
        stack->setSpacing(8);
        activity->setRange(0,0);
        activity->setFixedHeight(typeSize(3));
        activity->setTextVisible(false);
        activity->setAccessibleName(tr("Checking diagnostics"));
        pending.setSingleShot(true);
        pending.setInterval(175);
        connect(&pending,&QTimer::timeout,this,[this]{showPending=true; progress();});
        stack->addWidget(task);
        stack->addWidget(activity);
        // Kept outside the snapshot content so a watch refresh cannot replace
        // a review, duplicate a session or put alerts in the support summary.
        privateAlerts=new PrivateReview::Card(this,machine);
        privateAlerts->hide();
        stack->addWidget(privateAlerts);
        programAccess=new ProgramAccess::Card(this,machine);
        programAccess->hide();
        stack->addWidget(programAccess);
        actions.changed=[this]{redraw();};
        actions.progress=[this]{progress();};
        progress();
        setSizePolicy(QSizePolicy::Expanding,QSizePolicy::Expanding);
    }
    void monitor(PrivateReview::Notices *owner) {privateAlerts->attach(owner);}
    void syncNotices() {privateAlerts->sync();}
    void updatePrivateTarget(const QJsonObject &machine) {
        if (isSecurity()) {
            privateAlerts->updateTarget(machine);
            programAccess->describe(machine);
        }
    }
    void setView(int value) {
        if (view!=value) actions.cancelToolReview();
        const bool switching=isSecurity()!=(value==Security);
        if (switching && isVisible()) actions.stop();
        view=qBound(0,value,Security);
        if (switching) {
            privateAlerts->setVisible(isSecurity());
            programAccess->setVisible(isSecurity());
            setAccessibleName((isSecurity() ? tr("Security & Privacy for %1"):tr("Diagnostics for %1")).arg(actions.name));
            activity->setAccessibleName(isSecurity() ? tr("Checking AI privacy"):tr("Checking diagnostics"));
            if (isVisible()) actions.start(isSecurity());
        }
        if (isVisible()) redraw();
    }
    void setReadings(Diagnostics::Readings value) {
        readings=std::move(value);
        if (isVisible() && view==0) redraw();
    }
    void applyAccessibility() override {if (isVisible()) redraw();}
};
} // namespace Dashboard
