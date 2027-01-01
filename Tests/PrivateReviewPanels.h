#pragma once

#include "../Desktop/PrivateReview.h"

namespace PrivateReviewPanels {
using namespace Dashboard::PrivateReview;
inline QByteArray publicFixture() { return QByteArray(384,char(0x9f)); }
inline QJsonObject registration(const QString &reporter) {
    const auto actor=QString(32,'b');
    const auto value=publicFixture();
    const auto key=QStringLiteral("am1_")+QString::fromLatin1(value.toBase64(QByteArray::Base64UrlEncoding));
    const auto pin=QString::fromLatin1(QCryptographicHash::hash(value,QCryptographicHash::Sha256).toHex());
    return {{"key",key},{"pin",pin},{"controller",actor},{"reporter",reporter},
            {"preview",QStringLiteral("agentmeter manage approve-alerts %1 --expected-id %2 --recipient %3 --hours 1").arg(actor,reporter,key)}};
}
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
    if (!reviewTime(0).isEmpty() || reviewTime(1800000001)==reviewTime(1800000002) ||
        !QRegularExpression(QStringLiteral("[+-][0-9]{2}:[0-9]{2}$")).match(reviewTime(1800000001)).hasMatch())
        return fail(__LINE__);
    const auto setupFixture=registration(id);
    if (!validSetup(setupFixture,publicFixture(),id) || validSetup(setupFixture,publicFixture(),QString(32,'c')))
        return fail(__LINE__);
    for (const auto *field:{"preview","pin","controller","reporter","key"}) {
        auto invalid=setupFixture;
        invalid[field]=invalid[field].toString()+" --apply";
        if (validSetup(invalid,publicFixture(),id)) return fail(__LINE__);
    }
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
        return GuardRecipient::Result{publicFixture(),{}};
    };
    backend.open=[](quintptr,const QByteArray &recipient,const QByteArray &packet,const GuardRecipient::Approval &claim) {
        if (recipient!=publicFixture() || packet!=QByteArray(384,'s') || !claim() || claim())
            return GuardRecipient::Result{};
        return GuardRecipient::Result{"test-frame",{}};
    };
    backend.invoke=[state,id](const Request &r)->QJsonObject {
        if (r.operation=="stop") {++state->stopped;return {};}
        if (r.operation=="recipient") {
            ++state->issued;
            if (r.host!="test-peer" || r.identity!=id || r.recipient!=publicFixture()) ++state->wrong;
            return registration(id);
        }
        if (r.operation=="fetch" || r.operation=="open") {
            if (r.host!="test-peer" || r.identity!=id || r.recipient!=publicFixture()) ++state->wrong;
        } else if (!r.host.isEmpty() || !r.identity.isEmpty()) ++state->wrong;
        const bool remote=r.operation=="fetch" || r.operation=="open";
        if (r.operation=="review" || r.operation=="open") {
            ++state->opened;
            if (r.session!=id || (remote && r.bytes!="test-frame")) ++state->wrong;
            QJsonArray rows{QJsonObject{{"title","Fixture category"},{"value","Changed"},{"state","review"},
                {"note","A routine application update can also cause this notice."}}};
            if (remote) {
                for (int i=2;i<=17;++i)
                    rows.append(QJsonObject{{"title",QString("Synthetic category %1").arg(i)},
                        {"value","No recent notice"},{"note","An unavailable source cannot establish a quiet interval."}});
            }
            return {{"host",state->wrongHost?"wrong":remote?"test-peer":"This computer"},{"asOf",now()},
                {"title","Synthetic notice"},{"summary","Metadata only"},{"note","No attribution."},
                {"rows",rows},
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
        auto *option=dialog.findChild<QCheckBox *>("privateFollow");
        if (bool(option)!=remote || (option && option->isChecked())) return fail(__LINE__);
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
            if (!wait([&]{return ready("Copy") && ready("CopyPreview") && ready("Fetch");}) ||
                state->read || state->issued!=1) return fail(__LINE__);
            const auto label=dialog.findChild<QLabel *>("alertFingerprint");
            if (!label || !label->isVisible() || !label->wordWrap()) return fail(__LINE__);
            const auto displayed=label->text().section('\n',-2);
            const auto digits=displayed.split(QRegularExpression("\\s+"));
            if (digits.size()!=8 || digits.join("")!=setupFixture["pin"].toString() ||
                displayed.count('\n')!=1) return fail(__LINE__);
            for (const auto &group:digits) {
                if (group.size()!=8 || label->fontMetrics().horizontalAdvance(group)>label->width())
                    return fail(__LINE__);
            }
            button("Fetch")->click();
            if (!wait([&]{return ready("Discard") && ready("Review");}) || ready("CopyPreview") ||
                !detail->text().isEmpty()) return fail(__LINE__);
            const int before=state->opened;
            button("Discard")->click();
            if (!ready("Fetch") || ready("Discard") || ready("Review") || state->opened!=before ||
                state->prompts!=prompts+2 || state->issued!=1) return fail(__LINE__);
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
        if (ready("CopyPreview") || ready("Fetch") ||
            detail->window()!=button("Conceal")->window() ||
            !dialog.rect().contains(button("Conceal")->mapTo(&dialog,button("Conceal")->rect().center())))
            return fail(__LINE__);
        const auto *hint=dialog.findChild<QLabel *>("privateFollowHint");
        if (remote && (!hint || hint->isVisible() || ready("Discard"))) return fail(__LINE__);
        if (remote) {
            auto *area=dialog.findChild<QScrollArea *>();
            if (!area || !detail->text().contains("Synthetic category 17") ||
                !wait([&]{return area->verticalScrollBar()->maximum()>0;})) return fail(__LINE__);
            auto *hide=button("Conceal");
            const auto before=hide->mapTo(&dialog,QPoint());
            area->verticalScrollBar()->setValue(area->verticalScrollBar()->maximum());
            QCoreApplication::processEvents();
            if (!hide->isVisible() || hide->mapTo(&dialog,QPoint())!=before || area->isAncestorOf(hide))
                return fail(__LINE__);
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
    if (!wait([&]{return state->stopped==3;})) return fail(__LINE__);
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
                    !scope->text().contains(QString("8 of %1 checks armed or sampled").arg(QList<int>{11,15,13,17}.at(options))))
                    return fail(__LINE__);
                stop->click();
                if (files->isChecked() || network->isChecked() || !files->isEnabled() || !network->isEnabled())
                    return fail(__LINE__);
            }
            if (!wait([&]{return state->stopped==prior+1;}) || state->options!=options ||
                state->prompts!=previousPrompts || state->issued!=1 || state->read!=2 || state->wrong)
                return fail(__LINE__);
        }
    }
