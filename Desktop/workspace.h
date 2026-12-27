#pragma once

#include "analyticspanel.h"
#include "executionpanel.h"
#include "financepanel.h"
#include "fleetcontrol.h"
#include "incidentspanel.h"
#include "labpanel.h"
#include <QtWidgets>
#include <functional>

// Create a page on demand. A hidden page retains the user's selections,
// but never dictates the visible page's minimum size or starts a new scan.
class AnalysisWorkspace final : public QWidget {
    Q_DISABLE_COPY_MOVE(AnalysisWorkspace)
    QVBoxLayout *body = new QVBoxLayout(this);
    QTabBar *topics = new QTabBar(this);
    QComboBox *chooser = new QComboBox(this);
    QList<QWidget *> tools;
    int active = -1;

    static QWidget *create(int index) {
        switch (index) {
        case 0: return new AnalyticsPanel;
        case 1: return new ExecutionPanel;
        case 2: return new IncidentsPanel;
        case 3: return new LabPanel;
        case 4: return new FinancePanel;
        case 5: return new FleetControlPanel;
        }
        return nullptr;
    }

    void fitNavigation() {
        const bool compact=width()<topics->sizeHint().width()+12;
        topics->setVisible(!compact);
        chooser->setVisible(compact);
    }

public:
    std::function<void()> sectionChanged;

    explicit AnalysisWorkspace(QWidget *parent = nullptr) : QWidget(parent) {
        body->setContentsMargins(0,0,0,0);
        body->setSpacing(12);
        topics->setAccessibleName("Workspace section");
        topics->setObjectName("workspaceTopics");
        topics->setExpanding(false);
        topics->setUsesScrollButtons(true);
        chooser->setAccessibleName("Workspace section");
        chooser->setObjectName("workspaceChooser");
        chooser->setMaximumWidth(260);
        for (const auto *title : {"Analytics","Execution tree","Incidents","Model lab","Costs","Management"}) {
            const int index = topics->addTab(title);
            chooser->addItem(title);
            tools.append(nullptr);
            auto *shortcut = new QShortcut(QKeySequence("Ctrl+Shift+" + QString::number(index + 1)), this);
            shortcut->setAutoRepeat(false);
            const auto keys = shortcut->key().toString(QKeySequence::NativeText);
            topics->setTabToolTip(index, QString::fromLatin1(title) + "   " + keys);
            chooser->setItemData(index, keys, Qt::ToolTipRole);
            connect(shortcut, &QShortcut::activated, this, [this, index] { select(index); });
        }
        body->addWidget(topics);
        body->addWidget(chooser,0,Qt::AlignLeft);
        connect(topics,&QTabBar::currentChanged,this,&AnalysisWorkspace::select);
        connect(chooser,&QComboBox::currentIndexChanged,this,&AnalysisWorkspace::select);
    }
    void select(int index) {
        if (index<0 || index>=tools.size() || active==index) return;
        if (active>=0) tools.at(active)->hide();
        active=index;
        topics->setCurrentIndex(index);
        chooser->setCurrentIndex(index);
        if (!tools.at(index)) {
            tools[index]=create(index);
            tools[index]->setProperty("workspaceSection", index);
            body->addWidget(tools.at(index),1);
        }
        tools.at(index)->show();
        fitNavigation();
        if (sectionChanged) sectionChanged();
    }
protected:
    void showEvent(QShowEvent *event) override {
        QWidget::showEvent(event);
        if (active<0) select(0);
        fitNavigation();
    }
    void resizeEvent(QResizeEvent *event) override {
        QWidget::resizeEvent(event);
        fitNavigation();
    }
};
