#pragma once

#include "../Desktop/privacyreport.h"

// Native Windows builds can send warnings to a debugger instead of the CI
// log. The existing preview collector reads these small, synthetic receipts.
namespace DiagnosticTest {
inline bool failure(const QString &file,int line,const QString &stage,const QString &detail={})
{
    const auto *screen=QGuiApplication::primaryScreen();
    const auto available=screen ? screen->availableGeometry().size() : QSize();
    const auto text=QString("Diagnostics assertion failed in %1 line %2 stage=%3 scale=%4 available=%5x%6 %7")
        .arg(file).arg(line).arg(stage).arg(screen ? screen->devicePixelRatio() : 0)
        .arg(available.width()).arg(available.height()).arg(detail);
    qWarning().noquote()<<text;
    const auto prefix=qEnvironmentVariable("AGENTMETER_TEST_VIEW");
    if (!prefix.isEmpty()) {
        QFile receipt(prefix+"-diagnostics-failure.txt");
        if (receipt.open(QIODevice::WriteOnly | QIODevice::Text)) receipt.write(text.toUtf8()+"\n");
    }
    return false;
}

inline bool clickAt(QAbstractButton *row,const QPoint &point)
{
    if (!row || !row->isVisible() || !row->isEnabled() || row->height()<Dashboard::typeSize(44) ||
        !row->rect().contains(point) || row->childAt(point)) return false;
    const auto global=row->mapToGlobal(point);
    QMouseEvent down(QEvent::MouseButtonPress,point,global,Qt::LeftButton,Qt::LeftButton,Qt::NoModifier);
    QMouseEvent up(QEvent::MouseButtonRelease,point,global,Qt::LeftButton,Qt::NoButton,Qt::NoModifier);
    QCoreApplication::sendEvent(row,&down);
    if (!row->isDown()) return false;
    QCoreApplication::sendEvent(row,&up);
    return true;
}

inline bool disclosure(QAbstractButton *row)
{
    QCoreApplication::processEvents();
    if (!row || !row->isCheckable() || row->focusPolicy()!=Qt::StrongFocus || row->accessibleName().isEmpty())
        return false;
    const bool initial=row->isChecked();
    const auto *caption=row->findChild<QLabel *>("diagnosticTitle");
    if (!caption || !caption->isVisible()) return false;
    for (int hit=0;hit<4;++hit) {
        // Opening a disclosure can introduce a scrollbar and move the edge.
        QCoreApplication::processEvents();
        for (int pass=0;pass<4;++pass) QCoreApplication::sendPostedEvents(nullptr,QEvent::LayoutRequest);
        const auto point=hit==0 ? QPoint(2,2) : hit==1 ? caption->mapTo(row,caption->rect().center()) :
            hit==2 ? QPoint(row->width()-Dashboard::typeSize(20),row->height()/2) :
                     QPoint(row->width()-2,row->height()-2);
        const bool before=row->isChecked();
        if (!clickAt(row,point) || row->isChecked()==before) return false;
    }
    const auto key=[row](int code,bool expanded) {
        QKeyEvent press(QEvent::KeyPress,code,Qt::NoModifier);
        QKeyEvent release(QEvent::KeyRelease,code,Qt::NoModifier);
        QCoreApplication::sendEvent(row,&press);
        QCoreApplication::sendEvent(row,&release);
        return row->isChecked()==expanded;
    };
    row->setFocus(Qt::TabFocusReason);
    if (!key(row->isRightToLeft() ? Qt::Key_Left:Qt::Key_Right,true) ||
        !key(row->isRightToLeft() ? Qt::Key_Right:Qt::Key_Left,false) ||
        !key(Qt::Key_Return,true) || !key(Qt::Key_Space,false)) return false;
    row->setChecked(initial);
    return true;
}
}

