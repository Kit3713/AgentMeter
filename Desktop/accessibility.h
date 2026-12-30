#pragma once

#include <QtWidgets>
#include <array>
#include <utility>

namespace Dashboard {

// Presentation belongs to the person reading this window. Keep it out of
// reporter preferences, the engine context and shared machine snapshots.
struct Accessibility {
    int textScale = 100;
    bool increaseContrast = false;
    bool reduceMotion = false;
    bool showChartValues = false;
    bool quietLiveUpdates = false;

    static Accessibility read(const QSettings &prefs) {
        const int size = prefs.value("accessibility/textScale",100).toInt();
        return {size==115 || size==130 ? size : 100,
                prefs.value("accessibility/increaseContrast",false).toBool(),
                prefs.value("accessibility/reduceMotion",false).toBool(),
                prefs.value("accessibility/showChartValues",false).toBool(),
                prefs.value("accessibility/quietLiveUpdates",false).toBool()};
    }
    void save(QSettings &prefs) const {
        prefs.setValue("accessibility/textScale",textScale);
        prefs.setValue("accessibility/increaseContrast",increaseContrast);
        prefs.setValue("accessibility/reduceMotion",reduceMotion);
        prefs.setValue("accessibility/showChartValues",showChartValues);
        prefs.setValue("accessibility/quietLiveUpdates",quietLiveUpdates);
    }
};

inline Accessibility accessibility;

// Update custom captions and scoped styles without requesting another report.
struct AccessibilityView {
    virtual void applyAccessibility()=0;
protected:
    ~AccessibilityView()=default;
};

inline void setAccessibility(const Accessibility &settings)
{
    // Restore the platform's original per-effect choices when motion is re-enabled.
    static const std::array effects{Qt::UI_AnimateMenu,Qt::UI_FadeMenu,Qt::UI_AnimateCombo,
                                    Qt::UI_AnimateTooltip,Qt::UI_FadeTooltip,Qt::UI_AnimateToolBox};
    static const auto defaults=[] {
        std::array<bool,effects.size()> result{};
        for (size_t i=0;i<effects.size();++i) result[i]=QApplication::isEffectEnabled(effects[i]);
        return result;
    }();
    if (settings.reduceMotion!=accessibility.reduceMotion) {
        for (size_t i=0;i<effects.size();++i)
            QApplication::setEffectEnabled(effects[i],!settings.reduceMotion && defaults[i]);
    }
    const bool changed=settings.showChartValues!=accessibility.showChartValues ||
                       settings.quietLiveUpdates!=accessibility.quietLiveUpdates ||
                       settings.textScale!=accessibility.textScale ||
                       settings.increaseContrast!=accessibility.increaseContrast;
    accessibility=settings;
    if (changed) {
        QList<QPointer<QWidget>> views;
        for (auto *widget : QApplication::allWidgets())
            if (dynamic_cast<AccessibilityView *>(widget)) views.append(widget);
        for (const auto &widget : std::as_const(views))
            if (auto *view=dynamic_cast<AccessibilityView *>(widget.data())) view->applyAccessibility();
    }
}

// Throttle background paints only. Clock changes, loss of coverage, alerts
// and explicit refreshes must always make it through immediately.
class ReadingCadence {
    qint64 last = 0;
public:
    bool display(qint64 timestamp,bool passive) {
        if (accessibility.quietLiveUpdates && passive && last>0 &&
            timestamp>=last && timestamp-last<30) return false;
        last=timestamp;
        return true;
    }
};

class AccessibilityPanel final : public QWidget {
    Q_DECLARE_TR_FUNCTIONS(AccessibilityPanel)
    Q_DISABLE_COPY_MOVE(AccessibilityPanel)
    QComboBox *textSize = new QComboBox;
    QCheckBox *contrast = new QCheckBox(tr("Increase contrast"));
    QCheckBox *motion = new QCheckBox(tr("Reduce motion"));
    QCheckBox *values = new QCheckBox(tr("Show chart values"));
    QCheckBox *quiet = new QCheckBox(tr("Quiet live updates"));

