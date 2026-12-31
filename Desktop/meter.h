#pragma once
#include <QtCore>
#include <AgentMeterCore.h>
#include <AgentMeterEngine.h>
#include <algorithm>
#include <array>
#include <memory>

int runQuery(int argc, char **argv);

const QStringList &outcomes();
const QStringList &detailNames();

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
    qint64 cacheKnown() const { return sums.value("cache-known"); }
    int cacheEvidence() const { return am_engine_v1_cache_evidence(cached,sums.value("cache-known",-1),records); }
    bool hasCacheReads() const { return cacheEvidence()!=0; }
    QString cacheReadsLabel(const QString &formatted = {}) const {
        const auto evidence = cacheEvidence();
        if (!evidence) return QString("—");
        return (formatted.isEmpty() ? QLocale().toString(cached) : formatted) + (evidence==1 ? "*" : "");
    }
    QString cacheCoverage() const {
        if (cached>0 && !sums.contains("cache-known")) return QString("Recorded reads only. Coverage is unknown.");
        return QString("Cache reads reported in %1 of %2 records").arg(cacheKnown()).arg(records);
    }
    double cacheRate() const { return am_engine_v1_cache_rate(fresh,cached,sums.value("cache-known",-1),records); }
    QString cacheLabel() const {
        const auto hit = cacheRate();
        if (hit < 0) return QString("—");
        return QString::number(hit,'f',1) + (cacheEvidence()==1 ? "%*" : "%");
    }
    // One implicitly shared profile on model groups only. Copies detach when updated.
    QList<AMModelProfile> shape;
    QJsonObject distributions() const;
    qint64 total() const { return fresh + cached + output; }
    void combine(const Bucket &b);
    qint64 metric(int index) const;
private:
    // In-memory addition only. No change to the Swift bridge or JSON.
    std::array<double,4> priceCarry{};
};
struct Metrics : Bucket {
    QMap<qint64, Bucket> minutes;
    // Peaks and distributions cannot be subtracted from a series. Remember
    // the aggregate before a frequently replaced last minute instead.
    struct Prefix { qint64 until; Bucket totals; };
    std::shared_ptr<const Prefix> prefix;
    QMap<qint64,QSet<QString>> helperModelsByMinute;
    QJsonObject observedOutput(qint64 from, qint64 until) const;
    qint64 peakMinute() const {
        qint64 peakTokens=0;
        for (const auto &m : minutes) peakTokens=qMax(peakTokens,m.total());
        return peakTokens;
    }
    QJsonObject json() const;
    Metrics slice(qint64 first, qint64 end) const;
};

