#pragma once
#include "accounts.h"
#include "engineio.h"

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
        if (!Accounts::available()) spec["invalidAccounts"]=true;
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
    auto spec = profile;
    if (spec.isEmpty() && arguments.value(0)!="agent-access" && !qEnvironmentVariableIsSet("AGENTMETER_TEST_HOME")) {
        spec = context(QDir::homePath(),QSettings().value("local").toString());
    }
    return invoke(arguments,payload,spec,cli,status,reader,owner,visit);
}
inline QJsonObject query(const QStringList &arguments, const QJsonObject &payload = {},
                         const QJsonObject &profile = {})
{
    int status = 0;
    return request(arguments, payload, profile, false, &status);
}
// The policy check itself must not enumerate providers, read the index or
// require an existing catalog. Fail closed against a mismatched engine.
inline bool accessCheck(const QStringList &arguments, bool continued=false, bool service=false)
{
    int status=2;
    const QJsonObject payload{{"arguments",QJsonArray::fromStringList(arguments)},
                              {"continued",continued},{"service",service}};
    const auto result=invoke({"agent-access-check"},payload,{},false,&status);
    return !status && result.value("allowed").toBool();
}
inline bool handles(const QStringList &arguments)
{
    const auto name = arguments.value(arguments.value(0)=="help" ? 1 : 0).toUtf8();
    return am_engine_v1_handles(reinterpret_cast<const uint8_t *>(name.constData()),name.size()) == 1;
}
inline int printResult(const QJsonObject &result, int status)
{
    auto text = result.value(status ? "error" : "text").toString().toUtf8();
    if (!text.isEmpty()) {
        if (!text.endsWith('\n')) text.append('\n');
        QFile stream;
        if (!stream.open(status ? stderr : stdout,QIODevice::WriteOnly) || stream.write(text)!=text.size() || !stream.flush())
            return 2;
    }
    return status ? status : result.value("exit").toInt();
}
inline int command(const QStringList &arguments)
{
    int status = 0;
    const auto result = request(arguments, {}, {}, true, &status);
    return printResult(result,status);
}
}
