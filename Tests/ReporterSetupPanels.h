#pragma once
#include "../Desktop/reportersetup.h"

// Exercise only the local preview. No installation, connection or poll.
namespace ReporterSetupPanels {
// Drive the real modal handoffs and cancel before any review or connection.
inline bool handoff(QPushButton *button,const QString &existing = {}) {
    const auto alias = existing.isEmpty() ? QString("example.view") : existing;
    int step = existing.isEmpty() ? 0 : 1;
    bool passed = true;
    const QDeadlineTimer deadline(4000);
    QTimer drive;
    QObject::connect(&drive,&QTimer::timeout,&drive,[&] {
        auto *dialog = qobject_cast<QDialog *>(QApplication::activeModalWidget());
        if (deadline.hasExpired()) {
            passed = false;
            for (auto *top : QApplication::topLevelWidgets())
                if (auto *modal=qobject_cast<QDialog *>(top); modal && modal->isVisible()) modal->reject();
            return;
        }
        if (!dialog) return;
        if (step==0) {
            auto *login = dialog->findChild<QLineEdit *>("viewingLogin");
            auto *setup = dialog->findChild<QPushButton *>("addReporterSetup");
            if (login && setup) {
                login->setText(alias);
                const auto prefix=qEnvironmentVariable("AGENTMETER_TEST_VIEW");
                if (!prefix.isEmpty()) passed = dialog->grab().save(prefix+"-add-computer.png");
                ++step;
                setup->click();
                return;
            }
        } else if (step==1) {
            auto *login = dialog->findChild<QLineEdit *>("setupLogin");
            auto *context = dialog->findChild<QLabel *>("reporterAlias");
            if (login && context && login->text().isEmpty() && context->text().contains(alias)) {
                login->setText("fixture-setup");
                step = existing.isEmpty() ? 2 : 3;
                dialog->reject();
                return;
            }
        } else if (step==2) {
            auto *login = dialog->findChild<QLineEdit *>("viewingLogin");
            if (login && login->text()==alias) {
                ++step;
                dialog->reject();
                return;
            }
        }
        passed = false;
        dialog->reject();
    });
    drive.start(20);
    button->click();
    return passed && step==3;
}

inline bool run(const QJsonObject &fixture) {
    const auto fail = [](int line){ qWarning()<<"Reporter setup assertion at line"<<line; return false; };
    const QJsonObject peer{{"id","example-view"},{"host","example.view"},{"windows",false}};
    const Hub::PollResult missing = Hub::PollResult::from({{"status","Missing CLI"},{"cliMissing",true}});
    const auto denied = Hub::PollResult::from({{"status","Check SSH access"}});
    if (!missing.cliMissing || denied.cliMissing ||
        Hub::PollResult::from({{"error","Installation unavailable"},{"cliMissing",true}}).cliMissing ||
        !Hub::PollResult::from({{"status","Retry later"},{"deferred",true}}).deferred) return fail(__LINE__);
    QJsonObject sample{{"id","example-view"},{"platform","macOS"},{"connection","ssh"},
                       {"version",1},{"agentMeterVersion","0.8.1"},{"timestamp",1798416000},{"fresh",true}};
    const auto old = Hub::Reporter::saved(peer,{sample},denied);
    if (old.os!="macos" || old.note.contains("could not find") || !old.note.contains("Collector status unknown") ||
        !old.note.contains("AgentMeter 0.8.1")) return fail(__LINE__);
    sample["collectorState"]="on-demand";
    if (!Hub::Reporter::saved(peer,{sample},{}).note.contains("background status unknown")) return fail(__LINE__);
    sample["collectorState"]="desktop";
    if (!Hub::Reporter::saved(peer,{sample},{}).note.contains("Desktop collector")) return fail(__LINE__);
    sample["collectorState"]="history";
    sample["lastHistoryAt"]=1798415990;
    const auto active = Hub::Reporter::saved(peer,{sample},{});
    if (!active.current || !active.note.contains("Local history reported") || !active.note.contains("Last history"))
        return fail(__LINE__);
    const auto revoked = Hub::Reporter::saved(peer,{sample},Hub::PollResult::from({{"revoked",true}}));
    if (revoked.current || !revoked.revoked || !revoked.note.contains("revoked")) return fail(__LINE__);
    sample["freshUntil"]=QDateTime::currentSecsSinceEpoch()-1;
    if (Hub::Reporter::saved(peer,{sample},{}).current) return fail(__LINE__);
    sample["fresh"]=false;
    const auto stale = Hub::Reporter::saved(peer,{sample},{});
    if (!stale.note.contains("Last direct report") || !stale.note.contains("Current collector unknown")) return fail(__LINE__);
    for (const auto *route : {"folder","hub:example-view","local"}) {
        sample["connection"]=route;
        const auto other = Hub::Reporter::saved(peer,{sample},{});
        if (other.os!="linux" || other.note.contains("0.8.1") || other.note.contains("Local history reported"))
            return fail(__LINE__);
    }
    sample["connection"]="ssh";
    sample["id"]="different";
    const auto info = Hub::Reporter::saved(peer,{sample},missing);
    if (info.note.contains("0.8.1") || !info.note.contains("could not find")) return fail(__LINE__);
    Hub::ReporterSetup dialog(nullptr,info,[&](const QString &alias){
        if (alias=="known") { auto entry = active; entry.host = alias; return entry; }
        if (alias=="blocked") { auto entry = revoked; entry.host = alias; return entry; }
        return Hub::Reporter{};
    });
    auto *login = dialog.findChild<QLineEdit *>("setupLogin");
    auto *system = dialog.findChild<QComboBox *>("setupSystem");
    auto *review = dialog.findChild<QPushButton *>("setupReview");
    auto *install = dialog.findChild<QCheckBox *>("setupInstall");
    auto *start = dialog.findChild<QCheckBox *>("setupStart");
    auto *history = dialog.findChild<QCheckBox *>("setupHistory");
    if (!login || !system || !review || !install || !start || !history || !login->text().isEmpty() ||
        review->isEnabled() || install->isChecked() || start->isChecked() || history->isEnabled() ||
        history->isChecked()) return fail(__LINE__);
    login->setText(QString(33,'a'));
    if (review->isEnabled()) return fail(__LINE__);
    login->setText("two aliases");
    if (review->isEnabled()) return fail(__LINE__);
    install->setChecked(true);
    login->setText("known");
    if (install->isChecked() || install->isEnabled() || !review->isEnabled()) return fail(__LINE__);
    login->setText("blocked");
    if (review->isEnabled() || install->isEnabled()) return fail(__LINE__);
    login->setText("example-setup");
    if (!review->isEnabled() || dialog.selection().arguments()!=QStringList{"setup","example-setup","--os","linux"})
        return fail(__LINE__);
    install->setChecked(true);
    start->setChecked(true);
    if (!history->isEnabled() || dialog.selection().history) return fail(__LINE__);
    history->setChecked(true);
    dialog.show();
    QCoreApplication::processEvents();
    auto *scroll=dialog.findChild<QScrollArea *>();
    if (!scroll || scroll->horizontalScrollBar()->maximum()!=0) return fail(__LINE__);
    const auto prefix = qEnvironmentVariable("AGENTMETER_TEST_VIEW");
    if (!prefix.isEmpty() && !dialog.grab().save(prefix+"-setup.png")) return fail(__LINE__);
    for (const auto *os : {"linux","macos","windows"}) {
        system->setCurrentIndex(system->findData(os));
        const auto args = dialog.selection().arguments();
        if (args!=QStringList{"setup","example-setup","--os",os,"--install","--start","--history"})
            return fail(__LINE__);
        const auto reply = Engine::query({"manage"},{{"fleetAction","command"},
            {"arguments",QJsonArray::fromStringList(args)}},fixture).value("result").toObject();
        const auto plan = reply.value("plan").toString();
        if (reply.value("applied")!=false || reply.value("target")!="example-setup" ||
            !plan.contains("fleet watch --history") || plan.contains("example.view") ||
            reply.value("viewing").toObject().value("registeredBySetup")!=false) return fail(__LINE__);
    }
    start->setChecked(false);
    if (history->isEnabled() || history->isChecked() || dialog.selection().arguments().contains("--history"))
        return fail(__LINE__);
    start->setChecked(true);
    if (dialog.selection().history || !dialog.selection().arguments().contains("--start")) return fail(__LINE__);
    return true;
}
} // namespace ReporterSetupPanels
