#pragma once
#include "../Desktop/accesspanel.h"

namespace GlanceQtAccess {
inline bool run() {
    using namespace Dashboard;
    const auto fail=[](int line){qWarning()<<"Local program access fixture failed at line"<<line;return false;};
    const auto wait=[](auto done) {
        QDeadlineTimer deadline(5000);
        do {
            QCoreApplication::processEvents(QEventLoop::AllEvents,10);
            if (done()) return true;
            QThread::msleep(2);
        } while (!deadline.hasExpired());
        return false;
    };
    const auto now=PrivateReview::now();
    for (int from=0;from<3;++from) for (int to=0;to<3;++to) {
        ProgramAccess::State initial{from,true,true,now};
        if (ProgramAccess::Action{initial,to,true}.needsProof()!=(to<from) ||
            !ProgramAccess::Action{initial,to,false}.needsProof() ||
            !ProgramAccess::Action{initial,from,true,true}.needsProof() ||
            !ProgramAccess::Action{initial}.needsProof()) return fail(__LINE__);
    }
    struct State {
        std::atomic<int> summaries{0},events{0},writes{0},clears{0},errors{0};
        int mode=0;
        bool recording=false;
        bool allow=false;
        int prompts=0;
    };
    const auto state=std::make_shared<State>();
    QJsonObject event{{"hour",now-now%3600},{"operation","storage"},{"source","cli"},{"scope","machine"},
                      {"count",60},{"allowed",false},{"ignored","UNSHARED-FIXTURE"}};
    QJsonObject unsafe=event;
    unsafe["operation"]="UNSHARED-FIXTURE";
    if (!ProgramAccess::historyPages({{"asOf",now},{"events",QJsonArray{unsafe}},{"historyAvailable",true},
        {"mode","allow"},{"recording",true}},now).isEmpty()) return fail(__LINE__);
    PrivateReview::Backend backend;
    backend.fakeAuth=[state](PrivateReview::Authorize reply){++state->prompts;reply(state->allow);};
    backend.invoke=[state](const PrivateReview::Request &){++state->errors;return QJsonObject{};};
    backend.access=[state,event](const QJsonObject &body)->QJsonObject {
        QJsonObject response;
        if (body.contains("mode")) {
            if (body["expectedMode"]!=ProgramAccess::modes.at(state->mode) ||
                body["expectedRecording"].toBool()!=state->recording) ++state->errors;
            ++state->writes;
            state->mode=int(ProgramAccess::modes.indexOf(body["mode"].toString()));
            state->recording=body["recording"].toBool();
            if (body["clear"].toBool()) ++state->clears;
        } else if (body["summary"].toBool()) ++state->summaries;
        else {
            ++state->events;
            response["historyAvailable"]=true;
            QJsonArray rows;
            for (int i=0;i<21;++i) rows.append(event);
            response["events"]=rows;
        }
        response["asOf"]=PrivateReview::now();
        response["protection"]="owner";
        response["recording"]=state->recording;
        response["configured"]=state->writes>0;
        response["mode"]=ProgramAccess::modes.at(state->mode);
        return response;
    };
    ProgramAccess::Card remote(nullptr,{{"host","test-node"}});
    remote.useFixture(backend);
    remote.setAttribute(Qt::WA_DontShowOnScreen);
    remote.show();
    QCoreApplication::processEvents();
    if (!remote.findChild<QPushButton *>("configureAccess")->isHidden() ||
        !remote.findChild<QLabel *>("accessSummary")->text().contains("Fleet cannot") || state->summaries) return fail(__LINE__);
    remote.describe({{"agentAccess","This version supports CLI and MCP controls. Use this computer’s desktop."}});
    if (!remote.findChild<QLabel *>("accessSummary")->text().startsWith("This version supports") ||
        state->summaries || state->writes || state->events) return fail(__LINE__);
    ProgramAccess::Card local(nullptr,{});
    local.useFixture(backend);
    local.setAttribute(Qt::WA_DontShowOnScreen);
    local.resize(690,440);
    local.show();
    const auto button=[&](const QString &name){return local.findChild<QPushButton *>(name);};
    auto *mode=local.findChild<QComboBox *>("accessMode");
    auto *record=local.findChild<QCheckBox *>("recordAccess");
    if (!wait([&]{return button("configureAccess")->isEnabled() && state->summaries==1;}) ||
        state->writes || state->events || state->prompts || mode->currentIndex()!=0) return fail(__LINE__);
    button("configureAccess")->click();
    if (!record->isChecked()) return fail(__LINE__);
    mode->setCurrentIndex(2);
    button("applyAccess")->click();
    if (!wait([&]{return state->writes==1 && mode->isEnabled();}) || !record->isChecked() ||
        state->prompts || state->events || mode->currentIndex()!=2) return fail(__LINE__);
    const auto prefix=qEnvironmentVariable("AGENTMETER_TEST_VIEW");
    if (!prefix.isEmpty()) {
        local.adjustSize();
        local.resize(690,local.layout()->totalHeightForWidth(690));
        QCoreApplication::processEvents();
        if (!local.grab().save(prefix+"-access-controls.png")) return fail(__LINE__);
    }
    const auto prompt=[&]()->QDialog *{return local.findChild<QDialog *>("privateAlertDialog");};
    mode->setCurrentIndex(1);
    record->setChecked(false);
    button("applyAccess")->click();
    if (!prompt() || state->writes!=1 || state->prompts) return fail(__LINE__);
    button("privateReview")->click();
    if (state->prompts!=1 || state->writes!=1) return fail(__LINE__);
    state->allow=true;
    button("privateReview")->click();
    if (!wait([&]{return state->writes==2 && !prompt() && mode->isEnabled();}) ||
        state->prompts!=2 || state->recording || state->mode!=1) return fail(__LINE__);
    button("reviewAccess")->click();
    auto *evidence=local.findChild<QLabel *>("privateEvidence");
    if (!prompt() || !evidence || state->events || !evidence->text().isEmpty()) return fail(__LINE__);
    state->allow=false;
    button("privateReview")->click();
    if (state->events || !evidence->text().isEmpty()) return fail(__LINE__);
    state->allow=true;
    button("privateReview")->click();
    if (!wait([&]{return evidence->text().contains("60+");}) || state->events!=1 ||
        !evidence->text().contains("Blocked") || !evidence->text().contains("UTC") ||
        evidence->text().contains("UNSHARED-FIXTURE") || evidence->textInteractionFlags()!=Qt::NoTextInteraction ||
        !button("nextAccessPage")->isEnabled()) return fail(__LINE__);
    button("nextAccessPage")->click();
    if (button("nextAccessPage")->isEnabled() || !button("previousAccessPage")->isEnabled()) return fail(__LINE__);
    QEvent deactivate(QEvent::WindowDeactivate);
    QApplication::sendEvent(prompt(),&deactivate);
    if (!evidence->text().isEmpty()) return fail(__LINE__);
    prompt()->reject();
    if (!wait([&]{return !prompt() && mode->isEnabled();})) return fail(__LINE__);
    button("eraseAccess")->click();
    if (!prompt() || state->clears) return fail(__LINE__);
    button("privateReview")->click();
    if (!wait([&]{return state->clears==1 && !prompt() && mode->isEnabled();}) ||
        state->errors || state->events!=1 || state->prompts!=5 || state->writes!=3) return fail(__LINE__);
    return true;
}
} // namespace GlanceQtAccess
