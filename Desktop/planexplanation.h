#pragma once
#include "planallowance.h"
#include "quotadays.h"

namespace PlanAllowance {
// Compare the returned evidence to the reading that opened the dialog.
// A background update or expired reading retires just the affected window.
class Explanation final : public QDialog {
    Q_DISABLE_COPY_MOVE(Explanation)
    Q_DECLARE_TR_FUNCTIONS(Explanation)
    struct Window {
        int minutes;
        QJsonObject shown, reply;
        QLabel *body;
        bool pending = true;
    };
    QString key;
    QVector<Window> items;
    QTimer clock;
    DayHistory *days=new DayHistory;
    quint64 generation = 0;
    void render() {
        clock.stop();
        const auto ms=QDateTime::currentMSecsSinceEpoch(), now=ms/1000;
        qint64 next=0;
        for (const auto &item : std::as_const(items)) {
            const auto &row=item.reply;
            const auto account=row.value("account").toString();
            const auto deadline=row.value("explanationDisplay").toObject().value("validUntil").toInteger();
            const auto reading=Reading(item.shown,now);
            QString text;
            if (!reading.measured) text=reading.title;
            else if (item.pending) text=tr("Reading recorded usage…");
            else if (account!=key || row.value("state")!="fresh" || !QuotaPace::sameReading(item.shown,row))
                text=tr("No matching observation in recorded history.");
            else {
                text=QuotaPace::explanation(row,now);
                if (text.isEmpty()) text=tr("No current explanation for this observation.");
                else {
                    text+="\n"+reading.observation();
                    const auto usual=QuotaPace::pattern(row,now);
                    if (!usual.isEmpty()) text+="\n\n"+QuotaPace::evidence(row,now);
                    for (const auto at : {deadline,QuotaPace::validUntil(row),QuotaPace::validUntil(item.shown),
                                           usual.value("validUntil").toInteger()})
                        if (at>now && (!next || at<next)) next=at;
                }
            }
            item.body->setText(text);
        }
        if (next) clock.start(int(qMin<qint64>(next-now,3600)*1000-ms%1000));
    }
public:
    Explanation(QWidget *parent,const QString &account,const QString &name,
                const QJsonObject &five,const QJsonObject &week) : QDialog(parent),key(account) {
        setWindowTitle(tr("Allowance history and changes · %1").arg(name));
        setObjectName("planExplanation");
        auto *body=new QVBoxLayout(this);
        auto *scroll=new QScrollArea;
        scroll->setWidgetResizable(true);
        scroll->setFrameShape(QFrame::NoFrame);
        auto *page=new QWidget;
        auto *layout=new QVBoxLayout(page);
        layout->setContentsMargins(0,0,8,0);
        for (const int minutes : {300,10080}) {
            auto *card=new QFrame;
            card->setObjectName("chartBox");
            auto *box=new QVBoxLayout(card);
            auto *title=new QLabel(minutes==300 ? tr("Five-hour allowance") : tr("Weekly allowance"));
            title->setObjectName("chartTitle");
            box->addWidget(title);
            auto *details=new QLabel;
            details->setObjectName(minutes==300 ? "changeFive" : "changeWeek");
            details->setTextFormat(Qt::PlainText);
            details->setWordWrap(true);
            details->setSizePolicy(QSizePolicy::Ignored,QSizePolicy::Preferred);
            details->setTextInteractionFlags(Qt::TextSelectableByMouse|Qt::TextSelectableByKeyboard);
            box->addWidget(details);
            layout->addWidget(card);
            items.append({minutes,minutes==300 ? five : week,{},details});
        }
        layout->addStretch();
        scroll->setWidget(page);
        auto *tabs=new QTabWidget;
        tabs->setObjectName("planHistoryTabs");
        tabs->addTab(days,tr("Day history and forecast"));
        tabs->addTab(scroll,tr("Explain change"));
        body->addWidget(tabs,1);
        auto *buttons=new QDialogButtonBox(QDialogButtonBox::Close);
        connect(buttons,&QDialogButtonBox::rejected,this,&QDialog::reject);
        body->addWidget(buttons);
        clock.setSingleShot(true);
        clock.setTimerType(Qt::PreciseTimer);
        connect(&clock,&QTimer::timeout,this,&Explanation::render);
        render();
        resize(QSize(Dashboard::typeSize(690),Dashboard::typeSize(680)).boundedTo(screen()->availableGeometry().size()-QSize(30,60)));
    }
    quint64 revision() const { return generation; }
    bool observe(const QString &account,const QJsonObject &five,const QJsonObject &week) {
        if (account!=key) { reject(); return false; }
        bool dirty=false;
        for (auto &item : items) {
            const auto &next=item.minutes==300 ? five : week;
            if (QuotaPace::sameReading(item.shown,next) && item.shown.value("pace")==next.value("pace")) continue;
            item.shown=next;
            item.reply={};
            item.pending=true;
            dirty=true;
        }
        if (dirty) { ++generation; days->clear(tr("Updating daily history…")); render(); }
        return dirty;
    }
    void display(const QJsonObject &report,quint64 revision=0) {
        if (revision!=generation) return;
        const auto windows=report.value("windows").toArray();
        const auto history=report.value("days").toObject();
        bool hasHistory=false;
        for (auto &item : items) {
            item.pending=false;
            item.reply={};
            if (report.contains("error")) continue;
            for (const QJsonValue row : windows) {
                if (row["account"]!=key || row["minutes"].toInt()!=item.minutes) continue;
                if (!item.reply.isEmpty()) { item.reply={}; break; }
                item.reply=row.toObject();
            }
            const bool historical=history.value("historical").toBool();
            if (DayHistory::matches(history,item.reply,QDateTime::currentSecsSinceEpoch()) &&
                (historical || (!report.value("stale").toBool() && QuotaPace::sameReading(item.shown,item.reply))))
                hasHistory=true;
            if (report.value("stale").toBool()) item.reply={};
        }
        days->display(hasHistory ? history : QJsonObject{});
        render();
    }
};
} // namespace PlanAllowance
