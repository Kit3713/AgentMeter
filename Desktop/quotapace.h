#pragma once

#include <QDateTime>
#include <QJsonArray>
#include <QJsonObject>
#include <QString>
#include <QObject>

// Swift chooses the observations, estimates the rate and supplies both
// labels. Qt only limits how long the supplied presentation can be shown.
namespace QuotaPace {
inline bool sameReading(const QJsonObject &a,const QJsonObject &b) {
    for (const auto *field : {"minutes","observed","reset","source","usedPct","remainingPct"})
        if (a.value(field)!=b.value(field)) return false;
    return true;
}

// The formatted countdown can change every minute without new evidence.
inline bool updated(const QJsonObject &before,const QJsonObject &after) {
    if (before.size()!=after.size()) return true;
    for (auto it=after.constBegin();it!=after.constEnd();++it) {
        const auto a=before.value(it.key()).toObject(), b=it.value().toObject();
        if (!before.contains(it.key()) || !sameReading(a,b) || a.value("pace")!=b.value("pace") ||
            a.value("uncapped")!=b.value("uncapped") || a.value("plan")!=b.value("plan")) return true;
    }
    return false;
}

inline qint64 validUntil(const QJsonObject &window)
{
    qint64 deadline = 0;
    for (const auto expiry : {window.value("pace").toObject().value("validUntil").toInteger(),
                              window.value("paceDisplay").toObject().value("validUntil").toInteger(),
                              window.value("paceValidUntil").toInteger(),window.value("validUntil").toInteger(),
                              window.value("reset").toInteger()})
        if (expiry>0 && (!deadline || expiry<deadline)) deadline = expiry;
    return deadline;
}

inline QJsonObject presentation(const QJsonObject &window, qint64 now)
{
    const auto issue = window.value("paceIssue").toString();
    const auto state = window.value("state").toString();
    const bool explanation = issue=="multiple-accounts" || issue=="conflict";
    const auto expiry = validUntil(window);
    if ((expiry>0 && now>=expiry) || window.value("uncapped").toBool() ||
        (!state.isEmpty() && state!="fresh" && !(state=="conflict" && explanation)) ||
        (!explanation && window.value("pace").toObject().value("validUntil").toInteger()<=now)) return {};
    return window.value("paceDisplay").toObject();
}

inline QJsonObject pattern(const QJsonObject &window,qint64 now) {
    const auto personal=presentation(window,now).value("pattern").toObject();
    const auto observed=window.value("observed").toInteger(window.value("pace").toObject().value("asOf").toInteger());
    if (observed<=0 || personal.value("asOf").toInteger()!=observed || personal.value("validUntil").toInteger()<=now ||
        personal.value("title").toString().isEmpty()) return {};
    return personal;
}

inline QString headline(const QJsonObject &window, qint64 now = QDateTime::currentSecsSinceEpoch()) {
    const auto usual=pattern(window,now);
    return (usual.isEmpty() ? presentation(window,now) : usual).value("title").toString();
}

inline QString detail(const QJsonObject &window, qint64 now = QDateTime::currentSecsSinceEpoch())
{
    const auto recent=presentation(window,now);
    if (recent.isEmpty()) return {};
    const auto usual=pattern(window,now);
    QStringList lines;
    if (!usual.isEmpty()) {
        QStringList basis{usual.value("detail").toString(),usual.value("evidence").toString()};
        basis.removeAll(QString());
        lines << basis.join(" · ") << QObject::tr("Recent pace · %1").arg(recent.value("title").toString());
    }
    lines << recent.value("detail").toString();
    const auto state=window.value("pace").toObject().value("state").toString();
    if (usual.isEmpty() && (state=="projected" || state=="reset-first"))
        lines << QObject::tr("Usual pattern needs more history");
    lines.removeAll(QString());
    return lines.join('\n');
}

inline QString budget(const QJsonObject &window,qint64 now) {
    return presentation(window,now).value("budget").toString();
}

// Guidance can be based on both windows, each with a different observation.
// Explanations describe one particular reading.
inline QJsonObject guidance(const QJsonObject &window,qint64 now) {
    const auto row = window.value("planGuidance").toObject();
    return row.value("validUntil").toInteger()>now ? row : QJsonObject{};
}

inline QString explanation(const QJsonObject &window,qint64 now) {
    const auto row = window.value("explanationDisplay").toObject();
    const auto at = window.value("observed").toInteger();
    const auto until = validUntil(window);
    if (at<=0 || at!=row.value("asOf").toInteger() || row.value("validUntil").toInteger()<=now ||
        (until>0 && now>=until)) return {};
    QStringList lines{row.value("title").toString(),row.value("detail").toString()};
    for (const auto &entry : row.value("rows").toArray()) lines << entry.toString();
    lines.removeAll(QString());
    return lines.join('\n');
}

inline QString evidence(const QJsonObject &window, qint64 now = QDateTime::currentSecsSinceEpoch())
{
    const auto title=headline(window,now), note=detail(window,now);
    return title.isEmpty() ? note : note.isEmpty() ? title : title+"\n"+note;
}
} // namespace QuotaPace
