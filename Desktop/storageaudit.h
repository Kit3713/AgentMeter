#pragma once

#include <QtWidgets>
#include <QtConcurrent/QtConcurrentRun>
#include <atomic>
#include <functional>
#include <memory>
#include <mutex>

// One explicit foreground sample. Each OS exposes different evidence.
// Widget tests inject simulated reads and cancellation callbacks.
class StorageAuditDialog final : public QDialog {
    Q_DISABLE_COPY_MOVE(StorageAuditDialog)
    Q_DECLARE_TR_FUNCTIONS(StorageAuditDialog)
public:
    enum class Mode { WindowsEvents, LinuxGroups, MacCounters };
    using Query = std::function<QJsonObject(const QStringList &)>;
    using Cancel = std::function<int()>;
    using Bytes = QString (*)(const QJsonValue &);

    StorageAuditDialog(QWidget *parent, Query read, Cancel stop, Bytes format, Mode sampleMode)
        : QDialog(parent), query(std::move(read)), cancel(std::move(stop)), bytes(format), mode(sampleMode) {
        setWindowTitle(tr("Check disk writes"));
        setObjectName("storageAuditDialog");
        auto *layout = new QVBoxLayout(this);
        layout->setContentsMargins(18,18,18,18);
        layout->setSpacing(10);
        const auto text = [this,layout](const QString &value) {
            auto *label = new QLabel(value,this);
            label->setTextFormat(Qt::PlainText);
            label->setWordWrap(true);
            layout->addWidget(label);
            return label;
        };
        if (mode == Mode::WindowsEvents) {
            text(tr("Windows reports completed disk requests. AgentMeter can link a write only when "
                    "its issuing thread belongs to one of your AI processes throughout the check. "
                    "Delayed system writes can remain unattributed."));
            text(tr("No trace file, file names or command lines are saved. "
                    "These events cannot measure SSD wear by application."));
        } else if (mode == Mode::LinuxGroups) {
            text(tr("Compare host disk writes with Linux block writes charged to control groups "
                    "that contained only AI processes when sampled. This reads cgroup v2 counters."));
            text(tr("Shared files, delayed writes and temporary members can affect the result. "
                    "Group charges cannot establish app ownership or SSD wear."));
        } else {
            text(tr("Compare AI process writes, system disk activity and any available NVMe host counter "
                    "over the same interval."));
            text(tr("Cached writes can reach disk later. A controller covers all workloads. "
                    "These readings cannot measure SSD wear by application."));
        }
        auto *controls = new QHBoxLayout;
        consent = new QCheckBox(tr("Allow this machine-wide sample"),this);
        consent->setObjectName("storageAuditConsent");
        controls->addWidget(consent);
        controls->addStretch();
        seconds = new QSpinBox(this);
        seconds->setAccessibleName(tr("Sample duration in seconds"));
        seconds->setObjectName("storageAuditSeconds");
        seconds->setRange(1,30);
        seconds->setSuffix(tr(" s"));
        seconds->setValue(10);
        controls->addWidget(seconds);
        layout->addLayout(controls);
        if (mode != Mode::LinuxGroups) {
            names = new QCheckBox(tr("Show local process names in this result"),this);
            names->setObjectName("storageAuditNames");
            layout->addWidget(names);
        }
        progress = new QProgressBar(this);
        progress->setTextVisible(false);
        progress->setFixedHeight(6);
        progress->setAccessibleName(tr("Elapsed time"));
        progress->hide();
        layout->addWidget(progress);
        state = text(tr("One-time check using your current permissions."));
        state->setObjectName("storageAuditState");
        result = new QPlainTextEdit(this);
        result->setReadOnly(true);
        result->setTabChangesFocus(true);
        result->setAccessibleName(tr("Disk event measurements"));
        result->setMaximumHeight(210);
        result->setObjectName("storageAuditResult");
        layout->addWidget(result);
        result->hide();
        auto *buttons = new QDialogButtonBox(QDialogButtonBox::Close,this);
        start = buttons->addButton(tr("Start check"),QDialogButtonBox::ActionRole);
        start->setObjectName("storageAuditStart");
        start->setAutoDefault(false);
        start->setEnabled(false);
        stopButton = buttons->addButton(tr("Cancel check"),QDialogButtonBox::ActionRole);
        stopButton->setObjectName("storageAuditCancel");
        stopButton->hide();
        layout->addWidget(buttons);
        connect(consent,&QCheckBox::toggled,this,[this](bool checked){ start->setEnabled(checked && !active); });
        connect(start,&QPushButton::clicked,this,[this]{ begin(); });
        connect(stopButton,&QPushButton::clicked,this,[this]{
            state->setText(tr("Stopping the check…"));
            stopButton->setEnabled(false);
            stopActive();
        });
        connect(buttons,&QDialogButtonBox::rejected,this,&QDialog::reject);
        connect(qApp,&QCoreApplication::aboutToQuit,this,[this]{ stopActive(); });
        connect(&tick,&QTimer::timeout,this,[this]{
            progress->setValue(qMin(progress->maximum(),int(elapsed.elapsed())));
        });
        resize(490,295);
    }
    ~StorageAuditDialog() override { stopActive(); }
    void done(int code) override { stopActive(); QDialog::done(code); }

private:
    // Keep one worker available for cancellation even on hosts that restrict
    // Qt's global pool to a single thread. No task captures the dialog.
    static QThreadPool *workers() {
        static QThreadPool pool;
        pool.setMaxThreadCount(2);
        return &pool;
    }
    inline static std::atomic<bool> occupied{false};
    struct Request {
        explicit Request(Cancel stop) : stop(std::move(stop)) {}
        Cancel stop;
        std::mutex gate;
        bool cancelled = false, dispatching = false;

