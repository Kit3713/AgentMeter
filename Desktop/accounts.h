#pragma once
#include "engineio.h"
#include "testprofile.h"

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
inline QJsonObject operation(const QStringList &options)
{
    if (TestProfile::interactive()) return {};
    const QJsonObject spec = {{"home",TestProfile::home()},{"accounts",QJsonArray{}},
        {"quotaStorage",TestProfile::data()}};
    int status = 0;
    return Engine::invoke(QStringList{"account-catalog"}+options,{},spec,false,&status);
}

inline int find(const QList<Profile> &list,QString name) {
    if (name.toLower()=="claude") return 1;
    if (name.toLower()=="gemini") return 2;
    for (int i=0;i<list.size();++i)
        if (list[i].key==name.toUpper() || name.compare(list[i].label,Qt::CaseInsensitive)==0) return i;
    return -1;
}
inline QList<Profile> load()
{
    const auto data=operation({});
    const auto records=data.value("profiles").toArray();
    if (data.contains("error") || records.size()<4 || records.size()>32) return {};
    QList<Profile> list;
    for (const QJsonValue row : records) {
        const auto kind=row["kind"].toInt(-1);
        if (kind<0 || kind>3 || !row["key"].isString() || !row["folder"].isString()) return {};
        list.append(Profile{row["key"].toString(),row["label"].toString(),
            QDir::fromNativeSeparators(row["folder"].toString()),row["link"].toString(),kind});
    }
    return list;
}
inline const QList<Profile> &loaded() {
    static const auto profiles=load();
    return profiles;
}
inline bool available() { return !loaded().isEmpty(); }
inline const QList<Profile> &all() {
    // Preserve the four navigation slots on a corrupt configuration. No
    // paths or readings are attached, and editing requires a valid re-read.
    static const QList<Profile> missing = {{"CX","Codex",{},{},0},{"CC","Claude Code",{},{},1},
        {"AGG","AG Gemini",{},{},2},{"AGC","AG Claude/GPT",{},{},3}};
    return available() ? loaded() : missing;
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
inline QJsonObject edit(const QStringList &args)
{
    if (args.isEmpty()) return {{"error","Choose an account operation."}};
    return operation(args);
}
}
