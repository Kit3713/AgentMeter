#pragma once
#include "dashboardtheme.h"
#include <QtWidgets>

namespace Dashboard::Watchdogs {
inline QLabel *note(const QString &value) {
    auto *label=new QLabel(value);
    label->setTextFormat(Qt::PlainText);
    label->setObjectName("subtle");
    label->setSizePolicy(QSizePolicy::Ignored,QSizePolicy::Preferred);
    label->setWordWrap(true);
    return label;
}

inline QString providerName(const QString &id) {
    static const QMap<QString,QString> names{{"CX","Codex"},{"CC","Claude Code"},{"AGG","AG Gemini"},
        {"AGC","AG Claude/GPT"},{"GR","Grok"},{"LOCAL","Local AI"}};
    return names.value(id,id);
}

inline bool planMetric(const QString &key) {
    return key.startsWith("quota-") || key.startsWith("pace-");
}

// Both paths use the controller's typed metric catalog. Only the local form
// accepts a private label. A managed form returns arguments for review.
class Editor final : public QDialog {
    Q_DISABLE_COPY_MOVE(Editor)
    Q_DECLARE_TR_FUNCTIONS(Editor)
    const bool managed;
    QFormLayout *form=new QFormLayout;
    QComboBox *mode=new QComboBox, *metric=new QComboBox, *provider=new QComboBox;
    QComboBox *comparison=new QComboBox, *unit=new QComboBox;
    QLineEdit *name=nullptr, *threshold=new QLineEdit;
    QDoubleValidator *numbers=new QDoubleValidator(threshold);
    QCheckBox *sustained=new QCheckBox(tr("Require a sustained condition"));
    QSpinBox *amount=new QSpinBox;
    QHBoxLayout *duration=new QHBoxLayout;
    QWidget *limit=new QWidget;
    QLabel *rule=note({});
    QLabel *suffix=new QLabel;
    QLabel *providerLabel=new QLabel;
    QPushButton *submit=nullptr;
    bool condition() const { return mode->currentData()=="condition"; }
    bool thresholdRequired() const { return metric->currentData().toJsonObject().value("metric")!="inactive"; }
    bool timed() const { return !condition() || sustained->isChecked(); }
    void validate() {
        const auto selected=metric->currentData().toJsonObject();
        const bool valid=!condition() || (!selected.isEmpty() &&
            (!selected.value("requiresProvider").toBool() || !provider->currentData().toString().isEmpty()) &&
            (!thresholdRequired() || (!threshold->text().isEmpty() && threshold->hasAcceptableInput())));
        submit->setEnabled(valid && (!name || name->text().isEmpty() || name->hasAcceptableInput()));
    }
    void showRule() {
        form->setRowVisible(duration,timed());
        if (condition()) {
            if (!thresholdRequired()) rule->setText(tr("Alert when the selected provider has been inactive for this long."));
            else if (timed()) rule->setText(tr("Alert when the observed condition holds for the full duration."));
            else rule->setText(tr("Alert on the first qualifying measurement."));
            if (planMetric(metric->currentData().toJsonObject().value("metric").toString()))
                rule->setText(rule->text()+" "+tr("This checks the default plan. Named profiles are excluded."));
            if (metric->currentData().toJsonObject().value("metric").toString().startsWith("quota-left-"))
                rule->setText(rule->text()+" "+tr("Arm below your threshold to catch a refill. Only fresh balances on the default plan count.")
                              +(timed() ? QString() : " "+tr("A match can alert immediately.")));
        } else if (mode->currentData()=="heartbeat") {
            rule->setText(tr("Check in before the deadline. Each check-in starts the interval over."));
        } else rule->setText(tr("Alert when the countdown ends."));
        validate();
    }
    void chooseMetric() {
        const auto selected=metric->currentData().toJsonObject();
        providerLabel->setText(planMetric(selected.value("metric").toString()) ? tr("Default plan") : tr("Provider"));
        const auto providers=selected.value("providers").toArray();
        const auto previous=provider->currentData();
        const QSignalBlocker block(provider);
        provider->clear();
        if (!selected.value("requiresProvider").toBool()) provider->addItem(tr("All providers"),"");
        for (const auto &v : providers) provider->addItem(providerName(v.toString()),v.toString());
        const auto at=provider->findData(previous);
        if (at>=0) provider->setCurrentIndex(at);
        numbers->setRange(0,selected.value("maximum").toDouble(),selected.value("integer").toBool() ? 0 : 6);
        suffix->setText(selected.value("unit").toString());
        threshold->clear();
        if (selected.value("metric").toString().startsWith("quota-left-")) {
            comparison->setCurrentIndex(comparison->findData("--above"));
            threshold->setText("15");
        }
        const bool required=selected.value("requiresDuration").toBool();
        sustained->setChecked(required);
        sustained->setEnabled(!required);
        form->setRowVisible(metric,condition());
        form->setRowVisible(provider,condition() && !providers.isEmpty());
        form->setRowVisible(limit,condition() && thresholdRequired());
        form->setRowVisible(sustained,condition() && !required);
        showRule();
    }
public:
    Editor(QWidget *parent,const QJsonArray &catalog,bool remote,const QString &effect={})
        : QDialog(parent),managed(remote) {
        setObjectName("timerEditor");
        setWindowTitle(managed ? tr("Review a timer on this machine") : tr("New timer"));
        auto *layout=new QVBoxLayout(this);
        auto *scroll=new QScrollArea;
        scroll->setFrameShape(QFrame::NoFrame);
        scroll->setWidgetResizable(true);
        auto *page=new QWidget;
        page->setLayout(form);
        form->setContentsMargins(0,0,8,0);
        form->setRowWrapPolicy(QFormLayout::WrapLongRows);
        form->setFieldGrowthPolicy(QFormLayout::AllNonFixedFieldsGrow);
        if (!effect.isEmpty()) form->addRow(note(effect));
        mode->setObjectName("timerMode");
        mode->addItem(tr("Countdown"),"countdown");
        mode->addItem(tr("Heartbeat"),"heartbeat");
        metric->setObjectName("timerMetric");
        for (const auto &entry : catalog) {
            const auto item=entry.toObject();
            if (!item.value("metric").toString().isEmpty() && !item.value("title").toString().isEmpty())
                metric->addItem(item.value("title").toString(),item);
        }
        if (metric->count()) mode->addItem(tr("Watch a condition"),"condition");
        form->addRow(tr("Mode"),mode);
        if (!managed) {
            name=new QLineEdit;
            name->setObjectName("timerName");
            name->setPlaceholderText(tr("Optional · this computer only"));
            name->setValidator(new QRegularExpressionValidator(
                QRegularExpression("[A-Za-z0-9][A-Za-z0-9 _.-]{0,47}"),name));
            form->addRow(tr("Label"),name);
        }
        form->addRow(tr("Measurement"),metric);
        provider->setObjectName("timerProvider");
        providerLabel->setObjectName("timerProviderLabel");
        providerLabel->setBuddy(provider);
        form->addRow(providerLabel,provider);
        auto *values=new QHBoxLayout(limit);
        values->setContentsMargins(0,0,0,0);
        comparison->setObjectName("timerComparison");
        comparison->addItem(tr("Above"),"--above");
        comparison->addItem(tr("At least"),"--at-least");
        values->addWidget(comparison);
        numbers->setNotation(QDoubleValidator::StandardNotation);
        QLocale locale;
        locale.setNumberOptions(QLocale::RejectGroupSeparator);
        numbers->setLocale(locale);
        threshold->setObjectName("timerThreshold");
        threshold->setAccessibleName(tr("Threshold"));
        threshold->setValidator(numbers);
        threshold->setMinimumWidth(65);
        values->addWidget(threshold,1);
        suffix->setTextFormat(Qt::PlainText);
        values->addWidget(suffix);
        form->addRow(tr("Trigger"),limit);
        sustained->setObjectName("timerSustained");
        form->addRow(sustained);
        amount->setObjectName("timerAmount");
        amount->setAccessibleName(tr("Timer duration"));
        unit->setObjectName("timerUnit");
        unit->setAccessibleName(tr("Duration units"));
        unit->addItem(tr("Seconds"),"s");
        unit->addItem(tr("Minutes"),"m");
        unit->addItem(tr("Hours"),"h");
        unit->addItem(tr("Days"),"d");
        connect(unit,&QComboBox::currentIndexChanged,this,[this](int index){
            static constexpr int maxima[]={2592000,43200,720,30};
            if (index>=0 && index<4) amount->setRange(1,maxima[index]);
        });
        unit->setCurrentIndex(1);
        amount->setValue(15);
        duration->addWidget(amount,1);
        duration->addWidget(unit);
        form->addRow(tr("Duration"),duration);
        form->addRow(rule);
        scroll->setWidget(page);
        layout->addWidget(scroll);
        auto *buttons=new QDialogButtonBox(QDialogButtonBox::Ok|QDialogButtonBox::Cancel);
        submit=buttons->button(QDialogButtonBox::Ok);
        submit->setText(managed ? tr("Review") : tr("Set timer"));
        connect(buttons,&QDialogButtonBox::accepted,this,&QDialog::accept);
        connect(buttons,&QDialogButtonBox::rejected,this,&QDialog::reject);
        layout->addWidget(buttons);
        connect(mode,&QComboBox::currentIndexChanged,this,&Editor::chooseMetric);
        connect(metric,&QComboBox::currentIndexChanged,this,&Editor::chooseMetric);
        connect(sustained,&QCheckBox::toggled,this,&Editor::showRule);
        connect(provider,&QComboBox::currentIndexChanged,this,&Editor::validate);
        connect(threshold,&QLineEdit::textChanged,this,&Editor::validate);
        if (name) connect(name,&QLineEdit::textChanged,this,&Editor::validate);
        chooseMetric();
        resize(QSize(typeSize(500),typeSize(420)).boundedTo(screen()->availableGeometry().size()-QSize(30,60)));
    }
    QStringList arguments() const {
        if (!submit->isEnabled()) return {};
        QStringList args;
        if (timed()) args<<QString::number(amount->value())+unit->currentData().toString();
        if (mode->currentData()=="heartbeat") args<<"--heartbeat";
        if (condition()) {
            args<<"--watch"<<metric->currentData().toJsonObject().value("metric").toString();
            if (thresholdRequired()) {
                bool ok=false;
                const auto number=numbers->locale().toDouble(threshold->text(),&ok);
                if (!ok) return {};
                auto text=QString::number(number,'f',6);
                while (text.endsWith('0')) text.chop(1);
                if (text.endsWith('.')) text.chop(1);
                args<<comparison->currentData().toString()<<text;
            }
            if (!provider->currentData().toString().isEmpty()) args<<"--provider"<<provider->currentData().toString();
        }
        if (name && !name->text().trimmed().isEmpty()) args<<"--name"<<name->text().trimmed();
        return args;
    }
};
} // namespace Dashboard::Watchdogs
