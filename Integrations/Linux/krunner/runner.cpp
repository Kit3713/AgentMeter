// Session D-Bus runner. Never forward the KRunner query verbatim.
#include <QCoreApplication>
#include <QDateTime>
#include <QDBusArgument>
#include <QDBusConnection>
#include <QDBusContext>
#include <QDBusMessage>
#include <QDBusMetaType>
#include <QJsonDocument>
#include <QJsonObject>
#include <QProcess>
#include <QRegularExpression>
#include <QStandardPaths>
#include <QTimer>
#include <QUuid>
#include <optional>

#include "../native/Reading.h"

using namespace Glance;
constexpr auto service = "io.github.kit3713.AgentMeter.Runner";

// org.kde.krunner1 wire signatures a(sssida{sv}) and a(sss).
struct Result {
    QString id, text, icon;
    int category = 70;
    double relevance = 1.0;
    QVariantMap properties;
};
struct Action {
    QString id, text, icon;
};
using Results = QList<Result>;
using ActionsList = QList<Action>;
Q_DECLARE_METATYPE(Result)
Q_DECLARE_METATYPE(Action)

QDBusArgument &operator<<(QDBusArgument &a, const Result &m) {
    a.beginStructure();
    a << m.id << m.text << m.icon << m.category << m.relevance << m.properties;
    a.endStructure();
    return a;
}
const QDBusArgument &operator>>(const QDBusArgument &a, Result &m) {
    a.beginStructure();
    a >> m.id >> m.text >> m.icon >> m.category >> m.relevance >> m.properties;
    a.endStructure();
    return a;
}
QDBusArgument &operator<<(QDBusArgument &a, const Action &m) {
    a.beginStructure();
    a << m.id << m.text << m.icon;
    a.endStructure();
    return a;
}
const QDBusArgument &operator>>(const QDBusArgument &a, Action &m) {
    a.beginStructure();
    a >> m.id >> m.text >> m.icon;
    a.endStructure();
    return a;
}

class Runner final : public QObject, protected QDBusContext {
    Q_OBJECT
    Q_CLASSINFO("D-Bus Interface", "org.kde.krunner1")
public:
    Runner() {
        idle.setSingleShot(true);
        idle.setInterval(30000);
        connect(&idle, &QTimer::timeout, QCoreApplication::instance(), &QCoreApplication::quit);
        idle.start();
        debounce.setSingleShot(true);
        debounce.setInterval(180);
        connect(&debounce, &QTimer::timeout, this, &Runner::query);
    }

public slots:
    ActionsList Actions() const { return {}; }
    void SetActivationToken(const QString &) {}
    void Teardown() { reset(); }
    Results Match(const QString &line) {
        reset();
        auto request = Request::parse(line);
        if (!request || !calledFromDBus()) return {};
        // At most one pending request. Return an empty list for a superseded
        // keystroke rather than polling once for every character.
        setDelayedReply(true);
        replyTo = message();
        current = request;
        debounce.start();
        return {};
    }
    void Run(const QString &id, const QString &action) {
        if (!calledFromDBus() || !action.isEmpty() || !current || id.isEmpty() || id != activation ||
            message().service() != replyTo.service() || QDateTime::currentSecsSinceEpoch() >= expires) return;
        // Only explicit result activation opens a local, read-only terminal.
        // The new command rechecks all permissions and freshness.
        if (!terminal.isEmpty() && !cli.isEmpty())
            QProcess::startDetached(terminal, QStringList{"--hold", "-e", cli} + current->arguments());
        reset();
    }

private:
    QTimer idle, debounce;
    std::optional<Request> current;
    QString activation, cli, terminal;
    QDBusMessage replyTo;
    qint64 expires = 0;