    void populate(const Accessibility &settings) {
        textSize->setCurrentIndex(textSize->findData(settings.textScale));
        contrast->setChecked(settings.increaseContrast);
        motion->setChecked(settings.reduceMotion);
        values->setChecked(settings.showChartValues);
        quiet->setChecked(settings.quietLiveUpdates);
    }
public:
    explicit AccessibilityPanel(QWidget *parent=nullptr) : QWidget(parent) {
        setObjectName("accessibilityPanel");
        auto *box=new QVBoxLayout(this);
        box->setSpacing(10);
        const auto note=[&](const QString &message) {
            auto *label=new QLabel(message,this);
            label->setTextFormat(Qt::PlainText);
            label->setWordWrap(true);
            label->setSizePolicy(QSizePolicy::Ignored,QSizePolicy::Preferred);
            label->setObjectName("subtle");
            box->addWidget(label);
        };
        note(tr("These choices apply to all views on this device, including other machines and Fleet."));
        auto *sizeRow=new QHBoxLayout;
        auto *title=new QLabel(tr("Text size"),this);
        title->setBuddy(textSize);
        textSize->setAccessibleName(title->text());
        textSize->setObjectName("accessTextScale");
        textSize->addItem(tr("Default"),100);
        textSize->addItem("115%",115);
        textSize->addItem("130%",130);
        sizeRow->addWidget(title);
        sizeRow->addWidget(textSize,1);
        box->addLayout(sizeRow);
        contrast->setObjectName("accessContrast");
        motion->setObjectName("accessMotion");
        values->setObjectName("accessChartValues");
        quiet->setObjectName("accessQuiet");
        for (auto *toggle : {contrast,motion,values,quiet}) box->addWidget(toggle);
        quiet->setAccessibleDescription(tr("Leave 30 seconds between background refreshes. Collection and alerts continue."));
        note(quiet->accessibleDescription());
        note(tr("Use Tab to reach charts and tables. Use the arrow keys to read values, Home or End to jump and F2 to read a table cell."));
        note(tr("Press %1 to show the latest local reading or %2 to return to Accessibility.")
                 .arg(QKeySequence(QKeySequence::Refresh).toString(QKeySequence::NativeText),
                      QKeySequence("Ctrl+Alt+A").toString(QKeySequence::NativeText)));
        auto *reset=new QPushButton(tr("Restore accessibility defaults"),this);
        reset->setObjectName("accessDefaults");
        connect(reset,&QPushButton::clicked,this,[this] { populate({}); });
        box->addWidget(reset,0,Qt::AlignLeft);
        box->addStretch();
        populate(accessibility);
    }
    Accessibility choices() const {
        return {textSize->currentData().toInt(),contrast->isChecked(),motion->isChecked(),
                values->isChecked(),quiet->isChecked()};
    }
};

// Use the view's public display roles only. Hidden columns and application
// data roles may contain identifiers or action arguments.
inline QString tableReading(const QTableView *table)
{
    const auto cell=table->currentIndex();
    if (!cell.isValid() || table->isColumnHidden(cell.column()) || table->isRowHidden(cell.row())) return {};
    auto text=cell.data(Qt::AccessibleTextRole).toString();
    if (text.isEmpty()) text=cell.data().toString();
    if (text.isEmpty()) return {};
    if (text=="—") text=QObject::tr("Unavailable");
    const auto detail=cell.data(Qt::AccessibleDescriptionRole).toString();
    if (!detail.isEmpty() && detail!=text) text+="\n"+detail;
    const auto name=table->model()->headerData(cell.column(),Qt::Horizontal).toString();
    return name.isEmpty() ? text : name+"   ·   "+text;
}

} // namespace Dashboard
