#pragma once

#include "analyticspanel.h"
#include "executionpanel.h"
#include "financepanel.h"
#include "fleetcontrol.h"
#include "incidentspanel.h"
#include "labpanel.h"
#include "storagepanel.h"
#include <QtWidgets>
#include <functional>
#include <utility>

namespace Dashboard {

enum class Page {
    Agents, Execution, History, Analytics, Quotas, Costs, Performance, Storage, IO,
    Local, Lab, Machines, Management, Diagnostics, Incidents, Security,
};

struct Destination {
    Page page;
    const char *title;
};

struct Section {
    const char *name;
    QList<Destination> tabs;
};

// The sidebar, section selector, shortcuts and deep links share these routes.
// The first tab is the landing view when a sidebar entry is activated.
inline const QList<Section> &sections()
{
    static const QList<Section> items = {
        {"Activity", {{Page::Agents, "Agents"}, {Page::Execution, "Execution tree"}}},
        {"Usage", {{Page::History, "History"}, {Page::Analytics, "Analytics"},
                   {Page::Quotas, "Quotas"}, {Page::Costs, "Costs"}}},
        {"Performance", {{Page::Performance, "Performance"}}},
        {"Storage", {{Page::Storage, "Overview"}, {Page::IO, "Live I/O"}}},
        {"Local AI", {{Page::Local, "Overview"}, {Page::Lab, "Model lab"}}},
        {"Fleet", {{Page::Machines, "Machines"}, {Page::Management, "Management"}}},
        {"Diagnostics", {{Page::Diagnostics, "Overview"}, {Page::Incidents, "Incidents"}}},
        {"Security & Privacy", {{Page::Security, "Security & Privacy"}}},
    };
    return items;
}

inline int sectionOf(Page page)
{
    const auto &items = sections();
    for (int i = 0; i < items.size(); ++i)
        for (const auto &entry : items.at(i).tabs)
            if (entry.page == page) return i;
    Q_UNREACHABLE();
}

// Keep the familiar direct shortcuts to all six tools, even when a different
// section is visible. The compact picker is a second view of the same tabs.
class SectionTabs final : public QWidget {
    Q_DISABLE_COPY_MOVE(SectionTabs)
    QTabBar *tabs = new QTabBar(this);
    QComboBox *chooser = new QComboBox(this);
    int section = -1;
    bool fitting = false;

    void fit()
    {
        // Showing a child can synchronously activate the toolbar's layout
        // and resize us. Hiding that child before show() returns can leave
        // both selectors visible. Finish this switch before fitting again.
        if (fitting) return;
        const QScopedValueRollback<bool> guard(fitting, true);
        const bool compact = tabs->sizeHint().width() > width();
        const bool restoreFocus = tabs->hasFocus() || chooser->hasFocus();
        tabs->setVisible(!compact);
        chooser->setVisible(compact);
        if (!compact) {
            // Resizing a newly populated QTabBar can change the first and
            // last tab's style margins. Ask for the final hint after that
            // resize, while the selector still owns its toolbar space.
            layout()->activate();
            if (tabs->width() < tabs->sizeHint().width()) {
                tabs->updateGeometry();
                layout()->activate();
            }
        }
        if (restoreFocus) (compact ? static_cast<QWidget *>(chooser) : tabs)->setFocus();
        if (compact != (tabs->sizeHint().width() > width()))
            QMetaObject::invokeMethod(this, &SectionTabs::fit, Qt::QueuedConnection);
    }
    void select(int index)
    {
        if (section < 0 || index < 0 || index >= chooser->count()) return;
        const auto page = static_cast<Page>(chooser->itemData(index).toInt());
        if (page == Page::Diagnostics && diagnosticActivated) diagnosticActivated(index);
        else if (activated) activated(page);
    }

public:
    std::function<void(Page)> activated;
    std::function<void(int)> diagnosticActivated;
    explicit SectionTabs(QWidget *parent = nullptr) : QWidget(parent)
    {
        auto *row = new QHBoxLayout(this);
        row->setContentsMargins(0, 0, 0, 0);
        tabs->setObjectName("dashboardTabs");
        tabs->setProperty("segmented",true);
        tabs->setExpanding(false);
        tabs->setDrawBase(false);
        tabs->setUsesScrollButtons(false);
        tabs->setFocusPolicy(Qt::StrongFocus);
        chooser->setObjectName("dashboardChooser");
        chooser->setSizeAdjustPolicy(QComboBox::AdjustToMinimumContentsLengthWithIcon);
        chooser->setMinimumContentsLength(6);
        chooser->setMaximumWidth(240);
        row->addWidget(tabs);
        row->addWidget(chooser);
        row->addStretch();
        setSizePolicy(QSizePolicy::Ignored, QSizePolicy::Fixed);
        connect(tabs, &QTabBar::currentChanged, this, &SectionTabs::select);
        connect(chooser, &QComboBox::currentIndexChanged, this, &SectionTabs::select);
    }

