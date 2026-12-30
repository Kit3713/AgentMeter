#pragma once
#include "../Desktop/insights.h"
#include "../Desktop/fleetcontrol.h"
#include "../Desktop/machineusage.h"
#include "../Desktop/storagepanel.h"

namespace AccessibilityPanels {

inline void key(QWidget *widget,int code) {
    QKeyEvent event(QEvent::KeyPress,code,Qt::NoModifier);
    QCoreApplication::sendEvent(widget,&event);
}

// Invoked only from the isolated desktop self-test. The dialog writes to
// the temporary test profile, never to the user's native application store.
inline bool run(QPushButton *entry,QSettings &prefs,const std::function<bool()> &verifyViews) {
    using namespace Dashboard;
    const auto fail=[](int line) { qWarning() << "Accessibility assertion at line" << line; return false; };
    const int normal=typeSize(16);
    const auto original=qApp->styleSheet();
    int storageReads=0;
    StoragePanel loaded(nullptr,[&](const QStringList &) { ++storageReads; return QJsonObject{}; });
    const auto storageStyle=loaded.styleSheet();
    const auto prefix=qEnvironmentVariable("AGENTMETER_TEST_VIEW");
    enum class Edit { Enable, Cancel, Reset };
    auto edit=[&](Edit action) {
        bool visited=false;
        QTimer callback;
        QTimer::singleShot(0,&callback,[&] {
            auto *dialog=qobject_cast<QDialog *>(QApplication::activeModalWidget());
            if (!dialog) return;
            auto *buttons=dialog->findChild<QDialogButtonBox *>();
            auto *size=dialog->findChild<QComboBox *>("accessTextScale");
            auto *reset=dialog->findChild<QPushButton *>("accessDefaults");
            if (dialog->objectName()!="accessibilityDialog" || !size || !reset || !buttons ||
                size->count()!=3 || size->itemData(1).toInt()!=115 || size->accessibleName().isEmpty()) {
                dialog->reject();
                return;
            }
            if (action==Edit::Enable) {
                size->setCurrentIndex(size->findData(130));
                for (const auto *name : {"accessContrast","accessMotion","accessChartValues","accessQuiet"}) {
                    auto *check=dialog->findChild<QCheckBox *>(name);
                    if (!check || check->isChecked()) { dialog->reject(); return; }
                    check->click();
                }
            } else {
                if (size->currentData().toInt()!=130) { dialog->reject(); return; }
                if (action==Edit::Cancel) {
                    QCoreApplication::processEvents();
                    const auto *scroll=dialog->findChild<QScrollArea *>();
                    if (!scroll || size->width()>scroll->viewport()->width() ||
                        reset->width()>scroll->viewport()->width()) {
                        dialog->reject();
                        return;
                    }
                    if (!prefix.isEmpty()) dialog->grab().save(prefix+"-accessibility.png");
                }
                reset->click();
            }
            visited=true;
            buttons->button(action==Edit::Cancel ? QDialogButtonBox::Cancel : QDialogButtonBox::Save)->click();
        });
        entry->click();
        QCoreApplication::processEvents();
        return visited;
    };
    if (prefs.format()!=QSettings::IniFormat || !edit(Edit::Enable)) return fail(__LINE__);
    const auto saved=Accessibility::read(prefs);
    if (storageReads || !loaded.styleSheet().contains("#B5C9DC") ||
        !loaded.styleSheet().contains("font-size:"+QString::number(typeSize(26))+"px")) return fail(__LINE__);
    if (saved.textScale!=130 || !saved.increaseContrast || !saved.showChartValues || !saved.reduceMotion ||
        !saved.quietLiveUpdates || typeSize(16)<=normal || !qApp->styleSheet().contains("#fff073") ||
        qApp->style()->styleHint(QStyle::SH_Widget_Animation_Duration)!=0) return fail(__LINE__);
    if (!edit(Edit::Cancel) || accessibility.textScale!=130) return fail(__LINE__);
    if (!prefix.isEmpty()) entry->window()->grab().save(prefix+"-accessibility-selected.png");
    if (!verifyViews()) return fail(__LINE__);
    ReadingCadence cadence;
    if (!cadence.display(100,true) || cadence.display(115,true) || !cadence.display(130,true) ||
        !cadence.display(131,false) || !cadence.display(88,true)) return fail(__LINE__);

    ResourceTrend trend;
    trend.set({{100,7},{110,-1},{120,42}},"%","System CPU");
    key(&trend,Qt::Key_Home);
    if (!trend.accessibleDescription().contains("7")) return fail(__LINE__);
    key(&trend,Qt::Key_Right);
    if (!trend.accessibleDescription().contains("No reading")) return fail(__LINE__);
    key(&trend,Qt::Key_End);
    if (!trend.accessibleDescription().contains("42")) return fail(__LINE__);
    QJsonArray minutes;
    for (int i=0;i<60;++i) minutes.append(i ? QJsonValue(i) : QJsonValue(QJsonValue::Null));
    FleetMinuteChart fleet;
    fleet.showSeries({{"from",60},{"values",minutes},{"label","Reported CPU"}});
    key(&fleet,Qt::Key_Home);
    if (!fleet.accessibleDescription().contains("No reading")) return fail(__LINE__);
    key(&fleet,Qt::Key_End);
    if (!fleet.accessibleDescription().contains("59")) return fail(__LINE__);
    QLabel caption;
    Usage::Chart chart({{"title","Usage"},{"columns",QJsonArray{"Day","Tokens"}},
        {"rows",QJsonArray{QJsonArray{"Mon","27"},QJsonArray{"Tue","41"}}},
        {"series",QJsonArray{"Tokens"}},{"bars",QJsonArray{QJsonArray{27},QJsonArray{41}}}},&caption);
    key(&chart,Qt::Key_End);
    if (!caption.text().contains("Tue") || chart.accessibleDescription()!=caption.text()) return fail(__LINE__);
    key(&chart,Qt::Key_Left);
    if (!caption.text().contains("Mon")) return fail(__LINE__);
#if QT_CONFIG(accessibility)
    auto *reader=QAccessible::queryAccessibleInterface(&chart);
    if (!reader || reader->text(QAccessible::Name)!="Usage" ||
        reader->text(QAccessible::Description)!=caption.text()) return fail(__LINE__);
#endif

    QTableWidget table(1,2);
    table.setHorizontalHeaderLabels({"CPU","Hidden"});
    table.setEditTriggers(QAbstractItemView::NoEditTriggers);
    table.setItem(0,0,new QTableWidgetItem("7%"));
    table.setItem(0,1,new QTableWidgetItem("Hidden data"));
    table.item(0,0)->setData(Qt::UserRole,"private-target");
    table.setCurrentCell(0,0);
    table.ensurePolished();
    if (table.tabKeyNavigation() || tableReading(&table)!="CPU   ·   7%") return fail(__LINE__);
    table.item(0,0)->setData(Qt::AccessibleTextRole,"System 7%");
    if (tableReading(&table)!="CPU   ·   System 7%") return fail(__LINE__);
    table.item(0,0)->setData(Qt::AccessibleDescriptionRole,"Reported at noon");
    if (tableReading(&table)!="CPU   ·   System 7%\nReported at noon") return fail(__LINE__);
    table.setColumnHidden(1,true);
    table.setCurrentCell(0,1);
    if (!tableReading(&table).isEmpty()) return fail(__LINE__);
    if (!edit(Edit::Reset) || typeSize(16)!=normal || qApp->styleSheet()!=original ||
        storageReads || loaded.styleSheet()!=storageStyle ||
        accessibility.reduceMotion || accessibility.quietLiveUpdates || accessibility.showChartValues ||
        Accessibility::read(prefs).increaseContrast || !cadence.display(90,true)) return fail(__LINE__);
    return true;
}

} // namespace AccessibilityPanels