    void respond(const Results &results) {
        QDBusConnection::sessionBus().send(replyTo.createReply(QVariant::fromValue(results)));
    }
    void reset() {
        idle.start();
        if (debounce.isActive()) {
            debounce.stop();
            respond({});
        }
        current.reset();
        activation.clear();
        expires = 0;
    }
    void query() {
        cli = QStandardPaths::findExecutable("agentmeter");
        terminal = QStandardPaths::findExecutable("konsole");
        QByteArray bytes;
        if (!cli.isEmpty()) {
            // This is a separate D-Bus service, never the shell process.
            QProcess p;
            p.setStandardErrorFile(QProcess::nullDevice());
            p.setStandardInputFile(QProcess::nullDevice());
            p.start(cli, current->arguments() + QStringList{"--json"});
            if (p.waitForFinished(1800) && p.exitStatus() == QProcess::NormalExit && !p.exitCode())
                bytes = p.read(16386);
            else if (p.state() != QProcess::NotRunning) {
                p.terminate();
                if (!p.waitForFinished(200)) {
                    p.kill();
                    p.waitForFinished(200);
                }
            }
        }
        const auto result = render(*current, bytes, QDateTime::currentSecsSinceEpoch());
        expires = result.expires;
        activation = QUuid::createUuid().toString(QUuid::WithoutBraces);
        auto description = result.info;
        if (expires && !terminal.isEmpty())
            description += " · " + tr("Enter to recheck in Konsole");
        respond({Result{activation, result.main, "utilities-system-monitor", 70, 1.0,
                        {{"subtext", description}, {"category", "AgentMeter"}}}});
    }
};

static bool test() {
    const auto r = Request::parse("agentmeter build builder");
    if (!r || r->arguments() != QStringList{"glance", "--preset", "build", "--machine", "builder"}) return false;
    for (auto invalid : {"other", "agentmeter build -x", "agentmeter quota a;b",
                         "agentmeter build ../path", "agentmeter build abc\n", "agentmeter tok"})
        if (Request::parse(invalid)) return false;
    const auto entry = Request::parse("agentmeter fleet");
    if (!entry || entry->target != "@fleet") return false;
    const QByteArray fixture = R"({"schema":1,"scope":"machine","host":"builder","source":"cached","state":"partial","preset":"build","ageSeconds":5,"validUntil":200,"compact":"18 MB/s AI writes"})";
    if (render(*r, fixture, 199).expires != 200 || render(*r, fixture, 200).expires != 0) return false;
    auto legacy = QByteArray(fixture).replace("\"validUntil\":200,", "");
    if (render(*r, legacy, 180).expires != 215 ||
        render(*r, legacy.replace("\"ageSeconds\":5", "\"ageSeconds\":158"), 180).expires) return false;
    for (auto token : {"denied", "stale", "unknown"})
        if (render(*r, QByteArray(fixture).replace("partial", token), 188).main.contains("18")) return false;
    if (render(*r, QByteArray(fixture).replace("builder", "another"), 180).expires ||
        render(*r, QByteArray(fixture).replace("18 MB/s AI writes", "/private/data"), 180).expires) return false;
    return true;
}

static bool protocol() {
    return QByteArray(QDBusMetaType::typeToSignature(QMetaType::fromType<Results>())) == "a(sssida{sv})" &&
           QByteArray(QDBusMetaType::typeToSignature(QMetaType::fromType<ActionsList>())) == "a(sss)";
}

int main(int argc, char **argv) {
    QCoreApplication app(argc, argv);
    qRegisterMetaType<Results>("Results");
    qRegisterMetaType<ActionsList>("ActionsList");
    qDBusRegisterMetaType<Result>();
    qDBusRegisterMetaType<Action>();
    qDBusRegisterMetaType<Results>();
    qDBusRegisterMetaType<ActionsList>();
    if (app.arguments() == QStringList{app.arguments().first(), "--self-test"}) return test() ? 0 : 1;
    if (app.arguments() == QStringList{app.arguments().first(), "--check-protocol"}) return protocol() ? 0 : 1;
    if (app.arguments().size() != 1) return 2;
    if (!protocol()) return 1;
    auto bus = QDBusConnection::sessionBus();
    Runner runner;
    if (!bus.registerObject("/runner", &runner, QDBusConnection::ExportAllSlots)
        || !bus.registerService(service)) return 1;
    return app.exec();
}

#include "runner.moc"
