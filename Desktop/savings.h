#pragma once
#include <QtCore>
#include <AgentMeterCore.h>

namespace Savings {
// Report numeric buckets only. The receiving app recomputes prices using the
// same catalog as the sender. Never apply a long tier to a whole day's tokens.
inline const QStringList periods{"Today","7 days","All recorded"};
inline const QStringList models{"Claude Opus 5.6","Claude Sonnet 5.6","Claude Haiku 5.5"};
inline const QStringList fields{"input","cached","output","records","longInput","longCached","longOutput","longPrompts"};
inline AMRate rate(int i) {
    const char *ids[]={"claude-opus-5-6","claude-sonnet-5-6","claude-haiku-5-5"};
    return am_find_rate(ids[i]);
}
inline QJsonArray combine(QJsonArray total,const QJsonArray &usage) {
    if (usage.size()!=3) return total;
    for (int i=0;i<3;++i) {
        auto entry=total.size()>i ? total[i].toObject() : QJsonObject{};
        for (auto key:fields) entry[key]=entry.value(key).toInteger()+usage[i][key].toInteger();
        if (total.size()>i) total[i]=entry; else total.append(entry);
    }
    return total;
}
inline bool valid(const QJsonArray &a) {
    if (a.size()!=3) return false;
    for (int i=0;i<3;++i) {
        const auto r=a[i].toObject();
        if (r.size()!=fields.size()) return false;
        for (int k=0;k<fields.size();++k) {
            auto n=r.value(fields[k]).toInteger(-1);
            if (n<0 || n>1000000000000000LL || (k>=4 && n>r.value(fields[k-4]).toInteger()) ||
                (i && n<a[i-1][fields[k]].toInteger())) return false;
        }
    }
    return true;
}
inline QJsonObject estimate(const QJsonArray &usage) {
    QJsonArray rows,prices;
    for (int j=0;j<models.size();++j) {
        auto r=rate(j);
        prices.append(QJsonObject{{"model",models[j]},{"input",r.input},{"cached",r.read},{"output",r.output},
            {"threshold",r.threshold},{"inputMultiplier",r.longInput},{"outputMultiplier",r.longOutput}});
    }
    for (int i=0;i<usage.size() && i<3;++i) {
        auto row=usage[i].toObject();
        QJsonObject cost,components;
        for (int j=0;j<models.size();++j) {
            auto r=rate(j);
            auto part=[&](int index,double price,double multiplier) {
                return (row.value(fields[index]).toDouble()+(multiplier-1)*row.value(fields[index+4]).toDouble())*price/1e6;
            };
            const double input=part(0,r.input,r.longInput),cached=part(1,r.read,r.longInput),output=part(2,r.output,r.longOutput);
            cost[models[j]]=input+cached+output;
            components[models[j]]=QJsonObject{{"input",input},{"cached",cached},{"output",output}};
        }
        row["total"]=row.value("input").toInteger()+row.value("cached").toInteger()+row.value("output").toInteger();
        row["period"]=periods[i]; row["cost"]=cost; row["components"]=components; rows.append(row);
    }
    return {{"currency","USD"},{"estimate",true},{"basis","Claude API list prices"},{"pricesChecked","2026-12-23"},
        {"assumptions","Cache writes count as fresh input. Haiku uses 5x above 100,000 input tokens including cache reads. Excludes hardware, power and subscriptions."},
        {"ratesPerMillion",prices},{"periods",rows}};
}
inline QString dollars(double usd) {
    return usd>0 && usd<.01 ? "<$0.01" : "$"+QString::number(usd,'f',2);
}
inline QString text(const QJsonArray &usage) {
    QStringList lines;
    for (QJsonValue p:estimate(usage).value("periods").toArray()) {
        QStringList costs;
        for (auto model:models) costs<<model+" "+dollars(p["cost"][model].toDouble());
        lines<<p["period"].toString()+"   "+costs.join("   ·   ");
        lines<<QString("  %1 tokens · %2 input · %3 cached · %4 output · %5 requests · %6 long")
            .arg(p["total"].toInteger()).arg(p["input"].toInteger()).arg(p["cached"].toInteger())
            .arg(p["output"].toInteger()).arg(p["records"].toInteger()).arg(p["longPrompts"].toInteger());
    }
    return lines.join("\n");
}
}