        QJsonObject run(const Query &read, int duration, bool labels) {
            {
                std::lock_guard<std::mutex> lock(gate);
                if (cancelled) {
                    occupied = false;
                    return {{"state","cancelled"}};
                }
                dispatching = true;
            }
            QStringList args{"storage","audit","--seconds",QString::number(duration),"--start","--json"};
            if (labels) args << "--labels";
            auto response = read(args);
            std::lock_guard<std::mutex> lock(gate);
            dispatching = false;
            occupied = false;
            if (cancelled && response.value("state") != "error" && !response.contains("error"))
                return {{"state","cancelled"}};
            return response;
        }
        bool requestStop() {
            std::lock_guard<std::mutex> lock(gate);
            if (cancelled) return false;
            cancelled = true;
            return dispatching;
        }
        bool stopped() {
            std::lock_guard<std::mutex> lock(gate);
            return !dispatching || stop() != 0;
        }
    };
    Query query;
    Cancel cancel;
    Bytes bytes;
    Mode mode;
    std::shared_ptr<Request> active;
    QCheckBox *consent = nullptr;
    QCheckBox *names = nullptr;
    QSpinBox *seconds = nullptr;
    QProgressBar *progress = nullptr;
    QLabel *state = nullptr;
    QPlainTextEdit *result = nullptr;
    QPushButton *start = nullptr, *stopButton = nullptr;
    QTimer tick;
    QElapsedTimer elapsed;

