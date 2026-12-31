#pragma once

#include "diagnosticwidgets.h"
#include "meter.h"

namespace Dashboard::Diagnostics {
struct Readings {
    QJsonArray findings, evidence, links;
    bool measured=false, historical=false, partial=false;
    QString issue;
    qint64 at=0;

    void section(const QString &title,const QStringList &lines) {
        if (!lines.isEmpty()) evidence.append(QJsonObject{{"title",title},{"lines",QJsonArray::fromStringList(lines)}});
    }

    static Readings local(const Snapshot &sample) {
        Readings view;
        view.findings=sample.diagnostics();
        view.at=sample.now;
        view.issue=sample.collectionError;
        view.measured=view.at>0 && view.issue.isEmpty();
        view.partial=sample.partial || sample.unreadable;
        const auto own=sample.impact.value("monitor").toObject();
        const auto pct=[](QJsonValue n){return n.isDouble() ? QLocale().toString(n.toDouble(),'f',2)+"%" : QString("—");};
        const auto raw=sample.engineImpact.value("load")["monitorCPU"];
        const auto cores=raw.isDouble() ? QObject::tr(" · %1 logical cores").arg(QLocale().toString(raw.toDouble()/100.,'f',2)) : QString();
        view.section(QObject::tr("Resource readings"),{
            QObject::tr("AgentMeter · %1 CPU%2 · %3 memory · %4 writes")
                .arg(pct(own["cpuPct"]),cores,byteLabel(own["memoryBytes"]),byteLabel(own["writeBps"],true)),
            QObject::tr("System · %1 CPU · %2 installed RAM · %3 available")
                .arg(pct(sample.impact["systemCPUPercent"]),byteLabel(sample.impact["physicalBytes"]),byteLabel(sample.impact["availableBytes"])),
            QObject::tr("Host writes · %1 · %2").arg(byteLabel(sample.impact["diskWriteBps"],true),sample.impact["diskSource"].toString("—")),
            QObject::tr("AI transfers · %1 · %2").arg(byteLabel(sample.impact["writeBps"],true),sample.impact["ioSource"].toString("—")),
            QObject::tr("CPU measured for %1 of %2 linked processes").arg(sample.impact["cpuSamples"].toInt()).arg(sample.impact["linkedProcesses"].toInt())
        });
        QStringList records{
            QObject::tr("%1 eligible files · %2 read errors").arg(sample.files).arg(sample.unreadable),
            QObject::tr("%1 active turns with explicit evidence").arg(sample.busy.size()),
            QObject::tr("Reports with cache writes · %1 of %2").arg(sample.all.writesKnown).arg(sample.all.records),
            QObject::tr("Reports with reasoning · %1 of %2").arg(sample.all.thinkingKnown).arg(sample.all.records),
            QSystemTrayIcon::isSystemTrayAvailable() ? QObject::tr("System tray available") :
                                                      QObject::tr("No system tray · Closing the window quits AgentMeter"),
            QObject::tr("AgentMeter %1 · Local SQLite history").arg(AM_VERSION)
        };
        for (const auto &[name,m] : sample.providers.asKeyValueRange())
            records<<QObject::tr("%1 · %2 records · Last seen %3").arg(name).arg(m.records).arg(time(m.last));
        view.section(QObject::tr("Collection coverage"),records);
        return view;
    }

    static Readings selected(const QJsonObject &report,const QJsonObject &panel) {
        Readings view;
        const auto host=report.value("hostReport").toObject(), fleet=report.value("fleet").toObject();
        const bool shared=report.value("sharedReport").toBool();
        view.at=shared ? host.value("timestamp").toInteger() :
            fleet.value("observedAt").toInteger(fleet.value("sampledAt").toInteger());
        view.historical=shared ? !host.value("fresh").toBool() : fleet.value("stale").toBool();
        view.partial=shared ? host.value("partial").toBool() : report.value("partial").toBool();
        view.measured=view.at>0 && !panel.isEmpty();
        if (!shared) view.links=panel.value("links").toArray();
        view.findings=panel.value("observations").toArray();
        if (view.findings.isEmpty()) {
            // An older reporter may expose only the fixed check and severity.
            for (const QJsonValue item : report.value("diagnostics").toArray()) {
                if (item["check"].toString().isEmpty()) continue;
                view.findings.append(QJsonObject{{"check",item["check"]},{"severity",item["severity"]}});
            }
        }
        QStringList chart;
        for (const QJsonValue item : panel.value("cards").toArray()) {
            QStringList text{item["label"].toString(),item["value"].toString(),item["detail"].toString()};
            text.removeAll(QString());
            chart<<text.join(" · ");
        }
        view.section(QObject::tr("At capture"),chart);
        for (const QJsonValue group : panel.value("sections").toArray()) {
            const auto names=group["columns"].toArray();
            QStringList lines;
            for (const QJsonValue row : group["rows"].toArray()) {
                const auto cells=row.toArray();
                QStringList parts;
                for (qsizetype i=0;i<cells.size();++i) {
                    const auto name=names.at(i).toString();
                    parts<<((name.isEmpty() || (!i && names.size()>1)) ? QString() : name+" ")+cells.at(i).toString("—");
                }
                lines<<parts.join(" · ");
            }
            view.section(group["title"].toString(),lines);
        }
        QStringList scope;
        for (const QJsonValue item : panel.value("notes").toArray()) if (!item.toString().isEmpty()) scope<<item.toString();
        view.section(QObject::tr("Coverage and source"),scope);
        return view;
    }
};
} // namespace Dashboard::Diagnostics
