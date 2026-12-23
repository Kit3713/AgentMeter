#pragma once
#include <QtCore>
#include <AgentMeterCore.h>
namespace Prices {
inline QString path() {return QDir::home().filePath(".agentmeter/prices.json");}
inline const QStringList fields{"Input","Cache read","Output","Short write","Long write","Tier above","Input ×","Output ×"};
inline bool valid(const QString &id,const QJsonArray &a) {
    static const QRegularExpression pattern("\\A[a-z0-9][a-z0-9._:/+@ -]{0,94}\\z");
    if (!pattern.match(id).hasMatch() || a.size()!=8) return false;
    for(int i=0;i<5;i++) if (a[i].toDouble(-1)<0 || a[i].toDouble()>100000) return false;
    for(int i=6;i<8;i++) if (a[i].toDouble()<=0 || a[i].toDouble()>100) return false;
    return a[5].toInt(-2)>=-1 && a[5].toInt()<=1000000000;
}
inline QJsonObject read(bool *ok=nullptr) {
    QFile file(path());
    if (ok) *ok=true;
    if (!file.exists()) return {};
    if (ok) *ok=false;
    if (!file.open(QIODevice::ReadOnly) || file.size()>1048576) return {};
    auto doc=QJsonDocument::fromJson(file.readAll());
    auto rows=doc.object();
    if (!doc.isObject() || rows.size()>512) return {};
    for (auto it=rows.begin();it!=rows.end();++it) if (!valid(it.key(),it.value().toArray())) return {};
    if (ok) *ok=true;
    return rows;
}
inline QJsonObject catalog(QJsonObject rows) {
    for(int i=0;i<am_rate_count();i++) {
        auto r=am_rate_at(i);
        auto name=QString::fromUtf8(r.model);
        if (!rows.contains(name)) rows[name]=QJsonArray{r.input,r.read,r.output,r.write,r.extended,r.threshold,r.longInput,r.longOutput};
    }
    return rows;
}
inline AMCost estimate(const char *model,qint64 at,qint64 fresh,qint64 cached,qint64 output,qint64 write,qint64 s,qint64 h) {
    static const QJsonObject overrides=read();
    if (!overrides.isEmpty()) {
        auto a=overrides.value(QString::fromUtf8(model).toLower()).toArray();
        auto base=am_find_rate(model);
        if (a.isEmpty() && base.model) a=overrides.value(QString::fromUtf8(base.model)).toArray();
        if (a.size()==8) {
            AMRate rate{nullptr,a[0].toDouble(),a[1].toDouble(),a[2].toDouble(),a[3].toDouble(),
                        a[4].toDouble(),a[5].toInt(),a[6].toDouble(),a[7].toDouble()};
            return am_quote(rate,at,fresh,cached,output,write,s,h);
        }
    }
    return am_estimate(model,at,fresh,cached,output,write,s,h);
}
}
