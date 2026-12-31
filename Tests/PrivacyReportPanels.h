#pragma once

#include "../Desktop/privacyreport.h"

// Synthetic snapshots only. No provider, shell or system settings launch.
namespace PrivacyReportPanels {
inline bool run()
{
    using Dashboard::PrivacyReport;
    using Dashboard::PrivacySettings::target;
    const auto fail=[](int line) { qWarning()<<"Privacy panel assertion at line"<<line; return false; };
    if (target("Windows","camera").uri!="ms-settings:privacy-webcam" ||
        target("Windows","files").uri!="ms-settings:privacy-broadfilesystemaccess" ||
        target("Linux","applications","ubuntu:GNOME").arguments!=QStringList{"applications"} ||
        target("Linux","privacy","KDE").program!="/usr/bin/systemsettings" ||
        target("Linux","privacy","unknown").available() ||
        target("Linux","https://example.invalid","GNOME").available() ||
        target("Windows","ms-settings:windowsupdate").available()) return fail(__LINE__);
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
    PrivacyReport panel(nullptr,report,true);
    panel.resize(qMax(945,Dashboard::typeSize(765)),640);
    panel.show();
    QCoreApplication::processEvents();
    auto *items=panel.findChild<QListWidget *>("privacyApps");
    auto *picker=panel.findChild<QComboBox *>("privacyPicker");
    if (!items || !picker || !items->isVisible() || picker->isVisible() || items->count()!=4 ||
        panel.selectedTool()!="codex" || items->accessibleName().isEmpty()) return fail(__LINE__);
    auto *section=panel.findChild<QAbstractButton *>("privacy-0-permissions");
    auto *review=panel.findChild<QPushButton *>("privacyReview");
    if (!section || section->isChecked() || !review || !review->isVisible()) return fail(__LINE__);
    review->click();
    QCoreApplication::processEvents();
    if (!section->isChecked() || panel.findChild<QPushButton *>("privacySettingAction") ||
        !panel.focusWidget() || panel.focusWidget()->objectName()!="privacyValue") return fail(__LINE__);
    if (!prefix.isEmpty()) panel.grab().save(prefix+"-privacy.png");
    items->setFocus(Qt::TabFocusReason);
    QKeyEvent down(QEvent::KeyPress,Qt::Key_Down,Qt::NoModifier);
    QCoreApplication::sendEvent(items,&down);
    if (panel.selectedTool()!="claude" || picker->currentIndex()!=1) return fail(__LINE__);
    panel.resize(410,680);
    QCoreApplication::processEvents();
    if (!picker->isVisible() || items->isVisible() || panel.width()>410) return fail(__LINE__);
    panel.setSelectedTool("codex");
    panel.setSelectedTool("absent");
    QCoreApplication::processEvents();
    auto *restored=panel.findChild<QAbstractButton *>("privacy-0-permissions");
    if (panel.selectedTool()!="codex" || !restored || !restored->isChecked()) return fail(__LINE__);
    auto *activity=panel.findChild<QAbstractButton *>("privacy-0-activity");
    if (!activity) return fail(__LINE__);
    activity->click();
    QCoreApplication::processEvents();
    for (int pass=0;pass<4;++pass) QCoreApplication::sendPostedEvents(nullptr,QEvent::LayoutRequest);
    if (!prefix.isEmpty()) panel.grab().save(prefix+"-privacy-narrow.png");
    const auto *detail=panel.findChild<QWidget *>("privacyDetails");
    const auto *notice=panel.findChild<QLabel *>("privacyNotice");
    if (!detail || !notice || detail->geometry().intersects(notice->geometry())) return fail(__LINE__);
    for (auto *label : panel.findChildren<QLabel *>()) {
        if (label->text().contains("https://") || label->openExternalLinks()) return fail(__LINE__);
        if (label->isVisible() && label->wordWrap() && !label->text().isEmpty() &&
            label->height()<label->heightForWidth(label->width())) return fail(__LINE__);
        if (!label->isVisible()) continue;
        const auto peers=label->parentWidget()->findChildren<QLabel *>(Qt::FindDirectChildrenOnly);
        for (auto *other : peers)
            if (other!=label && other->isVisible() && label->geometry().intersects(other->geometry())) return fail(__LINE__);
    }
    const auto narrowHeight=detail->minimumHeight();
    panel.resize(qMax(945,Dashboard::typeSize(765)),680);
    QCoreApplication::processEvents();
    for (int pass=0;pass<4;++pass) QCoreApplication::sendPostedEvents(nullptr,QEvent::LayoutRequest);
    if (detail->minimumHeight()>=narrowHeight || !items->isVisible() || picker->isVisible() ||
        panel.selectedTool()!="codex") return fail(__LINE__);
    auto historical=report;
    historical["historical"]=true;
    PrivacyReport archived(nullptr,historical,false);
    if (archived.findChild<QPushButton *>("privacySettingAction")) return fail(__LINE__);
    const auto *oldReview=archived.findChild<QPushButton *>("privacyReview");
    if (oldReview && !oldReview->isHidden()) return fail(__LINE__);
    PrivacyReport local(nullptr,report,false);
#ifdef Q_OS_WIN
    if (local.findChildren<QPushButton *>("privacySettingAction").size()!=1) return fail(__LINE__);
#else
    if (local.findChild<QPushButton *>("privacySettingAction")) return fail(__LINE__);
#endif
    auto unknown=report;
    unknown["detailed"]=false;
    PrivacyReport limited(nullptr,unknown,true);
    return limited.selectedTool().isEmpty() && !limited.findChild<QLabel *>("privacyToolName") &&
           limited.findChild<QLabel *>("privacyNotice");
}
} // namespace PrivacyReportPanels
