#pragma once
#include <QtCore>

// Immutable for the lifetime of a reader. Quota keys never depend on row order.
namespace Accounts {
struct Profile {
    QString key, label, folder, link;
    int kind;
    QString name() const {
        if (!key.startsWith('P')) return label;
        return (kind==0 ? "Codex / " : "Claude Code / ")+label;
    }
};
inline QString root(const char *variable,const QString &fallback) {
    const auto env=QDir::fromNativeSeparators(qEnvironmentVariable(variable));
    return QDir::cleanPath(QDir::isAbsolutePath(env) ? env : QDir::homePath()+fallback);
}
inline QString path() {
    return QStandardPaths::writableLocation(QStandardPaths::AppLocalDataLocation)+"/accounts.json";
}
inline bool validLink(const QString &code) {
    static const QRegularExpression pattern("\\A[0-9a-f]{16}\\z");
    return pattern.match(code).hasMatch();
}
inline QString makeLink() { return QUuid::createUuid().toString(QUuid::Id128).left(16); }
inline QList<Profile> defaults() {
    return {{"CX","Codex",root("CODEX_HOME","/.codex")+"/sessions",{},0},
            {"CC","Claude Code",root("CLAUDE_CONFIG_DIR","/.claude")+"/projects",{},1},
            {"AGG","AG Gemini",{},{},2},{"AGC","AG Claude/GPT",{},{},3}};
}
inline bool validLabel(const QString &label) {
    static const QRegularExpression re("\\A[A-Za-z0-9][A-Za-z0-9 ._-]{0,31}\\z");
    return re.match(label).hasMatch() && !QStringList{"codex","claude","gemini","claude code","cx","cc","agg","agc"}.contains(label.toLower());
}
inline bool overlap(const QList<Profile> &list,const QString &folder) {
    auto clean=[](QString value) {
        const auto canonical=QFileInfo(value).canonicalFilePath();
        return QDir::cleanPath(canonical.isEmpty()?value:canonical).toCaseFolded()+"/";
    };
    const auto target=clean(folder);
    for (const auto &a : list) if (!a.folder.isEmpty()) {
        const auto base=clean(a.folder);
        if (base.startsWith(target) || target.startsWith(base)) return true;
    }
    return false;
}
inline int find(const QList<Profile> &list,QString name) {
    if (name.toLower()=="claude") return 1;
    if (name.toLower()=="gemini") return 2;
    for (int i=0;i<list.size();++i)
        if (list[i].key==name.toUpper() || name.compare(list[i].label,Qt::CaseInsensitive)==0) return i;
    return -1;
}
inline QList<Profile> load() {
    auto list=defaults();
    QFile file(path());
    if (!file.exists()) return list;
    if (QFileInfo(file).isSymLink() || !file.open(QIODevice::ReadOnly) || file.size()>262144) return {};
    auto doc=QJsonDocument::fromJson(file.readAll());
    if (!doc.isArray() || doc.array().size()>32) return {};
    QSet<QString> links;
    for (QJsonValue row : doc.array()) {
        Profile p{row["key"].toString(),row["label"].toString(),row["folder"].toString(),
                  row["link"].toString(),row["kind"].toInt(-1)};
        if (!p.link.isEmpty()) {
            if (!validLink(p.link) || links.contains(p.link)) return {};
            links.insert(p.link);
        }
        if (p.key=="CC" || p.key=="CX") {
            auto &base=list[p.key=="CC"?1:0];
            if (!QDir::isAbsolutePath(p.folder) || QFileInfo(p.folder).fileName()!=(base.kind ? "projects":"sessions")) return {};
            base.folder=p.folder;
            base.link=p.link;
            continue;
        }
        if ((p.kind!=0 && p.kind!=1) || !validLabel(p.label) ||
            !QRegularExpression("\\AP[A-F0-9]{12}\\z").match(p.key).hasMatch() ||
            !QDir::isAbsolutePath(p.folder) || QFileInfo(p.folder).fileName()!=(p.kind ? "projects":"sessions") ||
            find(list,p.key)>=0 || find(list,p.label)>=0 || overlap(list,p.folder)) return {};
        list.append(p);
    }
    return list;
}
inline const QList<Profile> &all() {
    static const auto profiles=[]{
        const auto list=load();
        return list.isEmpty()?defaults():list;
    }();
    return profiles;
}
inline QJsonArray keys() {
    QJsonArray result;
    for (const auto &p : all()) result.append(p.key);
    return result;
}
inline bool matches(const QJsonObject &snapshot) {
    // Older dashboards predate configured profiles. Never associate old data
    // with a new account merely because it has the same label.
    if (!snapshot.contains("profileKeys")) return all().size()==4;
    return snapshot.value("profileKeys").toArray()==keys();
}
inline int index(const QString &name) {
    const auto &list=all();
    for (int i=0;i<list.size();++i) if (list[i].name()==name) return i;
    return -1;
}
inline QString base(const QString &name) {
    if (name.startsWith("Claude Code / ")) return "Claude Code";
    if (name.startsWith("Codex / ")) return "Codex";
    return name;
}
inline QJsonObject edit(const QStringList &args) {
    auto error=[](const QString &text){ return QJsonObject{{"error",text}}; };
    if (!QDir().mkpath(QFileInfo(path()).absolutePath())) return error("Settings folder unavailable.");
    QLockFile lock(path()+".lock");
    if (!lock.tryLock(250)) return error("Account settings busy.");
    auto list=load();
    if (list.isEmpty()) return error("Check account settings and overlapping profile folders.");
    const auto op=args.value(0);
    QJsonObject result{{"reopen",true}};
    if (op=="add" && args.size()==4) {
        int kind=QStringList{"codex","claude"}.indexOf(args[1].toLower());
        const auto name=args[2], folder=QFileInfo(args[3]).canonicalFilePath();
        if (kind<0 || list.size()>=31 || !validLabel(name) || find(list,name)>=0)
            return error("Choose Claude or Codex and a unique short label.");
        if (folder.isEmpty() || !QFileInfo(folder).isDir() || !QFileInfo(folder).isReadable() ||
            QFileInfo(folder).fileName()!=(kind ? "projects":"sessions") || overlap(list,folder))
            return error("Choose a separate readable projects or sessions folder.");
        const auto key="P"+makeLink().left(12).toUpper();
        list.append(Profile{key,name,folder,{},kind});
        result["account"]=key;
        if (kind==1) result["statusLine"]="agentmeter --statusline --account "+key;
    } else {
        auto i=find(list,args.value(1));
        if (i<0 || list[i].kind>1 || (args.size()!=2 && !(op=="link" && args.size()==3))) return error("Check account key and options.");
        result["account"]=list[i].key;
        if (op=="remove" && i>=4) list.removeAt(i);
        else if (op=="unlink") list[i].link.clear();
        else if (op=="link") {
            const auto code=args.value(2,list[i].link.isEmpty()?makeLink():list[i].link).toLower();
            if (!validLink(code)) return error("Use a 16-digit hexadecimal code.");
            for (const auto &a : std::as_const(list))
                if (a.key!=list[i].key && a.link==code) return error("Link code already in use.");
            result["link"]=list[i].link=code;
        } else return error("Use add, link, unlink or remove. Built-in accounts cannot be removed.");
    }
    QJsonArray rows;
    for (const auto &a : std::as_const(list)) {
        if (a.kind>1) continue;
        QJsonObject obj{{"key",a.key},{"link",a.link},{"folder",a.folder}};
        if (a.key.startsWith('P')) { obj["kind"]=a.kind; obj["label"]=a.label; }
        rows.append(obj);
    }
    QSaveFile out(path());
    const auto data=QJsonDocument(rows).toJson();
    if (!out.open(QIODevice::WriteOnly)) return error("Cannot write account settings.");
#ifndef Q_OS_WIN
    if (!out.setPermissions(QFileDevice::ReadOwner|QFileDevice::WriteOwner)) return error("Cannot protect account settings.");
#endif
    if (out.write(data)!=data.size() || !out.commit()) return error("Could not save account settings.");
    return result;
}
}