    void stopActive() {
        if (!active || !active->requestStop()) return;
        // The native request may have entered the bridge but not registered
        // its cancellation callback yet. Never retry after this read returns.
        workers()->start([request=active]{
            while (!request->stopped()) QThread::msleep(20);
        });
    }
    void begin() {
        if (active || !consent->isChecked()) return;
        if (occupied.exchange(true)) { state->setText(tr("Another disk check is active.")); return; }
        active = std::make_shared<Request>(cancel);
        const bool labels = names && names->isChecked();
        if (names) { names->setChecked(false); names->setEnabled(false); }
        consent->setChecked(false);
        consent->setEnabled(false);
        seconds->setEnabled(false);
        start->hide();
        stopButton->setEnabled(true);
        stopButton->show();
        result->hide();
        const auto duration = seconds->value();
        state->setText(tr("Reading disk activity for %1 s…").arg(duration));
        progress->setRange(0,duration*1000);
        progress->setValue(0);
        progress->show();
        elapsed.start();
        tick.start(200);
        auto *watcher = new QFutureWatcher<QJsonObject>(this);
        connect(watcher,&QFutureWatcherBase::finished,this,[this,watcher]{
            const auto response = watcher->result();
            watcher->deleteLater();
            active.reset();
            tick.stop();
            progress->hide();
            consent->setEnabled(true);
            if (names) names->setEnabled(true);
            seconds->setEnabled(true);
            stopButton->hide();
            start->show();
            present(response);
        });
        watcher->setFuture(QtConcurrent::run(workers(),[read=query,request=active,duration,labels]{
            return request->run(read,duration,labels);
        }));
    }
    void present(const QJsonObject &response) {
        const auto code = response.value("state").toString();
        const bool complete = code == "reported";
        const bool partial = code == "partial";
        if (complete || partial) {
            state->setText(complete ? tr("Disk check complete") : tr("Partial sample · see limitations below"));
        } else if (code == "denied") state->setText(tr("Access denied. No elevation was requested."));
        else if (code == "busy") state->setText(tr("Another disk check is active."));
        else if (code == "cancelled") state->setText(tr("Disk check cancelled."));
        else if (code == "no-targets") state->setText(tr("No eligible AI processes were active."));
        else if (code == "unavailable") state->setText(tr("Disk counters are unavailable."));
        else state->setText(tr("Could not complete the disk check."));

        QStringList lines;
        if (complete || partial) {
            if (response.value("elapsedMs").isDouble())
                lines << tr("Elapsed · %1 s").arg(QLocale().toString(response.value("elapsedMs").toDouble()/1000,'f',1));
            const auto count = [](const QJsonValue &value) {
                return value.isDouble() ? QLocale().toString(value.toInteger()) : QStringLiteral("—");
            };
            const auto observed = bytes(response.value("observedWriteBytes"));
            if (mode == Mode::LinuxGroups) {
                lines << tr("Host disk writes · %1").arg(observed)
                      << tr("Block writes charged to AI groups · %1").arg(bytes(response.value("groupWriteBytes")))
                      << tr("Groups measured · %1     Excluded · %2")
                            .arg(count(response.value("groupsMeasured")),count(response.value("groupsExcluded")));
            } else {
                if (mode == Mode::MacCounters) {
                    lines << tr("Host writes · disk0 · %1").arg(observed)
                          << tr("NVMe host writes · controller · %1").arg(bytes(response.value("controllerWriteBytes")))
                          << tr("AI process writes · %1").arg(bytes(response.value("aiWriteBytes")));
                    if (response.value("sampledProcesses").isDouble())
                        lines << tr("Processes sampled · %1     Unpaired · %2")
                               .arg(count(response.value("sampledProcesses")),count(response.value("unpairedProcesses")));
                } else {
                    lines << tr("Observed disk writes · %1").arg(observed)
                          << tr("Host counter change · %1").arg(bytes(response.value("hostBracketBytes")))
                          << tr("AI-linked writes · %1").arg(bytes(response.value("aiWriteBytes")));
                }
                lines << tr("Direct · %1     Child · %2").arg(bytes(response.value("directWriteBytes")),
                                                                bytes(response.value("childWriteBytes")));
                if (mode == Mode::WindowsEvents) {
                    lines << tr("Unattributed · %1").arg(bytes(response.value("unassignedWriteBytes")))
                          << tr("Completed requests · %1     Unmatched · %2")
                                .arg(count(response.value("completedWrites")),count(response.value("unmatchedWrites")))
                          << tr("Events lost · %1     Buffers lost · %2     Invalid · %3")
                                .arg(count(response.value("eventsLost")),count(response.value("buffersLost")),
                                     count(response.value("invalidEvents")));
                }
            }
            if (mode != Mode::LinuxGroups) {
                const auto writers = response.value("writers").toArray();
                if (!writers.isEmpty()) lines << QString() << tr("Process chains");
                for (int i=0; i<writers.size() && i<12; ++i) {
                    const auto row = writers[i].toObject();
                    QStringList chain;
                    for (const auto &link : row.value("chain").toArray()) chain << link.toString();
                    auto label = chain.isEmpty() ? row.value("name").toString(tr("Unknown")) : chain.join(" → ");
                    const auto source = row.value("provider").toString();
                    if (!source.isEmpty() && source != label) label = source + " · " + label;
                    const auto samples = mode == Mode::MacCounters ? tr("%1 samples").arg(count(row.value("samples"))) :
                        tr("%1 requests").arg(count(row.value("completedWrites")));
                    lines << tr("%1 · %2 · %3").arg(label,bytes(row.value("writeBytes")),samples);
                }
                if (response.value("writersTruncated").toBool())
                    lines << tr("Other verified writers · %1").arg(bytes(response.value("otherWriterBytes")));
            }
            lines << QString();
        }
        for (const auto &note : response.value("notes").toArray()) lines << note.toString();
        result->setPlainText(lines.join('\n'));
        result->setVisible(!lines.isEmpty());
        resize(qMax(490,width()),lines.isEmpty() ? 315 : 540);
    }
};
