#pragma once
#include "engine.h"
#include "live.h"

// Qt supplies dashboard IPC and OS counters. The Swift engine owns option
// parsing, validation, historical queries, rankings, diagnostics and output.
inline int resourceQuery(const QStringList &args)
{
    if (qEnvironmentVariableIsSet("AGENTMETER_TEST_HOME") || args.contains("--help") || args.contains("-h"))
        return Engine::command(args);

    int status = 0;
    const auto profile = Engine::context(QDir::homePath(),QSettings().value("local").toString());
    auto request = [&](const QString &action, const QJsonObject &input = {}) {
        return Engine::request(QStringList{"resource-bridge",action}+args,input,profile,false,&status);
    };
    const auto plan = request("prepare");
    if (status) return Engine::printResult(plan,status);
    if (plan.value("historical").toBool()) return Engine::command(args);

    if (!plan.value("sample").toBool()) {
        const auto live = liveQuery("providers",{},0);
        if (live.value("liveDashboard").toBool()) {
            QJsonObject payload{{"cores",sampledCores(live.value("impact").toObject())}};
            for (const auto *key : {"impact","asOf","liveDashboard","detected","quotas","partial","readErrors","forecasts","problems","usageIncrease"})
                payload[key] = live.value(key);
            payload["attention"] = live.value("attentionCount");
            payload["reported"] = QJsonArray::fromStringList(live.value("providers").toObject().keys());
            const auto result = request("dashboard",payload);
            if (status || result.value("ready").toBool()) return Engine::printResult(result,status);
        }
        const auto saved = request("cache");
        if (status || saved.value("ready").toBool()) return Engine::printResult(saved,status);
    }

    // A paired OS sample only. Neither index provider logs nor publish a
    // second collector's observations over an active dashboard.
    Reader reader;
    reader.warmUp();
    QThread::msleep(700);
    const auto snapshot = reader.scan(QDir::homePath(),{},false,true);
    const QJsonObject payload{{"impact",snapshot.impact},{"asOf",snapshot.now},{"liveDashboard",false},
                              {"cores",sampledCores(snapshot.impact)}};
    const auto answer = request("command",payload);
    return Engine::printResult(answer,status);
}
