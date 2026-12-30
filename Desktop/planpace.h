#pragma once

#include "quotapace.h"
#include <QtWidgets>
#include <functional>

namespace Dashboard {

// A plan groups two separately expiring windows. Managed reports present
// one window per row. Swift supplies the rate, title and evidence. The timer
// only updates observation age and retires readings.
class PlanPace final : public QLabel {
    Q_DISABLE_COPY_MOVE(PlanPace)
    QTableWidget *table;
    QTimer clock;
    QJsonArray entries;
    int column = -1;
    qint64 reportUntil = 0;
    bool grouped = false;
    QPointer<QPushButton> explain;

    QString selectedAccount() const {
        const auto index=table->currentRow();
        if (grouped || index<0 || index>=entries.size()) return {};
        const auto row=entries.at(index).toObject();
        const auto now=QDateTime::currentSecsSinceEpoch();
        const auto end=QuotaPace::validUntil(row);
        const auto minutes=row.value("minutes").toInt();
        if ((minutes!=300 && minutes!=10080) || reportUntil<=now || (end>0 && end<=now) ||
            !QuotaPace::explanation(row,now).isEmpty()) return {};
        const auto account=row.value("account").toString();
        static const QRegularExpression opaque("\\A[0-9a-f]{32}\\z");
        return opaque.match(account).hasMatch() ? account : QString();
    }

