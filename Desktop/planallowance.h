#pragma once

#include "dashboardtheme.h"
#include "glancemark.h"
#include "quotapace.h"
#include <QtWidgets>
#include <functional>

// A live allowance belongs to the selected plan, independently of the
// history dates and token filters displayed below it.
namespace PlanAllowance {
inline QString percentage(const QJsonValue &value)
{
    if (!value.isDouble()) return QStringLiteral("—");
    const QLocale locale;
    auto number = locale.toString(value.toDouble(),'f',4);
    while (number.endsWith(locale.zeroDigit())) number.chop(locale.zeroDigit().size());
    if (number.endsWith(locale.decimalPoint())) number.chop(locale.decimalPoint().size());
    return number+locale.percent();
}

struct Reading {
    QString used, left, title, detail, reset, source, checked, state;
    bool measured = false, uncapped = false;

    explicit Reading(const QJsonObject &window, qint64 now) {
        const auto expires = window.value("validUntil").toInteger();
        const auto resets = window.value("reset").toInteger();
        const auto observed = window.value("observed").toInteger();
        const auto status = window.value("state").toString();
        const bool current = (!expires || now<expires) && (!resets || now<resets) &&
                             (status.isEmpty() || status=="fresh" || status=="uncapped");
        uncapped = current && window.value("uncapped").toBool();
        measured = current && !uncapped && resets>now && window.value("remainingPct").isDouble();
        if (uncapped) {
            left = QObject::tr("Unlimited");
            title = QObject::tr("No five-hour cap");
            detail = QObject::tr("The weekly allowance applies.");
            source = window.value("plan").toString(QObject::tr("Weekly plan"));
        } else if (measured) {
            left = percentage(window.value("remainingPct"));
            used = percentage(window.value("usedPct"));
            reset = QLocale().toString(QDateTime::fromSecsSinceEpoch(resets),QLocale::ShortFormat);
            source = window.value("source").toString();
            if (observed>0) checked = QLocale().toString(QDateTime::fromSecsSinceEpoch(observed).time(),QLocale::ShortFormat);
            title = QuotaPace::headline(window,now);
            detail = QuotaPace::detail(window,now);
            const auto budget = QuotaPace::budget(window,now);
            if (!budget.isEmpty()) detail += "\n"+budget;
            if (title.isEmpty()) {
                title = QObject::tr("Pace unavailable");
                detail = QObject::tr("Waiting for recent readings from this window.");
            } else state = QuotaPace::pattern(window,now).value("state").toString(
                                window.value("pace").toObject().value("state").toString());
        } else {
            title = QObject::tr("No current reading");
            detail = QObject::tr("Check the plan connection in Quotas.");
        }
    }
    QColor tint() const {
        if (state=="projected" || state=="exhausted") return Dashboard::warning;
        if (state=="reset-first") return Dashboard::activeColor();
        return Dashboard::muted;
    }
    QString observation() const {
        QStringList parts;
        if (!source.isEmpty()) parts << source;
        if (!checked.isEmpty()) parts << QObject::tr("Checked %1").arg(checked);
        return parts.join(" · ");
    }
    QString summary() const {
        QStringList parts;
        if (measured) parts << QObject::tr("%1 left").arg(left);
        parts << title;
        if (!reset.isEmpty()) parts << QObject::tr("Resets %1").arg(reset);
        if (!observation().isEmpty()) parts << observation();
        return parts.join(" · ");
    }
};

class Strip final : public QWidget {
    Q_DISABLE_COPY_MOVE(Strip)
    Q_DECLARE_TR_FUNCTIONS(Strip)
    struct Window {
        QFrame *card;
        QLabel *allowance, *reset, *pace, *detail, *source;
        Dashboard::Glance::Bar *bar;
    };
    QHBoxLayout *pair = new QHBoxLayout;
    QLabel *caption = new QLabel;
    QPushButton *explain = new QPushButton(tr("History && changes…"));
    Window five, week;

