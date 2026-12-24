#pragma once
#include "live.h"

// Use the running collector if it has a fresh paired sample. A headless query
// can warm its own counters without opening a window or writing any state.
inline int resourceQuery(const QStringList &args)
{
    QCommandLineParser parser;
    parser.addHelpOption();
    parser.addOption({"json","Return numeric fields and nulls for unavailable counters."});
    parser.addOption({"compact","Omit process rows."});
    parser.addOption({"provider","Restrict rows to one provider.","name"});
    parser.addOption({"sort","Rank by cpu, ram, read, write or gpu.","metric",args[1]=="disk"?"write":"cpu"});
    parser.addOption({"by","Group rows by provider.","provider"});
    parser.addOption({"limit","Return up to 100 rows.","count","20"});
    parser.addOption({"tree","Show linked tools under the launching agent."});
    parser.addOption({"pid","Restrict --tree to one branch.","pid"});
    const auto topic=args[1];
    const QMap<QString,QString> fields{{"cpu","cpuPct"},{"ram","memoryBytes"},{"read","readBps"},{"write","writeBps"},{"gpu","gpuMsPerSecond"}};
    const bool parsed=parser.parse(args);
    auto field=fields.value(parser.value("sort"));
    int limit=parser.value("limit").toInt();
    bool tree=parser.isSet("tree"),by=parser.isSet("by");
    if (!parsed || parser.isSet("help") || field.isEmpty() || parser.positionalArguments().size()!=1 ||
        limit<1 || limit>100 || (by && (tree || parser.value("by")!="provider")) ||
        (parser.isSet("pid") && (!tree || parser.value("pid").toLongLong()<=0))) {
        QTextStream(stderr)<<"agentmeter "<<topic<<" [options]"<<Qt::endl<<parser.helpText();
        return parser.isSet("help") ? 0 : 1;
    }
    auto result=liveQuery("providers",{},0);
    auto age=QDateTime::currentSecsSinceEpoch()-result.value("asOf").toInteger();
    if (age<0 || age>90 || !result.contains("diagnostics") || result.value("impact")["sampleSeconds"].toDouble()<=0) {
        Reader reader;
        reader.warmUp();
        QThread::msleep(700);
        const auto snapshot=reader.scan(QDir::homePath(),QSettings().value("local").toString(),false,topic!="diagnose");
        result=snapshot.json();
        result["liveDashboard"]=false;
    }
    auto impact=result.value("impact").toObject();
    QJsonObject out{{"asOf",result.value("asOf")},{"liveDashboard",result.value("liveDashboard")}};
    QStringList lines;
    if (topic=="diagnose") {
        out["diagnostics"]=result.value("diagnostics");
        out["monitor"]=impact["monitor"];
        out["thresholds"]=impact["thresholds"];
        out["partial"]=result.value("partial");
        for (QJsonValue item : result.value("diagnostics").toArray())
            lines<<item["check"].toString()+" · "+item["reading"].toString()+" · "+item["hint"].toString();
        if (lines.isEmpty()) lines<<"No active warnings in measured data";
    } else {
        auto rows=impact.take("processes").toArray();
        out["impact"]=impact;
        auto filter=parser.value("provider");
        QMap<QString,QJsonObject> totals;
        QList<QJsonObject> items;
        if (tree) rows=processTree(rows,field,parser.value("pid").toLongLong());
        for (QJsonValue r:rows) {
            const auto name=r["provider"].toString();
            if (!filter.isEmpty() && name.compare(filter,Qt::CaseInsensitive)) continue;
            if (!by) { items.append(r.toObject()); continue; }
            auto &t=totals[name]; t["provider"]=name;
            t["processes"]=t.value("processes").toInt()+1;
            for (const auto &key:fields) if (r[key].isDouble()) t[key]=t.value(key).toDouble()+r[key].toDouble();
        }
        if (by) items=totals.values();
        if (!tree) std::stable_sort(items.begin(),items.end(),[&](const auto &a,const auto &b){
            return a.value(field).toDouble(-1)>b.value(field).toDouble(-1);
        });
        out["matches"]=qint64(items.size());
        QJsonArray selected;
        lines<<"AI reads "+byteLabel(impact["readBps"],true)+" · writes "+byteLabel(impact["writeBps"],true)+
            " · direct "+byteLabel(impact["directWriteBps"],true)+" · children "+byteLabel(impact["childWriteBps"],true)
            <<"Host disk reads "+byteLabel(impact["diskReadBps"],true)+" · writes "+byteLabel(impact["diskWriteBps"],true)
            <<impact.value("ioSource").toString();
        if (!parser.isSet("compact")) {
            for (const auto &r:items.mid(0,limit)) {
                selected.append(r);
                QString n=r["provider"].toString();
                if (!by) n+=QString(" · %1 #%2").arg(r["name"].toString()).arg(r["pid"].toInteger());
                lines<<QString(r["depth"].toInt()*2,' ')+n+"   "+
                    (r["cpuPct"].isDouble()?QString::number(r["cpuPct"].toDouble(),'f',1)+"% CPU":"— CPU")+
                    "   "+byteLabel(r["memoryBytes"])+"   R "+byteLabel(r["readBps"],true)+"   W "+byteLabel(r["writeBps"],true);
            }
            out[by?"providers":"processes"]=selected;
        }
    }
    QTextStream(stdout)<<(parser.isSet("json") ? QString::fromUtf8(QJsonDocument(out).toJson(QJsonDocument::Compact)) : lines.join('\n'))<<Qt::endl;
    return 0;
}
