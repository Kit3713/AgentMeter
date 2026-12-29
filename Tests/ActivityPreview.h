#pragma once
#include <QtCore>

// Fill the sample dashboard through the actual usage parser. All records
// belong to the self-test's temporary profile. No provider is contacted.
namespace ActivityPreview {
template<class Append>
bool seed(qint64 now, Append append)
{
    const auto line = [](const QJsonObject &value) {
        return QJsonDocument(value).toJson(QJsonDocument::Compact) + '\n';
    };
    const auto stamp = [](qint64 t) { return QDateTime::fromSecsSinceEpoch(t).toUTC().toString(Qt::ISODate); };
    // Short bursts alternate with quiet periods. The two agents overlap and
    // have different cache-hit ratios, including a real zero at the start.
    for (int job=0; job<4; ++job) {
        const bool claude = job%2;
        const auto name = QStringLiteral("build-%1").arg(job);
        QByteArray records;
        for (int i=59; i>=0; --i) {
            const int phase = (59-i + 6*job)%19;
            if (i && (phase>=16 || ((i*3+job)%11)==0)) continue;
            const int input = 520+(phase*151+i*43+job*157)%1400;
            const int cached = i==59 ? 0 : input*(phase<4 ? 3 : 1+(phase*job+2*i)%6);
            const int output = 90+(i*267+job*35)%540;
            const auto id = name+'-'+QString::number(i);
            const auto t = stamp(now-i*60);
            if (claude) {
                const QJsonObject usage{{"input_tokens",input},{"cache_read_input_tokens",cached},{"output_tokens",output}};
                const QJsonObject msg{{"id",id},{"model",job==1?"opus":"sonnet"},{"usage",usage}};
                records += line({{"type","assistant"},{"timestamp",t},{"message",msg}});
            } else {
                const QJsonObject usage{{"input_tokens",input+cached},{"cached_input_tokens",cached},{"output_tokens",output}};
                const QJsonObject payload{{"response_id",id},{"turn_id",name},{"model","gpt"},{"usage",usage}};
                records += line({{"type","token_usage_record"},{"timestamp",t},{"payload",payload}});
            }
        }
        if (job==0) {
            const QJsonObject start{{"type","task_started"},{"turn_id",name}};
            records += line({{"type","event_msg"},{"timestamp",stamp(now)},{"payload",start}});
        }
        const auto prefix = claude ? QStringLiteral(".claude/projects/") : QStringLiteral(".codex/sessions/");
        if (!append(prefix+name+".jsonl",records)) return false;
    }
    return true;
}

inline QList<QPair<qint64,double>> cpu(qint64 now)
{
    QList<QPair<qint64,double>> points;
    for (int i=59; i>0; --i) {
        const int phase = (59-i)%20;
        const double busy = 6.0 + (i*23%11) + (phase<6 ? phase*7.0 : phase<13 ? 46.0 : (20-phase)*6.0);
        points.append({now-i*5,busy});
    }
    return points;
}
}