    Window card(const QString &name) {
        auto *frame = new QFrame(this);
        frame->setObjectName("chartBox");
        frame->setSizePolicy(QSizePolicy::Ignored,QSizePolicy::Preferred);
        auto *body = new QVBoxLayout(frame);
        body->setContentsMargins(12,9,12,9);
        body->setSpacing(4);
        auto *head = new QHBoxLayout;
        body->addLayout(head);
        const auto label = [&](QBoxLayout *box,const QString &role,bool muted=false) {
            auto *item = new QLabel(frame);
            item->setObjectName("plan"+name+role);
            item->setTextFormat(Qt::PlainText);
            item->setSizePolicy(QSizePolicy::Ignored,QSizePolicy::Preferred);
            item->setWordWrap(true);
            if (muted) item->setProperty("allowanceNote",true);
            box->addWidget(item);
            return item;
        };
        auto *bar=new Dashboard::Glance::Bar(frame);
        body->addWidget(bar);
        Window view{frame,label(head,"Allowance"),label(head,"Reset",true),label(body,"Pace"),
                    label(body,"Evidence",true),label(body,"Source",true),bar};
        view.reset->setAlignment(Qt::AlignRight|Qt::AlignVCenter);
        head->setStretch(0,5);
        head->setStretch(1,6);
        body->addStretch();
        pair->addWidget(frame,1);
        return view;
    }
    static void showText(QLabel *label,const QString &value) {
        label->setText(value);
        label->setVisible(!value.isEmpty());
    }
    static void display(const Window &view,const QString &period,const Reading &reading) {
        auto title = period;
        if (reading.measured) title += tr(" · %1 left").arg(reading.left);
        showText(view.allowance,title);
        showText(view.reset,reading.reset.isEmpty() ? QString() : tr("Resets %1").arg(reading.reset));
        showText(view.pace,reading.title);
        const auto css = QStringLiteral("color:%1;font-weight:600;").arg(reading.tint().name());
        if (view.pace->styleSheet()!=css) view.pace->setStyleSheet(css);
        showText(view.detail,reading.detail);
        showText(view.source,reading.observation());
        view.card->setAccessibleName(period+" · "+reading.summary());
        view.card->setAccessibleDescription(reading.detail);
    }
    void fit() {
        if (!layout() || width()<1) return;
        const bool stacked=width()<Dashboard::typeSize(605);
        pair->setDirection(stacked ? QBoxLayout::TopToBottom : QBoxLayout::LeftToRight);
        for (const int index : {0,1}) if (pair->stretch(index)!=(stacked ? 0:1)) pair->setStretch(index,stacked ? 0:1);
        const int need=layout()->totalHeightForWidth(width());
        if (need>0 && minimumHeight()!=need) setMinimumHeight(need);
    }
protected:
    void resizeEvent(QResizeEvent *event) override {
        QWidget::resizeEvent(event);
        fit();
    }
public:
    explicit Strip(QWidget *parent=nullptr) : QWidget(parent), five(card("Five")), week(card("Week")) {
        setObjectName("planAllowance");
        setSizePolicy(QSizePolicy::Ignored,QSizePolicy::Maximum);
        auto *layout = new QVBoxLayout(this);
        layout->setSpacing(5);
        layout->setContentsMargins(0,0,0,0);
        auto *header = new QHBoxLayout;
        caption->setObjectName("planGuidance");
        caption->setTextFormat(Qt::PlainText);
        caption->setSizePolicy(QSizePolicy::Ignored,QSizePolicy::Preferred);
        caption->setWordWrap(true);
        header->addWidget(caption,1);
        explain->setObjectName("planExplain");
        explain->setToolTip(tr("See daily and weekday history and the activity behind allowance changes."));
        explain->hide();
        header->addWidget(explain);
        layout->addLayout(header);
        pair->setContentsMargins(0,0,0,0);
        pair->setSpacing(10);
        layout->addLayout(pair);
    }
    void onExplain(std::function<void()> open) {
        connect(explain,&QPushButton::clicked,this,std::move(open));
        explain->show();
    }
    void set(const QString &account,const QJsonObject &shortWindow,const QJsonObject &longWindow,qint64 now) {
        setAccessibleName(tr("Current plan allowance for %1 on this computer").arg(account));
        const Reading shortReading(shortWindow,now), longReading(longWindow,now);
        const auto index=Accounts::index(account);
        const int kind=index<0 ? (account=="Grok" ? 4 : -1) : Accounts::all().at(index).kind;
        five.bar->set(kind,shortReading.measured ? shortWindow["remainingPct"].toDouble(-1) : -1);
        week.bar->set(kind,longReading.measured ? longWindow["remainingPct"].toDouble(-1) : -1);
        display(five,tr("5h"),shortReading);
        display(week,tr("Weekly"),longReading);
        auto guidance = QuotaPace::guidance(shortWindow,now);
        if (guidance.isEmpty()) guidance=QuotaPace::guidance(longWindow,now);
        const auto title = guidance.value("title").toString();
        auto heading=title.isEmpty() ? tr("Plan allowance") : tr("Plan outlook · %1").arg(title);
        const auto warning=guidance.value("recentWarning").toString();
        if (!warning.isEmpty()) heading+="\n"+warning;
        caption->setText(heading);
        caption->setAccessibleDescription(guidance.value("detail").toString());
        caption->setToolTip(Qt::convertFromPlainText(caption->accessibleDescription()));
        explain->setAccessibleName(tr("Day history and allowance changes for %1").arg(account));
        fit();
    }
};
} // namespace PlanAllowance