// Synthetic snapshots only. No provider, shell or system settings launch.
namespace PrivacyReportPanels {
inline bool run()
{
    using Dashboard::PrivacyReport;
    using Dashboard::PrivacySettings::target;
    const auto fail=[](int line,const QString &stage,const QString &detail={}) {
        return DiagnosticTest::failure("PrivacyReportPanels.h",line,stage,detail);
    };
    if (target("Windows","camera").uri!="ms-settings:privacy-webcam" ||
        target("Windows","files").uri!="ms-settings:privacy-broadfilesystemaccess" ||
        target("Linux","applications","ubuntu:GNOME").arguments!=QStringList{"applications"} ||
        target("Linux","privacy","KDE").program!="/usr/bin/systemsettings" ||
        target("Linux","privacy","unknown").available() ||
        target("Linux","https://example.invalid","GNOME").available() ||
        target("Windows","ms-settings:windowsupdate").available()) return fail(__LINE__,"settings-targets");
    const QJsonArray sections{
        QJsonObject{{"id","settings"},{"title","Saved settings"},{"note","This user’s defaults"},
            {"rows",QJsonArray{
                QJsonObject{{"title","File changes"},{"value","Workspace only"},{"state","limited"},
                            {"note","A project can have its own rules."}},
                QJsonObject{{"title","Commands"},{"value","Ask first"},{"state","ask"}}}}},
        QJsonObject{{"id","activity"},{"title","Observed activity"},{"note","Latest process sample"},
            {"rows",QJsonArray{
                QJsonObject{{"title","Linked processes"},{"value","2 observed"},{"state","info"}},
                QJsonObject{{"title","Established TCP"},{"value","Local and non-loopback"},{"state","info"},
                    {"note","Two processes checked. A connection cannot establish what data moved."}},
                QJsonObject{{"title","Recorded context"},{"value","1,200 fresh input · 430 output · 97,560 cached"},
                    {"state","info"},{"note","Token counts cannot measure network bytes."}}}}},
        QJsonObject{{"id","permissions"},{"title","System permissions"},{"note","Review the terminal that starts the tool."},
            {"rows",QJsonArray{
                QJsonObject{{"title","Files"},{"value","Review in Settings"},{"control","files"},
                            {"action","https://example.invalid"},{"state","review"},{"note","Check project overrides."}},
                QJsonObject{{"title","User folders"},{"value","Read requested"},{"state","info"}},
                QJsonObject{{"title","Camera"},{"value","Unknown"},{"control","invalid"},{"state","unknown"}}}}}
    };
    QJsonArray tools;
    for (const auto &name : {"Codex","Claude","Gemini","Ollama"}) {
        const bool first = tools.isEmpty();
        tools.append(QJsonObject{{"id",QString(name).toLower()},{"name",name},{"version","1.2.3"},
            {"detected",true},{"status",first ? "Review settings" : "Observed"},
            {"state",first ? "review" : "info"},{"summary","Saved settings and recent activity"},
            {"sections",sections}});
    }
    const QJsonObject report{{"platform","Windows"},{"detailed",true},{"apps",tools},
        {"note","A recorded process cannot establish access to a particular file."}};
    const auto prefix=qEnvironmentVariable("AGENTMETER_TEST_VIEW");
    // A native Windows work area can be only 685 logical pixels wide at
    // 150% scaling. Exercise both real widths independently of the monitor.
    const auto wide=qMax(945,Dashboard::typeSize(765));
    QWidget surface;
    surface.setAttribute(Qt::WA_DontShowOnScreen);
    surface.resize(wide,680);
    PrivacyReport panel(&surface,report,true);
    panel.resize(wide,640);
    surface.show();
    QCoreApplication::processEvents();
    auto *items=panel.findChild<QListWidget *>("privacyApps");
    auto *picker=panel.findChild<QComboBox *>("privacyPicker");
    const auto layoutFailure=[&](int line,const QString &stage,int expected) {
        return fail(line,stage,QString("requiredWidth=%1 actual=%2x%3 list=%4 picker=%5 count=%6")
            .arg(expected).arg(panel.width()).arg(panel.height()).arg(items && items->isVisible())
            .arg(picker && picker->isVisible()).arg(items ? items->count() : -1));
    };
    if (!items || !picker || !items->isVisible() || picker->isVisible() || items->count()!=4 ||
        panel.width()!=wide || panel.selectedTool()!="codex" || items->accessibleName().isEmpty())
        return layoutFailure(__LINE__,"wide",wide);
    auto *section=panel.findChild<QAbstractButton *>("privacy-0-permissions");
    auto *review=panel.findChild<QPushButton *>("privacyReview");
    if (!section || section->isChecked() || !review || !review->isVisible()) return fail(__LINE__,"review-button");
    if (!DiagnosticTest::disclosure(section)) return fail(__LINE__,"wide-hit-target");
    review->click();
    QCoreApplication::processEvents();
    if (!section->isChecked() || panel.findChild<QPushButton *>("privacySettingAction") ||
        !panel.focusWidget() || panel.focusWidget()->objectName()!="privacyValue") return fail(__LINE__,"review-focus");
    if (!prefix.isEmpty() && !panel.grab().save(prefix+"-privacy.png")) return fail(__LINE__,"preview-wide");
    items->setFocus(Qt::TabFocusReason);
    QKeyEvent down(QEvent::KeyPress,Qt::Key_Down,Qt::NoModifier);
    QCoreApplication::sendEvent(items,&down);
    if (panel.selectedTool()!="claude" || picker->currentIndex()!=1) return fail(__LINE__,"keyboard-choice");
    panel.resize(410,680);
    QCoreApplication::processEvents();
    if (!picker->isVisible() || items->isVisible() || panel.width()!=410) return layoutFailure(__LINE__,"compact",410);
    panel.setSelectedTool("codex");
    panel.setSelectedTool("absent");
    QCoreApplication::processEvents();
    auto *restored=panel.findChild<QAbstractButton *>("privacy-0-permissions");
    if (panel.selectedTool()!="codex" || !restored || !restored->isChecked()) return fail(__LINE__,"restore-section");
    auto *activity=panel.findChild<QAbstractButton *>("privacy-0-activity");
    if (!activity) return fail(__LINE__,"activity-section");
    if (!DiagnosticTest::disclosure(activity)) return fail(__LINE__,"compact-hit-target");
    activity->click();
    QCoreApplication::processEvents();
    for (int pass=0;pass<4;++pass) QCoreApplication::sendPostedEvents(nullptr,QEvent::LayoutRequest);
    if (!prefix.isEmpty() && !panel.grab().save(prefix+"-privacy-narrow.png")) return fail(__LINE__,"preview-compact");
    const auto *detail=panel.findChild<QWidget *>("privacyDetails");
    const auto *notice=panel.findChild<QLabel *>("privacyNotice");
    if (!detail || !notice || detail->geometry().intersects(notice->geometry())) return fail(__LINE__,"detail-overlap");
    for (auto *label : panel.findChildren<QLabel *>()) {
        if (label->text().contains("https://") || label->openExternalLinks()) return fail(__LINE__,"remote-link");
        if (label->isVisible() && label->wordWrap() && !label->text().isEmpty() &&
            label->height()<label->heightForWidth(label->width()))
            return fail(__LINE__,"wrap",QString("label=%1 actual=%2x%3 requiredHeight=%4").arg(label->objectName())
                .arg(label->width()).arg(label->height()).arg(label->heightForWidth(label->width())));
        if (!label->isVisible()) continue;
        const auto peers=label->parentWidget()->findChildren<QLabel *>(Qt::FindDirectChildrenOnly);
        for (auto *other : peers)
            if (other!=label && other->isVisible() && label->geometry().intersects(other->geometry()))
                return fail(__LINE__,"overlap",label->objectName()+" "+other->objectName());
    }
    const auto narrowHeight=detail->minimumHeight();
    panel.resize(wide,680);
    QCoreApplication::processEvents();
    for (int pass=0;pass<4;++pass) QCoreApplication::sendPostedEvents(nullptr,QEvent::LayoutRequest);
    if (detail->minimumHeight()>=narrowHeight || !items->isVisible() || picker->isVisible() ||
        panel.width()!=wide || panel.selectedTool()!="codex") return layoutFailure(__LINE__,"restore-wide",wide);
    auto historical=report;
    historical["historical"]=true;
    PrivacyReport archived(nullptr,historical,false);
    if (archived.findChild<QPushButton *>("privacySettingAction")) return fail(__LINE__,"archived-settings");
    const auto *oldReview=archived.findChild<QPushButton *>("privacyReview");
    if (oldReview && !oldReview->isHidden()) return fail(__LINE__,"archived-review");
    PrivacyReport local(nullptr,report,false);
#ifdef Q_OS_WIN
    if (local.findChildren<QPushButton *>("privacySettingAction").size()!=1) return fail(__LINE__,"windows-settings");
#else
    if (local.findChild<QPushButton *>("privacySettingAction")) return fail(__LINE__,"other-platform");
#endif
    auto unknown=report;
    unknown["detailed"]=false;
    PrivacyReport limited(nullptr,unknown,true);
    if (!limited.selectedTool().isEmpty() || limited.findChild<QLabel *>("privacyToolName") ||
        !limited.findChild<QLabel *>("privacyNotice")) return fail(__LINE__,"unavailable");
    return true;
}
} // namespace PrivacyReportPanels
