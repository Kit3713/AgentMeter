#pragma once
#include "engine.h"
#include <QtCore>
#include <functional>

// Desktop-only adapter for the engine's local data-access controls. Nothing
// here is a Fleet action, an MCP tool, or an executable command.
namespace Dashboard::ProgramAccess {
inline const QStringList modes{"allow","noMCP","noAutomation"};
inline const QStringList choices{"Allow MCP and CLI","Block MCP readers","Block MCP and CLI readers"};
using Query=std::function<QJsonObject(const QJsonObject &)>;
inline QJsonObject query(const QJsonObject &payload) {
    if (qEnvironmentVariableIsSet("AGENTMETER_TEST_HOME")) return {};
    // This policy belongs to the application. Do not assemble a usage
    // profile or read account settings to inspect it.
    int status=0;
    return Engine::invoke({"agent-access"},payload,{},false,&status);
}
struct State {
    int mode=-1;
    bool recording=false,configured=false;
    qint64 at=0;
    QString protection;
    bool valid() const {return mode>=0 && mode<modes.size() && at>0;}
    static State parse(const QJsonObject &result,qint64 now) {
        const auto at=result["asOf"].toInteger();
        if (result.contains("error") || at<=0 || at<now-150 || at>now+10 ||
            !result["recording"].isBool()) return {};
        const auto label=result["protection"]=="dpapi" ? QObject::tr("Windows account encryption") :
            result["protection"]=="owner" ? QObject::tr("Owner permissions") : QObject::tr("Protection unavailable");
        return {int(modes.indexOf(result["mode"].toString())),result["recording"].toBool(),
                result["configured"].toBool(true),at,label};
    }
};
struct Action {
    State before;
    int mode=-1;
    bool recording=false,clear=false;
    bool history() const {return mode==-1 && !clear;}
    bool valid() const {
        return before.valid() && (history() || (mode>=0 && mode<modes.size() &&
            (!clear || (before.mode==mode && before.recording==recording))));
    }
    bool needsProof() const {
        return !valid() || history() || clear || mode<before.mode || (before.recording && !recording);
    }
    QJsonObject payload() const {
        if (history()) return {};
        return {{"mode",modes.value(mode)},{"recording",recording},{"clear",clear},
                {"expectedMode",modes.value(before.mode)},{"expectedRecording",before.recording}};
    }
    bool applied(const QJsonObject &result,qint64 now) const {
        const auto status=State::parse(result,now);
        return !history() && status.valid() && status.mode==mode && status.recording==recording;
    }
    QString description() const {
        if (history()) return QObject::tr("Review grouped access requests from the past 24 hours on this computer.");
        if (clear) return QObject::tr("Erase the saved access history on this computer. This cannot be undone.");
        return QObject::tr("Change access on this computer to “%1”. Recording will be %2.")
            .arg(choices.value(mode),recording ? QObject::tr("on") : QObject::tr("off"));
    }
    QJsonObject run(const Query &read,bool verified) const {
        if (!valid() || verified!=needsProof()) return {};
        auto result=read(payload());
        if (!verified || !history()) result.remove("events");
        return result;
    }
};

// Render only the fixed, bounded vocabulary. Refuse malformed or future
// records without echoing a raw operation, error, host or account identifier.
inline QStringList historyPages(const QJsonObject &reply,qint64 time) {
    if (!State::parse(reply,time).valid() || !reply["historyAvailable"].toBool() ||
        !reply["events"].isArray()) return {};
    const auto rows=reply["events"].toArray();
    if (rows.size()>3168) return {};
    static const QMap<QString,QString> readers{{"mcp","MCP"},{"cli","CLI"}};
    static const QMap<QString,QString> scopes{{"local","This computer"},{"machine","Selected computer"},{"fleet","Fleet"}};
    static const QMap<QString,QString> categories{
        {"plans","Plans"},{"activity","Activity"},{"resources","Resources"},{"power","Power"},
        {"diagnostics","Diagnostics"},{"watchdogs","Watchdogs"},{"glance","Glance"},{"storage","Storage"},
        {"fleet","Fleet"},{"privacy","Privacy"},{"other","Other"}};
    QStringList pages;
    int count=0;
    qint64 prior=0;
    for (QJsonValue row:rows) {
        const auto stamp=row["hour"].toInteger();
        const auto reader=readers.value(row["source"].toString());
        const auto scope=scopes.value(row["scope"].toString());
        const auto category=categories.value(row["operation"].toString());
        const auto n=row["count"].toInt();
        if (stamp<=0 || stamp%3600 || stamp>time+10 || stamp<time-90000 || (prior && stamp>prior) ||
            reader.isEmpty() || scope.isEmpty() || category.isEmpty() || n<=0 || n>60 ||
            !row["allowed"].isBool()) return {};
        if (count%20==0) {pages.append(QString());prior=0;}
        if (stamp!=prior)
            pages.last()+=(prior ? QString("\n") : QString())+
                QDateTime::fromSecsSinceEpoch(stamp).toUTC().toString("yyyy-MM-dd HH:mm 'UTC'")+"\n";
        pages.last()+=QObject::tr("%1 · %2 · %3 · %4 × %5\n")
            .arg(reader,scope,category,row["allowed"].toBool() ? QObject::tr("Allowed") : QObject::tr("Blocked"),
                 n==60 ? QString("60+") : QString::number(n));
        prior=stamp;
        ++count;
    }
    if (pages.isEmpty()) pages.append(QObject::tr("No recorded requests in the last 24 hours."));
    return pages;
}
} // namespace Dashboard::ProgramAccess
