// Offscreen acceptance checks against the same Swift bridge and theme as
// AgentMeterDesktop. The child sees only a freshly seeded disposable profile.
#include "../Desktop/dashboardtheme.h"
#include "../Desktop/engine.h"
#include "../Desktop/analyticspanel.h"
#include "../Desktop/discoverypanel.h"
#include "../Desktop/executionpanel.h"
#include "../Desktop/financepanel.h"
#include "FinanceWidgets.h"
#include "ExecutionFinancePanels.h"
#include "../Desktop/fleetcontrol.h"
#include "FleetToolsPanels.h"
#include "MachineReportPanels.h"
#include "MachinePacePanels.h"
#include "MachineExtrasPanels.h"
#include "../Desktop/incidentspanel.h"
#include "../Desktop/labpanel.h"
#include "../Desktop/storagepanel.h"
#include "StorageWriterPanels.h"
#include "../Desktop/usagechart.h"
#include "../Desktop/modelprofile.h"
#include "../Desktop/workspace.h"
#include "PrivateReviewPanels.h"

#include <atomic>
#include <chrono>
#include <cstdio>
#include <QRawFont>

namespace {
bool writeFile(const QString &path, const QByteArray &data)
{
    if (!QDir().mkpath(QFileInfo(path).absolutePath())) return false;
    QFile file(path);
    return file.open(QIODevice::WriteOnly | QIODevice::NewOnly)
        && file.write(data) == data.size() && file.flush();
}

QByteArray line(const QJsonObject &object)
{
    return QJsonDocument(object).toJson(QJsonDocument::Compact) + '\n';
}

bool seed(const QString &home)
{
    const qint64 now = QDateTime::currentSecsSinceEpoch();
    const auto stamp = [](qint64 t) {
        return QDateTime::fromSecsSinceEpoch(t, QTimeZone::UTC).toString(Qt::ISODate);
    };
    const auto claude = [&](const QString &id, qint64 t, bool recent) {
        const QJsonObject usage{{"input_tokens", recent ? 52000 : 500}, {"output_tokens", 600},
            {"cache_read_input_tokens", recent ? 0 : 28000}};
        const QJsonObject msg{{"model", "claude-opus-5-6"}, {"id", id}, {"usage", usage},
                              {"stop_reason", recent ? "failed" : "end_turn"}};
        return line({{"type", "assistant"}, {"timestamp", stamp(t)}, {"message", msg}});
    };
    QByteArray usage;
    for (int i = 0; i < 10; ++i)
        for (int j = 0; j < 5; ++j)
            usage += claude(QString("response-%1-%2").arg(i).arg(j), now - i * 900 - j * 30, i == 0);
    const QJsonObject codexUsage{{"input_tokens", 1500}, {"cached_input_tokens", 1200}, {"output_tokens", 200}};
    const QJsonObject codex{{"response_id", "sample"}, {"model", "gpt-6.3-astra"}, {"usage", codexUsage}};
    const QJsonObject meta{{"runtime", "ollama"}, {"host_id", "1234567890abcdef"}, {"platform", "linux"},
        {"runtime_version", "1.0"}, {"model_revision", "rev1"}, {"quantization", "Q4"},
        {"context_tokens", 4096}, {"concurrency", 1}, {"state", "warm"}};
    QByteArray requests;
    for (int i = 0; i < 72; ++i) {
        const qint64 age = i < 30 ? i * 65 : (i - 29) * 3 * 3600;
        // Keep the recent slowdown on one host. Two identical model builds
        // swap comparison ranks between 24 hours and seven days.
        auto configuration = meta;
        if (i == 30 || i == 35 || i >= 37) configuration["host_id"] = "2222222222222222";
        if (i > 30) configuration["runtime_version"] = "0.9";
        requests += line({{"id", QString::number(i)}, {"created", now - age}, {"model", "Demo-8B"},
            {"done", true}, {"eval_count", 100}, {"prompt_eval_count", 512}, {"prompt_eval_cached_count", 110},
            {"eval_duration", i < 14 ? 2500000000LL : 1000000000LL}, {"prompt_eval_duration", 100000000},
            {"time_to_first_token_ms", 80 + ((i * 11) % 13) * 15}, {"agentmeter", configuration}});
    }
    QJsonArray history;
    for (int minute = 59; minute >= 0; --minute)
        history.append(QJsonArray{now - 60 * minute, minute < 15 ? 835 : 180, 400000000, 0, 110});
    const QJsonObject machine{{"version", 1}, {"id", "demo"}, {"timestamp", now}, {"cores", 8},
        {"platform", "Linux"}, {"sampleSeconds", 10}, {"linked", 1}, {"measured", 1},
        {"machineID", QString(32, '1')}, {"agentMeterVersion", "0.6.2"},
        {"runtimes", QJsonArray{"Ollama"}}, {"aiMemoryBytes", 400000000}, {"aiCPUPercent", 83.5},
        {"tools", QJsonArray()}, {"history", history}};
    return writeFile(home + "/.agentmeter-test", {})
        && writeFile(home + "/.claude/projects/task.jsonl", usage)
        && writeFile(home + "/.claude/projects/task/subagents/worker.jsonl", claude("child", now, false))
        && writeFile(home + "/.codex/sessions/orchard.jsonl",
              line({{"type", "token_usage_record"}, {"timestamp", stamp(now)}, {"payload", codex}}))
        && writeFile(home + "/local/demo.jsonl", requests)
        && writeFile(home + "/data/DirectFleet/demo.agentmeter.json", line(machine));
}

template<class Predicate> bool waitFor(Predicate ready)
{
    const QDeadlineTimer deadline(std::chrono::seconds(10));
    do {
        QCoreApplication::processEvents(QEventLoop::AllEvents, 50);
        if (ready()) return true;
        QThread::msleep(5);
    } while (!deadline.hasExpired());
    return false;
}

QSize rejectedPreview;
bool preview(QWidget &panel, const QString &name)
{
    const auto prefix = qEnvironmentVariable("AGENTMETER_TEST_VIEW");
    for (const int width : {640, 1050}) {
        panel.resize(width, 650);
        QCoreApplication::processEvents();
        if (panel.width() > width || panel.height() > 650) {
            rejectedPreview = panel.size();
            qWarning() << name << "requires" << panel.size() << "at width" << width;
            if (!prefix.isEmpty()) panel.grab().save(prefix + "-" + name + "-rejected.png");
            return false;
        }
        const auto capture = panel.grab();
        if (capture.isNull()) return false;
        const auto suffix = width == 640 ? "-narrow.png" : "-wide.png";
        if (!prefix.isEmpty() && !capture.save(prefix + "-" + name + suffix)) return false;
    }
    return true;
}

bool incidents()
{
    IncidentsPanel panel;
    auto table = panel.findChild<QTableWidget *>("incidentTable");
    auto scope = panel.findChild<QComboBox *>("incidentScope");
    auto refresh = panel.findChild<QPushButton *>("incidentRefresh");
    auto action = panel.findChild<QPushButton *>("incidentAction");
    auto replay = panel.findChild<QCheckBox *>("incidentReplay");
    if (!table || !scope || !refresh || !action || !replay) return false;
    panel.resize(640, 650);
    panel.show();
    const auto ready = [&] { return refresh->isEnabled() && table->rowCount() > 0; };
    if (!waitFor(ready) || !action->isVisible() || table->rowCount() < 3) return false;
    table->setCurrentCell(1, 0);
    if (!preview(panel, "incidents")) return false;
    const auto before = action->text();
    action->click();
    if (!waitFor(ready) || action->text() == before) return false;
    action->click();
    if (!waitFor(ready) || action->text() != before) return false;
    replay->click();
    if (!waitFor([&] { return refresh->isEnabled(); }) || action->isVisible()) return false;
    replay->click();
    if (!waitFor(ready)) return false;
    scope->setCurrentIndex(1);
    if (!waitFor(ready) || !table->item(0, 1)->text().contains("demo") || scope->count() != 3) return false;
    scope->setCurrentIndex(2);
    if (!waitFor(ready) || scope->currentData() != "demo") return false;
    panel.resize(460, 540);
    QCoreApplication::processEvents();
    return panel.width() == 460 && table->width() > 0 && action->isVisible();
}

bool execution()
{
    ExecutionPanel panel;
    panel.show();
    return waitFor([&] { return panel.readyForTest(); }) && panel.selfTest() && preview(panel, "execution");
}

bool fleet()
{
    // Compare runtime routes, including the separate Qt settings window.
    // Machines and Management are already controller-side destinations.
    QSet<QString> local{"Settings/Settings"};
    for (const auto &section : Dashboard::sections())
        for (const auto &page : section.tabs)
            local.insert(QString::fromUtf8(section.name) + "/" + QString::fromUtf8(page.title));
    QSet<QString> managed{"Fleet/Machines", "Fleet/Management"};
    const auto catalog = Engine::query({"manage","tools","--json"});
    for (const auto &value : catalog.value("tools").toArray()) {
        const auto entry = value.toObject();
        managed.insert(entry.value("area").toString() + "/" + entry.value("page").toString());
        // The viewer's dedicated privacy route shares the scoped doctor tool.
        if (entry.value("name")=="doctor") managed.insert("Security & Privacy/Security & Privacy");
    }
    if (local != managed) {
        qWarning() << "Qt pages missing a Fleet tool" << (local-managed)
                   << "Fleet routes missing in Qt" << (managed-local);
        return false;
    }
    FleetControlPanel panel;
    panel.show();
    if (!waitFor([&] { return panel.readyForTest(); }) || !panel.selfTest() || !preview(panel, "management"))
        return false;
    panel.selectMachine("missing-fixture-host");
    const auto *targets=panel.findChild<QTableWidget *>("fleetControlRows");
    const auto *approve=panel.findChild<QPushButton *>("fleetReview");
    if (!targets || targets->currentRow()!=-1 || !approve || approve->isEnabled()) return false;
    panel.hide();

    // A refresh can remove a selected installation or replace it at the
    // same alias. Neither case should select this computer or enable Review.
    const auto inventory=std::make_shared<std::atomic<int>>(0);
    FleetControlPanel pinned(nullptr,[inventory](const QStringList &args) -> QJsonObject {
        if (args!=QStringList{"manage","panel"}) return {{"error","Unexpected request"}};
        const int step=++*inventory;
        const QJsonArray actions{QJsonObject{{"title","History"},{"arguments",QJsonArray{"history","sample"}}}};
        QJsonArray rows{QJsonObject{{"id","@local"},{"cells",QJsonArray{"This computer"}},{"actions",actions}}};
        if (step!=2) rows.append(QJsonObject{{"id","sample"},{"machineID",QString(32,step==1?'a':'b')},
            {"cells",QJsonArray{"sample"}},{"actions",actions}});
        return {{"sections",QJsonArray{QJsonObject{{"title","Machines"},{"headers",QJsonArray{"Host"}},{"rows",rows}}}}};
    });
    pinned.selectMachine("sample",{},QString(32,'a'));
    pinned.show();
    auto *table=pinned.findChild<QTableWidget *>("fleetControlRows");
    auto *refreshTargets=pinned.findChild<QPushButton *>("fleetRefresh");
    auto *approveTarget=pinned.findChild<QPushButton *>("fleetReview");
    if (!waitFor([&] {return pinned.readyForTest();}) || table->currentRow()!=1 || !approveTarget->isEnabled())
        return false;
    for (int step : {2,3}) {
        refreshTargets->click();
        if (!waitFor([&] {return refreshTargets->isEnabled() && *inventory==step;}) ||
            table->currentRow()!=-1 || approveTarget->isEnabled()) return false;
    }
    table->setCurrentCell(1,0);
    refreshTargets->click();
    if (!waitFor([&] { return pinned.readyForTest(); }) || table->currentRow()!=1 || !approveTarget->isEnabled())
        return false;
    pinned.hide();

    // The injected backend is entirely local. Hold the final response until
    // the panel is hidden. It must never submit the same operation twice.
    struct Fixture {
        std::atomic<int> reads{0}, previews{0}, applies{0}, syncs{0};
        QSemaphore complete;
    };
    const auto fixture = std::make_shared<Fixture>();
    const auto command = [fixture](const QStringList &args) -> QJsonObject {
        if (args == QStringList{"manage","panel"}) {
            const auto read = ++fixture->reads;
            if (read == 5) return {{"error","Fixture inventory unavailable."}};
            const auto title = QString::number(read);
            const QJsonObject preview{{"title","Suspend"},{"arguments",QJsonArray{"preview","sample","suspend"}},
                                      {"expectedTarget",QString(32,'a')}};
            const QJsonObject sync{{"title","Sync"},{"arguments",QJsonArray{"sync","sample"}}};
            const QJsonObject row{{"id","sample"},{"machineID",QString(32,'a')},
                                  {"cells",QJsonArray{title}},{"actions",QJsonArray{preview,sync}}};
            const QJsonObject section{{"title","Machines"},{"headers",QJsonArray{"Refresh"}},{"rows",QJsonArray{row}}};
            return {{"sections",QJsonArray{section}}};
        }
        if (args == QStringList{"manage","preview","sample","suspend","--expected-id",QString(32,'a')}) {
            const auto preview = ++fixture->previews;
            const auto expires = QDateTime::currentSecsSinceEpoch() + (preview == 2 ? -1 : 120);
            return {{"description","Review fixture"},{"phase","prepared"},{"expires",expires},
                    {"host","sample"},{"operation","suspend"},{"target",QString(32,'a')},
                    {"request",QString::number(preview).repeated(32)}};
        }
        if (args == QStringList{"manage","apply","sample",QString(32,'3'),"--apply"}) {
            ++fixture->applies;
            if (fixture->complete.tryAcquire(1, 5000)) return {{"error","Outcome uncertain. Check audit."}};
        } else if (args == QStringList{"manage","apply","sample",QString(32,'4'),"--apply"}) {
            ++fixture->applies;
            if (fixture->complete.tryAcquire(1, 5000)) return {{"description","Verified suspend."}};
        } else if (args == QStringList{"manage","sync","sample"}) {
            ++fixture->syncs;
            if (fixture->complete.tryAcquire(1, 5000)) return {{"description","Synchronized fixture."}};
        }
        return {{"error","Unexpected fixture operation."}};
    };
    FleetControlPanel control(nullptr, command);
    auto *refresh = control.findChild<QPushButton *>("fleetRefresh");
    auto *actions = control.findChild<QComboBox *>("fleetActions");
    auto *review = control.findChild<QPushButton *>("fleetReview");
    auto *outcome = control.findChild<QLabel *>("fleetOutcome");
    auto *rows = control.findChild<QTableWidget *>("fleetControlRows");
    if (!refresh || !actions || !review || !outcome || !rows) return false;
    int approvals = 0;
    QTimer confirm;
    const auto answer = [&] {
        auto *dialog = qobject_cast<QDialog *>(QApplication::activeModalWidget());
        if (!dialog || dialog->parentWidget() != &control) return;
        if (auto *question = qobject_cast<QMessageBox *>(dialog)) {
            ++approvals;
            question->button(QMessageBox::Yes)->click();
        } else dialog->accept();
    };
    QObject::connect(&confirm, &QTimer::timeout, &control, answer);
    confirm.start(std::chrono::milliseconds(5));
    control.show();
    const auto ready = [&] { return refresh->isEnabled() && review->isEnabled() && actions->count() == 2; };
    if (!waitFor(ready)) return false;
    review->click();
    control.hide();
    control.show();
    if (!waitFor(ready) || approvals || fixture->previews != 1 || fixture->applies != 0 || fixture->reads != 2)
        return false;
    review->click();
    if (!waitFor(ready) || approvals || fixture->previews != 2 || !outcome->text().contains("expired")) return false;
    review->click();
    if (!waitFor([&] { return fixture->applies == 1; }) || approvals != 1) return false;
    control.hide();
    fixture->complete.release();
    if (!waitFor([&] { return refresh->isEnabled(); })) return false;
    control.show();
    if (!waitFor(ready) || fixture->reads != 3 || !outcome->isVisible() ||
        !outcome->text().contains("uncertain") || !outcome->text().contains(QString(32,'3'))) return false;
    actions->setCurrentIndex(1);
    review->click();
    if (!waitFor([&] { return fixture->syncs == 1; })) return false;
    control.hide();
    control.show();
    fixture->complete.release();
    if (!waitFor(ready) || fixture->reads != 4 || !rows->item(0, 0) || rows->item(0, 0)->text() != "4" ||
        !outcome->isVisible() || outcome->text() != "Synchronized fixture.") return false;
    review->click();
    if (!waitFor([&] { return fixture->applies == 2; })) return false;
    control.hide();
    control.show();
    fixture->complete.release();
    // The subsequent inventory read fails. Keep the verified result and request ID.
    return waitFor(ready) && fixture->reads == 5 && fixture->applies == 2 && fixture->previews == 4 &&
        fixture->syncs == 1 && approvals == 2 && outcome->isVisible() &&
        outcome->text().contains("Verified suspend") && outcome->text().contains(QString(32,'4'));
}

bool discovery()
{
    // The engine disables browsing entirely when the fixture marker is active.
    if (qEnvironmentVariableIsEmpty("AGENTMETER_TEST_HOME")) return false;
    DiscoveryPanel panel;
    auto find = panel.findChild<QPushButton *>("findReporters");
    auto aliases = panel.findChild<QComboBox *>("reporterAliases");
    auto status = panel.findChild<QLabel *>("reporterDiscoveryStatus");
    if (!find || !aliases || !status) return false;
    panel.show();
    find->click();
    return waitFor([&] { return find->isEnabled(); }) && status->text().contains("unavailable")
        && aliases->isHidden() && aliases->count() == 0;
}

bool finance()
{
    FinancePanel panel;
    auto rows = panel.findChild<QTableWidget *>("financeRows");
    auto tabs = panel.findChild<QTabBar *>("financeSections");
    if (!rows || !tabs) return false;
    panel.show();
    if (!waitFor([&] { return rows->rowCount() > 0 && tabs->count() == 4; }) || !preview(panel, "finance")) return false;
    tabs->setCurrentIndex(3);
    if (!waitFor([&] { return !rows->findItems("Energy", Qt::MatchContains).isEmpty(); })) return false;
    tabs->setCurrentIndex(0);
    return true;
}

bool analytics()
{
    AnalyticsPanel panel;
    auto rank = panel.findChild<QTableWidget *>("analyticsRank");
    auto heatmap = panel.findChild<QTableWidget *>("analyticsHeatmap");
    auto group = panel.findChild<QComboBox *>("analyticsGroup");
    auto refresh = panel.findChild<QPushButton *>("analyticsRefresh");
    auto back = panel.findChild<QToolButton *>("analyticsBack");
    auto *views = panel.findChild<QToolButton *>("analyticsViews");
    auto *outcome = panel.findChild<QLabel *>("analyticsOutcome");
    if (!rank || !heatmap || !group || !refresh || !back || !views || !outcome) return false;
    panel.show();
    const auto ready = [&] { return refresh->isEnabled() && rank->rowCount() > 0; };
    if (!waitFor(ready) || heatmap->rowCount() != 7 || heatmap->columnCount() != 24) return false;
    if (!preview(panel, "analytics")) return false;
    rank->cellActivated(0, 0);
    if (!waitFor([&] { return ready() && group->currentData() == "account" && back->isEnabled(); })) return false;
    back->click();
    if (!waitFor([&] { return ready() && group->currentData() == "provider"; })) return false;
    auto *menu = views->menu();
    if (!menu || menu->actions().isEmpty()) return false;
    auto *lifetime = panel.findChild<QToolButton *>("analyticsLifetime");
    auto *scope = panel.findChild<QLabel *>("analyticsScope");
    auto *compare = panel.findChild<QCheckBox *>("analyticsCompare");
    if (!lifetime || !scope || !compare || !lifetime->isVisible()) return false;
    lifetime->click();
    if (!waitFor([&] { return ready() && group->currentData() == "agent"; }) ||
        rank->rowCount() != 4 || compare->isEnabled() || !scope->isVisible()) return false;
    int helper = -1;
    for (int row = 0; row < rank->rowCount(); ++row)
        if (rank->item(row, 0)->text() == "CC-task/worker") helper = row;
    if (helper < 0) return false;
    rank->cellActivated(helper, 0);
    if (!waitFor([&] { return ready() && group->currentData() == "model"; }) ||
        rank->rowCount() != 1 || rank->item(0, 4)->text() != "1 / 1" || !scope->text().contains("active min"))
        return false;
    auto *query = menu->findChild<QAction *>("analyticsQuery");
    if (!query) return false;
    query->trigger();
    const auto *text = panel.findChild<QPlainTextEdit *>("analyticsQueryText");
    if (!text || !text->isReadOnly() || !text->toPlainText().contains("--agent CC-task/worker") ||
        !text->toPlainText().contains("--since 0") || !text->toPlainText().contains("--until ") ||
        text->toPlainText().contains("--labels")) return false;
    text->window()->close();
    back->click();
    if (!waitFor([&] { return ready() && group->currentData() == "agent"; })) return false;
    back->click();
    if (!waitFor([&] { return ready() && group->currentData() == "provider" && compare->isEnabled(); })) return false;
    const auto editor = [] { return qobject_cast<QInputDialog *>(QApplication::activeModalWidget()); };
    for (const bool duplicate : {false, true}) {
        menu->actions().first()->trigger();
        if (!waitFor(editor)) return false;
        editor()->setTextValue("after-switch");
        editor()->accept();
        panel.hide();
        if (!duplicate && !waitFor([&] { return panel.isEnabled(); })) return false;
        panel.show();
        if (!waitFor(ready) || !outcome->isVisible() ||
            !outcome->text().contains(duplicate ? "Dashboard exists" : "after-switch")) return false;
    }
    const auto children = menu->findChildren<QMenu *>();
    if (children.size() != 1) return false;
    const QPointer<QMenu> open = children.first();
    for (int i = 0; i < 4; ++i) {
        refresh->click();
        if (!waitFor(ready) || !open || open->actions().size() != 1 ||
            open->actions().first()->text() != "after-switch" || menu->findChildren<QMenu *>().size() != 1)
            return false;
    }
    return outcome->text().contains("Dashboard exists") &&
        Engine::query({"analytics","list"}).value("dashboards").toArray() == QJsonArray{"after-switch"};
}

bool laboratory()
{
    LabPanel panel;
    auto rows = panel.findChild<QTableWidget *>("labMeasurements");
    auto groups = panel.findChild<QComboBox *>("labGroup");
    auto metric = panel.findChild<QComboBox *>("labMetric");
    auto mode = panel.findChild<QComboBox *>("labMode");
    auto period = panel.findChild<QComboBox *>("labPeriod");
    auto vary = panel.findChild<QComboBox *>("labVary");
    auto before = panel.findChild<QComboBox *>("labBefore");
    auto after = panel.findChild<QComboBox *>("labAfter");
    auto refresh = panel.findChild<QPushButton *>("labRefresh");
    if (!rows || !groups || !metric || !mode || !period || !vary || !before || !after || !refresh) return false;
    const auto ready = [&] { return refresh->isEnabled() && rows->isVisible() && rows->rowCount() > 0; };
    panel.show();
    if (!waitFor(ready) || groups->count() != 4) return false;
    // Preview the build with measured intervals spanning several days.
    groups->setCurrentIndex(3);
    if (metric->count() > 1) metric->setCurrentIndex(1);
    if (!preview(panel, "laboratory")) return false;
    groups->setCurrentIndex(1);
    const auto build = groups->currentData().toString();
    if (build.isEmpty() || !groups->currentText().contains("2222222222222222")) return false;

    // Filtering away a host must not silently display another machine.
    period->setCurrentIndex(period->findData("1h"));
    if (!waitFor([&] { return refresh->isEnabled() && groups->count() == 1; }) ||
        groups->currentIndex() != -1 || rows->isVisible()) return false;
    period->setCurrentIndex(period->findData("7d"));
    if (!waitFor(ready) || groups->currentData() != build) return false;

    mode->setCurrentIndex(1);
    before->setEditText("0.9");
    after->setEditText("1.0");
    refresh->click();
    if (!waitFor(ready) || groups->count() != 2) return false;
    groups->setCurrentIndex(1);
    const auto workload = groups->currentData().toString();
    if (workload.isEmpty() || workload == build || !groups->currentText().contains("1234567890abcdef")) return false;
    const auto preserved = [&] {
        return ready() && groups->currentData() == workload &&
               before->currentText() == "0.9" && after->currentText() == "1.0";
    };
    period->setCurrentIndex(period->findData("24h"));
    if (!waitFor(preserved) || groups->currentIndex() != 0) return false;
    refresh->click();
    if (!waitFor(preserved)) return false;
    panel.hide();
    panel.show();
    if (!waitFor(preserved)) return false;
    mode->setCurrentIndex(0);
    if (!waitFor(ready) || groups->currentData() != build) return false;
    mode->setCurrentIndex(1);
    if (!waitFor(preserved)) return false;

    // An unfinished edit on the other comparison axis survives a hide/show.
    vary->setCurrentIndex(1);
    before->setEditText("manual-revision");
    panel.hide();
    panel.show();
    if (before->currentText() != "manual-revision" || !after->currentText().isEmpty()) return false;
    vary->setCurrentIndex(0);
    return waitFor(preserved);
}

// Last test only, after all read-only views have inspected the original fixture.
// Exercise both cancellation and confirmation without interacting with a real login.
bool retention()
{
    const auto original = Engine::query({"index", "status"});
    if (!original.value("testProfile").toBool() || !original.value("backups").toArray().isEmpty()) return false;
    const auto count = [] {
        return Engine::query({"analytics", "--since", "all"}).value("overall").toObject().value("records").toInt(-1);
    };
    auto before = count();
    if (before < 1) return false;
    AnalyticsPanel panel;
    auto *review = panel.findChild<QToolButton *>("analyticsRetention");
    auto *outcome = panel.findChild<QLabel *>("analyticsOutcome");
    if (!review || !outcome) return false;
    panel.show();
    const auto ready = [review] { return review->isVisible() && review->isEnabled(); };
    if (!waitFor(ready)) return false;
    enum class Trial { LeavePreview, Cancel, Conflict, Apply };
    for (const auto trial : {Trial::LeavePreview, Trial::Cancel, Trial::Conflict, Trial::Apply}) {
        review->click();
        const auto editor = [] { return qobject_cast<QInputDialog *>(QApplication::activeModalWidget()); };
        if (!waitFor(editor)) return false;
        editor()->setTextValue("2");
        editor()->accept();
        const auto prompt = [] { return qobject_cast<QMessageBox *>(QApplication::activeModalWidget()); };
        if (trial == Trial::LeavePreview) {
            panel.hide();
            panel.show();
            if (!waitFor(ready) || prompt() || count() != before) return false;
            continue;
        }
        if (!waitFor(prompt)) return false;
        auto *dialog = prompt();
        auto *cancel = dialog->button(QMessageBox::Cancel);
        if (!cancel || dialog->defaultButton() != cancel) return false;
        if (count() != before || !Engine::query({"index", "status"}).value("backups").toArray().isEmpty()) return false;
        if (trial == Trial::Cancel) { cancel->click(); continue; }

        const auto preview = Engine::query({"index", "retention", "--days", "2"});
        const int expiring = preview.value("eventsToExpire").toInt();
        if (expiring <= 0 || expiring >= before) return false;
        QAbstractButton *confirm = nullptr;
        const auto actions = dialog->buttons();
        for (auto *button : actions)
            if (dialog->buttonRole(button) == QMessageBox::DestructiveRole) confirm = button;
        if (!confirm) return false;
        if (trial == Trial::Conflict) {
            // A newly indexed older record invalidates the reviewed count.
            const auto dir = qEnvironmentVariable("AGENTMETER_TEST_HOME");
            if (dir.isEmpty() || !writeFile(dir + "/local/older.jsonl", line({
                {"id","older"},{"created",QDateTime::currentSecsSinceEpoch() - 12*86400},
                {"done",true},{"model","Demo-8B"},{"eval_count",8},{"prompt_eval_count",10}}))) return false;
            if (Engine::query({"index","update"}).contains("error") || count() != before + 1) return false;
            ++before;
        }
        confirm->click();
        panel.hide();
        if (trial == Trial::Apply && !waitFor([&] { return panel.isEnabled(); })) return false;
        panel.show();
        if (!waitFor(ready) || !outcome->isVisible() || prompt()) return false;
        const auto result = Engine::query({"index", "status"});
        const auto backups = result.value("backups").toArray();
        if (trial == Trial::Conflict) {
            if (!backups.isEmpty() || !outcome->text().contains("Preview again") || count() != before) return false;
            continue;
        }
        if (backups.size() != 1 || backups.first().toString().isEmpty() ||
            !outcome->text().contains("Verified backup") || !outcome->text().contains(backups.first().toString()) ||
            result.value("coverage").toObject().value("retentionDays").toInt() != 2 ||
            count() != before - expiring) return false;
    }
    return true;
}

bool timeline()
{
    Metrics chosen, peer;
    chosen.fresh=peer.fresh=20;
    chosen.cached=10;
    chosen.records=peer.records=2;
    chosen.sums["cache-known"]=1;
    peer.sums["cache-known"]=2;
    ModelProfilePanel panel;
    const QMap<QString,Metrics> choices{{"other",peer}};
    panel.inspect(chosen,0,60,"current",choices,-1,-1);
    auto *delta = panel.findChild<QLabel *>("cacheDelta");
    auto *comparison = panel.findChild<QComboBox *>("modelCompare");
    if (!comparison || !delta) return false;
    comparison->setCurrentIndex(1);
    panel.inspect(chosen,0,60,"current",choices,-1,-1);
    if (delta->text()!="—" || delta->toolTip().isEmpty()) return false;
    chosen.sums["cache-known"]=2;
    panel.inspect(chosen,0,60,"current",choices,-1,-1);
    if (!delta->text().startsWith('+') || !delta->toolTip().isEmpty()) return false;

    UsageChart chart;
    chart.resize(660,140);
    if (chart.focusPolicy()!=Qt::StrongFocus) return false;
    Metrics usage;
    const qint64 anchor = 28000000;
    usage.minutes[anchor].fresh = 1;
    usage.minutes[anchor].records = 1;
    auto &end = usage.minutes[anchor+10];
    end.fresh = 2;
    end.records = 1;
    end.sums["cache-known"] = 1;
    qint64 first = -1, until = -1;
    int changes = 0;
    chart.inspect = [&](qint64 from,qint64 stop) {
        first=from;
        until=stop;
        ++changes;
    };
    const auto press = [&](int key) {
        QKeyEvent event(QEvent::KeyPress,key,Qt::NoModifier);
        QApplication::sendEvent(&chart,&event);
    };
    chart.set(usage,(anchor+12)*60,5,2,"Cache reads",-1,anchor);
    press(Qt::Key_End);
    if (first!=anchor+10 || until!=anchor+13 || !chart.accessibleDescription().contains("1 of 1")) return false;
    press(Qt::Key_Right);
    if (changes!=1) return false;
    press(Qt::Key_Left);
    if (first!=anchor+5 || until!=anchor+10 || !chart.accessibleDescription().contains("No recorded")) return false;
    press(Qt::Key_Home);
    if (first!=anchor || until!=anchor+5 || !chart.accessibleDescription().contains("0 of 1")) return false;
    press(Qt::Key_Escape);
    if (first!=-1 || until!=-1 || changes!=4) return false;
    // A full calendar-day chart can show future bars. Keep them unselectable.
    const auto noon = QDateTime(QDate(2026,11,1),QTime(12,4));
    chart.set(usage,noon.toSecsSinceEpoch(),30,0,"Total",-1,-1);
    press(Qt::Key_End);
    return first==noon.toSecsSinceEpoch()/60-4 && until==first+5;
}

// The dialog takes injected callbacks even on Windows. This test never opens
// a system trace or asks the OS for permission.
bool storageAuditDialog()
{
    struct State {
        std::atomic<int> probes{0}, stops{0};
        std::atomic<bool> invalid{false};
        QSemaphore finish;
    };
    const auto state = std::make_shared<State>();
    const auto read = [state](const QStringList &args) -> QJsonObject {
        QStringList expected{"storage","audit","--seconds","25","--start","--json"};
        const int step = ++state->probes;
        if (step == 2) expected << "--labels";
        if (args != expected) state->invalid = true;
        switch (step) {
        case 1: return {{"state","denied"},{"notes",QJsonArray{"Denied by OS"}}};
        case 2: return {{"state","reported"},{"aiWriteBytes",2500},{"observedWriteBytes",5000},
                        {"directWriteBytes",0},{"childWriteBytes",2500},{"unassignedWriteBytes",2500},
                        {"writers",QJsonArray{QJsonObject{{"provider","Codex"},{"chain",QJsonArray{"Codex","compiler"}},
                            {"writeBytes",2500},{"completedWrites",2}}}}};
        case 3: return {{"state","partial"},{"observedWriteBytes",7500},{"aiWriteBytes",QJsonValue::Null},
                        {"eventsLost",2},{"notes",QJsonArray{"Totals withheld"}}};
        default:
            if (!state->finish.tryAcquire(1,5000)) state->invalid = true;
            return {{"state","cancelled"}};
        }
    };
    const auto stop = [state]{
        // Model a slow registration. The caller must keep trying until the
        // operation has really started or its response has returned.
        if (++state->stops % 4 != 0) return 0;
        state->finish.release();
        return 1;
    };
    StorageAuditDialog dialog(nullptr,read,stop,DiskWidgets::bytes,StorageAuditDialog::Mode::WindowsEvents);
    dialog.open();
    const auto permit = dialog.findChild<QCheckBox *>("storageAuditConsent");
    const auto names = dialog.findChild<QCheckBox *>("storageAuditNames");
    const auto seconds = dialog.findChild<QSpinBox *>("storageAuditSeconds");
    const auto start = dialog.findChild<QPushButton *>("storageAuditStart");
    const auto cancel = dialog.findChild<QPushButton *>("storageAuditCancel");
    const auto status = dialog.findChild<QLabel *>("storageAuditState");
    const auto output = dialog.findChild<QPlainTextEdit *>("storageAuditResult");
    if (!permit || !names || names->isChecked() || !seconds || !start || !cancel || !status || !output || permit->isChecked() ||
        seconds->minimum() != 1 || seconds->maximum() != 30 || start->isEnabled() || cancel->isVisible()) return false;
    seconds->setValue(25);
    start->click();
    if (state->probes || state->stops) return false;
    const auto run = [&]{
        permit->click();
        start->click();
        return waitFor([&]{ return permit->isEnabled() && !permit->isChecked() && !start->isEnabled(); }) &&
               !state->invalid;
    };
    if (!run() || !status->text().contains("denied") || output->toPlainText() != "Denied by OS") return false;
    names->click();
    if (!run() || !output->toPlainText().contains("AI-linked writes · " + DiskWidgets::bytes(2500)) ||
        names->isChecked() || !output->toPlainText().contains("Codex → compiler") ||
        !output->toPlainText().contains("Direct · " + DiskWidgets::bytes(0))) return false;
    if (!run() || !status->text().contains("Partial") || !output->toPlainText().contains("AI-linked writes · —") ||
        !output->toPlainText().contains("Totals withheld")) return false;
    permit->click();
    start->click();
    if (!waitFor([&]{ return state->probes == 4; }) || permit->isEnabled() || seconds->isEnabled() ||
        output->isVisible() || !cancel->isVisible()) return false;
    cancel->click();
    if (!waitFor([&]{ return permit->isEnabled(); }) || !status->text().contains("cancelled") ||
        state->stops != 4 || state->invalid || output->isVisible()) return false;
    permit->click();
    start->click();
    if (!waitFor([&]{ return state->probes == 5; })) return false;
    dialog.reject();
    if (!waitFor([&]{ return permit->isEnabled(); }) || state->stops != 8 || state->invalid) return false;
    for (const auto mode : {StorageAuditDialog::Mode::LinuxGroups,StorageAuditDialog::Mode::MacCounters}) {
        // Deliberately include fields from every platform to verify the
        // Linux view never describes cgroup charges as per-process writes.
        const auto load = [](const QStringList &) -> QJsonObject {
            return {{"state","reported"},{"elapsedMs",10000},{"observedWriteBytes",109000000},
                    {"controllerWriteBytes",118000000},{"aiWriteBytes",42000000},{"groupWriteBytes",19000000},
                    {"childWriteBytes",30000000},{"groupsMeasured",3},{"groupsExcluded",7}};
        };
        StorageAuditDialog page(nullptr,load,[]{ return 0; },DiskWidgets::bytes,mode);
        page.open();
        page.findChild<QCheckBox *>("storageAuditConsent")->click();
        page.findChild<QPushButton *>("storageAuditStart")->click();
        auto *report = page.findChild<QPlainTextEdit *>("storageAuditResult");
        if (!waitFor([&]{ return report->isVisible(); })) return false;
        const auto text = report->toPlainText();
        if (!text.contains(DiskWidgets::bytes(109000000)) || text.contains("AI-linked writes")) return false;
        if (mode == StorageAuditDialog::Mode::LinuxGroups) {
            if (!text.contains(DiskWidgets::bytes(19000000)) || text.contains("AI process writes") ||
                text.contains("Direct") || text.contains("Child") || text.contains("NVMe")) return false;
        } else if (!text.contains(DiskWidgets::bytes(118000000)) || !text.contains(DiskWidgets::bytes(42000000)) ||
                   !text.contains(DiskWidgets::bytes(30000000)) || text.contains("Groups measured")) return false;
        page.reject();
    }
    return true;
}

bool storage()
{
    // The isolated profile has indexed events but has never been scanned.
    // Check the real bridge before supplying the deterministic visual fixture.
    const auto empty = Engine::query({"storage", "--labels", "--json", "--since", "7d"});
    if (empty.value("source") != "archive" || !empty.value("summary").isObject() ||
        empty.value("footprint").toObject().value("state") != "not-scanned" ||
        !empty.value("folders").toObject().value("folders").toArray().isEmpty()) return false;
    QFile file(QString::fromUtf8(STORAGE_PANEL_FIXTURE));
    if (!file.open(QIODevice::ReadOnly)) return false;
    const auto sample = QJsonDocument::fromJson(file.readAll()).object();
    if (sample.value("series").toArray().size() != 7) return false;
    if (!StorageWriterPanels::run(sample,[](auto ready){ return waitFor(ready); })) return false;
    const auto id = sample.value("folders").toObject().value("folders").toArray().first().toObject().value("id").toString();
    struct Calls {
        std::atomic<int> reads{0}, actions{0}, custom{0}, intervals{0};
        std::atomic<bool> unexpected{false};
    };
    const auto calls = std::make_shared<Calls>();
    const auto query = [sample, calls, id](const QStringList &args) -> QJsonObject {
        const QStringList root{"storage","--labels","--json","--since"};
        if (args == root + QStringList{"7d"}) {
            ++calls->reads;
            auto result = sample;
            auto folders = sample.value("folders").toObject();
            auto first = folders.value("folders").toArray().first().toObject();
            first["workingDirectorySupported"] = calls->actions < 9;
            first["workingDirectoryEnabled"] = calls->actions == 8;
            folders["folders"] = QJsonArray{first};
            result["folders"] = folders;
            return result;
        }
        for (const int i : {0,6}) {
            const auto item = sample.value("series").toArray().at(i).toObject();
            const auto from = item.value("from");
            const auto until = item.value("until");
            if (args != QStringList{"storage","writers","--since",QString::number(from.toInteger()),"--until",
                    QString::number(until.toInteger()),"--by","chain","--labels","--limit","100","--json"}) continue;
            ++calls->intervals;
            const auto child = QJsonObject{{"title",i == 0 ? "Claude → First" : "Claude → Last"},{"provider","Claude"},
                {"role","child"},{"writeBytes",item.value("childWriteBytes")}};
            return {{"from",from},{"until",until},{"by","chain"},{"summary",item},{"rows",QJsonArray{child}}};
        }
        if (args == root + QStringList{"2025-01-01","--until","2025-01-04"}) {
            ++calls->custom;
            QJsonObject legacy = sample;
            auto totals = legacy.value("summary").toObject();
            totals["legacySamples"] = 17;
            totals["directOnly"] = true;
            legacy["summary"] = totals;
            legacy["writers"] = QJsonArray{};
            auto devices = sample.value("devices").toObject();
            const auto healthy = devices.value("devices").toArray().first().toObject();
            auto failed = healthy;
            failed["health"] = "failed";
            devices["devices"] = QJsonArray{healthy,healthy,failed};
            devices["alerts"] = QJsonObject{{"current",1},{"historical",0}};
            legacy["devices"] = devices;
            return legacy;
        }
        if (args == root + QStringList{"24h"}) {
            // Even a stale ratio in a transfer report must be suppressed.
            QJsonObject transfer = sample;
            auto totals = sample.value("summary").toObject();
            totals["hostWriteBytes"] = QJsonValue::Null;
            totals["monitorWriteBytes"] = 0;
            auto footprint = sample.value("footprint").toObject();
            footprint["partial"] = true;
            footprint["state"] = "partial";
            transfer["summary"] = totals;
            transfer["ioKind"] = "transfer";
            transfer["footprint"] = footprint;
            auto devices = sample.value("devices").toObject();
            auto item = devices.value("devices").toArray().first().toObject();
            item["percentUsed"] = 255;
            item["percentUsedAtLeast"] = true;
            item["state"] = "stale";
            item["health"] = "unknown";
            item["observedHealth"] = "warning";
            auto change = item.value("change").toObject();
            change["state"] = "historical";
            auto observed = change.value("observed").toObject();
            observed["ioKind"] = "transfer";
            change["observed"] = observed;
            item["change"] = change;
            devices["devices"] = QJsonArray{item};
            transfer["devices"] = devices;
            return transfer;
        }
        const QList<QStringList> expected{
            {"storage","footprint","scan","--json"},
            {"storage","health","--refresh","--json"},
            {"storage","folders","scan","--id",id,"--labels","--json"},
            {"storage","budget","--weekly-tb","1.555","--apply","--json"},
            {"storage","folders","schedule","--id",id,"--every-hours","6","--apply","--json"},
            {"storage","footprint","schedule","--every-hours","24","--apply","--json"},
            {"storage","health","schedule","--every-hours","6","--apply","--json"},
            {"storage","folders","context","--id",id,"--working-directory","on","--apply","--json"},
            {"storage","folders","context","--id",id,"--working-directory","off","--apply","--json"}
        };
        const int i = calls->actions++;
        if (i >= expected.size() || args != expected[i]) calls->unexpected = true;
        return {};
    };
    QScrollArea scroll;
    scroll.setWidgetResizable(true);
    auto *panel = new StoragePanel(nullptr,query);
    scroll.setWidget(panel);
    const auto button = [panel](const char *name) { return panel->findChild<QPushButton *>(name); };
    const auto field = [panel](const char *name) {
        const auto label = panel->findChild<QLabel *>(name);
        return label ? label->text() : QString();
    };
    const auto refresh = button("storageRefresh");
    const auto periods = panel->findChild<QComboBox *>("storagePeriod");
    const auto chart = panel->findChild<QWidget *>("storageChart");
    const auto start = panel->findChild<QDateEdit *>("storageSince");
    const auto end = panel->findChild<QDateEdit *>("storageThrough");
    if (!refresh || !periods || !chart || !start || !end) return false;
    const auto ready = [&] { return refresh->isEnabled() && !calls->unexpected; };
    scroll.resize(440,625);
    scroll.show();
    if (!waitFor(ready) || calls->reads != 1 || calls->actions != 0 ||
        field("storageHostWrites") != DiskWidgets::bytes(2400000000000LL) ||
        field("storageFootprint") != DiskWidgets::bytes(393600000000LL) ||
        !field("storageDataGrowth").contains(DiskWidgets::bytes(21800000000LL)) ||
        !field("storageDataGrowth").contains(DiskWidgets::bytes(77200000000LL)) ||
        !field("storageDataGrowth").contains("Local models") ||
        !field("storageDataGrowth").contains(DiskWidgets::bytes(18000000000LL)) ||
        !field("storageIndirect").contains(DiskWidgets::percent(25.757576)) ||
        !field("storageFindingTitle").contains("Repeated compiler runs") ||
        !field("storageDeviceDelta").contains(DiskWidgets::bytes(368000000000LL)) ||
        field("storageDirect") != DiskWidgets::bytes(980000000000LL) ||
        field("storageChildren") != DiskWidgets::bytes(340000000000LL) ||
        !field("storageProportion").contains(DiskWidgets::percent(24.96)) ||
        !field("storageMatch").contains(DiskWidgets::percent(55)) ||
        !field("storageHealthState").contains(DiskWidgets::percent(8))) return false;
    const auto prefix = qEnvironmentVariable("AGENTMETER_TEST_VIEW");
    for (const int width : {440,640,1050}) {
        scroll.resize(width,650);
        QCoreApplication::processEvents();
        if (scroll.horizontalScrollBar()->maximum() || panel->width() > width) return false;
        if (width == 440) continue;
        QPixmap image((panel->size() + QSize(24,24)) * panel->devicePixelRatioF());
        image.setDevicePixelRatio(panel->devicePixelRatioF());
        image.fill(QColor("#11151C"));
        panel->render(&image,QPoint(12,12));
        const auto suffix = width == 640 ? "-narrow.png" : "-wide.png";
        if (image.isNull() || (!prefix.isEmpty() && !image.save(prefix + "-storage" + suffix))) return false;
    }
    QKeyEvent first(QEvent::KeyPress,Qt::Key_Home,Qt::NoModifier);
    QApplication::sendEvent(chart,&first);
    const auto allDates = button("storageAllDates");
    if (!allDates || allDates->isVisible() ||
        !chart->accessibleDescription().contains(DiskWidgets::bytes(172000000000LL)) ||
        !chart->accessibleDescription().contains(DiskWidgets::bytes(52000000000LL)) ||
        !chart->accessibleDescription().contains(DiskWidgets::bytes(12000000000LL)) ||
        !chart->accessibleDescription().contains(DiskWidgets::percent(94))) return false;
    QKeyEvent inspect(QEvent::KeyPress,Qt::Key_Return,Qt::NoModifier);
    QApplication::sendEvent(chart,&inspect);
    if (!waitFor(ready) || calls->intervals != 1 || !allDates->isVisible() ||
        field("storageWriter") != "Claude → First" || field("storageHostWrites") != DiskWidgets::bytes(2400000000000LL))
        return false;
    const auto explore = button("storageExplore");
    if (!explore || !explore->isVisible()) return false;
    explore->click();
    if (!waitFor([&]{
        auto *dialog = QApplication::activeModalWidget();
        auto *ranking = dialog ? dialog->findChild<QTreeWidget *>("writerRanking") : nullptr;
        return ranking && ranking->isVisible() && ranking->topLevelItemCount() == 1 &&
               ranking->topLevelItem(0)->text(0) == "Claude → First" && calls->intervals == 1;
    })) return false;
    QApplication::activeModalWidget()->close();
    QCoreApplication::processEvents();
    QKeyEvent last(QEvent::KeyPress,Qt::Key_End,Qt::NoModifier);
    QApplication::sendEvent(chart,&last);
    if (!chart->accessibleDescription().contains(DiskWidgets::bytes(368000000000LL))) return false;
    QApplication::sendEvent(chart,&inspect);
    if (!waitFor(ready) || calls->intervals != 2 || field("storageWriter") != "Claude → Last") return false;
    QApplication::sendEvent(chart,&first);
    QApplication::sendEvent(chart,&inspect);
    if (!waitFor(ready) || calls->intervals != 2 || field("storageWriter") != "Claude → First") return false;
    allDates->click();
    if (allDates->isVisible() || field("storageWriter") != "Codex") return false;

    refresh->click();
    if (!waitFor(ready) || calls->reads != 2 || calls->actions != 0) return false;
    periods->setCurrentIndex(periods->findData("24h"));
    if (!waitFor(ready) || field("storageHostWrites") != "—" || field("storageMonitor") != DiskWidgets::bytes(0) ||
        !field("storageMatch").contains("network") || field("storageMatch").contains(DiskWidgets::percent(55)) ||
        !field("storageHealthState").contains("≥" + DiskWidgets::percent(255)) ||
        !field("storageHealthState").contains("Warning at last check") ||
        !field("storageDeviceDelta").contains("Last interval") ||
        !field("storageAppLegend").contains("transfers") || field("storageProportion") != "Partial scan") return false;
    button("storageHealthDetails")->click();
    auto *transferDetail = QApplication::activeModalWidget();
    const auto *transferText = transferDetail ? transferDetail->findChild<QPlainTextEdit *>("storageDetailsText") : nullptr;
    if (!transferText || !transferText->toPlainText().contains("Historical interval · current health unknown") ||
        !transferText->toPlainText().contains("AI transfers") ||
        !transferText->toPlainText().contains("network activity") || transferText->toPlainText().contains("AI process writes"))
        return false;
    transferDetail->close();
    QCoreApplication::processEvents();
    periods->setCurrentIndex(periods->findData("custom"));
    start->setDate(QDate(2025,1,1));
    end->setDate(QDate(2025,1,3));
    const auto apply = button("storageApply");
    if (!apply || !apply->isVisible()) return false;
    apply->click();
    const auto *childNotice = panel->findChild<QLabel *>("storageChildNotice");
    if (!waitFor(ready) || calls->custom != 1 || calls->actions != 0 || !childNotice || !childNotice->isVisible() ||
        !field("storageNoWriters").contains("totals only") || !field("storageHealthState").contains("1 current")) return false;
    periods->setCurrentIndex(periods->findData("7d"));
    if (!waitFor(ready) || childNotice->isVisible()) return false;
    int actions = 0;
    for (const char *name : {"storageMeasure","storageHealth","storageScan"}) {
        const auto action = button(name);
        if (!action || !action->isVisible()) return false;
        action->click();
        if (!waitFor(ready) || calls->actions != ++actions) return false;
    }
    const auto alert = button("storageBudget");
    if (!alert) return false;
    alert->click();
    const auto amount = panel->findChild<QDoubleSpinBox *>("storageBudgetAmount");
    if (!amount || !amount->isVisible()) return false;
    amount->setLocale(QLocale(QLocale::German));
    amount->setValue(1.555);
    auto *buttons = amount->window()->findChild<QDialogButtonBox *>();
    if (!buttons || !buttons->button(QDialogButtonBox::Save)) return false;
    buttons->button(QDialogButtonBox::Save)->click();
    if (!waitFor(ready) || calls->actions != 4 || calls->reads != 7) return false;
    for (const auto &check : QList<QPair<QString,QString>>{
             {"storageNotes","Unattributed difference"}, {"storageDataDetails","Local models"},
             {"storageHealthDetails","Endurance change"}}) {
        const auto details = panel->findChild<QPushButton *>(check.first);
        if (!details) return false;
        details->click();
        const auto active = QApplication::activeModalWidget();
        const auto text = active ? active->findChild<QPlainTextEdit *>("storageDetailsText") : nullptr;
        if (!text || !text->toPlainText().contains(check.second)) return false;
        if (check.first == "storageDataDetails" &&
            (!text->toPlainText().contains("Recent space on disk") ||
             !text->toPlainText().contains(DiskWidgets::bytes(371800000000LL)))) return false;
        if (check.first == "storageHealthDetails") {
            const auto result = text->toPlainText();
            if (!result.contains("Whole machine during this interval") || !result.contains("Partial interval") ||
                !result.contains(DiskWidgets::bytes(367000000000LL)) || !result.contains(DiskWidgets::bytes(187000000000LL)) ||
                !result.contains(DiskWidgets::bytes(153000000000LL)) || !result.contains(DiskWidgets::bytes(34000000000LL)) ||
                !result.contains(DiskWidgets::percent(84.79)) || !result.contains("Wear cannot be assigned")) return false;
        }
        active->close();
        QCoreApplication::processEvents();
    }
    const auto folders = button("storageFolderDetails");
    if (!folders) return false;
    folders->click();
    const auto *folderDetails = QApplication::activeModalWidget();
    const auto *folderText = folderDetails ? folderDetails->findChild<QPlainTextEdit *>("storageDetailsText") : nullptr;
    if (!folderText || !folderText->toPlainText().contains("Recent space on disk") ||
        !folderText->toPlainText().contains(DiskWidgets::bytes(119400000000LL)) ||
        !folderText->toPlainText().contains(DiskWidgets::bytes(71000000000LL) + " on disk")) return false;
    const auto schedule = panel->findChild<QComboBox *>("storageSchedule");
    const auto save = button("storageSaveSchedule");
    if (!schedule || !save || save->isEnabled() || schedule->currentData() != "off") return false;
    schedule->setCurrentIndex(schedule->findData("6"));
    if (!save->isEnabled() || calls->actions != 4) return false;
    save->click();
    if (!waitFor(ready) || calls->actions != 5 || calls->reads != 8) return false;
    for (const auto &name : {QString("Footprint"),QString("Health")}) {
        const auto details = button(name == "Footprint" ? "storageDataDetails" : "storageHealthDetails");
        if (!details) return false;
        const int before = calls->actions;
        details->click();
        auto *editor = QApplication::activeModalWidget();
        if (!editor) return false;
        auto *combo = editor->findChild<QComboBox *>("storage" + name + "Schedule");
        auto *commit = editor->findChild<QPushButton *>("storage" + name + "SaveSchedule");
        if (!combo || !commit || commit->isEnabled() || combo->currentData() != "off") return false;
        combo->setCurrentIndex(combo->findData(name == "Footprint" ? "24" : "6"));
        if (!commit->isEnabled() || calls->actions != before) return false;
        commit->click();
        if (!waitFor(ready) || calls->actions != before+1) return false;
    }
    if (calls->actions != 7 || calls->reads != 10) return false;
    for (int step = 0; step < 3; ++step) {
        folders->click();
        auto *editor = QApplication::activeModalWidget();
        if (!editor) return false;
        auto *toggle = editor->findChild<QPushButton *>("storageWorkFolder");
        if (step == 2) {
            if (toggle || !editor->findChild<QLabel *>("storageWorkFolderUnavailable")) return false;
            editor->close();
            break;
        }
        if (!toggle || !toggle->isEnabled() || calls->actions != 7+step) return false;
        toggle->click();
        if (!waitFor(ready) || calls->actions != 8+step) return false;
    }
    return calls->actions == 9 && calls->reads == 12;
}

int run()
{
    const auto status = Engine::query({"index", "status"});
    if (!status.value("testProfile").toBool() || status.value("exists").toBool()) return 2;
    const auto indexed = Engine::query({"index", "update", "--budget-ms", "30000"});
    if (indexed.value("events").toInt() != 124 || indexed.value("partial").toBool(true)) {
        qWarning() << "Expected 124 indexed responses" << indexed.value("events").toInt();
        return 3;
    }
    if (!incidents()) return 4;
    if (!execution()) return 5;
    if (!finance()) return 6;
    if (!laboratory()) return 7;
    if (!analytics()) return 8;
    if (!fleet()) return 9;
    if (!discovery()) return 10;
    if (!FinanceWidgets::run()) return 12;
    if (!timeline()) return 13;
    if (!storage()) return 14;
    if (!storageAuditDialog()) return 15;
    if (!FleetToolsPanels::run([](auto done){return waitFor(done);},preview)) return 16;
    if (!MachineReportPanels::run([](auto done){return waitFor(done);},preview)) return 18;
    if (!MachinePacePanels::run([](auto done){return waitFor(done);},preview)) return 20;
    if (!MachineExtrasPanels::run()) return 19;
    if (!PrivateReviewPanels::run()) return 20;
    if (!retention()) return 11;
    return 0;
}
} // namespace