    void display(Page page, int view = 0)
    {
        const QSignalBlocker quietTabs(tabs), quietChooser(chooser);
        const auto next = sectionOf(page);
        const auto &entry = sections().at(next);
        if (next != section) {
            section = next;
            const auto name = QString::fromLatin1(entry.name) + tr(" views");
            tabs->setAccessibleName(name);
            chooser->setAccessibleName(name);
            while (tabs->count()) tabs->removeTab(0);
            chooser->clear();
            const auto add = [this](Page route, const QString &title) {
                // A tab interprets '&' as a keyboard mnemonic. The compact
                // chooser and assistive technology use the unescaped label.
                const int index = tabs->addTab(QString(title).replace('&', "&&"));
                tabs->setAccessibleTabName(index, title);
                tabs->setTabToolTip(index, title);
                chooser->addItem(title, static_cast<int>(route));
            };
            for (const auto &tab : entry.tabs) {
                add(tab.page, QString::fromLatin1(tab.title));
                // Three views share one authorized Diagnostics report.
                if (tab.page == Page::Diagnostics) {
                    add(tab.page, tr("Update Center"));
                    add(tab.page, tr("System & drivers"));
                }
            }
        }
        const int selected = page == Page::Diagnostics ? qBound(0, view, 2) : chooser->findData(static_cast<int>(page));
        tabs->setCurrentIndex(selected);
        chooser->setCurrentIndex(selected);
        chooser->setToolTip(chooser->currentText());
        // Invalidate the old section's cached size before fitting. A
        // queued update can run before the parent toolbar has reflowed.
        tabs->updateGeometry();
        setVisible(tabs->count() > 1);
        fit();
    }

    void advance(int delta)
    {
        const int count = tabs->count();
        if (count > 1) select((tabs->currentIndex() + delta + count) % count);
    }

protected:
    void resizeEvent(QResizeEvent *event) override
    {
        QWidget::resizeEvent(event);
        fit();
    }
};

// Build the heavier views only on their first visit. Unlike a stacked layout,
// a hidden panel does not contribute to the minimum size of another page.
class Panels final : public QWidget {
    Q_DISABLE_COPY_MOVE(Panels)
    QVBoxLayout *body = new QVBoxLayout(this);
    QMap<Page, QWidget *> views;
    QWidget *active = nullptr;

    QWidget *create(Page page)
    {
        switch (page) {
        case Page::Analytics: return new AnalyticsPanel(this);
        case Page::Execution: return new ExecutionPanel;
        case Page::Incidents: return new IncidentsPanel(this);
        case Page::Lab: return new LabPanel;
        case Page::Costs: return new FinancePanel;
        case Page::Management: return new FleetControlPanel(this,{},inspect);
        case Page::Storage: return new StoragePanel(this);
        case Page::Agents:
        case Page::History:
        case Page::Quotas:
        case Page::Performance:
        case Page::IO:
        case Page::Local:
        case Page::Machines:
        case Page::Diagnostics:
        case Page::Security: return nullptr;
        }
        Q_UNREACHABLE();
    }

public:
    FleetControlPanel::Inspect inspect;
    void allowancesChanged() {
        if (active && active==views.value(Page::Costs)) static_cast<FinancePanel *>(active)->allowancesChanged();
    }
    void selectMachine(const QString &machine, FleetToolAction action, const QJsonValue &installation) {
        if (auto *panel = static_cast<FleetControlPanel *>(views.value(Page::Management)))
            panel->selectMachine(machine,std::move(action),installation);
    }
    explicit Panels(QWidget *parent = nullptr) : QWidget(parent)
    {
        body->setContentsMargins(0, 0, 0, 0);
    }

    void display(Page page)
    {
        auto *next = views.value(page);
        if (!next) {
            next = create(page);
            if (next) {
                next->setProperty("dashboardTool", int(page));
                views.insert(page, next);
                body->addWidget(next);
            }
        }
        if (active && active != next) active->hide();
        active = next;
        if (active) active->show();
        setVisible(active != nullptr);
    }
};
}
