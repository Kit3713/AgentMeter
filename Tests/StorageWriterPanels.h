#pragma once
#include "../Desktop/storagepanel.h"
#include "StorageEvidencePanels.h"
#include <atomic>

// Exercise the real controls against the same synthetic window as SwiftUI.
// Selection and backtracking must not perform a new archive read. A Fleet
// snapshot must never dispatch a local query or request process labels.
namespace StorageWriterPanels {
template<class Wait> bool run(const QJsonObject &sample, Wait wait)
{
    using namespace DiskWidgets;
    if (!StorageEvidencePanels::run(sample,wait)) return false;
    const auto fixture = sample.value("writerDetails").toObject();
    const auto route = WriterRoute::period(sample);
    const QStringList root{"storage","writers","--since","1797811200","--until","1798416000","--by"};
    const QStringList tail{"--labels","--limit","100","--json"};
    const auto normal = root + QStringList{"chain"} + tail;
    if (normal != route.arguments(true) || fixture.value("rows").toArray().size() != 2) return false;
    // The same timestamps can describe different populations of samples.
    // A legacy reply or seed cannot satisfy a whole-sample request.
    auto whole = fixture;
    whole["wholeSamples"] = true;
    const auto exact = WriterRoute::snapshot(whole);
    if (!route.matches(fixture) || route.matches(whole) || exact.matches(fixture) || !exact.matches(whole) ||
        exact.arguments(true)!=root+QStringList{"chain","--whole-samples"}+tail) return false;
    const QString machine(32,'a');
    const QJsonObject saved{{"name","rise"},{"host","desk"},{"tool","storage writers"},{"state","ready"},
        {"revision",QString(32,'b')},{"machineID",machine},{"arguments",QJsonArray{"storage","writers","--whole-samples"}}};
    if (!FleetSavedRoute::from(saved,"desk",machine).wholeSamples) return false;
    const QJsonObject entry{{"name","storage writers"},{"switches",QJsonArray{"--whole-samples"}}};
    if (!FleetFiltersDialog::fields(entry).contains("--whole-samples") ||
        FleetFiltersDialog::issue(entry,{{"--whole-samples","true"}},{},{},"7d",{}).isEmpty()) return false;
    auto rejected = std::make_shared<std::atomic<int>>(0);
    StorageWriterDialog mismatch(nullptr,exact,[rejected,fixture](const QStringList &) {
        ++*rejected;
        return fixture;
    },fixture);
    mismatch.open();
    const auto *status = mismatch.findChild<QLabel *>("writerStatus");
    if (!status || !wait([&]{ return status->text().contains("did not match"); }) ||
        *rejected!=1 || mismatch.findChild<QTreeWidget *>("writerRanking")->isVisible()) return false;
    mismatch.close();
    QCoreApplication::processEvents();
    const QList<QStringList> expected{
        normal,
        root + QStringList{"run"} + tail + QStringList{"--filter-by","chain","--filter","0026ff3035d8a2f3"},
        root + QStringList{"provider"} + tail,
        root + QStringList{"chain"} + tail + QStringList{"--filter-by","provider","--filter","0d474ad3cc497bb0"}
    };
    auto calls = std::make_shared<std::atomic<int>>(0);
    auto query = [calls,expected,fixture](const QStringList &args) {
        const int i = (*calls)++;
        if (i >= expected.size() || args != expected[i] || QThread::currentThread() == qApp->thread())
            return QJsonObject{{"error","Unexpected writer request"}};
        auto value = fixture;
        value["by"] = args.value(7);
        return value;
    };
    StorageWriterDialog dialog(nullptr,route,query);
    dialog.open();
    const auto tree = dialog.findChild<QTreeWidget *>("writerRanking");
    const auto by = dialog.findChild<QComboBox *>("writerGroup");
    const auto back = dialog.findChild<QPushButton *>("writerBack");
    const auto drill = dialog.findChild<QPushButton *>("writerDrill");
    const auto clear = dialog.findChild<QPushButton *>("writerReset");
    const auto text = [&dialog](const char *key){
        const auto *field = dialog.findChild<QLabel *>(key);
        return field ? field->text() : QString();
    };
    if (!tree || !by || !back || !drill || !clear || by->count() != 8) return false;
    const auto ready = [&]{ return tree->isVisible() && by->isEnabled() && tree->topLevelItemCount() == 2; };
    if (!wait(ready) || *calls != 1 || back->isEnabled() || text("writerSelected") != bytes(796000000000LL) ||
        text("writerHost") != bytes(2400000000000LL) || text("writerIndirect") != percent(25.757576) ||
        !text("writerUnlinked").contains(bytes(524000000000LL)) || !text("writerCoverage").contains(percent(81.5476))) return false;
    tree->setCurrentItem(tree->topLevelItem(1));
    if (*calls != 1 || text("writerName") != "Claude → xcodebuild → clang" ||
        tree->currentItem()->text(1) != bytes(314000000000LL) || !text("writerEvidence").contains("ancestry") ||
        drill->text() != "Show runs") return false;
    const auto prefix = qEnvironmentVariable("AGENTMETER_TEST_VIEW");
    if (!prefix.isEmpty()) {
        QCoreApplication::processEvents();
        if (!dialog.grab().save(prefix+"-storage-writers.png")) return false;
    }
    drill->click();
    if (!wait(ready) || *calls != 2 || by->currentData() != "run" || !clear->isVisible()) return false;
    back->click();
    if (!wait(ready) || *calls != 2 || tree->currentIndex().row() != 1 || by->currentData() != "chain") return false;
    by->setCurrentIndex(by->findData("provider"));
    if (!wait(ready) || *calls != 3 || drill->text() != "Show chains") return false;
    drill->click();
    if (!wait(ready) || *calls != 4 || by->currentData() != "chain") return false;
    clear->click();
    if (!wait(ready) || *calls != 4 || clear->isVisible()) return false;
    dialog.close();
    QCoreApplication::processEvents();

    QList<QStringList> requests;
    auto read = [&requests](QStringList args){ requests << args; };
    QScrollArea scroll;
    scroll.setWidgetResizable(true);
    scroll.resize(554,560);
    auto remoteSample = sample;
    remoteSample["selections"] = QJsonObject{{"--timezone","UTC"}};
    auto health = remoteSample.value("devices").toObject();
    health["schedule"] = QJsonObject{{"state","enabled"},{"everyHours",6},
                                     {"lastAttempt",1797811200},{"nextAt",1797832800}};
    remoteSample["devices"] = health;
    auto *remote = new StoragePanel(nullptr,remoteSample,read);
    scroll.setWidget(remote);
    scroll.show();
    QCoreApplication::processEvents();
    if (!requests.isEmpty()) return false;
    for (const auto *name : {"storageMeasure","storageRefresh","storageScan","storageHealth","storageAddFolder",
                              "storageDiskAudit","storageBudget","storagePeriod","storageApply"}) {
        const auto *button = remote->findChild<QWidget *>(name);
        if (button && button->isVisible()) return false;
    }
    const auto inspect = remote->findChild<QPushButton *>("storageWriterFinding");
    if (!inspect || !inspect->isVisible()) return false;
    const auto *dates = remote->findChild<QLabel *>("storageDate");
    const auto firstDay = QLocale().toString(QDate(2026,12,21),QLocale::ShortFormat);
    if (!dates || !dates->text().endsWith(" · UTC")) return false;
    inspect->click();
    const auto focused = root + QStringList{"chain","--limit","100","--json","--filter-by","tool","--filter","1234567890abcdef"};
    if (requests.size() != 1 || requests.last() != focused) return false;
    auto *history = remote->findChild<QWidget *>("storageChart");
    if (!history) return false;
    QKeyEvent first(QEvent::KeyPress,Qt::Key_Home,Qt::NoModifier);
    QKeyEvent enter(QEvent::KeyPress,Qt::Key_Return,Qt::NoModifier);
    QApplication::sendEvent(history,&first);
    if (!history->accessibleDescription().startsWith(firstDay)) return false;
    QApplication::sendEvent(history,&enter);
    if (requests.size() != 2 || requests.last() != QStringList{"storage","--since","1797811200","--until","1797897600","--json"})
        return false;
    remote->findChild<QPushButton *>("storageHealthDetails")->click();
    auto *page = QApplication::activeModalWidget();
    if (!page || page->findChild<QPushButton *>("storageImportHealth") || page->findChild<QComboBox *>("storageHealthSchedule"))
        return false;
    const auto details = page->findChild<QPlainTextEdit *>("storageDetailsText");
    const auto last = QLocale().toString(QDateTime::fromSecsSinceEpoch(1797811200,QTimeZone::utc()),QLocale::ShortFormat);
    const auto next = QLocale().toString(QDateTime::fromSecsSinceEpoch(1797832800,QTimeZone::utc()),QLocale::ShortFormat);
    if (!details || !details->toPlainText().contains("Next check due · " + next) ||
        !details->toPlainText().contains("Last scheduled attempt · " + last)) return false;
    if (!prefix.isEmpty() && !page->grab().save(prefix+"-storage-health-remote.png")) return false;
    remote->hide();
    if (!wait([]{ return QApplication::activeModalWidget() == nullptr; })) return false;

    auto transfer = fixture;
    transfer["ioKind"] = "transfer";
    transfer["timeZone"] = "UTC";
    auto *cached = new StorageWriterDialog(nullptr,transfer,read);
    scroll.setWidget(cached);
    cached->show();
    QCoreApplication::processEvents();
    auto *group = cached->findChild<QComboBox *>("writerGroup");
    auto *warning = cached->findChild<QLabel *>("writerCaveat");
    auto *period = cached->findChild<QLabel *>("writerPeriod");
    auto *timeline = cached->findChild<QWidget *>("writerChart");
    if (!period || !period->text().endsWith(" · UTC") || !timeline) return false;
    QApplication::sendEvent(timeline,&first);
    if (!timeline->accessibleDescription().startsWith(firstDay)) return false;
    if (!group || !warning || !warning->text().contains("network") || cached->findChild<QPushButton *>("writerRefresh") ||
        requests.size() != 2 || cached->isWindow()) return false;
    if (!prefix.isEmpty() && !cached->grab().save(prefix+"-storage-writers-remote.png")) return false;
    group->setCurrentIndex(group->findData("job"));
    if (requests.size() != 3 || group->currentData() != "chain" ||
        requests.last() != root + QStringList{"job","--limit","100","--json"}) return false;
    auto earlier = fixture;
    earlier["summary"] = QJsonObject{{"comparison","inclusive-children"}};
    StorageWriterDialog legacy(nullptr,earlier,read);
    const auto *caveat = legacy.findChild<QLabel *>("writerCaveat");
    if (!caveat || !caveat->text().contains("count child writes twice") || requests.size() != 3) return false;
    return true;
}
} // namespace StorageWriterPanels
