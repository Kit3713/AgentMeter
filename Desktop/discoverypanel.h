#pragma once

#include "engine.h"
#include <QtConcurrent/QtConcurrentRun>
#include <QtCore/QFutureWatcher>
#include <QtWidgets/QComboBox>
#include <QtWidgets/QHBoxLayout>
#include <QtWidgets/QLabel>
#include <QtWidgets/QPushButton>

class DiscoveryPanel final : public QWidget {
    Q_DISABLE_COPY_MOVE(DiscoveryPanel)
    Q_DECLARE_TR_FUNCTIONS(DiscoveryPanel)
public:
    explicit DiscoveryPanel(QWidget *parent = nullptr) : QWidget(parent)
    {
        auto *row = new QHBoxLayout(this);
        row->setContentsMargins(0, 0, 0, 0);
        auto *find = new QPushButton(tr("Find nearby reporters"), this);
        find->setObjectName("findReporters");
        find->setToolTip(tr("Browse AgentMeter names for three seconds on a private network. No connection or enrollment follows."));
        auto *status = new QLabel(tr("Browse advertised names on this network."), this);
        status->setObjectName("reporterDiscoveryStatus");
        status->setTextFormat(Qt::PlainText);
        status->setSizePolicy(QSizePolicy::Ignored, QSizePolicy::Preferred);
        status->setWordWrap(true);
        auto *aliases = new QComboBox(this);
        aliases->setObjectName("reporterAliases");
        aliases->setAccessibleName(tr("Unverified reporter names"));
        aliases->setToolTip(tr("Confirm aliases independently before configuring a trusted connection."));
        aliases->setSizeAdjustPolicy(QComboBox::AdjustToMinimumContentsLengthWithIcon);
        aliases->setMinimumContentsLength(8);
        aliases->hide();
        row->addWidget(find);
        row->addWidget(status, 2);
        row->addWidget(aliases, 1);

        auto *watcher = new QFutureWatcher<QJsonObject>(this);
        const auto browse = [find, aliases, status, watcher] {
            if (watcher->isRunning()) return;
            find->setEnabled(false);
            aliases->clear();
            aliases->hide();
            status->setText(tr("Looking for advertised names…"));
            watcher->setFuture(QtConcurrent::run([] {
                return Engine::query({"discover", "--seconds", "3", "--json"});
            }));
        };
        const auto showNames = [find, aliases, status, watcher] {
            find->setEnabled(true);
            const auto result = watcher->result();
            const auto names = result.value("names").toArray();
            status->setText(result.value("note").toString(tr("Local discovery unavailable.")));
            for (const auto &name : names) aliases->addItem(name.toString());
            aliases->setVisible(!names.isEmpty());
        };
        connect(find, &QPushButton::clicked, this, browse);
        connect(watcher, &QFutureWatcher<QJsonObject>::finished, this, showNames);
    }
};
