#pragma once

#include "../Desktop/dayhistory.h"
#include <atomic>
#include <memory>

namespace DayHistoryPanels {
inline bool bridge(QJsonObject context,const QString &folder) {
    if (context.isEmpty()) return false;
    context["fleetFolder"]=folder;
    for (const auto &scope : QStringList{"local","machine","fleet","missing"}) {
        QStringList args{"days","--days","7"};
        if (scope=="fleet") args<<"--fleet";
        if (scope=="machine" || scope=="missing") args<<"--machine"<<(scope=="machine" ? "test-node" : "absent-host");
        const auto response=Engine::query(args<<"--json",{},context);
        if (scope=="missing") {
            if (!response.contains("error") || response.contains("display")) return false;
            continue;
        }
        const auto display=response.value("display").toObject();
        if (display.value("dates").toArray().size()!=7 || display.value("weekdays").toArray().size()!=7 ||
            display.value("notes").toArray().isEmpty() || display.value("summary").toString().isEmpty() ||
            display.value("columns").toArray().first()!=(scope=="fleet" ? "Fleet":"Total") ||
            (scope=="machine" && response.value("hosts").toArray().first().toObject().value("host")!="test-node")) {
            qWarning()<<"Day history bridge assertion"<<scope;
            return false;
        }
    }
    return true;
}

inline QJsonObject report(bool fleet) {
    const QJsonArray columns=fleet ? QJsonArray{"Fleet","This computer","Studio","Build server"} :
        QJsonArray{"Total","Excl. cache","Cached","Output","Local AI"};
    QJsonArray dates, weekdays;
    const QStringList names{"Monday","Tuesday","Wednesday","Thursday","Friday","Saturday","Sunday"};
    for (int i=0;i<7;++i) {
        static constexpr int fixture[]{100,46,74,80,20,61,36};
        const bool absent=fleet && i==2;
        const auto amount=[i](int per){return QLocale::c().toString(per*fixture[i]);};
        const auto share=[i](int per){return per*fixture[i]/27400.0;};
        const int total=absent ? 222 : 274;
        const QJsonArray cells=fleet ? QJsonArray{amount(total),amount(86),absent ? QString("—") : amount(52),amount(136)} :
            QJsonArray{amount(274),amount(86),amount(188),amount(71),"0"};
        const QJsonArray bars=fleet ? QJsonArray{share(total),share(86),absent ? -1.0 : share(52),share(136)} :
            QJsonArray{share(274),share(86),share(188),share(71),0.0};
        QJsonObject row{{"label",QString("Dec %1").arg(27-i)},{"cells",cells},{"bars",bars},
            {"note",absent ? "One computer did not report." : "All selected computers reported."}};
        dates.append(row);
        row["label"]=names[6-i];
        weekdays.prepend(row);
    }
    return {{"display",QJsonObject{{"title","Recorded day history"},{"summary","7 dates with activity"},
        {"subtitle","Recorded usage · local dates"},{"columns",columns},{"dates",dates},{"weekdays",weekdays},
        {"notes",QJsonArray{"A dash marks unavailable data."}}}}};
}

inline bool run() {
    const auto fail=[](int line){qWarning()<<"Day history assertion at line"<<line;return false;};
    using Dialog=Dashboard::DayHistoryDialog;
    const auto wait=[](auto ready) {
        const QDeadlineTimer limit(5000);
        while (!ready() && !limit.hasExpired()) {
            QCoreApplication::processEvents(QEventLoop::AllEvents,10);
            QThread::msleep(2);
        }
        return ready();
    };
    for (const auto &target : QStringList{"",QString(32,'b'),"legacy-host","@fleet"}) {
        const bool fleet=target=="@fleet";
        const auto mode=fleet ? Dialog::Scope::Fleet : target.isEmpty() ? Dialog::Scope::Local : Dialog::Scope::Selected;
        auto count=std::make_shared<std::atomic<int>>(0);
        auto invalid=std::make_shared<std::atomic<bool>>(false);
        auto *owner=QThread::currentThread();
        Dialog dialog(nullptr,mode,target,"Fixture",[=](const QStringList &args)->QJsonObject {
            const int visit=++*count;
            QStringList expected{"days","--days",visit==1 ? "28" : visit==2 ? "7" : "84"};
            if (fleet) expected<<"--fleet";
            else if (!target.isEmpty()) expected<<"--machine"<<target;
            expected<<"--json";
            if (owner==QThread::currentThread() || args!=expected) *invalid=true;
            if (visit==4) return {{"error","Fixture became unavailable."}};
            return report(fleet);
        });
        auto *grid=dialog.findChild<QTableWidget *>("daysGrid");
        auto *period=dialog.findChild<QComboBox *>("daysPeriod");
        auto *group=dialog.findChild<QTabBar *>("daysMode");
        auto *reload=dialog.findChild<QPushButton *>("daysRefresh");
        if (!grid || !period || !group || !reload) return fail(__LINE__);
        dialog.show();
        const auto ready=[&]{return reload->isEnabled() && grid->rowCount()==7;};
        if (!wait(ready) || grid->columnCount()!=(fleet ? 4:5) || grid->verticalHeaderItem(0)->text()!="Dec 27" ||
            grid->horizontalHeaderItem(0)->text()!=(fleet ? "Fleet":"Total")) return fail(__LINE__);
        if (fleet && (grid->item(2,2)->text()!="—" || grid->item(2,2)->data(Qt::UserRole).toDouble()!=-1))
            return fail(__LINE__);
        const auto prefix=qEnvironmentVariable("AGENTMETER_TEST_VIEW");
        if (!prefix.isEmpty() && (fleet || target.isEmpty()) &&
            !dialog.grab().save(prefix+(fleet ? "-days-fleet.png":"-days-local.png"))) return fail(__LINE__);
        group->setCurrentIndex(1);
        if (grid->verticalHeaderItem(0)->text()!="Monday" || *count!=1) return fail(__LINE__);
        for (const auto *span : {"7","84"}) {
            period->setCurrentIndex(period->findData(span));
            if (grid->rowCount()!=0 || !wait(ready) || grid->verticalHeaderItem(0)->text()!="Monday") return fail(__LINE__);
        }
        reload->click();
        if (!wait([&]{return reload->isEnabled();}) || grid->rowCount() || grid->columnCount() ||
            *count!=4 || *invalid) return fail(__LINE__);
        dialog.reject();
    }
    return true;
}
} // namespace DayHistoryPanels
