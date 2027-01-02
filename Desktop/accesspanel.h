#pragma once
#include "PrivateReview.h"
#include "testprofile.h"

namespace Dashboard::ProgramAccess {
// A controller cannot change another computer's data-sharing preferences.
// All controls are local, with an independent verified view for event rows.
class Card final : public QFrame {
    Q_DISABLE_COPY_MOVE(Card)
    Q_DECLARE_TR_FUNCTIONS(Card)
    State current;
    Query read=query;
    QPointer<PrivateReview::Dialog> dialog;
    QLabel *status=Diagnostics::label({},"accessSummary"),*note=Diagnostics::label({},"accessPreview");
    QComboBox *mode=new QComboBox;
    QCheckBox *record=new QCheckBox(tr("Record hourly access totals"));
    QPushButton *apply=Diagnostics::action("applyAccess",tr("Apply"),true);
    QPushButton *audit=Diagnostics::action("reviewAccess",tr("Review history…"));
    QPushButton *erase=Diagnostics::action("eraseAccess",tr("Clear history…"));
    QPushButton *refresh=Diagnostics::action("refreshAccess",tr("Refresh"));
    QPushButton *manage=Diagnostics::action("configureAccess",tr("Manage"));
    QPushButton *guide=Diagnostics::action("verificationGuide",tr("Verification setup ↗"));
    QWidget *settings=new QWidget;
    bool busy=false,remote=false,fixture=false;
    quint64 generation=0;
    QString issue() const {return fixture ? QString() : PrivateReview::barrier(false);}
    Action change() const {return {current,mode->currentIndex(),record->isChecked(),false};}
    void controls() {
        const auto update=change();
        const bool ready=!busy && current.valid();
        const bool changed=ready && (update.mode!=current.mode || update.recording!=current.recording);
        const auto barrier=issue();
        manage->setEnabled(ready);
        refresh->setEnabled(!busy);
        mode->setEnabled(ready);
        record->setEnabled(ready);
        guide->setVisible(!barrier.isEmpty());
        audit->setEnabled(ready && barrier.isEmpty());
        erase->setEnabled(ready && barrier.isEmpty());
        apply->setEnabled(changed && (barrier.isEmpty() || !update.needsProof()));
        apply->setText(update.needsProof() ? tr("Confirm change…") : tr("Apply"));
        QStringList description;
        if (current.valid()) description<<tr("History storage · %1. Other software running as this user may access these totals.").arg(current.protection);
        if (changed) description<<update.description();
        if (!barrier.isEmpty())
            description<<tr("%1 You can tighten access here. To restore access, stop recording, erase or view history, use this computer with local verification available.").arg(barrier);
        else description<<tr("Restoring access, stopping recording and reading or erasing history require system verification.");
        note->setText(description.join(" "));
    }
    void showStatus(const State &value,const QString &outcome={}) {
        current=value;
        QSignalBlocker quiet(mode),silent(record);
        mode->setCurrentIndex(current.mode);
        record->setChecked(current.recording || (current.valid() && !current.configured));
        if (!current.valid()) {
            status->setText(tr("Could not confirm access. Check the local policy and refresh."));
            manage->setChecked(false);
        } else {
            QStringList summary;
            if (!outcome.isEmpty()) summary<<outcome;
            summary<<choices.at(current.mode)<<(current.recording ? tr("Recording on") : tr("Recording off"))
                   <<tr("Checked %1").arg(Diagnostics::time(current.at));
            status->setText(summary.join(" · "));
        }
        controls();
    }
    void load(const std::optional<Action> &update={}) {
        if (remote || busy || !isVisible()) return;
        if (!fixture && (TestProfile::active() || qEnvironmentVariableIsSet("AGENTMETER_TEST_HOME") ||
            QGuiApplication::platformName()=="offscreen" || QGuiApplication::platformName()=="minimal")) {
            showStatus({});
            status->setText(tr("Local controls are unavailable in an isolated test profile."));
            return;
        }
        if (update && (!update->valid() || update->needsProof())) return;
        const auto ticket=++generation;
        busy=true;
        controls();
        status->setText(update ? tr("Applying on this computer…") : tr("Reading this computer’s access policy…"));
        auto *job=new QFutureWatcher<QJsonObject>(this);
        connect(job,&QFutureWatcher<QJsonObject>::finished,this,[this,job,ticket,update] {
            const auto response=job->result();
            job->deleteLater();
            if (ticket!=generation) return;
            busy=false;
            if (!isVisible()) return;
            const auto now=PrivateReview::now();
            showStatus(State::parse(response,now),update && update->applied(response,now) ? tr("Applied") : QString());
        });
        job->setFuture(QtConcurrent::run([read=read,update] {
            return update ? update->run(read,false) : read({{"summary",true}});
        }));
    }
    void open(const Action &action) {
        if (remote || busy || dialog || !isVisible() || !current.valid() || !action.valid()) return;
        if (!action.needsProof()) {load(action);return;}
        if (!issue().isEmpty()) {controls();return;}
        dialog=new PrivateReview::Dialog(this,PrivateReview::Target(QJsonObject{})
#ifdef AGENTMETER_PRIVATE_TESTS
            ,hooks
#endif
        );
        dialog->setAttribute(Qt::WA_DeleteOnClose);
        dialog->prepareAccess(action);
        connect(dialog,&QDialog::finished,this,[this](int){load();});
        dialog->open();
    }
#ifdef AGENTMETER_PRIVATE_TESTS
    PrivateReview::Backend hooks;
#endif
protected:
    void showEvent(QShowEvent *event) override {QFrame::showEvent(event);if (!remote) load();}
    void hideEvent(QHideEvent *event) override {
        if (dialog) dialog->reject();
        ++generation;
        busy=false;
        manage->setChecked(false);
        QFrame::hideEvent(event);
    }
public:
    void describe(const QJsonObject &machine) {
        if (!remote) return;
        // The controller projects this capability note from the reporter
        // version. It contains no reporter policy, state or journal.
        const auto summary=machine.value("agentAccess").toString();
        status->setText(summary.isEmpty() || summary.size()>480 ?
            tr("Program access and recording are local choices. Use Security & Privacy on that computer to check its policy or review history. Fleet cannot change it.") : summary);
    }
    Card(QWidget *owner,const QJsonObject &machine) : QFrame(owner),remote(!machine.isEmpty()) {
        setObjectName("chartBox");
        setAccessibleName(tr("Program access"));
        auto *layout=new QVBoxLayout(this);
        layout->setAlignment(Qt::AlignTop);
        auto *head=new Diagnostics::AdaptiveRow(540);
        head->row->addWidget(Diagnostics::title(tr("Program access")),1);
        head->row->addWidget(refresh);
        head->row->addWidget(manage);
        layout->addWidget(head);
        layout->addWidget(status);
        layout->addWidget(settings);
        settings->hide();
        auto *options=new QVBoxLayout(settings);
        options->setContentsMargins(0,0,0,0);
        options->addWidget(Diagnostics::label(tr("Choose who can ask AgentMeter for readings. MCP connects AI tools. People and agents can both use the command line (CLI). These settings do not restrict direct file access or change operating system permissions.")));
        mode->setObjectName("accessMode");
        mode->setAccessibleName(tr("Allowed program interfaces"));
        mode->addItems(choices);
        options->addWidget(mode);
        record->setObjectName("recordAccess");
        record->setMinimumHeight(Dashboard::typeSize(36));
        options->addWidget(record);
        options->addWidget(Diagnostics::label(tr("Keep up to 24 hours of grouped requests by hour, interface, scope, operation and outcome. No prompts, arguments, machine names or paths. Counts stop at 60+ per group.")));
        options->addWidget(note);
        options->addWidget(guide,0,Qt::AlignLeading);
        guide->hide();
        connect(guide,&QPushButton::clicked,this,[]{
            QDesktopServices::openUrl(QUrl("https://github.com/Kit3713/AgentMeter/blob/main/docs/private-alerts.md"));
        });
        auto *actions=new Diagnostics::AdaptiveRow(580);
        for (auto *button:{apply,audit,erase}) actions->row->addWidget(button);
        actions->row->addStretch();
        options->addWidget(actions);
        manage->setCheckable(true);
        if (remote) {
            describe(machine);
            manage->hide();refresh->hide();
            return;
        }
        connect(manage,&QPushButton::toggled,this,[this](bool on){
            settings->setVisible(on);
            manage->setText(on ? tr("Close") : tr("Manage"));
        });
        connect(mode,&QComboBox::currentIndexChanged,this,&Card::controls);
        connect(record,&QCheckBox::toggled,this,&Card::controls);
        connect(refresh,&QPushButton::clicked,this,[this]{load();});
        connect(apply,&QPushButton::clicked,this,[this]{open(change());});
        connect(audit,&QPushButton::clicked,this,[this]{open({current});});
        connect(erase,&QPushButton::clicked,this,[this]{open({current,current.mode,current.recording,true});});
    }
#ifdef AGENTMETER_PRIVATE_TESTS
    void useFixture(const PrivateReview::Backend &backend) {
        if (!backend.fakeAuth) return;
        hooks=backend;
        read=backend.access;
        fixture=true;
    }
#endif
};
} // namespace Dashboard::ProgramAccess
