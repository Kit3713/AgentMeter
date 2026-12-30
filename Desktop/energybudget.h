#pragma once

#include "dashboardtheme.h"
#include <QtWidgets>

// The values come from finance settings. Send only changes through the
// existing Swift preview, revision check and backup flow.
class EnergyBudgetEditor final : public QDialog {
    Q_DISABLE_COPY_MOVE(EnergyBudgetEditor)
    Q_DECLARE_TR_FUNCTIONS(EnergyBudgetEditor)
    struct Field {
        QLineEdit *input;
        QString option, previous;
    };
    QVector<Field> fields;
    QPushButton *preview = nullptr;
    QLineEdit *idle = nullptr, *load = nullptr;
    QLabel *warning = nullptr;

    static QString amount(double value,int places) {
        auto number=QString::number(value,'f',places);
        while (number.endsWith('0')) number.chop(1);
        if (number.endsWith('.')) number.chop(1);
        return number.replace(".",QLocale().decimalPoint());
    }
    QLineEdit *add(QFormLayout *form,const QString &title,const QString &option,const QString &key,
                   const QJsonObject &settings,int places,double minimum,double maximum) {
        const auto current=settings.value(key);
        auto *field=new QLineEdit;
        field->setObjectName("energy-"+key);
        field->setAccessibleName(title);
        field->setPlaceholderText(tr("Off"));
        field->setClearButtonEnabled(true);
        auto *validator=new QDoubleValidator(minimum,maximum,places,field);
        validator->setNotation(QDoubleValidator::StandardNotation);
        QLocale locale;
        locale.setNumberOptions(QLocale::RejectGroupSeparator);
        validator->setLocale(locale);
        field->setValidator(validator);
        if (current.isDouble()) field->setText(amount(current.toDouble(),places));
        else if (current.isObject() && current.toObject().value("limitCents").isDouble()) {
            const auto budget=current.toObject();
            field->setText(amount(budget.value("limitCents").toInteger()/100.,2));
            if (budget.value("warnPct").isDouble()) field->setToolTip(
                tr("Current warning threshold · %1%").arg(budget.value("warnPct").toDouble()));
        }
        fields.append({field,option,field->text()});
        form->addRow(title,field);
        connect(field,&QLineEdit::textChanged,this,&EnergyBudgetEditor::refresh);
        return field;
    }
    void refresh() {
        bool valid=true, changed=false;
        for (const auto &field : std::as_const(fields)) {
            if (field.input->text()==field.previous) continue;
            changed=true;
            if (!field.input->text().isEmpty() && !field.input->hasAcceptableInput()) valid=false;
        }
        if (idle && load) {
            const auto locale=idle->validator()->locale();
            const bool pair=(idle->text().isEmpty() && load->text().isEmpty()) ||
                (idle->hasAcceptableInput() && load->hasAcceptableInput() &&
                 locale.toDouble(idle->text())<locale.toDouble(load->text()));
            warning->setVisible(!pair);
            valid=valid && pair;
        }
        preview->setEnabled(valid && changed);
    }
public:
    explicit EnergyBudgetEditor(QWidget *parent,const QJsonObject &settings) : QDialog(parent) {
        setObjectName("energyBudgetEditor");
        setWindowTitle(tr("Energy budgets and power calibration"));
        auto *layout=new QVBoxLayout(this);
        auto *scroll=new QScrollArea;
        scroll->setWidgetResizable(true);
        scroll->setFrameShape(QFrame::NoFrame);
        auto *body=new QWidget;
        auto *content=new QVBoxLayout(body);
        content->setContentsMargins(0,0,8,0);
        content->setAlignment(Qt::AlignTop);
        scroll->setWidget(body);
        layout->addWidget(scroll);
        auto *note=new QLabel(tr("Set monthly limits for this computer. Clear a value to turn it off. Existing warning thresholds are preserved."));
        note->setWordWrap(true);
        content->addWidget(note);
        auto *form=new QFormLayout;
        form->setRowWrapPolicy(QFormLayout::WrapLongRows);
        form->setFieldGrowthPolicy(QFormLayout::AllNonFixedFieldsGrow);
        content->addLayout(form);
        add(form,tr("Energy (kWh)"),"--kwh-budget","monthlyKWhBudget",settings,6,0.000001,1e9);
        add(form,tr("Electricity cost (USD)"),"--electricity-budget","electricityBudget",settings,2,0.01,1e9);
        add(form,tr("Total local AI cost (USD)"),"--local-budget","localBudget",settings,2,0.01,1e9);
        add(form,tr("Electricity rate (USD/kWh)"),"--kwh-usd","usdPerKWh",settings,12,0,10000);
        if (settings.contains("idleWatts") && settings.contains("loadWatts")) {
            auto *title=new QLabel(tr("Optional power calibration"));
            title->setObjectName("chartTitle");
            form->addRow(title);
            auto *guide=new QLabel(tr("Use measured computer power at idle and full CPU load, excluding discrete GPU power. Estimates stay separate from recorded request energy. Clear both readings to remove calibration."));
            guide->setWordWrap(true);
            guide->setObjectName("subtle");
            form->addRow(guide);
            idle=add(form,tr("Idle power (W)"),"--idle-watts","idleWatts",settings,6,0.1,100000);
            load=add(form,tr("Full CPU load (W)"),"--load-watts","loadWatts",settings,6,0.1,100000);
            warning=new QLabel(tr("Enter both readings from 0.1 to 100,000 W, with full load higher than idle."));
            warning->setWordWrap(true);
            warning->setStyleSheet(QStringLiteral("color:%1;").arg(Dashboard::warning.name()));
            form->addRow(warning);
        }
        auto *buttons=new QDialogButtonBox(QDialogButtonBox::Ok|QDialogButtonBox::Cancel);
        preview=buttons->button(QDialogButtonBox::Ok);
        preview->setText(tr("Preview"));
        connect(buttons,&QDialogButtonBox::accepted,this,&QDialog::accept);
        connect(buttons,&QDialogButtonBox::rejected,this,&QDialog::reject);
        layout->addWidget(buttons);
        refresh();
        resize(QSize(Dashboard::typeSize(500),Dashboard::typeSize(idle ? 515 : 295))
               .boundedTo(screen()->availableGeometry().size()-QSize(30,60)));
    }
    QStringList changes() const {
        QStringList args{"set"};
        bool updatePower=false;
        for (const auto &field : fields)
            if ((field.input==idle || field.input==load) && field.input->text()!=field.previous) updatePower=true;
        for (const auto &field : fields) {
            const auto text=field.input->text();
            if (text==field.previous && !(updatePower && (field.input==idle || field.input==load))) continue;
            args << field.option << (text.isEmpty() ? QStringLiteral("off") : QString(text).replace(QLocale().decimalPoint(),"."));
        }
        return args;
    }
};
