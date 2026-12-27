#pragma once
#include "accounts.h"
#include <AgentMeterEngine.h>
#include <memory>

// A library call, never an IPC command. All paths and profile settings stay
// local to this operation and are omitted from exported machine reports.
namespace Engine {
inline QJsonObject context(const QString &home = QDir::homePath(), const QString &local = {})
{
    const bool personal = home == QDir::homePath();
    QJsonObject spec = {{"home", home}};
    QJsonArray accounts;
    if (personal) {
        spec["quotaStorage"] = QStandardPaths::writableLocation(QStandardPaths::AppLocalDataLocation);
        for (const auto &profile : Accounts::all()) {
            if (profile.kind > 1) continue;
            accounts.append(QJsonObject{{"key",profile.key},{"kind",profile.kind},
                {"label",profile.label},{"folder",profile.folder},{"link",profile.link}});
        }
#ifdef Q_OS_WIN
        spec["storage"] = QStandardPaths::writableLocation(QStandardPaths::AppLocalDataLocation);
#endif
        const auto fleet = QSettings().value("fleetFolder").toString();
        if (!fleet.isEmpty()) spec["fleetFolder"] = fleet;
    }
    spec["accounts"] = accounts;
    if (!local.isEmpty()) spec["local"] = local;
    return spec;
}

inline QJsonObject request(const QStringList &arguments, const QJsonObject &payload,
                           const QJsonObject &profile, bool cli, int *status,
                           void *reader = nullptr, void *owner = nullptr, AMVisitBucketV1 visit = nullptr)
{
    *status = 2;
    if (am_engine_v1_version() != 1) return {{"error","Incompatible AgentMeter engine."}};
    auto spec = profile;
    if (spec.isEmpty() && !qEnvironmentVariableIsSet("AGENTMETER_TEST_HOME"))
        spec = context(QDir::homePath(),QSettings().value("local").toString());
    const QJsonObject call{{"schema",1},{"args",QJsonArray::fromStringList(arguments)},
                           {"context",spec},{"payload",payload},{"cli",cli}};
    const auto bytes = QJsonDocument(call).toJson(QJsonDocument::Compact);
    int64_t size = 0;
    const auto data = reinterpret_cast<const uint8_t *>(bytes.constData());
    std::unique_ptr<uint8_t,decltype(&am_engine_v1_free)> reply(
        reader ? am_engine_v1_project(reader,data,bytes.size(),&size,owner,visit)
               : am_engine_v1_request(data,bytes.size(),&size),
        &am_engine_v1_free);
    if (!reply || size <= 0 || size > 32 * 1024 * 1024) return {{"error","Engine response unavailable."}};
    const auto output = QByteArray::fromRawData(reinterpret_cast<const char *>(reply.get()),size);
    QJsonParseError failure;
    const auto document = QJsonDocument::fromJson(output,&failure);
    if (failure.error != QJsonParseError::NoError || !document.isObject())
        return {{"error","Unreadable engine response."}};
    const auto envelope = document.object();
    const auto code = envelope.value("status").toInt(-1);
    if (envelope.value("schema").toInt() != 1 || code < 0 || code > 3 ||
        (code == 0 && !envelope.value("value").isObject()))
        return {{"error","Unexpected engine response."}};
    *status = code;
    if (code) return {{"error",envelope.value("error").toString("Engine query failed.")}};
    return envelope.value("value").toObject();
}
inline QJsonObject query(const QStringList &arguments, const QJsonObject &payload = {},
                         const QJsonObject &profile = {})
{
    int status = 0;
    return request(arguments, payload, profile, false, &status);
}
inline bool handles(const QStringList &arguments)
{
    const auto name = arguments.value(arguments.value(0)=="help" ? 1 : 0).toUtf8();
    return am_engine_v1_handles(reinterpret_cast<const uint8_t *>(name.constData()),name.size()) == 1;
}
inline int command(const QStringList &arguments)
{
    int status = 0;
    const auto result = request(arguments, {}, {}, true, &status);
    auto text = result.value(status ? "error" : "text").toString().toUtf8();
    if (!text.isEmpty()) {
        if (!text.endsWith('\n')) text.append('\n');
        QFile stream;
        if (!stream.open(status ? stderr : stdout,QIODevice::WriteOnly) || stream.write(text)!=text.size() || !stream.flush())
            return 2;
    }
    return status;
}
}
