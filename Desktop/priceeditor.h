#pragma once
#include <QtWidgets>
#include <cmath>
#include "prices.h"
inline void editPrices(QWidget *parent) {
    QDialog dialog(parent);
    dialog.setWindowTitle("API prices · USD per million text tokens");
    auto form=new QFormLayout(&dialog);
    auto model=new QComboBox;
    model->setEditable(true);
    model->setInsertPolicy(QComboBox::NoInsert);
    bool ok=false;
    auto saved=Prices::read(&ok);
    if (!ok) {QMessageBox::warning(parent,"Check prices","Cannot safely read ~/.agentmeter/prices.json");return;}
    auto catalog=Prices::catalog(saved);
    model->addItems(catalog.keys());
    form->addRow("Model ID",model);
    QList<QLineEdit*> boxes;
    for (auto label : Prices::fields) {
        auto field=new QLineEdit;
        boxes<<field;
        form->addRow(label,field);
    }
    auto set=[&](QString id) {
        auto row=catalog.value(id).toArray();
        if (row.isEmpty()) row=QJsonArray{0,0,0,0,0,0,1,1};
        for (int i=0;i<boxes.size();i++) boxes[i]->setText(QString::number(row[i].toDouble(),'g',15));
    };
    set(model->currentText());
    QObject::connect(model,&QComboBox::currentTextChanged,&dialog,set);
    auto note=new QLabel("Choose a model or type a new ID. Zero write price bills ordinary input. Tier above uses input tokens. Use 0 for flat rates or −1 for DeepSeek hours. Restart after edits to recalculate history.");
    note->setWordWrap(true);
    note->setMinimumWidth(380);
    form->addRow(note);
    auto buttons=new QDialogButtonBox(QDialogButtonBox::Save|QDialogButtonBox::Cancel|QDialogButtonBox::RestoreDefaults);
    form->addRow(buttons);
    auto save=[&](bool reset) {
        auto id=model->currentText().toLower().trimmed();
        auto rows=Prices::read(&ok);
        if (!ok || rows!=saved) {note->setText("File changed. Reopen the editor.");return;}
        if (reset) rows.remove(id);
        else {
            QJsonArray numbers;
            for (auto box : boxes) {
                bool converted=false;
                auto v=box->text().toDouble(&converted);
                if (!converted || !std::isfinite(v)) {note->setText("Enter a number in every field.");return;}
                numbers.append(v);
            }
            if (!Prices::valid(id,numbers)) {note->setText("Check model ID, nonnegative prices, integer threshold and positive multipliers.");return;}
            rows[id]=numbers;
        }
        QSaveFile file(Prices::path());
        auto bytes=QJsonDocument(rows).toJson(QJsonDocument::Compact);
        if (rows.size()>512 || !QDir().mkpath(QFileInfo(file.fileName()).absolutePath()) ||
            !file.open(QIODevice::WriteOnly) || file.write(bytes)!=bytes.size() || !file.commit()) {
            note->setText("Unable to save the override file.");return;
        }
        dialog.accept();
    };
    QObject::connect(buttons,&QDialogButtonBox::accepted,&dialog,[&]{save(false);});
    QObject::connect(buttons->button(QDialogButtonBox::RestoreDefaults),&QPushButton::clicked,&dialog,[&]{save(true);});
    QObject::connect(buttons,&QDialogButtonBox::rejected,&dialog,&QDialog::reject);
    dialog.exec();
}
