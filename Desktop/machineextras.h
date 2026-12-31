#pragma once

#include "dashboardtheme.h"
#include "developerchecks.h"
#include "labpanel.h"
#include "machineusage.h"
#include <QtWidgets>
#include <functional>

// One controller-checked response and the selected installation's separately
// dated public report. No engine calls, OS queries or local profile reads.
namespace Dashboard {
namespace MachineSystem {
inline QJsonObject content(const QJsonObject &report) {
    auto panel=report["display"].toObject()["system"].toObject();
    const auto name=report["tool"].toString();
    if (panel.isEmpty() || report["sharedReport"].toBool() ||
        (name!="local" && name!="savings" && name!="diagnose")) return panel;
    const auto shared=report["machinePage"].toObject()["system"].toObject();
    for (const auto *key : {"cards","sections","notes"}) {
        auto items=panel.value(key).toArray();
        QSet<QString> titles;
        if (QLatin1StringView(key)=="sections") {
            for (const auto &item : items) titles.insert(item.toObject()["title"].toString());
        }
        for (const auto &item : shared.value(key).toArray()) {
            if (!titles.contains(item.toObject()["title"].toString())) items.append(item);
        }
        panel[key]=items;
    }
    return panel;
}

inline void buildTimeline(QVBoxLayout *layout,const QJsonObject &report,const QJsonObject &build) {
    const auto rows=report["rows"].toArray();
    const int index=build["index"].toInt(-1);
    const auto start=report["from"].toInteger(), end=report["until"].toInteger();
    const auto step=report["binSeconds"].toInteger();
    if (index<0 || index>=rows.size() || step<1 || step>7776000 || start<=0 ||
        end<=start || end>4102444801LL) return;
    const auto row=rows.at(index).toObject();
    if (!row["timeline"].isArray()) return;
    auto *metric=new QComboBox;
    metric->setObjectName("machineLabMetric");
    metric->setAccessibleName(QObject::tr("Request timeline measurement"));
    for (const auto &item : build["choices"].toArray()) {
        const auto choice=item.toObject();
        metric->addItem(choice["label"].toString(),choice["key"].toString());
    }
    auto *caption=Usage::label({},"subtle");
    auto *chart=new LabDisplay::Timeline(caption,layout->parentWidget());
    chart->setObjectName("machineLabTimeline");
    layout->addWidget(metric,0,Qt::AlignLeading);
    layout->addWidget(chart);
    layout->addWidget(caption);
    const auto select=[metric,chart,report,row] {
        chart->display(report,row,metric->currentData().toString());
    };
    QObject::connect(metric,&QComboBox::currentIndexChanged,chart,select);
    select();
}

inline void lab(QVBoxLayout *layout,const QJsonObject &report,const QJsonArray &builds) {
    if (builds.isEmpty()) return;
    auto *choice=new QComboBox;
    choice->setObjectName("machineLabBuild");
    choice->setAccessibleName(QObject::tr("Inspected build"));
    choice->setSizeAdjustPolicy(QComboBox::AdjustToMinimumContentsLengthWithIcon);
    choice->setMinimumContentsLength(14);
    for (const auto &item : builds) choice->addItem(item.toObject()["label"].toString());
    layout->addWidget(choice);
    auto *details=new QVBoxLayout;
    layout->addLayout(details);
    const auto select=[details,builds,report](int index) {
        if (index<0 || index>=builds.size()) return;
        if (auto *old=details->takeAt(0)) {
            if (auto *widget=old->widget()) { widget->hide(); widget->deleteLater(); }
            delete old;
        }
        const auto build=builds.at(index).toObject();
        const auto panel=build["panel"].toObject();
        auto *box=new QFrame;
        box->setObjectName("chartBox");
        auto *group=new QVBoxLayout(box);
        group->setContentsMargins(12,12,12,12);
        group->setSpacing(9);
        group->addWidget(Usage::label(build["label"].toString(),"chartTitle"));
        group->addWidget(Usage::label(build["subtitle"].toString(),"subtle"));
        const auto cards=panel["cards"].toArray();
        if (!cards.isEmpty()) group->addWidget(new Usage::Metrics(cards));
        for (const auto &note : panel["notes"].toArray()) group->addWidget(Usage::label(note.toString(),"subtle"));
        if (report["tool"]=="lab") buildTimeline(group,report,build);
        for (const auto &item : panel["sections"].toArray()) {
            const auto section=item.toObject();
            group->addWidget(Usage::label(section["title"].toString(),"chartTitle"));
            group->addWidget(Usage::section(section));
        }
        details->addWidget(box);
    };
    QObject::connect(choice,&QComboBox::currentIndexChanged,choice,select);
    select(0);
}

inline void incidents(QVBoxLayout *layout,const QJsonArray &rows,const QJsonArray &findings) {
    if (findings.isEmpty()) return;
    auto *table=new QTableWidget(int(findings.size()),4);
    table->setObjectName("machineIncidentTable");
    table->setAccessibleName(QObject::tr("Incident findings"));
    table->setHorizontalHeaderLabels({QObject::tr("State"),QObject::tr("Finding"),
                                      QObject::tr("Observed"),QObject::tr("Baseline")});
    table->setSelectionBehavior(QAbstractItemView::SelectRows);
    table->setSelectionMode(QAbstractItemView::SingleSelection);
    table->setEditTriggers(QAbstractItemView::NoEditTriggers);
    table->setHorizontalScrollMode(QAbstractItemView::ScrollPerPixel);
    table->setAlternatingRowColors(true);
    table->setShowGrid(false);
    table->verticalHeader()->hide();
    table->verticalHeader()->setDefaultSectionSize(typeSize(34));
    for (int i=0;i<findings.size();++i) {
        const auto finding=findings.at(i).toObject();
        int col=0;
        for (const auto *field : {"state","title","observed","baseline"}) {
            auto *item=new QTableWidgetItem(finding.value(field).toString("—"));
            if (col>=2) item->setTextAlignment(Qt::AlignVCenter|Qt::AlignRight);
            if (col==0 && finding["severity"]=="warning") item->setForeground(warning);
            table->setItem(i,col++,item);
        }
        Diagnostics::IncidentItem::describe(table,i,finding.value("severity").toString());
    }
    Diagnostics::IncidentItem::attach(table);
    table->setFixedHeight(qMin(5,int(findings.size()))*table->verticalHeader()->defaultSectionSize()+6);
    layout->addWidget(table);
    auto *detail=new QFrame;
    detail->setObjectName("chartBox");
    auto *group=new QVBoxLayout(detail);
    auto *title=Usage::label({},"chartTitle");
    group->addWidget(title);
    for (const auto *key : {"observed","baseline"}) {
        const auto name=QLatin1StringView(key)=="observed" ? QObject::tr("Observed") : QObject::tr("Baseline");
        auto *line=new QHBoxLayout;
        auto *label=new QLabel(name);
        label->setMinimumWidth(typeSize(88));
        line->addWidget(label);
        auto *bar=new QProgressBar;
        bar->setObjectName(QLatin1StringView(key)=="observed" ? "incidentObserved" : "incidentBaseline");
        bar->setRange(0,1000);
        bar->setTextVisible(false);
        bar->setAccessibleName(name);
        bar->setFixedHeight(typeSize(9));
        line->addWidget(bar,1);
        auto *amount=new QLabel;
        amount->setTextFormat(Qt::PlainText);
        amount->setAlignment(Qt::AlignRight|Qt::AlignVCenter);
        amount->setMinimumWidth(typeSize(116));
        line->addWidget(amount);
        group->addLayout(line);
        QObject::connect(table,&QTableWidget::currentCellChanged,detail,[findings,key,bar,amount](int row,int,int,int) {
            if (row<0 || row>=findings.size()) return;
            const auto item=findings.at(row).toObject();
            const auto fraction=item.value(QString::fromLatin1(key)+"Fraction");
            bar->setVisible(fraction.isDouble());
            if (fraction.isDouble()) bar->setValue(qRound(qBound(0.,fraction.toDouble(),1.)*1000));
            amount->setText(item.value(key).toString("—"));
            bar->setAccessibleDescription(amount->text());
        });
    }
    auto *evidence=Usage::label({},"subtle");
    evidence->setTextInteractionFlags(Qt::TextSelectableByMouse|Qt::TextSelectableByKeyboard);
    group->addWidget(evidence);
    QObject::connect(table,&QTableWidget::currentCellChanged,detail,[findings,rows,title,evidence](int row,int,int,int) {
        if (row<0 || row>=findings.size()) return;
        const auto item=findings.at(row).toObject();
        title->setText(item["title"].toString()+" · "+item["severity"].toString("—"));
        // The controller-generated display begins with the findings count.
        evidence->setText(rows.at(row+1).toObject()["note"].toString());
    });
    layout->addWidget(detail);
    table->setCurrentCell(0,1);
}
} // namespace MachineSystem

inline DeveloperChecksPanel *machineDiagnostics(QWidget *parent,const QJsonObject &machine,
                                               const QJsonObject &report,DeveloperChecksPanel::Query query) {
    if (machine.value("host").toString().isEmpty()) return nullptr;
    auto *checks=new DeveloperChecksPanel(parent,machine,std::move(query));
    checks->setObjectName("machineSystem");
    checks->setReadings(Diagnostics::Readings::selected(report,MachineSystem::content(report)));
    return checks;
}

inline QWidget *machineExtras(QWidget *parent,const QString &area,const QString &page,const QJsonObject &report,
                              std::function<void(const QString &,const QString &)> choose) {
    const bool local=area=="Local AI" && (page=="Overview" || page=="Model lab");
    const bool diagnostics=area=="Diagnostics" && (page=="Overview" || page=="Incidents");
    if (!local && !diagnostics && !(area=="Settings" && page=="Settings")) return nullptr;
    auto display=report["display"].toObject();
    const auto panel=MachineSystem::content(report);
    if (panel.isEmpty()) return nullptr;
    if (report["sharedReport"].toBool()) choose={};
    display["usage"]=panel;
    auto *body=machineUsageContent(parent,display,choose);
    if (!body) return nullptr;
    body->setObjectName("machineSystem");
    auto *layout=static_cast<QVBoxLayout *>(body->layout());
    MachineSystem::incidents(layout,display["rows"].toArray(),panel["findings"].toArray());
    MachineSystem::lab(layout,report,panel["builds"].toArray());
    layout->addStretch(1);
    return body;
}
} // namespace Dashboard
