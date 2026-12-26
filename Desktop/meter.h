#pragma once
#include <QtCore>
#include <AgentMeterCore.h>
#include <memory>

int runQuery(int argc, char **argv);

inline const QStringList &outcomes()
{
    static const QStringList names{"completed","limited","tool-stop","blocked","failed","other-stop"};
    return names;
}

inline const QStringList &detailNames()
{
    static const QStringList names = QStringList{"cache-5m","cache-1h","searches","fetches","turn-ms","ttft-ms","load-ms","eval-ms","prefill-ms","total-ms",
        "decode-tps","prefill-tps","reported-tps","audio-input","audio-output","accepted-prediction","rejected-prediction","tool-prompt","tool-calls"} + outcomes();
    return names;
}

struct Event {
    qint64 at = 0;
    QString provider, model, session;
    qint64 fresh = 0, cached = 0, output = 0, write = -1, thinking = -1;
    QMap<QString,qint64> details;
    AMCost cost{};
    qint64 total() const { return fresh + cached + output; }
};

struct Bucket {
    double inputUSD=0, cachedUSD=0, outputUSD=0, writeUSD=0;
    qint64 priced=0, assumed=0;
    double usd() const { return inputUSD+cachedUSD+outputUSD+writeUSD; }
    QString money() const {
        if (!priced) return QString("—");
        return (usd()>0 && usd()<.01 ? QString("<$0.01") : "$"+QString::number(usd(),'f',2))+(priced<records?"*":"");
    }
    qint64 fresh = 0, cached = 0, output = 0, records = 0, peak = 0;
    qint64 write = 0, thinking = 0, writesKnown = 0, thinkingKnown = 0, longInput = 0;
    qint64 last = 0;
    QMap<QString,qint64> sums, samples;
    // One implicitly shared profile on model groups only. Copies detach when updated.
    QList<AMModelProfile> shape;
    void detail(const QString &key, qint64 n);
    QJsonObject distributions() const;
    qint64 total() const { return fresh + cached + output; }
    void add(const Event &e, bool profile = false);
    void combine(const Bucket &b);
    qint64 metric(int index) const;
};
struct Metrics : Bucket {
    QMap<qint64, Bucket> minutes;
    void add(const Event &e, bool profile = false);
    QJsonObject observedOutput(qint64 from, qint64 until) const;
    qint64 peakMinute() const {
        qint64 peakTokens=0;
        for (const auto &m : minutes) peakTokens=qMax(peakTokens,m.total());
        return peakTokens;
    }
    QJsonObject json() const;
    Metrics slice(qint64 first, qint64 end) const;
};

struct Sample {
    QString name;
    quint64 born = 0;
    double seconds = -1;
    qint64 memory = -1, read = -1, written = -1;
    QString launchedBy;
    qint64 parentAI = 0;
    QString inherited;
    qint64 parent = 0;
};
using Processes = QHash<qint64, Sample>;
QJsonArray processTree(const QJsonArray &rows, const QString &rank = "cpuPct", qint64 root = 0);
// Direct ChatGPT -> Codex children are also present when the desktop is idle.
// Their CPU/RAM still counts. Actual sessions and shell launches count separately.
inline bool nestedRunner(const QString &origin,const QString &tool,int depth) {
    return depth>0 || (origin!=tool && !(origin=="ChatGPT" && tool=="Codex"));
}
struct HostCounters {
    qint64 read=-1, written=-1, physical=-1, available=-1;
    QString devices;
    double cpuBusy=-1, cpuTotal=-1;
};
HostCounters hostCounters();
void attachHost(QJsonObject &impact,const HostCounters &old,const HostCounters &now,double dt);
Processes attributeProcesses(const Processes &all,qint64 monitor,bool children);
Processes processes(Sample *self=nullptr,bool children=true);

QString byteLabel(const QJsonValue &value,bool rate=false);
QJsonObject rates(const Processes &before, const Processes &now, double seconds, int cores);

struct Snapshot {
    qint64 now = 0, periodStart = 0, periodEnd = 0;
    int files = 0, unreadable = 0;
    bool partial = false;
    QJsonObject impact, quotas;
    // In-process only. Never include profile paths in remote or IPC replies.
    QJsonObject engineContext, engineMeter, engineImpact;
    QJsonArray localUsage, calendarUsage;
    qint64 firstLocal=0;
    double sampleSeconds = 0;
    QStringList detected;
    QMap<QString,qint64> busy, agentPIDs;
    QMap<QString,QJsonArray> jobs;
    QMap<QString,QMap<QString,qint64>> subagents;
    QJsonObject estimates() const;
    QJsonArray diagnostics() const;
    QMap<QString,QString> sessionModels, sessionNames;
    QMap<QString,Metrics> helpers;
    QMap<QString,QSet<QString>> helperModels;
    QMap<QString,qint64> lastSeen, ended;
    QMap<QString, Metrics> providers, models, sessions;
    Metrics all;
    QJsonObject json(QString group = "providers", QString filter = {}, int minutes = 0) const;
    QJsonObject agentReview(const QString &key) const;
    QMap<QString,Metrics> agents(const QString &view = "recent") const;
    static bool matchesAgent(const QString &key, const QJsonObject &row, const QString &text);
    QJsonObject agentInfo(const QString &key) const;
};

class Reader {
    QDate day, since, until;
    QString localRoot;
    qint64 windowEnd = 0, sevenStart = 0, monday = 0, monthStart = 0;
    QMap<QString, qint64> offsets;
    QSet<QString> oversized;
    QSet<QByteArray> seen;
    struct Fragment {
        QString model, session;
        qint64 minute;
        bool reported;
        QSet<QByteArray> calls;
        QString helper;
    };
    QHash<QByteArray,Fragment> fragments;
    QMap<QString,QByteArray> checkpoints;
    QMap<QString,qint64> modified;
    struct Turn { QString id, model; qint64 minute; };
    QMap<QString,Turn> turns;
    QMap<QString,QString> activeTurns;
    Snapshot result;
    Processes previous;
    Sample previousSelf;
    HostCounters previousHost;
#ifdef Q_OS_MACOS
    std::unique_ptr<AMGPUState,decltype(&am_gpu_free)> gpu{am_gpu_create(),am_gpu_free};
#endif
    QElapsedTimer clock;
    bool add(QString id, Event e, const QString &split = {});
    void parse(const QByteArray &line, const QString &source, const QString &session, const QString &helper);
    void antigravity(const QString &path, int &rows);
public:
    explicit Reader(QDate from = {}, QDate through = {}) : since(from), until(through) {}
    void warmUp();
    Snapshot scan(const QString &home, const QString &local = {}, bool unlimited = false,bool resourcesOnly=false,bool localOnly=false);
};
