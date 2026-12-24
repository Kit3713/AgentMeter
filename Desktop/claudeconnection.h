#pragma once
#include "limits.h"

// Only touch the personal settings file. Never execute a pre-existing command.
namespace ClaudeConnection {
inline QString path() {
    const auto root=qEnvironmentVariable("CLAUDE_CONFIG_DIR", QDir::homePath()+"/.claude");
    return QDir::isAbsolutePath(root) ? QDir(root).filePath("settings.json") : QString();
}
inline QString command() {
#ifdef Q_OS_WIN
    const auto exe=QCoreApplication::applicationDirPath()+"/agentmeter.exe";
    if (!QFileInfo(exe).isFile()) return {};
    // Claude invokes either Git Bash or PowerShell. Both accept forward slashes.
    if (exe.contains(QRegularExpression("[^a-zA-Z0-9:/_ .()-]"))) return {};
    if (exe.contains(QRegularExpression("[ ()]")))
        return "powershell.exe -NoProfile -NonInteractive -Command \"[Console]::In.ReadToEnd() | & '"+exe+"' --statusline\"";
    return exe+" --statusline";
#else
    auto exe=qEnvironmentVariable("APPIMAGE",QCoreApplication::applicationFilePath());
    if (!QFileInfo(exe).isExecutable() || !QDir::isAbsolutePath(exe)) return {};
    return "'"+exe.replace("'","'\\''")+"' --statusline";
#endif
}
inline QString configure(const QString &file,const QString &cmd,QString action="status") {
    if (file.isEmpty() || cmd.isEmpty()) return "unavailable";
    QFileInfo info(file);
    if (info.isSymLink() || (info.exists() && (!info.isFile() || info.size()>1048576))) return "unreadable";
    QFile input(file);
    QByteArray before;
    const bool exists=info.exists();
    if (exists) {
        if (!input.open(QIODevice::ReadOnly)) return "unreadable";
        before=input.readAll();
        input.close();
    }
    auto doc=QJsonDocument::fromJson(exists ? before : QByteArray("{}"));
    if (!doc.isObject()) return "invalid";
    auto obj=doc.object();
    const QJsonObject line{{"type","command"},{"command",cmd}};
    const bool linked=obj.value("statusLine")==line;
    if (!linked && obj.contains("statusLine")) return "custom";
    if (action=="status" || (action=="connect" && linked) || (action=="disconnect" && !linked))
        return linked ? "configured" : "off";
    if (action=="connect") obj.insert("statusLine",line);
    else if (action=="disconnect") obj.remove("statusLine");
    else return "invalid";
    if (!QDir().mkpath(info.absolutePath())) return "unwritable";
    QLockFile lock(file+".agentmeter.lock");
    if (!lock.tryLock(100)) return "busy";
    QSaveFile out(file);
    const auto bytes=QJsonDocument(obj).toJson();
    if (!out.open(QIODevice::WriteOnly) || out.write(bytes)!=bytes.size()) return "unwritable";
    if (!exists) out.setPermissions(QFileDevice::ReadOwner|QFileDevice::WriteOwner);
    if (QFileInfo(file).isSymLink() || exists!=input.exists()) return "changed";
    if (exists && (!input.open(QIODevice::ReadOnly) || input.readAll()!=before)) return "changed";
    input.close();
    if (!out.commit()) return "unwritable";
    return action=="connect" ? "configured" : "off";
}
inline QJsonObject status(QString action="status",int provider=1) {
    const auto &profile=Accounts::all().at(provider);
    auto cmd=command();
    if (provider!=1) cmd.replace("--statusline","--statusline --account "+profile.key);
    const auto state=configure(QFileInfo(profile.folder).absolutePath()+"/settings.json",cmd,action);
    QJsonObject result{{"configuration",state}};
    QJsonObject fresh;
    const auto now=QDateTime::currentSecsSinceEpoch();
    Limits::local(fresh,QDir::homePath(),now);
    for (int m : {300,10080}) {
        const auto row=fresh.value(Limits::key(provider,m));
        if (!row.isUndefined()) result[m==300 ? "five_hour" : "seven_day"]=row;
    }
    if (QFileInfo(Limits::statusPath(provider)).exists()) result["lastReceipt"]=QFileInfo(Limits::statusPath(provider)).lastModified().toSecsSinceEpoch();
    return result;
}
inline bool test(QString folder) {
    const auto file=folder+"/test settings.json", cmd=QString("example --statusline");
    QFile f(file);
    auto write=[&](QByteArray bytes){
        if (!f.open(QIODevice::WriteOnly)) return false;
        auto n=f.write(bytes); f.close(); return n==bytes.size();
    };
    if (configure(file,cmd)!="off" || f.exists() || !write("{\"other\":true}")) return false;
    if (configure(file,cmd,"connect")!="configured" || configure(file,cmd)!="configured" ||
        configure(file,"other","disconnect")!="custom" || configure(file,cmd,"disconnect")!="off") return false;
    if (!f.open(QIODevice::ReadOnly) || !QJsonDocument::fromJson(f.readAll()).object()["other"].toBool()) return false;
    f.close();
    return write("broken") && configure(file,cmd,"connect")=="invalid" &&
        f.open(QIODevice::ReadOnly) && f.readAll()=="broken";
}
}