// The display holds the previous snapshot during collection. Dividing the
// largest grouping into independently shared maps limits copy-on-write work
// to pages touched by the new suffix. Only a sessions view needs sorted rows.
class SessionGroups {
    using Page = QMap<QString,Metrics>;
    std::array<Page,128> pages;
    size_t page(const QString &key) const { return qHash(key) % pages.size(); }
public:
    Metrics &operator[](const QString &key) { return pages[page(key)][key]; }
    Metrics value(const QString &key) const { return pages[page(key)].value(key); }
    bool contains(const QString &key) const { return pages[page(key)].contains(key); }
    void remove(const QString &key) { pages[page(key)].remove(key); }
    qsizetype size() const {
        qsizetype n = 0;
        for (const auto &part : pages) n += part.size();
        return n;
    }
    bool isEmpty() const { return size()==0; }
    template<class F> void each(F visit) const {
        for (const auto &part : pages)
            for (auto [key,value] : part.asKeyValueRange()) visit(key,value);
    }
    operator Page() const {
        Page result;
        each([&](const QString &key, const Metrics &value) { result.insert(key,value); });
        return result;
    }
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
    qint64 started = 0; // Unix seconds for wall-clock comparisons only.
    quint64 ownerBirth = 0; // Unrounded counter identity of an inherited owner.
#if defined(Q_OS_LINUX)
    QList<AMLinuxIOCounter> taskIO;
    bool taskSample = false, taskPartial = false;
#endif
    // Only populated on the monitor's own sample after a full user scan.
    bool processScopeComplete = false;
    qint64 visibleProcesses = 0;
#ifdef Q_OS_MACOS
    quint64 taskEnergyNJ = 0;
#endif
};
using Processes = QHash<qint64, Sample>;
inline bool pairedProcess(const Sample &before,const Sample &now,double seconds) {
    return am_process_pair(seconds,before.born,now.born,before.name==now.name,
        before.inherited.isEmpty() ? 0 : before.parentAI,now.inherited.isEmpty() ? 0 : now.parentAI,
        before.ownerBirth,now.ownerBirth,before.inherited==now.inherited);
}
// Legacy desktop IPC lacked the count used by its original gauge. Preserve
// that convention only for old snapshots. Current ones carry the divisor.
inline int sampledCores(const QJsonObject &impact) {
    const auto count=impact.value("cores").toInt();
    return count>0 && count<=65536 ? count : std::clamp(QThread::idealThreadCount(),1,65536);
}
QJsonArray processTree(const QJsonArray &rows, const QString &rank = "cpuPct", qint64 root = 0);
// Direct ChatGPT -> Codex children are also present when the desktop is idle.
// Their CPU/RAM still counts. Actual sessions and shell launches count separately.
inline bool nestedRunner(const QString &origin,const QString &tool,int depth) {
    return am_nested_runner(origin.toUtf8().constData(),tool.toUtf8().constData(),depth);
}
struct HostCounters {
    qint64 read=-1, written=-1, physical=-1, available=-1;
    QString devices;
    double cpuBusy=-1, cpuTotal=-1;
    int logicalCores=0;
#if defined(Q_OS_LINUX)
    AMLinuxHostTicks linuxCPU{};
    QList<AMLinuxIOCounter> disks;
    bool diskSample = false;
    AMLinuxServiceSet services{};
#elif defined(Q_OS_WIN)
    uint64_t readStamp = 0, writeStamp = 0;
#endif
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
    QJsonObject impact, quotas, localRates;
    QJsonObject timers; // Aggregate watchdog counts only, not the local labels.
    QJsonArray timerEvents; // Local delivery only. Never appears in Snapshot::json.
    // In-process only. Never include profile paths in remote or IPC replies.
    QJsonObject engineContext, engineMeter, engineImpact, estimated, activityCounters;
    QMap<QString,QJsonObject> activity;
    QString collectionError;
    QJsonObject coverage;
    // Only a bounded import with more work requests rapid follow-up.
    // Offline, malformed or open files use the user's normal sampling period.
    bool indexing() const {
        return collectionError.isEmpty() && coverage.value("budgetExhausted").toBool();
    }
    QString coverageMessage() const;
    int nextPollSeconds(bool hidden, int interval) const;
    QJsonValue preparedFindings = QJsonValue::Undefined;
    QJsonArray localUsage;
    QJsonObject localComparison, widgetComparison;
    qint64 firstLocal=0;
    double sampleSeconds = 0;
    QStringList detected;
    QMap<QString,qint64> busy, agentPIDs;
    QMap<QString,QJsonArray> jobs;
    QMap<QString,QMap<QString,qint64>> subagents;
    QJsonObject estimates() const;
    QJsonObject activityTotals() const { return activityCounters; }
    QJsonArray diagnostics() const;
    QMap<QString,QString> sessionModels, sessionNames;
    QMap<QString,Metrics> helpers;
    QMap<QString,QSet<QString>> helperModels;
    QMap<QString,qint64> lastSeen, ended;
    QMap<QString, Metrics> providers, models;
    SessionGroups sessions;
    Metrics all;
    QJsonObject json(QString group = "providers", QString filter = {}, int minutes = 0) const;
    QJsonObject agentReview(const QString &key) const;
    QString agentState(const QString &key) const;
    QMap<QString,Metrics> agents(const QString &view = "recent") const;
    static bool matchesAgent(const QString &key, const QJsonObject &row, const QString &text);
    static bool inScope(const QString &view, qint64 now, const QJsonObject &row);
    QJsonObject agentInfo(const QString &key) const;
};

// Reader-owned, never copied to the GUI. A group belongs to one minute,
// the latest minute represented in the current projection.
struct GroupEnds {
    using Index = QMap<qint64,QSet<QString>>;
    Index providers, models, sessions, helpers;
};

class Reader {
    QDate since, until;
    bool sampleHost = true;
    bool archiveOnly = false;
    std::unique_ptr<void,decltype(&am_engine_v1_close)> session{am_engine_v1_reader(),am_engine_v1_close};
    Snapshot result;
    GroupEnds groupEnds;
    Processes previous;
    Sample previousSelf;
    HostCounters previousHost;
#ifdef Q_OS_MACOS
    std::unique_ptr<AMGPUState,decltype(&am_gpu_free)> gpu{am_gpu_create(),am_gpu_free};
#endif
    QElapsedTimer clock;
    qint64 priorSampleWall = 0; // Unix seconds at the start of the previous sample.
    QJsonArray reportCommand;
    QString encodedReport;
public:
    explicit Reader(QDate from = {}, QDate through = {}) : since(from), until(through) {}
    static Snapshot history(const QString &home, const QString &local, QDate from, QDate through) {
        Reader reader(from,through);
        reader.sampleHost = false;
        reader.archiveOnly = true;
        return reader.scan(home,local);
    }
    // Synthetic provider fixtures have no relationship to processes on
    // this machine. Exclude those inputs before the engine does attribution.
    static Reader usageFixture(QDate from = {}, QDate through = {}) {
        Reader reader(from,through);
        reader.sampleHost = false;
        return reader;
    }
    void warmUp();
    QJsonObject prepareReport(const QStringList &arguments, int *status);
    const QString &reportText() const { return encodedReport; }
    void setQuotaObservations(const QJsonObject &windows) { result.quotas=windows; }
    Snapshot scan(const QString &home, const QString &local = {}, bool unlimited = false,bool resourcesOnly=false,
                  bool localOnly=false,bool collect=false,bool notifyTimers=false);
};
