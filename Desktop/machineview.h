#pragma once

#include "dashboardtheme.h"
#include "timerpanel.h"
#include <QtWidgets>
#include <functional>

// These are projections prepared on the controller by the Swift engine.
// The menu holds identity only. Every activation resolves it against the
// current inventory, including the case where an old reporter has no ID.
namespace Dashboard {
inline bool sameMachine(const QJsonObject &a, const QJsonObject &b) {
    return !a.value("host").toString().isEmpty() && a.value("host")==b.value("host") &&
           !a.value("selectionKey").toString().isEmpty() && a.value("selectionKey")==b.value("selectionKey") &&
           a.value("machineID")==b.value("machineID");
}

inline bool sameRoute(const QJsonObject &a, const QJsonObject &b) {
    if (!sameMachine(a,b)) return false;
    for (const auto *field : {"mode","connection","controlRoute","readRoute","enrolled","role","platform"})
        if (a.value(field)!=b.value(field)) return false;
    return true;
}

// Live consent is scoped to one visit. The active panel may be replaced
// when the user navigates. No permission or preference is persisted.
struct MachineVisit {
    QDeadlineTimer deadline{0};
    bool cachedOnly = false;
    void stop() { deadline = QDeadlineTimer(0); }
    void start() { cachedOnly=false; deadline = QDeadlineTimer(15*60*1000); }
    bool active() const { return !cachedOnly && !deadline.hasExpired(); }
};

inline QString machineName(const QJsonObject &row) {
    return row.value("local").toBool() ? QObject::tr("This computer") :
        row.value("label").toString(row.value("host").toString());
}
inline QString machineDetail(const QJsonObject &row) {
    return row.value("detail").toString(row.value("state").toString());
}
inline QJsonObject localMachine() {
    return {{"host","@local"},{"selectionKey","@local"},{"local",true},{"label","This computer"}};
}

// The reporter's wait proof expires before a general machine heartbeat.
inline bool activeWait(const QJsonObject &item,qint64 now=QDateTime::currentSecsSinceEpoch()) {
    const auto observed=item.value("observed").toInteger(), until=item.value("validUntil").toInteger();
    const auto count=item.value("count").toInt();
    return item.value("state")=="current" && count>0 && count<=65536 &&
           observed>0 && observed<=now+5 && until>observed && until<=observed+91 && now<until &&
           !item.value("summary").toString().isEmpty();
}

class MachineOverview final : public QWidget {
    Q_DISABLE_COPY_MOVE(MachineOverview)
    Q_DECLARE_TR_FUNCTIONS(MachineOverview)
    QVBoxLayout *rows = new QVBoxLayout(this);
    static QLabel *line(const QString &text, const QString &style) {
        auto *label = new QLabel;
        label->setObjectName(style);
        label->setTextFormat(Qt::PlainText);
        label->setWordWrap(true);
        label->setSizePolicy(QSizePolicy::Ignored,QSizePolicy::Preferred);
        label->setText(text);
        return label;
    }
public:
    std::function<void(const QJsonObject &)> open;
    std::function<void(const QJsonObject &)> openWaiting;
    std::function<void(const QJsonObject &)> openTimers;
    std::function<void(const QJsonObject &)> openSecurity;
    explicit MachineOverview(QWidget *parent=nullptr) : QWidget(parent) {
        setObjectName("machineOverview");
        rows->setContentsMargins(0,0,0,0);
        rows->setSpacing(10);
        rows->setAlignment(Qt::AlignTop);
    }

