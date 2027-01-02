#pragma once

#include <QJsonArray>
#include <QJsonDocument>
#include <QJsonObject>
#include <QObject>
#include <QRegularExpression>
#include <QStringList>
#include <optional>

namespace Glance {
inline const QStringList presets = {"attention", "quota", "build", "local", "fleet"};

struct Request {
    QString preset, target;

    QString scope() const {
        if (target == "@local") return "local";
        if (target == "@fleet") return "fleet";
        return "machine";
    }
    QStringList arguments() const {
        QStringList args{"glance", "--preset", preset};
        if (target == "@fleet") args << "--fleet";
        else if (target != "@local") args << "--machine" << target;
        return args;
    }
    static std::optional<Request> parse(const QString &query) {
        static const QRegularExpression alias(R"(\A[A-Za-z0-9][A-Za-z0-9_-]{0,31}\z)");
        static const QRegularExpression identity(R"(\A[a-f0-9]{32}\z)");
        if (query.size() > 64) return {};
        const QStringList tokens = query.split(' ', Qt::SkipEmptyParts);
        if (tokens.isEmpty() || tokens.size() > 3 || tokens.front() != "agentmeter") return {};
        const auto preset = tokens.value(1, "attention");
        if (!presets.contains(preset)) return {};
        const auto target = tokens.value(2, preset == "fleet" ? "@fleet" : "@local");
        if (target != "@fleet" && target != "@local" &&
            (!alias.match(target).hasMatch() || identity.match(target.toLower()).hasMatch())) return {};
        return Request{preset, target.toLower()};
    }
};

struct Summary {
    QString main, info;
    qint64 expires = 0;
};

inline QString plain(const QJsonValue &value) {
    static const QRegularExpression forbidden(
        R"([\x00-\x1f\x7f-\x9f\x{202a}-\x{202e}\x{2066}-\x{2069}\\]|[<>](?![0-9])|(?:^|[\s(=])(?:~|\.{1,2}|[a-zA-Z]:)?/|//|\S@\S|[a-fA-F0-9]{32})");
    const auto text = value.toString();
    return text.size() <= 160 && !forbidden.match(text).hasMatch() ? text : QString();
}

inline Summary render(const Request &request, const QByteArray &bytes, qint64 now) {
    const auto host = request.target == "@local" ? QObject::tr("This computer") :
                      request.target == "@fleet" ? QObject::tr("Fleet") : request.target;
    Summary missing{QObject::tr("AgentMeter unavailable"), host, 0};
    if (bytes.size() > 16385) return missing;
    const auto doc = QJsonDocument::fromJson(bytes).object();
    if (doc.value("schema").toInt() != 1 || doc.value("scope") != request.scope() ||
        doc.value("source") != "cached" || doc.value("preset") != request.preset) return missing;
    const auto state = doc.value("state").toString();
    if (state == "denied") return {QObject::tr("Access denied"), host, 0};
    if (doc.value("host").toString().toLower() != request.target) return missing;
    const auto at = doc.value("observedAt").toInteger(-1);
    if (at > now + 10) return missing;
    const auto age = at < 0 ? doc.value("ageSeconds").toInteger(-1) : qMax(qint64(0), now - at);
    const auto stamp = age < 0 ? QObject::tr("age unknown") : QObject::tr("%1 s old").arg(age);
    const auto source = host + " · " + QObject::tr("cached");
    Summary stale{QObject::tr("Reading expired"), source + " · " + stamp, 0};
    if (state == "stale") return stale;
    if (state != "fresh" && state != "partial") return missing;
    auto until = doc.value("validUntil").toInteger(-1);
    if (doc.value("validUntil").isUndefined() || doc.value("validUntil").isNull()) {
        if (age < 0 || age > now) return missing;
        until = qMin(now + 35, now - age + (request.scope() == "local" ? 90 : 150));
    } else if (until < 0) return missing;
    if (until <= now) return stale;
    const auto text = plain(doc.value("compact"));
    if (text.isEmpty()) return missing;
    return {text, source + " · " + state + " · " + stamp, until};
}
} // namespace Glance
