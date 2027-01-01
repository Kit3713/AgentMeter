#pragma once

#include "../Desktop/PrivateReview.h"

namespace PrivateReviewPanels {
using namespace Dashboard::PrivateReview;
inline bool run() {
    const auto fail=[](int line){qWarning()<<"Private review fixture failed at line"<<line;return false;};
    const auto wait=[](auto done) {
        QDeadlineTimer deadline(5000);
        do {
            QCoreApplication::processEvents(QEventLoop::AllEvents,10);
            if (done()) return true;
            QThread::msleep(2);
        } while (!deadline.hasExpired());
        return false;
    };
    QByteArray proc="62 (with ) space) R "+QByteArray("0 ").repeated(18)+"20240712 42";
    if (subject(proc,62,505)!="62,20240712,505" || !subject(proc,62,0).isEmpty() ||
        !subject(proc,61,505).isEmpty() || !subject("62 (app) R 9",62,505).isEmpty()) return fail(__LINE__);
    const QByteArray login="Active=yes\nRemote=no\nClass=user\nSeat=seat0\nUser=505\nLockedHint=no\nType=wayland\nId=g1\n";
    if (localSession(login,505)!="g1" || !localSession(login,0).isEmpty() ||
        !localSession(login,506).isEmpty() || !localSession(login+"Remote=no\n",505).isEmpty()) return fail(__LINE__);
    for (const auto *field:{"Active=yes","Remote=no","Seat=seat0","LockedHint=no","Type=wayland","Class=user"})
        if (!localSession(QByteArray(login).replace(field,""),505).isEmpty()) return fail(__LINE__);
    const QByteArray policy=R"(<policyconfig><action id="io.github.kit3713.AgentMeter.review"><defaults>
        <allow_any>no</allow_any><allow_inactive>no</allow_inactive><allow_active>auth_admin</allow_active>
        </defaults></action></policyconfig>)";
    if (!policyMatches(policy) || policyMatches(QByteArray(policy).replace("auth_admin","auth_admin_keep")) ||
        policyMatches(QByteArray(policy).replace("review","wrong")) ||
        policyMatches(QByteArray(policy).replace(">no<",">yes<"))) return fail(__LINE__);
    Approval once;
    if (!once.take() || once.take()) return fail(__LINE__);
    Approval cancelled;
    cancelled.valid=false;
    if (cancelled.take()) return fail(__LINE__);
    const auto id=QString(32,'a');
    const QJsonObject machine{{"host","test-peer"},{"selectionKey","test"},{"connection","ssh"},
        {"machineID",id},{"readRoute",true},{"fresh",true},{"mode","managed"},
        {"freshUntil",now()+50},{"enrolled",true},{"role","administrator"}};
    if (!Target(machine).available()) return fail(__LINE__);
    for (const auto *key:{"host","machineID","role","enrolled","selectionKey","connection","mode","readRoute","fresh","freshUntil"}) {
        auto denied=machine;
        denied.remove(key);
        if (Target(denied).available()) return fail(__LINE__);
    }
    struct Fixture {
        bool allow=false;
        int prompts=0, lifetime=10;
        std::atomic_int started{0},stopped{0},opened{0},issued{0},read{0},wrong{0};
        std::atomic_int options{-1};
        std::atomic_bool stale{false},wrongHost{false};
    };
    const auto state=std::make_shared<Fixture>();
    Backend backend;
    backend.fakeAuth=[state](Authorize finish){++state->prompts;finish(state->allow);};
    backend.forget=[]{};
    backend.pair=[](quintptr,const GuardRecipient::Approval &claim) {
        if (!claim() || claim()) return GuardRecipient::Result{};
        return GuardRecipient::Result{QByteArray(384,'p'),{}};
    };
    backend.open=[](quintptr,const QByteArray &recipient,const QByteArray &packet,const GuardRecipient::Approval &claim) {
        if (recipient!=QByteArray(384,'p') || packet!=QByteArray(384,'s') || !claim() || claim())
            return GuardRecipient::Result{};
        return GuardRecipient::Result{"test-frame",{}};
    };
    backend.invoke=[state,id](const Request &r)->QJsonObject {
        if (r.operation=="stop") {++state->stopped;return {};}
        if (r.operation=="recipient") {
            ++state->issued;
            return {{"key","public-fixture"},{"pin",QString(64,'a')}};
        }
        if (r.operation=="fetch" || r.operation=="open") {
            if (r.host!="test-peer" || r.identity!=id || r.recipient!=QByteArray(384,'p')) ++state->wrong;
        } else if (!r.host.isEmpty() || !r.identity.isEmpty()) ++state->wrong;
        const bool remote=r.operation=="fetch" || r.operation=="open";
        if (r.operation=="review" || r.operation=="open") {
            ++state->opened;
            if (r.session!=id || (remote && r.bytes!="test-frame")) ++state->wrong;
            return {{"host",state->wrongHost?"wrong":remote?"test-peer":"This computer"},{"asOf",now()},
                {"title","Synthetic notice"},{"summary","Metadata only"},{"note","No attribution."},
                {"rows",QJsonArray{QJsonObject{{"title","Fixture category"},{"value","Changed"},{"note","Synthetic"}}}},
                {"expiresAt",now()+state->lifetime},{"fresh",!state->stale}};
        }
        if (remote) ++state->read;
        else if (r.operation.startsWith("start")) {
            state->options=int(QStringList{"start","start-access","start-network","start-both"}.indexOf(r.operation));
            if (state->options<0) ++state->wrong;
            ++state->started;
        }
        else if (r.operation!="status") ++state->wrong;
        QJsonObject result{{"session",id},{"pending",true},{"asOf",now()},{"expiresAt",now()+120},{"fresh",!state->stale}};
        if (remote) result["sealed"]=QString::fromLatin1(QByteArray(384,'s').toBase64());
        else {
            result["total"]=11+((state->options&1) ? 4 : 0)+((state->options&2) ? 2 : 0);
            result["active"]=8;
        }
        return result;
    };
    QWidget surface;
    surface.setAttribute(Qt::WA_DontShowOnScreen);
    surface.show();
    for (bool remote:{false,true}) {
        state->allow=false;
        Dialog dialog(&surface,Target(remote ? machine : QJsonObject{}),backend);
        dialog.setAttribute(Qt::WA_DontShowOnScreen);
        dialog.show();
        const auto button=[&dialog](const QString &name) {return dialog.findChild<QPushButton *>("private"+name);};
        const auto ready=[&button](const QString &name){
            const auto *control=button(name);
            return control && control->isEnabled() && control->isVisible();
        };
        auto *detail=dialog.findChild<QLabel *>("privateEvidence");
        if (!detail || !detail->text().isEmpty() || detail->textInteractionFlags()!=Qt::NoTextInteraction ||
            detail->contextMenuPolicy()!=Qt::NoContextMenu || ready("Review") || ready("Copy")) return fail(__LINE__);
        const int prompts=state->prompts;
        if (remote) {
            if (dialog.findChild<QCheckBox *>("privateFileAccess") || dialog.findChild<QCheckBox *>("privateNetwork"))
                return fail(__LINE__);
            if (!ready("Pair") || ready("Start") || ready("Fetch")) return fail(__LINE__);
            button("Pair")->click();
            if (state->prompts!=prompts+1 || state->issued || ready("Copy")) return fail(__LINE__);
            state->allow=true;
            button("Pair")->click();
            if (!wait([&]{return ready("Copy") && ready("Fetch");}) || state->read || state->issued!=1) return fail(__LINE__);
            button("Fetch")->click();
        } else {
            if (!ready("Start") || ready("Pair")) return fail(__LINE__);
            button("Start")->click();
        }
        if (!wait([&]{return ready("Review");}) || !detail->text().isEmpty() ||
            state->prompts!=prompts+(remote?2:0) || state->options!=0) return fail(__LINE__);
        const int prior=state->opened;
        state->allow=false;
        button("Review")->click();
        if (state->opened!=prior || !detail->text().isEmpty()) return fail(__LINE__);
        state->allow=true;
        button("Review")->click();
        if (!wait([&]{return ready("Conceal");}) || !detail->text().contains("Fixture category") ||
            detail->textFormat()!=Qt::PlainText || ready("Copy") || state->opened!=prior+1) return fail(__LINE__);
        if (remote) {
            auto replaced=machine;
            replaced["machineID"]=QString(32,'b');
            dialog.updateTarget(Target(replaced));
            if (dialog.isVisible() || !detail->text().isEmpty()) return fail(__LINE__);
        } else {
            QEvent lostFocus(QEvent::WindowDeactivate);
            QCoreApplication::sendEvent(&dialog,&lostFocus);
            if (!detail->text().isEmpty() || !ready("Review")) return fail(__LINE__);
            const int previousApproval=state->prompts;
            state->lifetime=2;
            button("Review")->click();
            if (!wait([&]{return ready("Conceal");}) || state->prompts!=previousApproval+1 ||
                !wait([&]{return detail->text().isEmpty() && ready("Review");})) return fail(__LINE__);
            state->lifetime=10;
            state->stale=true;
            button("Review")->click();
            if (!wait([&]{return ready("Start");}) || !detail->text().isEmpty()) return fail(__LINE__);
            state->stale=false;
        }
    }
    if (!wait([&]{return state->stopped==2;})) return fail(__LINE__);
#if defined(Q_OS_LINUX) || defined(Q_OS_WIN)
    const auto previousPrompts=state->prompts;
    for (bool earlyClose:{false,true}) {
        for (int options:{1,2,3,0}) {
            Dialog local(&surface,Target(QJsonObject{}),backend);
            local.setAttribute(Qt::WA_DontShowOnScreen);
            local.show();
            auto *files=local.findChild<QCheckBox *>("privateFileAccess");
            auto *network=local.findChild<QCheckBox *>("privateNetwork");
            auto *start=local.findChild<QPushButton *>("privateStart");
            auto *stop=local.findChild<QPushButton *>("privateStop");
            auto *scope=local.findChild<QLabel *>("alertScope");
            if (!files || !network || !start || !stop || !scope || files->isChecked() || network->isChecked() ||
                files->accessibleDescription().isEmpty() || !network->accessibleDescription().contains("30 seconds"))
                return fail(__LINE__);
            files->click();
            network->click();
            if (!(options&1)) files->click();
            if (!(options&2)) network->click();
            const int prior=state->stopped;
            start->click();
            if (files->isEnabled() || network->isEnabled()) return fail(__LINE__);
            if (earlyClose) {
                // The watch can start in the worker after the operator left.
                // Its late handle must be released exactly once.
                local.hide();
            } else {
                if (!wait([&]{return stop->isVisible();}) || files->isEnabled() || network->isEnabled() ||
                    !scope->text().contains(QString("8 of %1 notice categories").arg(QList<int>{11,15,13,17}.at(options))))
                    return fail(__LINE__);
                stop->click();
                if (files->isChecked() || network->isChecked() || !files->isEnabled() || !network->isEnabled())
                    return fail(__LINE__);
            }
            if (!wait([&]{return state->stopped==prior+1;}) || state->options!=options ||
                state->prompts!=previousPrompts || state->issued!=1 || state->read!=1 || state->wrong)
                return fail(__LINE__);
        }
    }
#endif
    Authorize late;
    backend.fakeAuth=[&late](Authorize complete){late=std::move(complete);};
    Dialog pending(&surface,Target(machine),backend);
    pending.setAttribute(Qt::WA_DontShowOnScreen);
    pending.show();
    auto *setup=pending.findChild<QPushButton *>("privatePair");
    if (!setup) return fail(__LINE__);
    setup->click();
    if (!late) return fail(__LINE__);
    auto offline=machine;
    offline["fresh"]=false;
    pending.updateTarget(Target(offline));
    late(true);
    QCoreApplication::processEvents();
    if (state->issued!=1 || pending.isVisible()) return fail(__LINE__);
    return (wait([&]{return state->stopped>=2;}) && !state->wrong) || fail(__LINE__);
}
} // namespace PrivateReviewPanels