#endif
    // Each simulated clock belongs to a single operator window. Never run
    // real checks, sleep through a five-minute session or reuse an approval.
    for (const auto &mode:QStringList{"positive","manual","pause","cancel","host","expiry","unsupported",
                                      "denied","late","missing","wrong","future","extended","stale","error","late-poll"}) {
        struct Follow {
            std::atomic<qint64> time{now()};
            std::atomic_int fetches{0},polls{0},primaryStops{0},followStops{0},opens{0},wrong{0};
            int prompts=0;
        };
        const auto trace=std::make_shared<Follow>();
        const auto base=trace->time.load();
        const auto key=QString(32,'c');
        auto fake=backend;
        fake.fakeNow=[trace]{return trace->time.load();};
        fake.fakeAuth=[trace,mode](Authorize finish) {
            ++trace->prompts;
            finish(mode!="denied" || trace->prompts==1);
        };
        fake.invoke=[trace,id,key,base,mode](const Request &r)->QJsonObject {
            const auto at=trace->time.load();
            if (r.operation=="stop") {
                if (!r.host.isEmpty() || !r.identity.isEmpty() || !r.recipient.isEmpty() || !r.bytes.isEmpty()) ++trace->wrong;
                if (r.session==id) ++trace->primaryStops;
                else if (r.session==key) ++trace->followStops;
                else ++trace->wrong;
                return {};
            }
            if (r.host!="test-peer" || r.identity!=id || r.recipient!=publicFixture()) ++trace->wrong;
            if (r.operation=="recipient") return registration(id);
            if (r.operation=="fetch-follow" || r.operation=="fetch") {
                const auto n=++trace->fetches;
                if (!r.bytes.isEmpty() || !r.session.isEmpty() || (n==1)!=(r.operation=="fetch-follow")) ++trace->wrong;
                if (mode=="unsupported" && n==1) return {{"error","FOLLOW-FIXTURE-RAW"}};
                return {{"session",id},{"asOf",at},{"fresh",true},{"pending",false},
                    {"sealed",QString::fromLatin1(QByteArray(384,'s').toBase64())},{"expiresAt",at+90}};
            }
            if (r.operation=="open") {
                if (r.session!=id || r.bytes!="test-frame") ++trace->wrong;
                ++trace->opens;
                QJsonObject result{{"host","test-peer"},{"asOf",at},{"expiresAt",at+45},{"fresh",true},
                    {"title","Synthetic first review"},{"summary","Temporary"},{"note","Synthetic"},{"rows",QJsonArray{}}};
                if (mode!="missing" && trace->fetches==1) {
                    result["followSession"]=key;
                    result["followUntil"]=base+300;
                }
                return result;
            }
            if (r.operation!="follow" || r.session!=key || !r.bytes.isEmpty()) ++trace->wrong;
            const auto n=++trace->polls;
            if (mode=="error") return {{"error","FOLLOW-FIXTURE-RAW"}};
            return {{"session",mode=="wrong"?id:key},{"asOf",mode=="future"?at+11:at},
                {"pending",n==2},{"fresh",mode!="stale"},{"expiresAt",base+(mode=="extended"?301:300)},
                {"summary","FOLLOW-FIXTURE-RAW"},{"note","FOLLOW-FIXTURE-RAW"}};
        };
        Dialog dialog(&surface,Target(machine),fake);
        dialog.setAttribute(Qt::WA_DontShowOnScreen);
        dialog.show();
        auto *option=dialog.findChild<QCheckBox *>("privateFollow");
        auto *note=dialog.findChild<QLabel *>("privateFollowStatus");
        auto *evidence=dialog.findChild<QLabel *>("privateEvidence");
        auto *stop=dialog.findChild<QPushButton *>("privateStopFollow");
        const auto click=[&](const QString &name){
            auto *button=dialog.findChild<QAbstractButton *>("private"+name);
            if (!button || !button->isVisible() || !button->isEnabled()) return false;
            button->click();
            return true;
        };
        const auto idle=[&]{return wait([&]{return !dialog.testBusy();});};
        const auto pulse=[&](int seconds){
            trace->time=base+seconds;
            dialog.testPulse();
            dialog.testPulse(); // Simulate closely spaced ticks while a check is outstanding.
        };
        if (!option || !note || !evidence || !stop || option->isChecked() || !click("Pair") || !idle() ||
            !click("Follow") || !click("Fetch") || !idle() || trace->wrong || trace->polls ||
            trace->prompts!=1 || stop->isVisible()) return fail(__LINE__);
        if (mode=="unsupported") {
            if (option->isChecked() || click("Review") || trace->opens || trace->polls || trace->fetches!=1 ||
                !click("Fetch") || !idle() || trace->fetches!=2 || trace->prompts!=1 || trace->wrong)
                return fail(__LINE__);
            continue;
        }
        if (!click("Review")) return fail(__LINE__);
        if (mode=="late") {
            // Ensure the worker issued both handles, then dismiss before the
            // UI can consume its queued response. Do not race authorization.
            if (!queue()->waitForDone(2500) || trace->opens!=1) return fail(__LINE__);
            dialog.hide();
        }
        if (!idle() || !wait([&]{return trace->primaryStops==1;})) return fail(__LINE__);
        if (mode=="late" || mode=="missing" || mode=="denied") {
            if (mode=="late" && !wait([&]{return trace->followStops==1;})) return fail(__LINE__);
            pulse(30);
            if (trace->polls || stop->isVisible() || option->isChecked() ||
                (mode!="missing" && !evidence->text().isEmpty())) return fail(__LINE__);
            continue;
        }
        if (!stop->isVisible() || trace->prompts!=2 || trace->opens!=1 || evidence->text().isEmpty()) return fail(__LINE__);
        pulse(29);
        if (trace->polls || dialog.testBusy() || evidence->text().isEmpty()) return fail(__LINE__);
        if (mode=="cancel") {
            if (!click("StopFollow")) return fail(__LINE__);
        } else if (mode=="host") {
            auto changed=machine;
            changed["selectionKey"]="new pairing";
            dialog.updateTarget(Target(changed));
        } else if (mode=="expiry") pulse(300);
        else if (mode=="pause") {
            QEvent lost(QEvent::WindowDeactivate);
            QCoreApplication::sendEvent(&dialog,&lost);
            if (!evidence->text().isEmpty()) return fail(__LINE__);
        } else {
            pulse(30);
            if (mode=="late-poll") dialog.hide();
            if (!idle()) return fail(__LINE__);
            if (mode=="positive" || mode=="manual") {
                if (trace->polls!=1 || !stop->isVisible() || evidence->text().isEmpty()) return fail(__LINE__);
                pulse(45);
                if (!evidence->text().isEmpty() || trace->polls!=1) return fail(__LINE__);
                if (mode=="manual") {
                    if (!click("Fetch") || !idle() || trace->fetches!=2) return fail(__LINE__);
                } else {
                    pulse(60);
                    if (!idle() || trace->polls!=2 || !note->text().contains("New private activity")) return fail(__LINE__);
                }
            }
        }
        if (!wait([&]{return trace->followStops==1;}) || stop->isVisible() || option->isChecked() ||
            trace->prompts!=2 || trace->opens!=1 || trace->wrong) return fail(__LINE__);
        const int count=trace->polls;
        pulse(95);
        if (!idle() || trace->polls!=count || !evidence->text().isEmpty()) return fail(__LINE__);
        for (auto *label:dialog.findChildren<QLabel *>())
            if (label->text().contains("FOLLOW-FIXTURE-RAW")) return fail(__LINE__);
    }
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
