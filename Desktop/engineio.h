#pragma once
#include <AgentMeterEngine.h>
#include <QtCore>
#include <memory>

// Raw transport has no settings dependencies. This also lets Qt bootstrap
// its account selector from the Swift reader without recursively loading it.
namespace Engine {
inline QJsonObject invoke(const QStringList &arguments, const QJsonObject &payload,
                           const QJsonObject &profile, bool cli, int *status,
                           void *reader = nullptr, void *owner = nullptr, AMVisitBucketV1 visit = nullptr)
{
    *status = 2;
    if (am_engine_v1_version() != 1) return {{"error","Incompatible AgentMeter engine."}};
    const QJsonObject call{{"schema",1},{"args",QJsonArray::fromStringList(arguments)},
                           {"context",profile},{"payload",payload},{"cli",cli}};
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
}
