#pragma once

#include "../Desktop/machineextras.h"
#include <memory>

// The host picker and permission checks are exercised by the switcher tests.
// This fixture only switches between precomputed observations on one page.
namespace MachineExtrasPanels {
inline bool run() {
    using Panel=std::unique_ptr<QWidget>;
    int reads=0;
    const auto choose=[&reads](const QString &,const QString &){ ++reads; };
    const auto view=[&](const QString &area,const QString &page,const QByteArray &json) {
        const auto report=QJsonDocument::fromJson(json).object();
        return Panel(Dashboard::machineExtras(nullptr,area,page,report,choose));
    };
    auto lab=view("Local AI","Model lab",R"fixture({
      "tool":"lab","from":1800000000,"until":1800000180,"binSeconds":60,
      "rows":[{"timeline":[{"from":1800000000,"completed":1,"ttft-ms":0,"ttft-msKnown":1},
                            {"from":1800000120,"completed":0}]},{"timeline":[]}],
      "display":{"title":"Model lab","system":{"builds":[
        {"index":0,"label":"Build one","choices":[{"key":"completed","label":"Completions"},
          {"key":"ttft-ms","label":"First token"}],"panel":{"sections":[
          {"title":"Request percentiles","columns":["Measurement","P50"],"rows":[["First token","0"]]}]}},
        {"index":1,"label":"Build two","choices":[{"key":"completed","label":"Completions"}],
         "panel":{"notes":["No timing data in this build."]}}]}}
    })fixture");
    if (!lab) return false;
    auto *build=lab->findChild<QComboBox *>("machineLabBuild");
    auto *metric=lab->findChild<QComboBox *>("machineLabMetric");
    auto *timeline=lab->findChild<QWidget *>("machineLabTimeline");
    auto *percentiles=lab->findChild<QTableWidget *>("machineUsageTable");
    if (!build || build->count()!=2 || !metric || metric->count()!=2 || !timeline ||
        !percentiles || !percentiles->item(0,1) || percentiles->item(0,1)->text()!="0") return false;
    metric->setCurrentIndex(1);
    const auto observed=timeline->accessibleDescription();
    QKeyEvent next(QEvent::KeyPress,Qt::Key_Right,Qt::NoModifier);
    QApplication::sendEvent(timeline,&next);
    if (observed.isEmpty() || timeline->accessibleDescription()==observed) return false;
    build->setCurrentIndex(1);
    bool changed=false;
    for (auto *label:lab->findChildren<QLabel *>()) {
        if (label->text()=="No timing data in this build.") changed=true;
    }
    if (!changed || reads!=0) return false;
    auto incidents=view("Diagnostics","Incidents",R"fixture({
      "tool":"incidents","display":{"title":"Incidents",
        "rows":[{"title":"Findings"},{"note":"Process sample"},{"note":"Coverage unavailable"}],
        "system":{"findings":[
          {"title":"Process writes","state":"open","severity":"warning","observed":"0 B/s","baseline":"1 MB/s",
           "observedFraction":0,"baselineFraction":1},
          {"title":"Runtime failures","state":"open","severity":"review","observed":"2 failures","baseline":"—"}
        ]}}
    })fixture");
    if (!incidents) return false;
    auto *table=incidents->findChild<QTableWidget *>("machineIncidentTable");
    auto *current=incidents->findChild<QProgressBar *>("incidentObserved");
    auto *prior=incidents->findChild<QProgressBar *>("incidentBaseline");
    if (!table || !current || !prior || table->rowCount()!=2 || !table->item(1,3)) return false;
    table->setCurrentCell(1,0);
    if (!prior->isHidden() || !current->isHidden() || table->item(1,3)->text()!="—") return false;
    table->setCurrentCell(0,0);
    if (prior->isHidden() || current->isHidden() || prior->value()!=prior->maximum() || current->value()!=0) return false;
    auto shared=view("Diagnostics","Overview",R"fixture({
      "sharedReport":true,"display":{"title":"Diagnostics","system":{
        "links":[{"title":"Archive status","tool":"index status","group":""}],
        "sections":[{"title":"Recent and baseline medians","columns":["Signal","Status"],"rows":[["Runtime CPU","insufficient"]]}]
      }}
    })fixture");
    return shared && shared->findChild<QTableWidget *>("machineUsageTable") &&
        !shared->findChild<QPushButton *>("machineUsageExplore") && reads==0 &&
        !view("Settings","Settings",R"fixture({"display":{"rows":[]}})fixture");
}
} // namespace MachineExtrasPanels
