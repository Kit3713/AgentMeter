#pragma once
#include <QtWidgets>

// Comparison and widget values arrive with the background Swift projection.
// Rendering this table never opens an archive or reprices a host's usage.
class CostComparison final : public QTableWidget {
    Q_DISABLE_COPY_MOVE(CostComparison)
    QJsonObject displayed;

public:
    CostComparison() {
        horizontalHeader()->setSectionResizeMode(QHeaderView::Stretch);
        horizontalHeader()->setMinimumSectionSize(95);
        verticalHeader()->hide();
        verticalHeader()->setDefaultSectionSize(26);
        setEditTriggers(QAbstractItemView::NoEditTriggers);
        setAlternatingRowColors(true);
        setMinimumHeight(160);
        setMaximumHeight(265);
        setAccessibleName("Local usage at Claude API prices in USD");
        hide();
    }

    void load(const QJsonObject &comparison) {
        const auto periods = comparison.value("periods").toArray();
        const auto rates = comparison.value("ratesPerMillion").toArray();
        if (periods.isEmpty() || rates.isEmpty()) { hide(); return; }
        if (displayed == comparison) { show(); return; }
        displayed = comparison;
        clearContents();
        QStringList headings = {"Claude API equivalent"};
        for (const QJsonValue period : periods) headings.append(period["period"].toString());
        setColumnCount(int(headings.size()));
        setHorizontalHeaderLabels(headings);
        horizontalHeader()->setSectionResizeMode(0,QHeaderView::ResizeToContents);
        static const QStringList keys = {"total","input","cached","output","records","longPrompts",
                                         "longInput","longCached","longOutput"};
        static const QStringList titles = {"Total tokens","Fresh input","Cache reads","Output","Requests",
                                           "Long prompts","Long · fresh input","Long · cache reads","Long · output"};
        const int count = int(rates.size());
        setRowCount(count + int(keys.size()));
        for (int i = 0; i < rowCount(); ++i) {
            const auto title = i < count ? rates.at(i)["model"].toString() : titles.at(i-count);
            auto *label = new QTableWidgetItem(title);
            setItem(i,0,label);
            if (i < count) {
                const auto rate = rates.at(i);
                label->setToolTip(QString("USD per million   ·   Input %1   ·   Cache %2   ·   Output %3")
                    .arg(rate["input"].toDouble()).arg(rate["cached"].toDouble()).arg(rate["output"].toDouble()));
                label->setData(Qt::AccessibleDescriptionRole,label->toolTip());
            }
            for (int j = 0; j < periods.size(); ++j) {
                const auto row = periods.at(j);
                auto *cell = new QTableWidgetItem;
                cell->setTextAlignment(Qt::AlignRight | Qt::AlignVCenter);
                if (i < count) {
                    cell->setText(row["labels"][title].toString("—"));
                    const auto parts = row["components"][title];
                    if (parts.isObject()) {
                        cell->setToolTip(QString("USD   ·   Input %1   ·   Cache %2   ·   Output %3")
                            .arg(parts["input"].toDouble(),0,'f',6).arg(parts["cached"].toDouble(),0,'f',6)
                            .arg(parts["output"].toDouble(),0,'f',6));
                        cell->setData(Qt::AccessibleDescriptionRole,cell->toolTip());
                    }
                    cell->setForeground(QColor("#62d7c3"));
                } else {
                    const auto n = row[keys.at(i-count)];
                    cell->setText(n.isDouble() ? QLocale().toString(n.toInteger()) : QString("—"));
                }
                setItem(i,j+1,cell);
            }
        }
        setToolTip("Rates dated " + comparison.value("pricesChecked").toString() +
                   " · " + comparison.value("assumptions").toString());
        show();
    }
};