    void display(const QJsonArray &inventory, const QString &local, const QString &issue) {
        QString focus;
        while (auto *item=rows->takeAt(0)) {
            auto *old=item->widget();
            if (old && old->isAncestorOf(QApplication::focusWidget())) focus=old->property("key").toString();
            if (old) { old->hide(); old->deleteLater(); }
            delete item;
        }
        if (!issue.isEmpty()) rows->addWidget(line(issue,"subtle"));
        for (const auto &value : inventory) {
            const auto row=value.toObject();
            const bool here=row.value("local").toBool();
            auto *card=new QFrame;
            card->setObjectName("chartBox");
            card->setProperty("key",row.value("selectionKey").toString());
            auto *box=new QHBoxLayout(card);
            box->setContentsMargins(16,12,14,12);
            auto *info=new QVBoxLayout;
            info->setSpacing(4);
            auto name=machineName(row);
            const auto platform=row.value("platform").toString();
            auto *title=line(name+(here && !platform.isEmpty() ? "   ·   "+platform : QString()),"chartTitle");
            auto font=title->font();
            font.setWeight(QFont::DemiBold);
            title->setFont(font);
            info->addWidget(title);
            const auto detail=machineDetail(row);
            if (!detail.isEmpty()) info->addWidget(line(detail,"subtle"));
            const auto summary=here ? local : row.value("overview").toString();
            if (!summary.isEmpty()) info->addWidget(line(summary,"machineReadings"));
            box->addLayout(info,1);
            const auto wait=row.value("waiting").toObject();
            const auto now=QDateTime::currentSecsSinceEpoch();
            const auto clocks=row.value("timers").toObject();
            const auto until=row.value("freshUntil").toInteger();
            const bool past=!here && (!row.value("fresh").toBool() || until<=now);
            const Watchdogs::Summary timers(clocks,past,now);
            if (timers.available && (timers.active || timers.expired)) {
                auto *state=line(tr("Timers · %1").arg(timers.text()),"timerOverview");
                if (timers.due()) state->setStyleSheet(QStringLiteral("color:%1;").arg(warning.name()));
                info->addWidget(state);
                const auto cutoff=timers.next>now && (here || timers.next<until) ? timers.next : until;
                if (!past && cutoff>now) QTimer::singleShot(std::chrono::seconds(cutoff-now),Qt::PreciseTimer,state,[state,clocks] {
                    state->setStyleSheet({});
                    state->setText(tr("Timers · %1").arg(Watchdogs::Summary(clocks,true).text()));
                });
            }
            if ((here || row.value("state")=="fresh") && activeWait(wait,now)) {
                auto *pending=new QPushButton(wait.value("summary").toString());
                pending->setObjectName("openMachineWaits");
                pending->setAccessibleName(name+" · "+wait.value("summary").toString());
                pending->setToolTip(tr("Show waiting sessions on %1").arg(name));
                pending->setProperty("host",row.value("host").toString());
                connect(pending,&QPushButton::clicked,this,[this,row,wait] {
                    if (openWaiting && activeWait(wait)) openWaiting(row);
                });
                QTimer::singleShot(int(wait.value("validUntil").toInteger()-now)*1000,
                                   Qt::PreciseTimer,pending,&QWidget::hide);
                box->addWidget(pending,0,Qt::AlignVCenter);
            } else title->setToolTip(wait.value("state")=="current" && wait.value("count").toInt()>0
                ? tr("Wait report expired"):wait.value("summary").toString(tr("Wait status unavailable")));
            auto *view=new QPushButton(tr("Open"));
            view->setObjectName("openMachine");
            view->setAccessibleName(tr("Open %1").arg(name));
            view->setProperty("host",row.value("host").toString());
            view->setCursor(Qt::PointingHandCursor);
            connect(view,&QPushButton::clicked,this,[this,row] { if (open) open(row); });
            auto *controls=new QVBoxLayout;
            controls->setAlignment(Qt::AlignVCenter);
            controls->addWidget(view);
            if (openSecurity) {
                // Keep notice states and authentication out of the overview.
                auto *security=new QPushButton(tr("Security"));
                security->setObjectName("openMachineSecurity");
                security->setAccessibleName(tr("Security and privacy for %1").arg(name));
                security->setToolTip(tr("Open Security & Privacy for %1. Review private alerts there.").arg(name));
                security->setProperty("host",row.value("host").toString());
                security->setCursor(Qt::PointingHandCursor);
                connect(security,&QPushButton::clicked,this,[this,row] { if (openSecurity) openSecurity(row); });
                controls->addWidget(security);
            }
            if (openTimers && (here || (row.value("mode")=="managed" && row.value("enrolled").toBool()))) {
                auto *button=new QPushButton(tr("Timers…"));
                button->setObjectName("openMachineTimers");
                button->setAccessibleName(tr("Timers for %1").arg(name));
                button->setProperty("host",row.value("host").toString());
                button->setToolTip(here ? tr("View and set timers on this computer.") :
                    tr("Read timers for %1 with a timers grant. Changes require separate review.").arg(name));
                connect(button,&QPushButton::clicked,this,[this,row] { if (openTimers) openTimers(row); });
                controls->addWidget(button);
            }
            box->addLayout(controls);
            rows->addWidget(card);
            if (!focus.isEmpty() && focus==card->property("key").toString()) view->setFocus();
        }
        if (inventory.size()==1 && issue.isEmpty())
            rows->addWidget(line(tr("Use Connections and details to add a reporter or choose a reports folder."),"subtle"));
    }
};
}