    static QString observed(qint64 at,qint64 now) {
        if (at<=0 || at>now+5) return {};
        const auto minutes=(now-at)/60;
        return minutes<1 ? tr("Observed <1 min ago") : tr("Observed %1 min ago").arg(minutes);
    }
    static QString reset(qint64 tick,qint64 now) {
        if (tick<=now) return {};
        const auto time=QDateTime::fromSecsSinceEpoch(tick);
        const auto when=time.date()==QDate::currentDate() ? QLocale().toString(time.time(),QLocale::ShortFormat)
                                                          : QLocale().toString(time,QLocale::ShortFormat);
        return tr("Resets %1").arg(when);
    }
    void selection() {
        const auto *cell=column<0 ? nullptr : table->item(table->currentRow(),column);
        setText(cell ? cell->data(Qt::AccessibleDescriptionRole).toString() : QString());
        if (explain) explain->setVisible(!selectedAccount().isEmpty());
    }
    void refresh() {
        clock.stop();
        if (column<0 || entries.size()!=table->rowCount()) return;
        const auto now=QDateTime::currentSecsSinceEpoch();
        qint64 next=0;
        const auto schedule=[&](qint64 at) {
            if (at>now && (!next || at<next)) next=at;
        };
        for (int i=0;i<entries.size();++i) {
            const auto row=entries.at(i).toObject();
            schedule(reportUntil);
            const auto windows=grouped ? row.value("windows").toArray() : QJsonArray{row};
            QStringList titles, evidence;
            if (!reportUntil || reportUntil>now) {
                const auto guidance=QuotaPace::guidance(row,now);
                if (!guidance.isEmpty()) {
                    QStringList description{guidance.value("title").toString(),guidance.value("detail").toString()};
                    description.removeAll(QString());
                    if (!description.isEmpty()) evidence << description.join(" · ");
                    schedule(guidance.value("validUntil").toInteger());
                    schedule(reportUntil);
                }
            }
            for (const auto &v : windows) {
                const auto window=v.toObject();
                schedule(QuotaPace::pattern(window,now).value("validUntil").toInteger());
                const auto until=QuotaPace::validUntil(window);
                const bool expired=(reportUntil>0 && reportUntil<=now) || (until>0 && until<=now);
                const auto span=window.value("minutes").toInt()==300 ? tr("5h") : tr("7d");
                const auto label=grouped ? span : window.value("label").toString();
                const bool uncapped=window.value("state")=="uncapped" || window.value("uncapped").toBool();
                const auto title=expired ? QString() : uncapped ? tr("No 5h cap") : QuotaPace::headline(window,now);
                const auto display=title.isEmpty() ?
                    (expired && window.contains("paceDisplay") ? tr("Reading expired") : QStringLiteral("—")) : title;
                titles << (grouped ? span+"  "+display : display);
                if (!expired && !grouped) {
                    const auto explanation=QuotaPace::explanation(window,now);
                    if (!explanation.isEmpty()) {
                        evidence << explanation;
                        schedule(window.value("explanationDisplay").toObject().value("validUntil").toInteger());
                    }
                }
                if (title.isEmpty()) {
                    if (expired && window.contains("paceDisplay"))
                        evidence << tr("%1 · A newer reading is needed.").arg(label);
                    continue;
                }
                schedule(until);
                schedule(reportUntil);
                const auto sample=window.value("observed").toInteger(window.value("pace").toObject().value("asOf").toInteger());
                const auto source=window.value("source").toString(row.value("pace").toObject().value("source").toString());
                QStringList facts{label,QuotaPace::detail(window,now),QuotaPace::budget(window,now)};
                facts.removeAll(QString());
                QStringList timing{source,observed(sample,now),reset(window.value("reset").toInteger(),now)};
                timing.removeAll(QString());
                if (!facts.isEmpty()) evidence << facts.join(" · ");
                if (!timing.isEmpty()) evidence << timing.join(" · ");
                if (sample>0) schedule(sample+(qMax<qint64>(0,now-sample)/60+1)*60);
            }
            auto *cell=table->item(i,column);
            if (!cell) {
                cell=new QTableWidgetItem;
                table->setItem(i,column,cell);
            }
            const auto text=titles.isEmpty() ? QStringLiteral("—") : titles.join('\n');
            const auto explanation=evidence.isEmpty() ? tr("No current estimate for this reading.") : evidence.join('\n');
            cell->setText(text);
            if (!grouped) {
                const auto account=row.value("account").toString(row.value("label").toString());
                cell->setData(Qt::UserRole,account.isEmpty() ? QString() :
                    account+"/"+QString::number(row.value("minutes").toInt()));
            }
            cell->setData(Qt::AccessibleDescriptionRole,explanation);
            cell->setToolTip(Qt::convertFromPlainText(text+"\n"+explanation));
        }
        selection();
        if (next && isVisible())
            clock.start(int(qBound(1LL,next*1000-QDateTime::currentMSecsSinceEpoch(),60000LL)));
    }
    void showEvent(QShowEvent *event) override { QLabel::showEvent(event); refresh(); }
    void hideEvent(QHideEvent *event) override { clock.stop(); QLabel::hideEvent(event); }
public:
    explicit PlanPace(QTableWidget *rows,QWidget *parent=nullptr) : QLabel(parent),table(rows) {
        setObjectName("planPaceEvidence");
        setAccessibleName(tr("Evidence for the selected estimate"));
        setTextFormat(Qt::PlainText);
        setTextInteractionFlags(Qt::TextSelectableByMouse|Qt::TextSelectableByKeyboard);
        setWordWrap(true);
        setAlignment(Qt::AlignLeft|Qt::AlignTop);
        setSizePolicy(QSizePolicy::Ignored,QSizePolicy::Preferred);
        clock.setSingleShot(true);
        clock.setTimerType(Qt::PreciseTimer);
        connect(&clock,&QTimer::timeout,this,&PlanPace::refresh);
        connect(rows,&QTableWidget::currentCellChanged,this,[this] { selection(); });
        hide();
    }
    void clearRows() {
        clock.stop();
        column=-1;
        entries={};
        clear();
        hide();
    }
    void onExplain(QPushButton *button,std::function<void(QString,int)> action) {
        explain=button;
        connect(button,&QPushButton::clicked,this,[this,action] {
            const auto key=selectedAccount();
            if (!key.isEmpty()) action(key,entries.at(table->currentRow()).toObject().value("minutes").toInt());
        });
        selection();
    }
    void display(const QJsonArray &rows,int at,bool plans,qint64 until=0) {
        entries=rows;
        column=at;
        grouped=plans;
        reportUntil=until;
        table->setHorizontalHeaderItem(column,new QTableWidgetItem(tr("At current pace")));
        refresh();
        show();
    }
};
}
