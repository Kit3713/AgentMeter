// Offscreen acceptance checks against the same Swift bridge and theme as
// AgentMeterDesktop. The child sees only a freshly seeded disposable profile.
#include "../Desktop/dashboardtheme.h"
#include "../Desktop/engine.h"
#include "../Desktop/analyticspanel.h"
#include "../Desktop/discoverypanel.h"
#include "../Desktop/executionpanel.h"
#include "../Desktop/financepanel.h"
#include "../Desktop/fleetcontrol.h"
#include "../Desktop/incidentspanel.h"
#include "../Desktop/labpanel.h"

#include <chrono>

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
        requests += line({{"id", QString::number(i)}, {"created", now - age}, {"model", "Demo-8B"},
            {"done", true}, {"eval_count", 100}, {"prompt_eval_count", 512}, {"prompt_eval_cached_count", 110},
            {"eval_duration", i < 14 ? 2500000000LL : 1000000000LL}, {"prompt_eval_duration", 100000000},
            {"time_to_first_token_ms", 80 + ((i * 11) % 13) * 15}, {"agentmeter", meta}});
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

bool preview(QWidget &panel, const QString &name)
{
    const auto prefix = qEnvironmentVariable("AGENTMETER_TEST_VIEW");
    for (const int width : {640, 1050}) {
        panel.resize(width, 650);
        QCoreApplication::processEvents();
        if (panel.width() > width || panel.height() > 650) {
            qWarning() << name << "requires" << panel.size() << "at width" << width;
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
    FleetControlPanel panel;
    panel.show();
    return waitFor([&] { return panel.readyForTest(); }) && panel.selfTest() && preview(panel, "management");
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
    if (!rank || !heatmap || !group || !refresh || !back) return false;
    panel.show();
    const auto ready = [&] { return refresh->isEnabled() && rank->rowCount() > 0; };
    if (!waitFor(ready) || heatmap->rowCount() != 7 || heatmap->columnCount() != 24) return false;
    if (!preview(panel, "analytics")) return false;
    rank->cellActivated(0, 0);
    if (!waitFor([&] { return ready() && group->currentData() == "account" && back->isEnabled(); })) return false;
    back->click();
    return waitFor([&] { return ready() && group->currentData() == "provider"; });
}

bool laboratory()
{
    LabPanel panel;
    auto rows = panel.findChild<QTableWidget *>("labMeasurements");
    auto groups = panel.findChild<QComboBox *>("labGroup");
    auto metric = panel.findChild<QComboBox *>("labMetric");
    if (!rows || !groups || !metric) return false;
    panel.show();
    if (!waitFor([&] { return rows->isVisible() && rows->rowCount() > 0 && groups->count() > 0; }))
        return false;
    if (metric->count() > 1) metric->setCurrentIndex(1);
    return preview(panel, "laboratory");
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
    const auto before = count();
    if (before < 1) return false;
    AnalyticsPanel panel;
    auto *review = panel.findChild<QToolButton *>("analyticsRetention");
    if (!review) return false;
    panel.show();
    const auto ready = [review] { return review->isVisible() && review->isEnabled(); };
    if (!waitFor(ready)) return false;
    for (const bool apply : {false, true}) {
        review->click();
        const auto editor = [] { return qobject_cast<QInputDialog *>(QApplication::activeModalWidget()); };
        if (!waitFor(editor)) return false;
        editor()->setTextValue("2");
        editor()->accept();
        const auto prompt = [] { return qobject_cast<QMessageBox *>(QApplication::activeModalWidget()); };
        if (!waitFor(prompt)) return false;
        auto *dialog = prompt();
        auto *cancel = dialog->button(QMessageBox::Cancel);
        if (!cancel || dialog->defaultButton() != cancel) return false;
        if (count() != before || !Engine::query({"index", "status"}).value("backups").toArray().isEmpty()) return false;
        if (!apply) { cancel->click(); continue; }

        const auto preview = Engine::query({"index", "retention", "--days", "2"});
        const int expiring = preview.value("eventsToExpire").toInt();
        if (expiring <= 0 || expiring >= before) return false;
        QAbstractButton *confirm = nullptr;
        const auto actions = dialog->buttons();
        for (auto *button : actions)
            if (dialog->buttonRole(button) == QMessageBox::DestructiveRole) confirm = button;
        if (!confirm) return false;
        confirm->click();
        if (!waitFor([&] { return ready() && prompt() && prompt()->button(QMessageBox::Ok); })) return false;
        prompt()->button(QMessageBox::Ok)->click();
        const auto result = Engine::query({"index", "status"});
        if (result.value("backups").toArray().size() != 1 ||
            result.value("coverage").toObject().value("retentionDays").toInt() != 2 ||
            count() != before - expiring) return false;
    }
    return true;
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
    if (!retention()) return 11;
    return 0;
}
} // namespace

int main(int argc, char **argv)
{
    if (argc == 2 && QByteArray(argv[1]) == "--isolated") {
        const auto home = qEnvironmentVariable("AGENTMETER_TEST_HOME");
        if (home.isEmpty() || !QFileInfo::exists(home + "/.agentmeter-test")) return 1;
        QSettings::setDefaultFormat(QSettings::IniFormat);
        QSettings::setPath(QSettings::IniFormat, QSettings::UserScope, home);
        QCoreApplication::setAttribute(Qt::AA_DontUseNativeDialogs);
        QApplication app(argc, argv);
        app.setStyle(new DashboardStyle);
        app.setStyleSheet(dashboardTheme());
        const int result = run();
        if (result) qWarning() << "Panel test failed at stage" << result;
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
    // The Windows offscreen plugin lacks installed system fonts. CI also runs
    // the native plugin at each laptop scale, still in a disposable profile.
    const bool nativePreview = env.value("GITHUB_ACTIONS") == "true"
        && env.value("QT_QPA_PLATFORM") == "windows" && !env.value("AGENTMETER_TEST_VIEW").isEmpty();
    env.insert("QT_QPA_PLATFORM", nativePreview ? "windows" : "offscreen");
    QProcess isolated;
    isolated.setProcessEnvironment(env);
    isolated.setProcessChannelMode(QProcess::ForwardedChannels);
    isolated.start(app.applicationFilePath(), {"--isolated"});
    if (!isolated.waitForStarted() || !isolated.waitForFinished(90000) || isolated.exitStatus() != QProcess::NormalExit)
        return 1;
    return isolated.exitCode();
}
