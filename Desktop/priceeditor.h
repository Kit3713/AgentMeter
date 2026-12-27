#pragma once

#include "engine.h"
#include <QtConcurrent/QtConcurrentRun>
#include <QtWidgets>
#include <cmath>
#include <optional>
#include <utility>

class PriceEditorDialog final : public QDialog {
    Q_DISABLE_COPY_MOVE(PriceEditorDialog)
    QFormLayout *form = new QFormLayout(this);
    QComboBox *model = new QComboBox;
    QLabel *note = new QLabel;
    QDialogButtonBox *buttons = new QDialogButtonBox(QDialogButtonBox::Save | QDialogButtonBox::Cancel
                                                     | QDialogButtonBox::RestoreDefaults);
    QList<QLineEdit *> boxes;
    QJsonObject rates;
    QJsonArray blank;
    QString revision;
    std::optional<QString> displayed = std::nullopt;
    bool writing = false;

    static QString modelID(const QString &text) { return text.toLower().trimmed(); }

    void closeEvent(QCloseEvent *event) override {
        if (writing) event->ignore();
        else QDialog::closeEvent(event);
    }

    void enable(bool ready) {
        model->setEnabled(ready);
        for (auto *field : std::as_const(boxes)) field->setEnabled(ready);
        buttons->button(QDialogButtonBox::Save)->setEnabled(ready);
        buttons->button(QDialogButtonBox::RestoreDefaults)->setEnabled(ready);
    }
    void fill(const QString &id) {
        const auto key = modelID(id);
        if (displayed && *displayed == key) return;
        displayed = key;
        const auto row = rates.value(key).toArray(blank);
        for (int i = 0; i < boxes.size(); ++i)
            boxes.at(i)->setText(QString::number(row.at(i).toDouble(), 'g', 15));
    }
    void populate(const QJsonObject &response) {
        const auto fields = response.value("fields").toArray();
        rates = response.value("rates").toObject();
        blank = response.value("newRate").toArray();
        revision = response.value("revision").toString();
        if (fields.isEmpty() || fields.size() != blank.size() || revision.isEmpty()) {
            note->setText("Cannot read the price catalog.");
            return;
        }
        for (const auto &name : fields) {
            auto *field = new QLineEdit;
            field->setAccessibleName(name.toString());
            boxes.append(field);
            form->insertRow(int(boxes.size()), name.toString(), field);
        }
        model->addItems(rates.keys());
        fill(model->currentText());
        connect(model, &QComboBox::currentTextChanged, this, &PriceEditorDialog::fill);
        note->setText("Choose a model or type a new ID. Use a decimal point. A zero write rate bills ordinary input. "
                      "Use a zero threshold for flat pricing or −1 for the DeepSeek schedule. Dated revisions "
                      "take precedence. Reopen the app after editing to recalculate all history.");
        enable(true);
        model->setFocus();
    }
    void send(const QJsonObject &payload, bool reading) {
        writing = !reading;
        buttons->button(QDialogButtonBox::Cancel)->setEnabled(!writing);
        enable(false);
        note->setText(reading ? "Reading price settings…" : "Saving price settings…");
        auto *watcher = new QFutureWatcher<QJsonObject>(this);
        const auto finish = [this, watcher, reading] {
            const auto response = watcher->result();
            watcher->deleteLater();
            writing = false;
            buttons->button(QDialogButtonBox::Cancel)->setEnabled(true);
            if (response.contains("error")) {
                note->setText(response.value("error").toString());
                enable(!reading);
            } else if (reading) populate(response);
            else if (response.value("saved").toBool()) accept();
            else note->setText("Could not verify the saved price. Reopen the editor.");
        };
        connect(watcher, &QFutureWatcher<QJsonObject>::finished, this, finish);
        const auto query = [payload] { return Engine::query({"prices", "editor"}, payload); };
        watcher->setFuture(QtConcurrent::run(query));
    }
    void save(bool reset) {
        QJsonObject change = {{"action", reset ? "reset" : "save"}, {"revision", revision},
                              {"model", modelID(model->currentText())}};
        if (!reset) {
            QJsonArray numbers;
            for (const auto *field : std::as_const(boxes)) {
                bool converted = false;
                const auto value = field->text().toDouble(&converted);
                if (!converted || !std::isfinite(value)) {
                    note->setText("Enter a number in every field.");
                    return;
                }
                numbers.append(value);
            }
            change.insert("values", numbers);
        }
        send(change, false);
    }

public:
    // Escape calls reject directly. Once submitted, a local write cannot be canceled.
    void reject() override {
        if (!writing) QDialog::reject();
    }

    explicit PriceEditorDialog(QWidget *parent) : QDialog(parent) {
        setWindowTitle("API prices · USD per million text tokens");
        setAttribute(Qt::WA_DeleteOnClose);
        model->setEditable(true);
        model->setAccessibleName("Model ID");
        model->setInsertPolicy(QComboBox::NoInsert);
        model->setSizeAdjustPolicy(QComboBox::AdjustToMinimumContentsLengthWithIcon);
        model->setMinimumContentsLength(18);
        form->addRow("Model ID", model);
        note->setTextFormat(Qt::PlainText);
        note->setWordWrap(true);
        note->setMinimumWidth(380);
        form->addRow(note);
        form->addRow(buttons);
        connect(buttons, &QDialogButtonBox::accepted, this, [this] { save(false); });
        connect(buttons->button(QDialogButtonBox::RestoreDefaults), &QPushButton::clicked, this, [this] { save(true); });
        connect(buttons, &QDialogButtonBox::rejected, this, &QDialog::reject);
        send({{"action", "read"}}, true);
    }
};

inline void editPrices(QWidget *parent) {
    auto *dialog = new PriceEditorDialog(parent);
    dialog->open();
}
