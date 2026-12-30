#pragma once

#include "dashboardtheme.h"
#include "hub.h"
#include <QtWidgets>
#include <functional>

namespace Hub {
struct Viewing {
    QString host, os = "windows", exclude;
    bool models = true, link = false;
};

// Only the saved SSH registration supplies the reporting alias. Reports
// describe the last observation. They never supply the setup login.
struct Reporter {
    QString host, os = "linux", note;
    bool current = false, revoked = false;
    static Reporter saved(const QJsonObject &peer,const QJsonArray &machines,const PollResult &poll) {
        Reporter info;
        info.host = peer.value("host").toString();
        const bool windows = peer.value("windows").toBool();
        if (windows) info.os = "windows";
        QStringList notes;
        if (poll.revoked) {
            info.note = QObject::tr("Enrollment revoked. Restore access on the reporter first.");
            info.revoked = true;
            return info;
        }
        if (poll.cliMissing)
            notes << QObject::tr("This login could not find the AgentMeter CLI. Check the system and login, or install it during setup.");
        const auto key = peer.value("id").toString();
        if (!peer.value("hub").toBool() && valid(info.host) && key==id(info.host)) {
            for (const QJsonValue row : machines) {
                if (row["connection"]!="ssh" || row["id"]!=key) continue;
                const auto platform = row["platform"].toString();
                if ((platform=="Windows")!=windows ||
                    !QStringList{"Windows","macOS","Linux"}.contains(platform)) continue;
                info.os = platform.toLower();
                const auto stamp = row["timestamp"].toInteger();
                const auto version = row["agentMeterVersion"].toString();
                const auto state = row["collectorState"].toString();
                const auto until = row["freshUntil"].toInteger();
                info.current = row["fresh"].toBool() && !poll.cliMissing && (!until || QDateTime::currentSecsSinceEpoch()<until);
                QStringList facts;
                facts << (info.current ? QObject::tr("Direct report") : QObject::tr("Last direct report"));
                if (stamp>0) facts << QLocale().toString(QDateTime::fromSecsSinceEpoch(stamp),QLocale::ShortFormat);
                facts << platform << (version.isEmpty() ? QObject::tr("Version unavailable") : "AgentMeter "+version);
                if (!info.current) facts << QObject::tr("Current collector unknown");
                else if (state=="desktop") facts << QObject::tr("Desktop collector");
                else if (state=="history") facts << QObject::tr("Local history reported");
                else if (state=="on-demand") facts << QObject::tr("On demand · background status unknown");
                else if (row["collectorSnapshot"].toBool()) facts << QObject::tr("Recent collector snapshot");
                else facts << QObject::tr("Collector status unknown");
                const auto historyAt = row["lastHistoryAt"].toInteger();
                if (info.current && historyAt>0)
                    facts << QObject::tr("Last history %1").arg(QLocale().toString(QDateTime::fromSecsSinceEpoch(historyAt),QLocale::ShortFormat));
                notes << facts.join(" · ");
                break;
            }
        }
        if (notes.isEmpty()) notes << QObject::tr("No direct report with version or collector status.");
        info.note = notes.join("\n");
        return info;
    }
};

inline QLabel *setupNote(const QString &text) {
    auto *note = new QLabel(text);
    note->setObjectName("subtle");
    note->setTextFormat(Qt::PlainText);
    note->setWordWrap(true);
    note->setSizePolicy(QSizePolicy::Ignored,QSizePolicy::Preferred);
    return note;
}
inline void setupSystems(QComboBox *box,const QString &os) {
    for (const auto &system : QStringList{"Linux","macOS","Windows"}) box->addItem(system,system.toLower());
    box->setCurrentIndex(box->findData(os));
    box->setAccessibleName(QObject::tr("Target system"));
}

class ReporterSetup final : public QDialog {
    Q_DISABLE_COPY_MOVE(ReporterSetup)
    Q_DECLARE_TR_FUNCTIONS(ReporterSetup)
    QLineEdit *target = new QLineEdit, *hub = new QLineEdit, *peer = new QLineEdit;
    QComboBox *os = new QComboBox, *kind = new QComboBox;
    QCheckBox *install = new QCheckBox(tr("Install AgentMeter for this user"));
    QCheckBox *start = new QCheckBox(tr("Start reporting"));
    QCheckBox *history = new QCheckBox(tr("Keep local history"));
    QCheckBox *phone = new QCheckBox(tr("Private phone summary"));
    QCheckBox *share = new QCheckBox(tr("Read-only SSH fleet export"));
    QCheckBox *windows = new QCheckBox(tr("The added peer runs Windows"));
    QPushButton *advanced = new QPushButton(tr("Aggregator and sharing…"));
public:
    explicit ReporterSetup(QWidget *parent,const Reporter &reporter,
                           std::function<Reporter(QString)> lookup = {}) : QDialog(parent) {
        setWindowTitle(tr("Set up reporter"));
        auto *body = new QVBoxLayout(this);
        auto *scroll = new QScrollArea;
        scroll->setWidgetResizable(true);
        scroll->setFrameShape(QFrame::NoFrame);
        auto *page = new QWidget;
        auto *form = new QFormLayout(page);
        form->setContentsMargins(0,0,8,0);
        form->setRowWrapPolicy(QFormLayout::WrapLongRows);
        form->setFieldGrowthPolicy(QFormLayout::AllNonFixedFieldsGrow);
        scroll->setWidget(page);
        body->addWidget(scroll);
        auto *context = setupNote({});
        context->setObjectName("reporterAlias");
        auto *status = setupNote({});
        form->addRow(context);
        form->addRow(status);
        form->addRow(setupNote(tr("Enter a trusted SSH login for setup. Your reporting login and permissions stay separate. Review the plan before applying it.")));
        target->setObjectName("setupLogin");
        target->setAccessibleName(tr("Setup SSH alias"));
        form->addRow(tr("Setup SSH alias"),target);
        setupSystems(os,reporter.os);
        os->setObjectName("setupSystem");
        form->addRow(tr("Target system"),os);
        install->setObjectName("setupInstall");
        form->addRow(install);
        auto *package = setupNote({});
        form->addRow(package);
        start->setObjectName("setupStart");
        history->setObjectName("setupHistory");
        form->addRow(start);
        form->addRow(setupNote(tr("Run a background watcher for this user. It polls connections saved on that computer.")));
        form->addRow(history);
        form->addRow(setupNote(tr("With reporting enabled, save usage, model names and minute-by-minute resource samples on that computer. Remote access stays unchanged.")));
        history->setEnabled(false);
        connect(start,&QCheckBox::toggled,this,[this](bool on){
            if (!on) history->setChecked(false);
            history->setEnabled(on);
        });
        advanced->setCheckable(true);
        advanced->setAutoDefault(false);
        form->addRow(advanced);
        auto *extra = new QWidget;
        auto *options = new QFormLayout(extra);
        options->setRowWrapPolicy(QFormLayout::WrapLongRows);
        options->setFieldGrowthPolicy(QFormLayout::AllNonFixedFieldsGrow);
        options->setContentsMargins(0,0,0,0);
        options->addRow(tr("Aggregator name"),hub);
        options->addRow(phone);
        options->addRow(share);
        options->addRow(tr("Peer alias on target"),peer);
        kind->addItems({tr("Reporter"),tr("Linked aggregator")});
        options->addRow(tr("Peer type"),kind);
        options->addRow(windows);
        form->addRow(extra);
        extra->hide();
        connect(advanced,&QPushButton::toggled,extra,&QWidget::setVisible);
        auto *buttons = new QDialogButtonBox(QDialogButtonBox::Ok|QDialogButtonBox::Cancel);
        auto *review = buttons->button(QDialogButtonBox::Ok);
        review->setObjectName("setupReview");
        review->setText(tr("Review"));
        const auto explain = [this,package,review,reporter,lookup,context,status] {
            const auto alias = target->text().trimmed();
            const auto match = lookup ? lookup(alias) : reporter;
            const bool same = !alias.isEmpty() && alias.compare(match.host,Qt::CaseInsensitive)==0;
            const auto info = reporter.host.isEmpty() && same ? match : reporter;
            context->setVisible(!info.host.isEmpty());
            context->setText(tr("Reporting connection · %1").arg(info.host));
            status->setVisible(!info.note.isEmpty());
            status->setText(info.note);
            review->setEnabled(valid(alias) && !(same && match.revoked));
            const bool existing = same && (match.current || match.revoked);
            if (existing) install->setChecked(false);
            install->setEnabled(!existing);
            const auto system = os->currentData().toString();
            const auto release = system=="macos" ? tr("macOS app and CLI for Apple silicon") :
                                 system=="windows" ? tr("Windows x64 CLI") : tr("Linux x86-64 CLI");
            package->setText(existing ? (match.revoked ? tr("Restore access before using this login.") :
                tr("This login already has the AgentMeter CLI. Setup will reuse it.")) :
                tr("Install only if missing. Setup verifies the %1 from release %2 and preserves existing installations.")
                    .arg(release,QStringLiteral(AM_VERSION)));
        };
        connect(os,&QComboBox::currentIndexChanged,this,explain);
        connect(target,&QLineEdit::textChanged,this,[this,lookup,reporter,explain](const QString &name) {
            if (reporter.host.isEmpty() && lookup) {
                const auto match = lookup(name.trimmed());
                if (!match.host.isEmpty()) os->setCurrentIndex(os->findData(match.os));
            }
            explain();
        });
        explain();
        connect(buttons,&QDialogButtonBox::accepted,this,&QDialog::accept);
        connect(buttons,&QDialogButtonBox::rejected,this,&QDialog::reject);
        body->addWidget(buttons);
        resize(QSize(Dashboard::typeSize(540),Dashboard::typeSize(530)).boundedTo(screen()->availableGeometry().size()-QSize(30,60)));
        target->setFocus();
    }

    Setup selection() const {
        Setup plan;
        plan.host = target->text().trimmed();
        plan.os = os->currentData().toString();
        plan.install = install->isChecked();
        plan.start = start->isChecked();
        plan.history = plan.start && history->isChecked();
        if (advanced->isChecked()) {
            plan.hub = hub->text().trimmed();
            plan.peer = peer->text().trimmed();
            plan.phone = phone->isChecked();
            plan.share = share->isChecked();
            plan.link = kind->currentIndex()==1;
            plan.windows = windows->isChecked();
        }
        return plan;
    }
};
} // namespace Hub