int main(int argc, char **argv)
{
    const bool mixed = argc == 2 && QByteArray(argv[1]) == "--execution-parity";
    if (mixed || (argc == 2 && QByteArray(argv[1]) == "--isolated")) {
        const auto home = qEnvironmentVariable("AGENTMETER_TEST_HOME");
        if (home.isEmpty() || !QFileInfo::exists(home + "/.agentmeter-test")) return 1;
        if (mixed && !TestProfile::initialize(false)) return 1;
        QSettings::setDefaultFormat(QSettings::IniFormat);
        QSettings::setPath(QSettings::IniFormat, QSettings::UserScope, home);
        QCoreApplication::setAttribute(Qt::AA_DontUseNativeDialogs);
        QApplication app(argc, argv);
        app.setStyle(new DashboardStyle);
        app.setStyleSheet(dashboardTheme());
        if (mixed) return ExecutionFinancePanels::check([](auto ready){ return waitFor(ready); }) ? 0 : 15;
        const auto glyphs = QRawFont::fromFont(app.font(), QFontDatabase::Latin).glyphIndexesForString(QStringLiteral("Wi"));
        const bool fonts = glyphs.size()==2 && glyphs.first() && glyphs.last() && glyphs.first()!=glyphs.last();
        const bool native = app.platformName()=="windows";
        const int result = (native || !qEnvironmentVariableIsEmpty("AGENTMETER_TEST_VIEW")) && !fonts ? 17 : run();
        if (result) {
            // A Windows Qt warning can go to the debugger instead of CTest.
            // Only numbers from this synthetic test cross the process boundary.
            const auto receipt = QByteArray::number(result) + " " + QByteArray::number(FleetToolsPanels::failureLine)
                + " " + QByteArray::number(int(native)) + " " + QByteArray::number(int(fonts))
                + " " + QByteArray::number(rejectedPreview.width()) + " " + QByteArray::number(rejectedPreview.height());
            writeFile(home + "/panel-failure",receipt);
            qWarning() << "Panel test failed at stage" << result;
        }
        return result;
    }
    QCoreApplication app(argc, argv);
    QTemporaryDir dir(QDir::tempPath() + "/AgentMeter panels-XXXXXX");
    if (!dir.isValid() || !seed(dir.path())) return 1;
    // Swift Foundation and Qt may read the environment before main, so pass
    // the profile to a fresh process rather than changing HOME mid-run.
    auto env = QProcessEnvironment::systemEnvironment();
    for (const auto *key : {"HOME", "CFFIXED_USER_HOME", "XDG_CONFIG_HOME", "XDG_DATA_HOME", "AGENTMETER_TEST_HOME"})
        env.insert(key, dir.path());
    env.remove("CODEX_HOME");
    env.remove("CLAUDE_CONFIG_DIR");
    // Only CI previews use native windows. The same fixture can be taken to
    // an installed Windows desktop and run offscreen with its system fonts.
#ifdef Q_OS_WIN
    const bool nativePreview = env.value("GITHUB_ACTIONS") == "true" && !env.value("AGENTMETER_TEST_VIEW").isEmpty();
    if (!nativePreview) env.insert("QT_QPA_FONTDIR", QDir(env.value("SystemRoot")).filePath("Fonts"));
#else
    const bool nativePreview = false;
#endif
    env.insert("QT_QPA_PLATFORM", nativePreview ? "windows" : "offscreen");
    QProcess isolated;
    isolated.setProcessEnvironment(env);
    isolated.setProcessChannelMode(QProcess::ForwardedChannels);
    isolated.start(app.applicationFilePath(), {"--isolated"});
    if (!isolated.waitForStarted() || !isolated.waitForFinished(90000) || isolated.exitStatus() != QProcess::NormalExit) {
        std::fprintf(stderr,"Panel fixture child failed, process error %d, status %d\n",
                     int(isolated.error()),int(isolated.exitStatus()));
        return 1;
    }
    if (isolated.exitCode()!=0) {
        QFile failure(dir.path()+"/panel-failure");
        const auto data = failure.open(QIODevice::ReadOnly) ? failure.read(96).split(' ') : QList<QByteArray>{};
        std::fprintf(stderr,"Panel fixture exit %d, stage %d, managed line %d, Windows %d, fonts %d, rejected size %dx%d\n",
            isolated.exitCode(),data.value(0).toInt(),data.value(1).toInt(),data.value(2).toInt(),
            data.value(3).toInt(),data.value(4).toInt(),data.value(5).toInt());
        QFile layout(dir.path()+"/panel-layout-failure");
        if (layout.open(QIODevice::ReadOnly) && layout.size() > 0 && layout.size() <= 256) {
            const auto detail = layout.read(256);
            static const QRegularExpression safe("\\A[a-zA-Z0-9 ._=+,:/-]{1,256}\\z");
            if (safe.match(QString::fromLatin1(detail.trimmed())).hasMatch())
                std::fprintf(stderr,"Synthetic layout details: %s\n",detail.constData());
        }
    }
    return isolated.exitCode();
}
