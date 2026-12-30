#pragma once
#include "engine.h"
#include "limits.h"
#include "meter.h"

// Platform sampler and file adapters only. Report contents, validation,
// aggregation, diagnostics and freshness use the same Swift engine as macOS.
namespace Fleet {
// Older reporters supplied a subtotal without its sample count. They can
// establish positive reads, but cannot distinguish missing readings from zero.
inline QString cacheReadsLabel(const QJsonObject &row, const QString &formatted = {}) {
    const auto cached = row.contains("values") ? row.value("values").toObject().value("cached") : row.value("cached");
    if (!cached.isDouble() || cached.toInteger(-1)<0) return QString("—");
    const auto records = row.value("records").toInteger(row.value("values").toObject().value("records").toInteger(-1));
    const auto evidence = am_engine_v1_cache_evidence(cached.toInteger(),row.value("cacheKnown").toInteger(-1),records);
    if (!evidence) return QString("—");
    const auto text = formatted.isEmpty() ? QLocale().toString(cached.toInteger()) : formatted;
    return evidence==2 ? text : text+"*";
}

inline bool valid(const QString &name) {
    static const QRegularExpression pattern("\\A[A-Za-z0-9][A-Za-z0-9_-]{0,31}\\z");
    return pattern.match(name).hasMatch();
}
inline QJsonObject report(const Snapshot &s, const QString &name, double elapsed,
                          bool shareModels=false, bool snapshot=false, bool desktop=false) {
#if defined(Q_OS_WIN)
    const QString platform="Windows";
#elif defined(Q_OS_MACOS)
    const QString platform="macOS";
#else
    const QString platform="Linux";
#endif
    QJsonObject payload{{"fleetAction","report"},{"name",name},{"platform",platform},
                         {"timestamp",s.now},{"sampleSeconds",elapsed},
                         {"cores",qMax(1,QThread::idealThreadCount())},
                         {"partial",s.partial || s.unreadable>0},
                         {"models",shareModels},{"snapshot",snapshot},{"desktop",desktop}};
    if (!s.engineMeter.isEmpty()) payload["meter"]=s.engineMeter;
    if (!s.engineImpact.isEmpty()) payload["impact"]=s.engineImpact;
    if (!s.localUsage.isEmpty()) payload["localUsage"]=s.localUsage;
    const auto value=Engine::query({"manage"},payload,s.engineContext);
    return value.contains("error") ? QJsonObject{} : value;
}
inline void includeHistory(QJsonObject &report, QJsonArray &history, int limit=16384,
                           QJsonArray *systemHistory=nullptr,QJsonArray *powerHistory=nullptr) {
    report.remove("history");
    report.remove("systemHistory");
    report.remove("powerHistory");
    const auto result=Engine::query({"manage"},{{"fleetAction","history"},{"report",report},
                                                {"history",history},{"systemHistory",systemHistory ? *systemHistory : QJsonArray{}},
                                                {"powerHistory",powerHistory ? *powerHistory : QJsonArray{}},
                                                {"limit",limit}});
    if (!result.value("history").isArray()) return;
    history=result.value("history").toArray();
    report["history"]=history;
    if (systemHistory && result.value("systemHistory").isArray()) {
        *systemHistory=result.value("systemHistory").toArray();
        report["systemHistory"]=*systemHistory;
    }
    if (powerHistory && result.value("powerHistory").isArray()) {
        *powerHistory=result.value("powerHistory").toArray();
        if (!powerHistory->isEmpty()) report["powerHistory"]=*powerHistory;
    }
}
inline bool write(const QString &path, const QJsonObject &report) {
    const auto name=report["id"].toString();
    if (!valid(name) || path.isEmpty() || !QDir(path).exists()) return false;
    const auto dst=QDir(path).filePath(name+".agentmeter.json");
    const auto data=QJsonDocument(report).toJson(QJsonDocument::Compact);
    if (data.size()>16384 || QFileInfo(dst).isSymLink()) return false;
    if (QFileInfo::exists(dst)) {
        QFile prior(dst);
        if (!prior.open(QIODevice::ReadOnly) || prior.size()>16384) return false;
        const auto priorDocument=QJsonDocument::fromJson(prior.read(16385));
        if (!priorDocument.isObject() || priorDocument.object().value("id")!=name ||
            priorDocument.object().value("version").toInt()!=1) return false;
    }
    QSaveFile file(dst);
    return file.open(QIODevice::WriteOnly) && file.write(data)==data.size() && file.commit();
}
inline bool decode(QJsonObject &report, qint64 &total, qint64 &agents, bool snapshot=false) {
    const auto result=Engine::query({"manage"},{{"fleetAction","decode"},{"report",report},
                                               {"snapshot",snapshot}});
    if (!result.value("report").isObject()) return false;
    total=result.value("tokens").toInteger();
    agents=result.value("agents").toInteger();
    report=result.value("report").toObject();
    return true;
}
inline QJsonObject read(const QString &path, const QString &directPath={}) {
    const auto result=Engine::query({"manage"},{{"fleetAction","read"},{"folder",path},{"direct",directPath}});
    return result.contains("error") ? QJsonObject{} : result;
}
}
