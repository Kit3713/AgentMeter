#pragma once

#include "../Desktop/financepanel.h"
#include "../Desktop/priceeditor.h"

namespace {
template<class Predicate> bool waitFor(Predicate ready);

namespace FinanceWidgets {
// Occupy the only worker until the test has exercised a particular UI state.
// No timing assumptions about SQLite, the Swift bridge or the host filesystem.
class Pause {
    Q_DISABLE_COPY_MOVE(Pause)
    QThreadPool *pool = QThreadPool::globalInstance();
    const int original = pool->maxThreadCount();
    QSemaphore entered, resume;
    QFuture<void> blocker;
public:
    Pause() = default;
    bool start() {
        pool->setMaxThreadCount(1);
        blocker = QtConcurrent::run([this] { entered.release(); resume.acquire(); });
        return entered.tryAcquire(1, 5000);
    }
    ~Pause() {
        resume.release();
        blocker.waitForFinished();
        pool->setMaxThreadCount(original);
    }
};

bool prices()
{
    QWidget owner;
    {
        Pause pause;
        if (!pause.start()) return false;
        auto *reading = new PriceEditorDialog(&owner);
        reading->open();
        if (!reading->close()) return false;
    }
    const auto rates = [] {
        return Engine::query({"prices", "editor"}, {{"action", "read"}})
            .value("rates").toObject().value("claude-opus-5-6").toArray();
    };
    const auto initial = rates();
    if (initial.size() != 8 || initial.at(0).toDouble() != 4) return false;
    for (const bool reset : {false, true}) {
        QPointer<PriceEditorDialog> dialog(new PriceEditorDialog(&owner));
        dialog->open();
        auto *buttons = dialog->findChild<QDialogButtonBox *>();
        auto *model = dialog->findChild<QComboBox *>();
        if (!buttons || !model || !waitFor([&] { return model->isEnabled(); })) return false;
        QLineEdit *input = nullptr;
        for (auto *field : dialog->findChildren<QLineEdit *>())
            if (field->accessibleName() == "Input") input = field;
        if (!input) return false;
        model->setEditText("new-model");
        if (input->text() != "0") return false;
        model->setEditText("  CLAUDE-opus-5-6 ");
        if (input->text().toDouble() != (reset ? 12.75 : 4)) return false;
        if (!reset) {
            input->setText("-1");
            buttons->button(QDialogButtonBox::Save)->click();
            if (!waitFor([&] { return dialog && model->isEnabled(); }) ||
                !buttons->button(QDialogButtonBox::Cancel)->isEnabled() || rates() != initial) return false;
            input->setText("12.75");
        }
        model->setEditText("Claude-Opus-5-6   ");
        if (input->text() != "12.75") return false;
        {
            Pause pause;
            if (!pause.start()) return false;
            buttons->button(reset ? QDialogButtonBox::RestoreDefaults : QDialogButtonBox::Save)->click();
            if (buttons->button(QDialogButtonBox::Cancel)->isEnabled() || dialog->close()) return false;
            QKeyEvent escape(QEvent::KeyPress, Qt::Key_Escape, Qt::NoModifier);
            QApplication::sendEvent(dialog, &escape);
            if (!dialog || !dialog->isVisible()) return false;
        }
        if (!waitFor([&] { return !dialog || !dialog->isVisible(); })) return false;
        auto expected = initial;
        if (!reset) expected[0] = 12.75;
        if (rates() != expected) return false;
    }
    return true;
}

bool submit(QPushButton *settings, const QString &amount, Pause &pause)
{
    if (!settings->menu() || settings->menu()->actions().isEmpty()) return false;
    bool filled = false, confirmed = false, failed = false;
    QTimer drive;
    QObject::connect(&drive, &QTimer::timeout, &drive, [&] {
        auto *dialog = qobject_cast<QDialog *>(QApplication::activeModalWidget());
        if (!dialog) return;
        if (auto *prompt = qobject_cast<QMessageBox *>(dialog)) {
            drive.stop();
            if (filled && prompt->button(QMessageBox::Apply) && pause.start()) {
                confirmed = true;
                prompt->button(QMessageBox::Apply)->click();
                return;
            }
        } else if (!filled) {
            auto *budget = dialog->findChild<QLineEdit *>("financeBudget");
            auto *buttons = dialog->findChild<QDialogButtonBox *>();
            if (budget && buttons && buttons->button(QDialogButtonBox::Ok)) {
                filled = true;
                budget->setText(amount);
                buttons->button(QDialogButtonBox::Ok)->click();
                return;
            }
        }
        failed = true;
        dialog->reject();
    });
    drive.start(5);
    settings->menu()->actions().first()->trigger();
    return waitFor([&] { return failed || confirmed; }) && confirmed;
}

bool energy()
{
    const auto current=Engine::query({"finance","settings"});
    for (const auto *name : {"monthlyKWhBudget","electricityBudget","localBudget","usdPerKWh","idleWatts","loadWatts"})
        if (!current.contains(name)) return false;
    const QJsonObject sample{{"monthlyKWhBudget",120.5},{"usdPerKWh",0.15},{"idleWatts",22},{"loadWatts",110},
        {"electricityBudget",QJsonObject{{"limitCents",2500},{"warnPct",77}}},
        {"localBudget",QJsonObject{{"limitCents",4200},{"warnPct",80}}}};
    EnergyBudgetEditor editor(nullptr,sample);
    editor.show();
    auto *buttons=editor.findChild<QDialogButtonBox *>();
    auto *kwh=editor.findChild<QLineEdit *>("energy-monthlyKWhBudget");
    auto *power=editor.findChild<QLineEdit *>("energy-electricityBudget");
    auto *local=editor.findChild<QLineEdit *>("energy-localBudget");
    auto *rate=editor.findChild<QLineEdit *>("energy-usdPerKWh");
    auto *idle=editor.findChild<QLineEdit *>("energy-idleWatts");
    auto *load=editor.findChild<QLineEdit *>("energy-loadWatts");
    if (!buttons || !kwh || !power || !local || !rate || !idle || !load || idle->text()!="22" ||
        load->text()!="110" || power->text()!="25" || local->text()!="42" ||
        !power->toolTip().contains("77") || buttons->button(QDialogButtonBox::Ok)->isEnabled()) return false;
    const auto prefix=qEnvironmentVariable("AGENTMETER_TEST_VIEW");
    if (!prefix.isEmpty() && !editor.grab().save(prefix+"-energy-limits.png")) return false;
    idle->setText("110");
    if (buttons->button(QDialogButtonBox::Ok)->isEnabled()) return false;
    idle->clear();
    if (buttons->button(QDialogButtonBox::Ok)->isEnabled()) return false;
    load->clear();
    if (!buttons->button(QDialogButtonBox::Ok)->isEnabled() ||
        editor.changes()!=QStringList{"set","--idle-watts","off","--load-watts","off"}) return false;
    idle->setText("24");
    load->setText("110");
    if (editor.changes()!=QStringList{"set","--idle-watts","24","--load-watts","110"}) return false;
    {
        const auto preview=Engine::query(QStringList{"finance"}+editor.changes());
        if (!preview.value("changed").toBool() || preview.value("applied").toBool()) return false;
    }
    idle->setText("22");
    kwh->setText(QString("100.625").replace(".",QLocale().decimalPoint()));
    if (editor.changes()!=QStringList{"set","--kwh-budget","100.625"}) return false;
    power->clear();
    local->setText("0");
    if (buttons->button(QDialogButtonBox::Ok)->isEnabled()) return false;
    local->setText("50");
    rate->setText("0");
    const auto args=editor.changes();
    if (!buttons->button(QDialogButtonBox::Ok)->isEnabled() ||
        args!=QStringList{"set","--kwh-budget","100.625","--electricity-budget","off","--local-budget","50","--kwh-usd","0"})
        return false;
    const auto preview=Engine::query(QStringList{"finance"}+args);
    return preview.value("changed").toBool() && !preview.value("applied").toBool() &&
        !preview.value("revision").toString().isEmpty() && Engine::query({"finance","settings"})==current;
}

bool panel()
{
    FinancePanel view;
    auto *reload = view.findChild<QPushButton *>("financeRefresh");
    auto *settings = view.findChild<QPushButton *>("financeSettings");
    auto *group = view.findChild<QComboBox *>("financeGroup");
    auto *result = view.findChild<QLabel *>("financeWriteResult");
    auto *rows = view.findChild<QTableWidget *>("financeRows");
    auto *tabs = view.findChild<QTabBar *>("financeSections");
    if (!reload || !settings || !group || !result || !rows || !tabs) return false;
    const auto ready = [&] { return reload->isEnabled() && settings->isEnabled() && tabs->count() == 4; };
    const auto inFlight = [&] {
        int count = 0;
        for (auto *job : view.findChildren<QFutureWatcherBase *>())
            if (!job->isFinished()) ++count;
        return count;
    };
    view.show();
    if (!waitFor(ready)) return false;
    {
        Pause pause;
        if (!pause.start()) return false;
        reload->click();
        for (const auto &by : {"task", "session", "model"}) {
            group->setCurrentIndex(group->findData(by));
            view.hide();
            view.show();
            if (inFlight() != 1 || reload->isEnabled() || settings->isEnabled()) return false;
        }
    }
    if (!waitFor(ready) || rows->findItems("claude-opus-5-6", Qt::MatchExactly).isEmpty()) return false;
    tabs->setCurrentIndex(1);
    auto *energy=view.findChild<QPushButton *>("financeEnergyBudgets");
    if (!energy || !energy->isVisible() || !energy->isEnabled()) return false;
    tabs->setCurrentIndex(3);
    if (!energy->isVisible()) return false;
    tabs->setCurrentIndex(1);
    for (const bool stale : {false, true}) {
        {
            Pause pause;
            if (!submit(settings, stale ? "52" : "41", pause)) return false;
            view.hide();
            if (stale) {
                // A second writer changes the configuration after confirmation.
                const auto saved = Engine::query({"finance", "set", "--api-budget", "73", "--apply"});
                if (!saved.value("applied").toBool()) return false;
                view.show();
            }
            if (inFlight() != 1 || ready()) return false;
        }
        if (!stale) {
            if (!waitFor([&] { return !result->text().isEmpty(); }) || inFlight() != 0) return false;
            view.show();
        }
        if (!waitFor(ready) || !result->isVisible() ||
            !result->text().contains(stale ? "Preview the change again" : "Settings saved") ||
            rows->rowCount() != 1 || !rows->item(0, 1) ||
            !rows->item(0, 1)->text().contains(stale ? "73" : "41")) return false;
    }
    return true;
}

bool run()
{
    if (!Engine::query({"index", "status"}).value("testProfile").toBool()) return false;
    if (!prices()) { qWarning() << "Price editor check failed"; return false; }
    if (!energy()) { qWarning() << "Energy budget preview failed"; return false; }
    if (!panel()) { qWarning() << "Finance lifecycle check failed"; return false; }
    return true;
}
} // namespace FinanceWidgets
} // namespace
