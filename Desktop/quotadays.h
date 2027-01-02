#pragma once
#include "dashboardtheme.h"
#include "quotapace.h"
#include "quotaforecast.h"
#include <QtWidgets>

namespace PlanAllowance {
// Swift groups dates in the reporter's calendar and supplies the measured
// values, coverage and missing-data labels for both desktop views.
class DayHistory final : public QWidget {
    Q_DISABLE_COPY_MOVE(DayHistory)
    Q_DECLARE_TR_FUNCTIONS(DayHistory)
    QLabel *title = new QLabel, *note = new QLabel;
    QTabBar *mode = new QTabBar;
    QTableWidget *table = new QTableWidget;
    Forecast::Panel *outlook=new Forecast::Panel;
    QJsonObject data;
    QTimer clock;
    qint64 expires=0;

    void render() {
        clock.stop();
        const auto ms=QDateTime::currentMSecsSinceEpoch();
        if (expires>0 && ms/1000>=expires) {
            clear(tr("This reading expired. Open history again for updated observations."));
            return;
        }
        if (expires>0) clock.start(int(qMin<qint64>(expires-ms/1000,3600)*1000-ms%1000));
        const bool forecast=mode->currentIndex()==2;
        table->setVisible(!forecast);
        note->setVisible(!forecast);
        outlook->setVisible(forecast);
        if (forecast) {
            if (!outlook->widget()) outlook->display(data);
            return;
        }
        const bool weekly=mode->currentIndex()==1;
        const auto rows=data.value(weekly ? "weekdays" : "dates").toArray();
        table->setUpdatesEnabled(false);
        table->setHorizontalHeaderLabels({weekly ? tr("Weekday") : tr("Date"),tr("Use and coverage")});
        table->setRowCount(int(rows.size()));
        for (int i=0;i<rows.size();++i) {
            const auto row=rows.at(i).toObject();
            auto *label=new QTableWidgetItem(row.value("label").toString());
            QStringList values{row.value("value").toString(),row.value("detail").toString()};
            values.removeAll(QString());
            auto *value=new QTableWidgetItem(values.join('\n'));
            value->setToolTip(Qt::convertFromPlainText(value->text()));
            table->setItem(i,0,label);
            table->setItem(i,1,value);
        }
        table->setUpdatesEnabled(true);
    }
public:
    explicit DayHistory(QWidget *parent=nullptr) : QWidget(parent) {
        setObjectName("planDayHistory");
        auto *layout=new QVBoxLayout(this);
        layout->setContentsMargins(6,6,6,6);
        for (auto *label : {title,note}) {
            label->setWordWrap(true);
            label->setTextFormat(Qt::PlainText);
            label->setSizePolicy(QSizePolicy::Ignored,QSizePolicy::Preferred);
        }
        title->setObjectName("chartTitle");
        note->setObjectName("subtle");
        mode->setObjectName("planDayMode");
        mode->setAccessibleName(tr("Allowance history grouping"));
        mode->addTab(tr("Dates"));
        mode->addTab(tr("Weekday averages"));
        mode->addTab(tr("Forecast"));
        mode->setFocusPolicy(Qt::StrongFocus);
        mode->setUsesScrollButtons(true);
        table->setObjectName("planDayRows");
        table->setAccessibleName(tr("Daily allowance use and coverage"));
        table->setColumnCount(2);
        table->setWordWrap(true);
        table->setAlternatingRowColors(true);
        table->setShowGrid(false);
        table->setEditTriggers(QAbstractItemView::NoEditTriggers);
        table->setSelectionBehavior(QAbstractItemView::SelectRows);
        table->setSelectionMode(QAbstractItemView::SingleSelection);
        table->verticalHeader()->hide();
        table->verticalHeader()->setSectionResizeMode(QHeaderView::ResizeToContents);
        table->horizontalHeader()->setSectionResizeMode(0,QHeaderView::ResizeToContents);
        table->horizontalHeader()->setSectionResizeMode(1,QHeaderView::Stretch);
        table->setMinimumHeight(Dashboard::typeSize(165));
        layout->addWidget(title);
        layout->addWidget(mode);
        layout->addWidget(table,1);
        layout->addWidget(outlook,1);
        layout->addWidget(note);
        clock.setTimerType(Qt::PreciseTimer);
        clock.setSingleShot(true);
        connect(&clock,&QTimer::timeout,this,&DayHistory::render);
        connect(mode,&QTabBar::currentChanged,this,&DayHistory::render);
        clear(tr("Reading daily history…"));
    }
    static bool matches(const QJsonObject &days,const QJsonObject &window,qint64 now) {
        const auto at=days.value("asOf").toInteger();
        const auto minutes=days.value("minutes").toInt();
        if ((minutes!=300 && minutes!=10080) || minutes!=window.value("minutes").toInt() || at<=0) return false;
        if (days.value("historical").toBool())
            return at<=now && !days.contains("validUntil") && !days.contains("reset");
        const auto until=QuotaPace::validUntil(window);
        return at==window.value("observed").toInteger() && days.value("reset")==window.value("reset") &&
            at<=now+5 && until>now &&
            days.value("validUntil").toInteger()>now && days.value("validUntil").toInteger()<=until;
    }
    void clear(const QString &message) {
        clock.stop();
        data={};
        expires=0;
        title->setText(message);
        title->setToolTip({});
        table->setRowCount(0);
        table->hide();
        outlook->hide();
        outlook->clear();
        mode->hide();
        note->clear();
    }
    void display(const QJsonObject &days,qint64 until=0) {
        if (days.isEmpty()) { clear(tr("No recorded daily history for this allowance yet.")); return; }
        if (data!=days) {
            outlook->clear();
            table->setRowCount(0);
        }
        data=days;
        expires=days.value("validUntil").toInteger();
        if (until>0 && (!expires || until<expires)) expires=until;
        title->setText(days.value("title").toString(tr("Daily allowance history")));
        title->setToolTip(Qt::convertFromPlainText(title->text()));
        note->setText(days.value("detail").toString());
        mode->show();
        table->show();
        render();
    }
};
} // namespace PlanAllowance
