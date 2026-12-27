#include "dashboardtheme.h"
#include "workspace.h"
#include "discoverypanel.h"
#include "hub.h"
#include "claudeconnection.h"
#include "priceeditor.h"
#include "modelprofile.h"
#include "live.h"
#include "fleet.h"
#include "insights.h"
#include "navigation.h"
#include "testprofile.h"
#include "../Tests/InteractiveDesktop.h"
#include <QtWidgets>
#include <QtConcurrent/QtConcurrentRun>
#include <algorithm>

namespace {
QString compact(qint64 n)
{
    const QStringList suffix{"","K","M","B","T"};
    double v = n;
    int i = 0;
    while (v >= 1000 && i < 4) { v /= 1000; ++i; }
    return QString::number(v,'f',!i ? 0 : v >= 100 ? 1 : 2) + suffix[i];
}



const QStringList accents{"#5fe1ca","#73baff","#c4a1ff","#ffb570","#ff91b5"};
QString tint(int n) { return accents.value(n,accents.first()); }

void applyAppearance(int color, bool compactCards)
{
    static const QString original=qApp->styleSheet();
    QString css=original;
    for (const auto &value : {"#5fe1ca","#5ce1ca","#67d6c2","#60e4c7","#55c6b3","#52bba9"})
        css.replace(value,tint(color));
    const auto selection=QColor(tint(color)).darker(420).name();
    css.replace("#1e3534",selection).replace("#203938",selection);
    if (compactCards) css.replace("padding:13px","padding:8px").replace("padding:9px 12px","padding:6px 10px");
    if (css!=qApp->styleSheet()) qApp->setStyleSheet(css);
}
QIcon icon(int percent = -1, QString color=accents.first(), bool ringOnly=false)
{
    if (percent<0 && !TestProfile::interactive()) return QIcon(":/AgentMeter.png");
    QPixmap px(64,64);
    px.fill(Qt::transparent);
    QPainter p(&px);
    p.setRenderHint(QPainter::Antialiasing);
    if (TestProfile::interactive()) {
        p.setPen(Qt::NoPen);
        p.setBrush(QColor("#ffc65b"));
        p.drawRoundedRect(px.rect(),18,18);
        auto font=p.font();
        font.setPixelSize(48);
        font.setBold(true);
        p.setFont(font);
        p.setPen(QColor("#172431"));
        p.drawText(px.rect(),Qt::AlignCenter,"T");
        p.end();
        return QIcon(px);
    }
    p.setBrush(QColor("#112934"));
    p.setPen(Qt::NoPen);
    p.drawRoundedRect(px.rect(),18,18);
    p.setPen(QPen(QColor("#415262"),ringOnly?10:5));
    p.drawEllipse(QRect(6,6,52,52));
    p.setPen(QPen(QColor(color),ringOnly?10:5,Qt::SolidLine,Qt::RoundCap,Qt::RoundJoin));
    {
        p.drawArc(QRect(6,6,52,52),90*16,-qBound(0,percent,100)*360*16/100);
        if (ringOnly) { p.end(); return QIcon(px); }
        p.setPen(Qt::white);
        QFont font;
        font.setBold(true);
        font.setPixelSize(percent < 100 ? 26 : 20);
        p.setFont(font);
        p.drawText(px.rect(),Qt::AlignCenter,QString::number(percent));
    }
    return QIcon(px);
}

const QStringList fields{"Tokens today","Excl. reads","Cache hit","Tokens / min","AI CPU","AI memory",
                         "AI reads / s","AI writes / s","AI processes","Output","Active minutes",
                         "Peak minute","Cache writes","Thinking","Records","Long input","Codex left","Claude left","AG Gemini left","AG Claude/GPT left","Busy agents","Recent agents"
                         ,"Linked GPU ms/s","Worker GPU ms/s","System GPU","Est. active agents","API estimate","Terminal jobs","Subagents","Fresh input","Cache reads","Previous hour","Disk reads / s","Disk writes / s","Direct writes / s","Child writes / s"
};
QString reading(int id, const Snapshot &s)
{
    const auto &m = s.all;
    auto value = [&](QString key, QString unit) {
        const auto n = s.impact[key];
        if (!n.isDouble()) return QString("—");
        if (unit == "%" || unit == " ms/s") return QString::number(n.toDouble(),'f',1) + unit;
        if (unit=="B") return byteLabel(n,key.endsWith("Bps"));
        return compact(qRound64(n.toDouble())) + unit;
    };
    switch (id) {
    case 0: return compact(m.total());
    case 1: return compact(m.fresh+m.output);
    case 2: return m.cacheLabel();
    case 3: {
        if (s.engineMeter.value("perMinute").isDouble())
            return compact(s.engineMeter.value("perMinute").toInteger());
        qint64 tokens = 0;
        for (int i = 1; i <= 15; ++i) tokens += m.minutes.value(s.now/60-i).total();
        return s.now-QDateTime::fromSecsSinceEpoch(s.now).date().startOfDay().toSecsSinceEpoch() < 900 ?
               QString("—") : compact(tokens/15);
    }
    case 4: return value("cpuPct","%");
    case 5: return value("memoryBytes","B");
    case 6: return value("readBps","B");
    case 7: return value("writeBps","B");
    case 8: return value("linkedProcesses","");
    case 32: return value("diskReadBps","B");
    case 33: return value("diskWriteBps","B");
    case 34: return value("directWriteBps","B");
    case 35: return value("childWriteBps","B");
    case 9: return compact(m.output);
    case 10: return QString::number(m.minutes.size());
    case 11: return compact(m.peakMinute());
    case 12: return m.writesKnown ? compact(m.write)+(m.writesKnown<m.records ? "*" : "") : "—";
    case 13: return m.thinkingKnown ? compact(m.thinking)+(m.thinkingKnown<m.records ? "*" : "") : "—";
    case 14: return compact(m.records);
    case 15: return compact(m.longInput);
    case 20: return QString::number(s.busy.size());
    case 21: return QString::number(s.agents().size()-s.busy.size());
    case 22: return value("aiGPUMsPerSecond"," ms/s");
    case 23: return value("runtimeGPUMsPerSecond"," ms/s");
    case 24: return value("systemGPUPercent","%");
    case 25: {
        int n=0;
        for (auto v : s.estimates()) n+=v.toInt();
        return "≈"+QString::number(n);
    }
    case 26: return m.money();
    case 27: {
        int n=0; for (const auto &v : s.jobs) n+=int(v.size());
        return QString::number(n);
    }
    case 29: return compact(m.fresh);
    case 30: return compact(m.cached);
    case 31: {
        if (s.engineMeter.value("projectedHour").isDouble())
            return compact(s.engineMeter.value("projectedHour").toInteger());
        const auto start=QDateTime::fromSecsSinceEpoch(s.now).date().startOfDay().toSecsSinceEpoch();
        if (s.now-start<3600) return "—";
        qint64 sum=0;
        for (int i=1;i<=60;++i) sum+=m.minutes.value(s.now/60-i).total();
        return compact(sum);
    }
    case 28: {
        int n=0; for (const auto &v : s.subagents) n+=int(v.size());
        return QString::number(n);
    }
    default: {
        const auto &limits = s.quotas; // Freshness is evaluated once for the complete display sample.
        double left = 101;
        int window = 0;
        for (int minutes : {300,10080}) {
            const auto v = limits.value(Limits::key(id-16,minutes))["remainingPct"].toDouble(101);
            if (v<left) { left = v; window = minutes; }
        }
        return !window ? QString("—") : QString::number(left,'f',1)+(window==300 ? "% 5h" : "% 7d");
    }
    }
}

class Bars : public QWidget {
    QList<qint64> values;
    qint64 start = 0;
    int step = 0, selected = -1;
    QString unit;
    QList<Bucket> buckets;
public:
    std::function<void(qint64,qint64)> inspect;
    int current=-1;
    void clear() { selected=-1; update(); }
    void mousePressEvent(QMouseEvent *e) override {
        if (!inspect || values.isEmpty()) return;
        const int i = qBound(0,int(e->position().x()*values.size()/width()),int(values.size())-1);
        selected = selected==i ? -1 : i;
        const auto t = start+i*step;
        inspect(selected<0 ? -1 : t,t+step);
        update();
    }
public:
    Bars() { setMinimumHeight(115); setMouseTracking(true); setAccessibleName("Usage timeline"); }
    void set(const Metrics &m, qint64 now, int interval, int metric, QString label, qint64 pinned, qint64 anchor)
    {
        step = interval;
        int count=60;
        start = anchor>=0 ? anchor : (now/60/step - 59)*step;
        if (anchor<0 && interval==30) {
            const auto day=QDateTime::fromSecsSinceEpoch(now).date();
            start=day.startOfDay().toSecsSinceEpoch()/60;
            count=qMax(1,int((day.addDays(1).startOfDay().toSecsSinceEpoch()/60-start+step-1)/step));
        }
        current=int((now/60-start)/step);
        unit = label;
        selected = pinned>=start && pinned<start+count*step ? int((pinned-start)/step) : -1;
        buckets.fill(Bucket{},count);
        values.fill(0,count);
        for (auto [minute,n] : m.minutes.asKeyValueRange())
            if (minute >= start && minute < start+count*step && minute <= now/60) buckets[(minute-start)/step].combine(n);
        for (int i=0;i<count;++i) values[i] = buckets[i].metric(metric);
        update();
    }
    void mouseMoveEvent(QMouseEvent *event) override
    {
        if (values.isEmpty()) return;
        const int i = qBound(0,int(event->position().x()*values.size()/width()),int(values.size())-1);
        const auto time = QDateTime::fromSecsSinceEpoch((start+i*step)*60);
        QToolTip::showText(event->globalPosition().toPoint(),time.toString(step>30 ? "dd MMM hh:mm" : "hh:mm") + "   " +
                           unit + "   " + (unit=="API cost" ? buckets[i].money() : values[i]<0 ? QString("—") : QLocale().toString(values[i])) +
                           QString("\nFresh %1 · Read %2 · Out %3\nRecords %4 · Writes reported %5 · Thinking reported %6")
                           .arg(buckets[i].fresh).arg(buckets[i].cached).arg(buckets[i].output)
                           .arg(buckets[i].records).arg(buckets[i].writesKnown).arg(buckets[i].thinkingKnown),this);
    }
    void paintEvent(QPaintEvent *) override
    {
        if (values.isEmpty()) return;
        QPainter p(this);
        const double w = width()/double(values.size());
        const double peak = qMax<qint64>(1,*std::max_element(values.cbegin(),values.cend()));
        for (int j = 0; j < 4; ++j)
            p.fillRect(0,5+j*(height()-28)/3,width(),1,QColor("#2c3948"));
        for (int i = 0; i < values.size(); ++i) {
            if (i==selected) p.fillRect(QRectF(w*i,0,w,height()-23),QColor("#344e64"));
            const double h = (height()-28)*qMax<qint64>(0,values[i])/peak;
            if (unit=="Total" && values[i]>0) {
                double bottom = height()-23;
                auto segment = [&](qint64 n,QColor color) {
                    const double size = h*n/values[i];
                    bottom -= size;
                    p.fillRect(QRectF(w*i,bottom,w-2,size),color);
                };
                segment(buckets[i].fresh,QColor("#50cdb8"));
                segment(buckets[i].cached,QColor("#9e92fa"));
                segment(buckets[i].output,QColor("#f0b579"));
            } else {
                p.fillRect(QRectF(w*i,height()-23-h,w-2,h),i==current ? QColor("#eab776") : QColor("#50cdb8"));
                if (values[i]<0 && buckets[i].records) p.fillRect(QRectF(w*i,height()-26,w-2,3),QColor("#eab776"));
            }
            if ((i%qMax(1,int(values.size()/(width()<450?3:4)))==0 && i*w<width()-95) || i==values.size()-1) {
                p.setPen(QColor("#acbdcd"));
                p.drawText(i==values.size()-1 ? width()-42 : int(i*w),height()-3,
                           QDateTime::fromSecsSinceEpoch((start+i*step)*60).toString(step>30 ? "dd MMM" : "hh:mm"));
            }
        }
    }
};

class Window : public QWidget {
    QSettings prefs;
    QWidget *fleetPage=new QWidget;
    AnalysisWorkspace *analysis = new AnalysisWorkspace;
    QComboBox *costHost=new QComboBox;
    QMap<QString,QJsonObject> comparisons;
    CostComparison *costTable=new CostComparison;
    QLabel *folderState=new QLabel;
    QPushButton *disconnectFolder=new QPushButton("Disconnect folder");
    QLabel *fleetBanner=new QLabel;
    QTreeWidget *hosts=new QTreeWidget;
    QComboBox *fleetHost=new QComboBox, *fleetField=new QComboBox;
    ResourceTrend *fleetChart=new ResourceTrend;
    QJsonObject histories;
    void drawHistory() {
        const auto points=histories.value(fleetHost->currentText()).toArray();
        const int field=fleetField->currentIndex()+1;
        const bool cpuMetric=field==1 || field==4;
        QList<QPair<qint64,double>> values;
        for (QJsonValue raw : points) {
            const auto p=raw.toArray();
            const auto n=p.at(field).toInteger();
            const auto t=p.at(0).toInteger();
            if (!values.isEmpty()) for (auto m=values.last().first/60+1;m<t/60;++m) values.append({m*60,-1});
            values.append({t,n<0 ? -1. : n/(cpuMetric?10.:1048576.)});
        }
        fleetChart->set(values,cpuMetric?"%":field==2?" MiB":" MiB/s","Reported hour · hover for local time");
        for (QWidget *w : QList<QWidget*>{fleetHost,fleetField,fleetChart}) w->setVisible(!points.isEmpty());
    }
    struct FleetView {
        QJsonObject inventory, local;
        QString folder;
        bool folderAvailable = false;
    };
    QFutureWatcher<FleetView> fleetReader;
    bool readingFleet=false, readAgain=false;
    QTimer pollTimer;
    std::shared_ptr<Hub::Publisher> publisher;
    bool publishing=false, publishAgain=false;
    QString hubStatus;
    // Only value snapshots and shared services enter the pool. The window
    // owns the completion connection and gets every UI update on its thread.
    template<class Task, class Completion>
    void fleetTask(Task task, Completion completion) {
        using Job = QFutureWatcher<decltype(task())>;
        auto *job=new Job(this);
        connect(job,&Job::finished,this,[job,completion=std::move(completion)]{
            const auto result=job->result();
            job->deleteLater();
            completion(result);
        });
        job->setFuture(QtConcurrent::run(std::move(task)));
    }
    void publishFleet() {
        if (testing || TestProfile::interactive()) return;
        if (publishing) { publishAgain=true; return; }
        publishing=true;
        if (!publisher) {
            publisher=Hub::Publisher::background();
            connect(qApp,&QCoreApplication::aboutToQuit,this,[this]{
                pollTimer.stop();
                publisher->stop();
            });
        }
        fleetTask([writer=publisher,sample=data]{return writer->tick(&sample);},
                  [this](const QString &status){
            publishing=false;
            hubStatus=status;
            describeHost();
            if (publishAgain) { publishAgain=false; publishFleet(); }
        });
    }
    void remoteSetup() {
        QDialog dlg(this);
        dlg.setWindowTitle("Set up a machine over SSH");
        QFormLayout form(&dlg);
        QLabel info("Configure one computer you administer. This uses a trusted SSH alias. Nothing is installed until you review and apply the plan.");
        info.setWordWrap(true); info.setMinimumWidth(410); form.addRow(&info);
        QLineEdit target,hub,peer;
        QComboBox os,kind;
        os.addItems({"Linux","macOS","Windows"});
        kind.addItems({"Reporter","Linked aggregator"});
        QCheckBox install("Install matching release for this user");
        QCheckBox phone("Private phone summary"),share("Read-only SSH fleet export");
        QCheckBox windows("The added peer runs Windows"),start("Start watcher at user login");
        form.addRow("Target SSH alias",&target); form.addRow("Target system",&os); form.addRow(&install);
        form.addRow("Aggregator name (optional)",&hub); form.addRow(&phone); form.addRow(&share);
        form.addRow("Peer alias on target (optional)",&peer); form.addRow("Peer type",&kind); form.addRow(&windows);
        form.addRow(&start);

        QDialogButtonBox buttons(QDialogButtonBox::Ok|QDialogButtonBox::Cancel);
        buttons.button(QDialogButtonBox::Ok)->setText("Review");
        connect(&buttons,&QDialogButtonBox::accepted,&dlg,&QDialog::accept);
        connect(&buttons,&QDialogButtonBox::rejected,&dlg,&QDialog::reject);
        form.addRow(&buttons);
        while (dlg.exec()==QDialog::Accepted) {
            Hub::Setup p{target.text().trimmed(),os.currentText().toLower(),hub.text().trimmed(),peer.text().trimmed(),
                         install.isChecked(),phone.isChecked(),share.isChecked(),kind.currentIndex()==1,windows.isChecked(),start.isChecked()};
            const auto plan=p.preview();
            if (plan.isEmpty()) {
                QMessageBox::warning(this,"Check setup","Use short SSH aliases. Enter a unique aggregator name together with at least one sharing option.");
                continue;
            }
            if (QMessageBox::question(this,"Apply remote setup?",plan,QMessageBox::Yes|QMessageBox::No,QMessageBox::No)!=QMessageBox::Yes) continue;
            auto task=new QFutureWatcher<QString>(this);
            connectionState->setText("Setting up "+p.host+"…"); connectionState->show();
            connect(task,&QFutureWatcher<QString>::finished,this,[this,task,p]{
                auto error=task->result(); task->deleteLater(); describeHost();
                if (error.isEmpty()) {
                    QMessageBox::information(this,"Setup complete",p.host+" verified. "+(p.start?"Watcher configured. ":"Run the dashboard or fleet watch there. ")+"Use Add via SSH to view it here.");
                    if (p.phone && QMessageBox::question(this,"Private phone address","Copy this machine’s private phone path to the clipboard? Append it to the private HTTPS address.")==QMessageBox::Yes) {
                        auto path=new QFutureWatcher<QString>(this);
                        connect(path,&QFutureWatcher<QString>::finished,this,[this,path]{
                            auto value=path->result(); path->deleteLater();
                            if (value.isEmpty()) QMessageBox::warning(this,"Phone","Unable to read the private path.");
                            else QApplication::clipboard()->setText(value);
                        });
                        path->setFuture(QtConcurrent::run([p]{ QString v; p.apply(&v); return v; }));
                    }
                }
                else QMessageBox::warning(this,"Setup incomplete",error+" Check the target before retrying. Earlier steps may have completed.");
            });
            task->setFuture(QtConcurrent::run([p]{return p.apply();}));
            break;
        }
    }
    void configureHub() {
        QDialog dlg(this);
        dlg.setWindowTitle("Fleet aggregator");
        QFormLayout form(&dlg);
        auto role=Hub::role();
        QLabel info("Collect once here while AgentMeter runs. Use an always-on computer for access while your laptop sleeps. Each machine needs a unique name.");
        info.setWordWrap(true); info.setMinimumWidth(370);
        form.addRow(&info);
        QLineEdit name(role.value("name").toString());
        name.setPlaceholderText("Example: studio-server");
        form.addRow("This machine",&name);
        QCheckBox phone("Serve a read-only phone summary on 127.0.0.1:8098");
        QCheckBox share("Allow fleet export over existing SSH connections");
        phone.setChecked(!role.value("key").toString().isEmpty());
        share.setChecked(role.value("share").toBool());
        form.addRow(&phone); form.addRow(&share);
        QLabel privacy("Phone includes linked fleets. SSH shares this computer and direct machines only, without model names or session titles. Use a private HTTPS proxy on your LAN or VPN. Keep the phone path private. Saving rotates the path.");
        privacy.setWordWrap(true); form.addRow(&privacy);
        QPushButton copy("Copy private phone path");
        copy.setEnabled(phone.isChecked()); form.addRow(&copy);
        connect(&copy,&QPushButton::clicked,&dlg,[&]{
            const auto key=Hub::role().value("key").toString();
            if (!key.isEmpty()) { QApplication::clipboard()->setText("/"+key+"/feed.json"); copy.setText("Copied · append to your HTTPS address"); }
        });
        QDialogButtonBox buttons(QDialogButtonBox::Save|QDialogButtonBox::Cancel);
        auto off=buttons.addButton("Turn off",QDialogButtonBox::DestructiveRole);
        off->setEnabled(!role.isEmpty());
        connect(off,&QPushButton::clicked,&dlg,[&]{dlg.done(2);});
        connect(&buttons,&QDialogButtonBox::accepted,&dlg,&QDialog::accept);
        connect(&buttons,&QDialogButtonBox::rejected,&dlg,&QDialog::reject);
        form.addRow(&buttons);
        const int result=dlg.exec();
        if (!result) return;
        const bool servePhone=result==1 && phone.isChecked();
        fleetTask([result,alias=name.text().trimmed(),servePhone,exporting=share.isChecked()]{
            return result==2 ? Hub::disable() : Hub::configure(alias,servePhone,exporting);
        },[this,servePhone](bool ok){
            if (!ok) {
                QMessageBox::warning(this,"Fleet","Check the unique name, sharing options and storage permissions.");
                return;
            }
            publishFleet();
            refreshFleet();
            if (servePhone) QMessageBox::information(this,"Phone setup","Forward your private HTTPS address to http://127.0.0.1:8098. Reopen Aggregator and copy the new phone path to append to that address.");
        });
    }
    QSet<QString> pending;
    QHash<QString,QString> notices;
    QJsonArray registrations;
    QString registrationError;
    quint64 registrationRevision=0;
    bool changingRegistration=false, readingRegistrations=false;
    QComboBox *connections=new QComboBox;
    QLabel *connectionState=new QLabel;
    QPushButton *addConnection=new QPushButton("Add via SSH…");
    QPushButton *retryPolling=new QPushButton("Refresh");
    QPushButton *pausePolling=new QPushButton("Pause");
    QPushButton *forgetConnection=new QPushButton("Disconnect");
    bool pollingPaused(const QString &host) const {
        for (QJsonValue peer : registrations)
            if (peer["host"].toString()==host) return peer["paused"].toBool(true);
        return true;
    }
    void connectionButtons() {
        const auto host=connections->currentText();
        const bool enabled=!host.isEmpty() && !changingRegistration;
        const bool paused=pollingPaused(host);
        addConnection->setEnabled(!changingRegistration);
        pausePolling->setText(enabled && paused ? "Resume" : "Pause");
        pausePolling->setEnabled(enabled);
        retryPolling->setEnabled(enabled && !paused && !pending.contains(host));
        forgetConnection->setEnabled(enabled);
    }
    void describeHost() {
        QStringList lines;
        if (!hubStatus.isEmpty()) lines<<hubStatus;
        if (!registrationError.isEmpty()) lines<<registrationError;
        for (QJsonValue p : std::as_const(registrations)) {
            const auto name=p["host"].toString();
            lines<<name+(p["hub"].toBool()?" (aggregator)":"")+"   ·   "+(p["paused"].toBool() ? "Polling paused" : pending.contains(name) ? "Refreshing…" : notices.value(name,"Waiting for report"));
        }
        connectionState->setText(lines.join("\n"));
        connectionState->setVisible(!lines.isEmpty());
        connectionButtons();
    }
    void showRegistrations(const QJsonObject &reply) {
        const auto rows=reply.value("connections");
        registrationError=rows.isArray() ? QString{} : reply.value("error").toString("Fleet connections unavailable.");
        registrations=rows.toArray();
        const auto selected=connections->currentText();
        const QSignalBlocker guard(connections);
        connections->clear();
        for (QJsonValue p : std::as_const(registrations)) connections->addItem(p["host"].toString());
        connections->setCurrentText(selected);
        notices.removeIf([this](auto item){return connections->findText(item.key())<0;});
        describeHost();
    }
    void reloadRegistrations(const QString &only={},bool poll=true) {
        const auto revision=++registrationRevision;
        readingRegistrations=true;
        fleetTask([]{return Hub::list();},[this,revision,only,poll](const QJsonObject &reply){
            if (revision!=registrationRevision) return;
            readingRegistrations=false;
            changingRegistration=false;
            showRegistrations(reply);
            if (poll) pollSelected(only);
            refreshFleet();
        });
    }
    template<class Task>
    void changeRegistration(Task update, const QString &failure, const QString &only={}) {
        if (changingRegistration || testing || TestProfile::interactive()) return;
        changingRegistration=true;
        ++registrationRevision; // Discard any connection list read before this change.
        connectionButtons();
        fleetTask(std::move(update),[this,failure,only](bool ok){
            reloadRegistrations(only,ok);
            if (!ok) QMessageBox::warning(this,"Fleet",failure);
        });
    }
    QFuture<QJsonObject> folderHistory;
    void pollFleet() {
        if (testing || TestProfile::interactive()) return;
        publishFleet();
        if (!prefs.value("fleetFolder").toString().isEmpty() && !folderHistory.isRunning()) {
            const auto capture=[] {
                return Hub::claim() ? Engine::query({"manage"},{{"fleetAction","recordFolder"}}) : QJsonObject{};
            };
            folderHistory=QtConcurrent::run(capture);
        }
        if (!changingRegistration && !readingRegistrations) reloadRegistrations();
    }
    void pollSelected(const QString &only) {
        if (testing || TestProfile::interactive() || changingRegistration) return;
        for (QJsonValue p : std::as_const(registrations)) {
            const auto host=p["host"].toString();
            if (p["paused"].toBool(true) || (!only.isEmpty() && host!=only)) continue;
            if (pending.contains(host)) continue;
            pending.insert(host);
            fleetTask([p,automatic=only.isEmpty()] {
                return Hub::claim() ? Hub::pull(p,automatic) : QString("Using background watcher or storage unavailable");
            },[this,host](const QString &result){
                pending.remove(host);
                if (!pollingPaused(host))
                    notices[host]=result=="ok" ? "Updated "+QTime::currentTime().toString("hh:mm:ss") : result;
                describeHost();
                if (pending.isEmpty()) refreshFleet();
            });
        }
        describeHost();
    }
    void addComputer() {
        QDialog dlg(this);
        dlg.setWindowTitle("Add computer or server");
        QFormLayout form(&dlg);
        QLabel info("Use an existing trusted SSH alias or host, including over Tailscale. The remote account needs AgentMeter 0.4.7 or newer. Each minute, collect activity, quotas and impact without command lines or prompts.");
        info.setWordWrap(true); info.setMinimumWidth(340);
        form.addRow(&info);
        QLineEdit alias;
        form.addRow("SSH alias",&alias);
        QComboBox system;
        system.addItems({"Windows","Mac or Linux"});
        form.addRow("System",&system);
        QCheckBox models("Include model names");
        models.setChecked(true); form.addRow(&models);
        QCheckBox link("Read a linked aggregator instead of one machine");
        QLineEdit exclude; exclude.setPlaceholderText("This machine’s name there (optional)");
        exclude.setEnabled(false);
        form.addRow(&link); form.addRow("Exclude",&exclude);
        connect(&link,&QCheckBox::toggled,&dlg,[&](bool on){exclude.setEnabled(on);models.setDisabled(on);});
        QDialogButtonBox actions(QDialogButtonBox::Ok|QDialogButtonBox::Cancel);
        auto ok=actions.button(QDialogButtonBox::Ok);
        ok->setText("Connect"); ok->setEnabled(false);
        connect(&alias,&QLineEdit::textChanged,&dlg,[ok](const QString &v){ok->setEnabled(Hub::valid(v.trimmed()));});
        connect(&actions,&QDialogButtonBox::accepted,&dlg,&QDialog::accept);
        connect(&actions,&QDialogButtonBox::rejected,&dlg,&QDialog::reject);
        form.addRow(&actions);
        if (dlg.exec()!=QDialog::Accepted) return;
        changeRegistration([host=alias.text().trimmed(),windows=system.currentIndex()==0,
                            details=models.isChecked(),hub=link.isChecked(),excluded=exclude.text().trimmed()] {
            return Hub::add(host,windows,!hub && details,hub,hub ? excluded : QString{});
        },"Check the alias, permissions or 16-host limit.");
    }
    void refreshFleet() {
        if (TestProfile::interactive() || tabs->currentIndex()!=7) return;
        if (readingFleet) { readAgain=true; return; }
        readingFleet=true;
        const auto folder=prefs.value("fleetFolder").toString();
        fleetReader.setFuture(QtConcurrent::run([sample=data,fixture=testing,folder] {
            FleetView view;
            view.inventory=fixture ? QJsonObject{{"hosts",0},{"machines",QJsonArray{}}} : Hub::inventory(true);
            view.folder=folder;
            view.folderAvailable=!folder.isEmpty() && QDir(folder).exists();
            if (sample.now) {
                auto local=Fleet::report(sample,"local",sample.sampleSeconds,true,true);
                if (!local.isEmpty()) {
                    local["connection"]="local"; local["fresh"]=true; local["ageSeconds"]=0;
                    // Keep render-only prices out of the versioned machine report.
                    if (local.value("localUsage").isArray() && !sample.localComparison.isEmpty())
                        local.insert("localComparison",sample.localComparison);
                    view.local=local;
                }
            }
            return view;
        }));
    }
    void renderFleet(const FleetView &view) {
        if (tabs->currentIndex()!=7) return;
        const auto error=Hub::inventoryError(view.inventory);
        const auto f=error.isEmpty() ? view.inventory : QJsonObject{};
        const auto live=f["hosts"].toInt();
        const QStringList titles{"Remote AI CPU","AI memory","AI writes / sec","API estimate"};
        const QStringList values{f["aiCPUPercent"].isDouble()?QString::number(f["aiCPUPercent"].toDouble(),'f',1)+"%":QString("—"),
            byteLabel(f["memoryBytes"]),byteLabel(f["writeBps"],true),
            f["estimatedLabel"].toString("—")};
        const QStringList notes{"Weighted by cores",QString("%1 live machines").arg(live),
            QString("%1 shell jobs").arg(f["jobs"].toInteger()),QString("%1 / %2 priced").arg(f["priced"].toInteger()).arg(f["records"].toInteger())};
        const QStringList colors{accentColor,"#60b6ff","#bb94fc","#ff9e70"};
        for (int i=0;i<cards.size();++i) {
            const auto note=!error.isEmpty() ? QString("Unavailable") : live ? notes[i] : QString("No live remotes");
            cards[i]->setText(titles[i]+"<br><span style='font-size:21px;color:"+colors[i]+"'><b>"+
                values[i].toHtmlEscaped()+"</b></span><br>"+note);
            cards[i]->setToolTip(error.isEmpty() ? "Fresh remote reports only · "+notes[i] : error);
            cards[i]->show();
        }
        QSet<QString> expanded;
        for (int i=0;i<hosts->topLevelItemCount();++i)
            if (hosts->topLevelItem(i)->isExpanded()) expanded.insert(hosts->topLevelItem(i)->text(0));
        hosts->clear();
        histories={};
        const auto selectedHost=fleetHost->currentText();
        QSignalBlocker guard(fleetHost);
        fleetHost->clear();
        fleetBanner->setToolTip(error);
        fleetBanner->setText(!error.isEmpty() ? "Fleet inventory unavailable. "+error :
            f["machines"].toArray().isEmpty() ? "Add a trusted computer or select a reports folder." :
            QString("Remote fleet   ·   %1 live hosts  ·  ≈%2 agents  ·  %3 tokens  ·  %4 partial  ·  %5 ignored")
            .arg(f["hosts"].toInt()).arg(f["estimatedAgents"].toInteger()).arg(compact(f["tokens"].toInteger()))
            .arg(f["partialHosts"].toInt()).arg(f["ignored"].toInt()));
        if (f.value("incomplete").toBool())
            fleetBanner->setText(fleetBanner->text()+"\nIncomplete inventory. Some remote reports are unavailable.");
        if (f["hosts"].toInt()>0) {
            auto leader=[&](const QString &key,const QString &caption) {
                auto row=f["leaders"][key].toObject();
                QString label=row["host"].toString("—");
                if (!row.isEmpty()) label+=" "+(key=="cpuPercent" ? QString::number(row["value"].toDouble(),'f',1)+"%" :
                    byteLabel(row["value"],key=="writeBps"));
                return caption+"  "+label+QString(" (%1/%2)").arg(f["reporting"][key].toInt()).arg(f["hosts"].toInt());
            };
            fleetBanner->setText(fleetBanner->text()+"\n"+leader("cpuPercent","Top CPU")+"    ·    "+
                leader("memoryBytes","Memory")+"    ·    "+leader("writeBps","Writes"));
            fleetBanner->setToolTip("Highest positive measurements on fresh hosts. Counts show reporting hosts / live hosts.");
        }
        auto show=[](QJsonValue v) {return v.isDouble() ? QString::number(v.toDouble(),'f',1) : QString("—");};
        auto size=[](QJsonValue v) {return v.isDouble() ? compact(v.toInteger()) : QString("—");};
        const auto &path=view.folder;
        disconnectFolder->setVisible(!path.isEmpty());
        folderState->setText(path.isEmpty() ? "No folder connected" : view.folderAvailable ? QDir(path).dirName() : "Folder unavailable");
        folderState->setToolTip(path);
        auto machines=f["machines"].toArray();
        const auto subscriptions=f["accounts"].toArray();
        if (!subscriptions.isEmpty()) {
            auto group=new QTreeWidgetItem(hosts,QStringList{"Remote accounts",QString::number(subscriptions.size())});
            for (QJsonValue row : subscriptions) {
                QStringList quota;
                for (QJsonValue w : row["windows"].toArray())
                    quota<<(w["minutes"].toInt()==300 ? QString("5h "):QString("7d "))+
                        (w["uncapped"].toInt() ? QString("Unlimited") : show(w["remainingPct"])+"% left");
                auto item=new QTreeWidgetItem(group,QStringList{row["tool"].toString()+" · "+row["account"].toString(),
                    row["hosts"].toVariant().toStringList().join(", "),quota.join(" · "),{},{},{},
                    size(row["input"]),size(row["cached"]),size(row["output"]),show(row["estimatedUSD"])});
                item->setToolTip(0,"Host totals include each machine’s usage today. Linked accounts share one reading per window.");
            }
        }
        const QString previous=costHost->currentData().toString();
        QSignalBlocker costGuard(costHost);
        comparisons.clear();
        costHost->clear();
        costHost->addItem("Compare local AI savings by machine…",QString());
        if (f["savingsHosts"].toInt()) {
            costHost->addItem(QString("Remote fleet · %1/%2 live hosts").arg(f["savingsHosts"].toInt()).arg(f["hosts"].toInt()),"@remote");
            comparisons["@remote"]=f["localComparison"].toObject();
        }
        if (!view.local.isEmpty()) machines.prepend(view.local);
        for (QJsonValue r : machines) {
            const bool here=r["connection"]=="local";
            const auto id=here ? QString("This computer") : r["id"].toString();
            if (r["fresh"].toBool() && r["localComparison"].isObject()) {
                costHost->addItem(id,id);
                comparisons[id]=r["localComparison"].toObject();
            }
            if (r["history"].isArray()) {
                histories[id]=r["history"];
                fleetHost->addItem(id);
            }
            auto host=new QTreeWidgetItem(hosts,QStringList{id,r["platform"].toString(),r["fresh"].toBool()?"Live":"Stale",
                show(r["aiCPUPercent"]),byteLabel(r["aiMemoryBytes"]),byteLabel(r["writeBytesPerSecond"],true)});
            const auto via=r["connection"].toString();
            host->setText(1,r["platform"].toString()+" · "+(via.startsWith("hub:") ? "Via "+via.mid(4) :
                here ? QString("Local") : via=="ssh" ? QString("SSH") : QString("Folder")));
            if (r["systemCPUPercent"].isDouble()) new QTreeWidgetItem(host,QStringList{"System","Whole machine","",show(r["systemCPUPercent"])});
            if (here) host->setToolTip(0,"This computer is separate from remote totals.");
            else {
                const auto findings=r["diagnostics"].toArray();
                const auto target=via.startsWith("hub:") ? via.mid(4) : via=="ssh" ? id : QString();
                const QMap<QString,QString> names{{"cpuPct","AI CPU"},{"runtimeCPUPercent","Runtime CPU"},
                    {"memoryBytes","AI memory"},{"writeBps","AI writes"},{"coverage","Report"}};
                if (!findings.isEmpty()) {
                    auto group=new QTreeWidgetItem(host,QStringList{"Diagnostics",findings.first()["state"].toString()});
                    group->setExpanded(true);
                    for (QJsonValue row : findings) {
                        auto format=[&](QJsonValue v) {
                            if (!v.isDouble()) return QString("—");
                            if (row["unit"]=="percent") return QString::number(v.toDouble(),'f',1)+"%";
                            return byteLabel(v,row["unit"]=="bytes/s");
                        };
                        const auto metric=row["metric"].toString();
                        QString line=names.value(metric)+"   ·   "+row["state"].toString();
                        if (metric!="coverage") line+=QString("   ·   %1 → %2   ·   %3/15 → %4/5 min")
                            .arg(format(row["baselineMedian"]),format(row["recentMedian"]))
                            .arg(row["baselineSamples"].toInt()).arg(row["recentSamples"].toInt());
                        auto item=new QTreeWidgetItem(group,QStringList{line});
                        item->setFirstColumnSpanned(true);
                        item->setToolTip(0,line+"\n"+row["action"].toString());
                        if (row["rank"].toInt()>=2) item->setForeground(0,QColor("#ffac76"));
                        auto action=new QTreeWidgetItem(item,QStringList{row["action"].toString()});
                        action->setFirstColumnSpanned(true);
                    }
                    QString alias;
                    for (int index=0;index<connections->count();++index)
                        if (Hub::id(connections->itemText(index))==target) alias=connections->itemText(index);
                    if (!alias.isEmpty()) {
                        auto button=new QPushButton("Refresh "+alias);
                        button->setEnabled(!pollingPaused(alias) && !pending.contains(alias));
                        connect(button,&QPushButton::clicked,this,[this,alias]{pollSelected(alias);});
                        hosts->setItemWidget(group,1,button);
                        group->setText(2,findings.first()["state"].toString());
                    }
                }
            }
            if (r["diskWriteBytesPerSecond"].isDouble() || r["readBytesPerSecond"].isDouble()) {
                new QTreeWidgetItem(host,QStringList{"AI reads",r["platform"]=="Windows"?"Transfers":"Storage",byteLabel(r["readBytesPerSecond"],true)});
                new QTreeWidgetItem(host,QStringList{"Host disk","Reads",byteLabel(r["diskReadBytesPerSecond"],true),"","",byteLabel(r["diskWriteBytesPerSecond"],true)});
                new QTreeWidgetItem(host,QStringList{"AI clients","Direct writes","","","",byteLabel(r["directWriteBytesPerSecond"],true)});
                new QTreeWidgetItem(host,QStringList{"Child tools","Writes","","","",byteLabel(r["childWriteBytesPerSecond"],true)});
            }
            for (QJsonValue t : r["tools"].toArray())
                new QTreeWidgetItem(host,QStringList{t["id"].toString(),"",size(t["agents"]),show(t["cpuPercent"]),
                    byteLabel(t["memoryBytes"]),byteLabel(t["writeBps"],true),size(t["input"]),size(t["cached"]),size(t["output"]),show(t["estimatedUSD"])});
            if (r["tools"].toArray().isEmpty()) for (QJsonValue t : r["tokens"].toArray())
                new QTreeWidgetItem(host,QStringList{t["provider"].toString(),"Tokens only","","","","",
                    size(t["input"]),size(t["cached"]),size(t["output"])});
            for (QJsonValue t : r["models"].toArray())
                new QTreeWidgetItem(host,QStringList{t["model"].toString(),t["tool"].toString(),"","","","",
                    size(t["input"]),size(t["cached"]),size(t["output"])});
            host->setText(2,host->text(2)+QString(" · %1s").arg(qMax<qint64>(0,r["ageSeconds"].toInteger())));
            if (r["fresh"].toBool()) {
                const auto readings=r["readings"].toObject();
                for (const auto &group : readings.keys()) {
                    const auto rows=readings.value(group).toArray();
                    auto header=new QTreeWidgetItem(host,QStringList{group+"  ·  "+QString::number(rows.size())});
                    for (QJsonValue entry : rows) {
                        const auto v=entry["values"].toObject();
                        const auto state=group=="quotas" ? (v.value("minutes").toInt()==300 ? QString("5h ") : QString("7d "))+
                            (v.value("uncapped").toInt() ? QString("Unlimited") : show(v.value("remainingPct"))+"% left") :
                            group=="agents" ? QString(v.value("running").toInt()?"Busy":"Recent") : QString();
                        auto item=new QTreeWidgetItem(header,QStringList{entry["tool"].toString()+(entry["account"].isString() ? " · "+entry["account"].toString().left(8):QString()),entry["model"].toString(),state,
                            show(v.value("cpuPct")),byteLabel(v.value("memoryBytes")),byteLabel(v.value("writeBps"),true),
                            size(v.value("input")),size(v.value("cached")),size(v.value("output")),show(v.value("estimatedUSD"))});
                        for (auto field=v.begin();field!=v.end();++field)
                            new QTreeWidgetItem(item,QStringList{field.key(),QString::number(field.value().toDouble(),'g',12)});
                    }
                }
            }
            if (r["truncated"].toBool()) new QTreeWidgetItem(host,QStringList{"Some rows omitted"});
            host->setExpanded(expanded.contains(id));
        }
        costHost->setCurrentIndex(qMax(0,costHost->findData(previous)));
        costHost->setVisible(costHost->count()>1);
        costTable->load(comparisons.value(costHost->currentData().toString()));
        if (histories.contains(selectedHost)) fleetHost->setCurrentText(selectedHost);
        drawHistory();
    }
    QTabBar *tabs = new QTabBar;
    QList<QPushButton*> links;
    QList<ProviderButton*> providers;
    QVBoxLayout *providerLayout=new QVBoxLayout;
    QLabel *heading=new QLabel;
    QScrollArea *workspace=new QScrollArea;
    void resetScroll() {
        workspace->horizontalScrollBar()->setValue(0);
        workspace->verticalScrollBar()->setValue(0);
    }
    void highlight() {
        for (int i=0;i<links.size();++i) links[i]->setChecked(source.isEmpty() && tabs->currentIndex()==i);
        for (auto *button : providers) button->setChecked(source==button->text());
        heading->setText(source.isEmpty() ? tabs->tabText(tabs->currentIndex()) : source);
    }
    Insights *insights = new Insights;
    QWidget *traffic = new QWidget;
    QComboBox *period = new QComboBox;
    QDateEdit *from = new QDateEdit(QDate::currentDate().addDays(-6));
    QDateEdit *through = new QDateEdit(QDate::currentDate());
    QPushButton *load = new QPushButton("Load range");
    QFutureWatcher<Snapshot> history;
    quint64 rangeRevision = 0;
    quint64 requestedRange = 0;
    QFutureWatcher<QJsonObject> planWatcher;
    QJsonObject cliLimits;
    QuotaSchedule planSchedule;
    QMap<QString,QString> planWarnings;
    Snapshot data, past;
    bool historic() const { return period->currentIndex()>0 && past.now!=0; }
    Snapshot &scopeData() { return historic() ? past : data; }
    void checkLimits() {
        // Check one configured home at a time. Re-read preferences before
        // starting the next process, including after a user turns checks off.
        if (testing || !planSchedule.idle() || TestProfile::active()) return;
        const auto now = QuotaSchedule::Clock::now();
        const auto &profiles = Accounts::all();
        const QStringList checks{"checkCodex","checkClaude","checkAgy"};
        const QStringList tools{"codex","claude","agy"};
        int selected = -1;
        auto oldest = now;
        for (int i = 0; i < profiles.size(); ++i) {
            const auto &profile = profiles.at(i);
            if (profile.kind < 0 || profile.kind > 2 || !prefs.value(checks.at(profile.kind),false).toBool()) continue;
            if (!planSchedule.eligible(profile.key,now)) continue;
            const auto last = planSchedule.last(profile.key);
            if (!last) { selected = i; break; }
            if (*last >= oldest) continue;
            selected = i;
            oldest = *last;
        }
        if (selected < 0) return;
        const auto &profile = profiles.at(selected);
        const auto tool = tools.at(profile.kind);
        const auto ticket = planSchedule.queue(profile.key,profile.kind);
        if (!ticket) return;
        const auto read = [tool,selected,ticket] { return Limits::check(tool,selected,ticket); };
        planWatcher.setFuture(QtConcurrent::run(read));
    }
    QLocalServer server;
    qint64 lastSummary = 0;
    QSystemTrayIcon tray{icon()};
    QMenu popup;
    QWidget panel;
    QLabel *panelCosts = new QLabel;
    void updatePanelCosts() {
        const auto periods = data.widgetComparison.value("periods").toArray();
        const auto totals = data.widgetComparison.value("totals").toArray();
        const auto models = data.widgetComparison.value("rows").toArray();
        const bool visible = prefs.value("panelSavings",true).toBool() && periods.size() == 4 &&
                             totals.size() == periods.size() && !models.isEmpty();
        panelCosts->setVisible(visible);
        if (!visible) return;
        QString text = "<b>Local AI · API equivalent</b>";
        if (data.partial || data.unreadable) text += " · partial";
        text += "<table cellspacing='4'><tr><td>USD</td>";
        const auto cell = [](const QString &label) { return "<td align='right'>" + label.toHtmlEscaped() + "</td>"; };
        for (const auto &label : periods) text += cell(label.toString());
        for (const QJsonValue model : models) {
            text += "</tr><tr><td>" + model["model"].toString().toHtmlEscaped() + "</td>";
            const auto labels = model["labels"].toArray();
            for (const auto &amount : labels) text += cell(amount.toString("—"));
        }
        text += "</tr><tr><td>Tokens</td>";
        for (const auto &total : totals) text += cell(total.isDouble() ? compact(total.toInteger()) : QString("—"));
        panelCosts->setText(text+"</tr></table>");
        panelCosts->setToolTip("Week starts Monday. Month starts on the first. Estimates exclude electricity, hardware and subscriptions.");
    }
    QVBoxLayout *tiles = new QVBoxLayout(&panel);
    QGridLayout *metricGrid = new QGridLayout;
    QString accentColor=accents.first();
    int panelLayout=0;
    bool dense=false;
    void appearance() {
        const int color=prefs.value("accentIndex",0).toInt();
        accentColor=tint(color);
        dense=prefs.value("denseCards",false).toBool();
        applyAppearance(color,dense);
        panelLayout=qBound(0,prefs.value("panelLayout",0).toInt(),2);
        panel.setWindowOpacity(qBound(60,prefs.value("panelOpacity",94).toInt(),100)/100.);
        metricGrid->setSpacing(panelLayout==2 ? 3 : 7);
        const int columns=panelLayout==0 ? 2 : 1;
        for (auto label : widgets) metricGrid->removeWidget(label);
        for (int i=0;i<widgets.size();++i) {
            widgets[i]->setMinimumWidth(columns==2 ? 150 : 265);
            widgets[i]->setStyleSheet(panelLayout==2 ? "QLabel#tile {padding:6px;}" : "");
            metricGrid->addWidget(widgets[i],i/columns,i%columns);
        }
    }
    QIcon trayImage(int badge, const QString &color, bool ringOnly) const {
        double percent=-1;
        if (badge==1) percent=data.impact["cpuPct"].toDouble(-1);
        if (badge==2) percent=data.all.json()["cachePct"].toDouble(-1);
        if (badge>=3 && badge<=6) {
            const auto left=reading(badge+13,data);
            if (left.contains('%')) percent=left.section('%',0,0).toDouble();
        }
        return icon(percent<0 ? -1 : qRound(percent),color,ringOnly);
    }
    QString widgetValue(int k,int layout,const QString &color) const {
        if (k<0) return {};
        return fields[k]+(layout==0?"<br>":"  ·  ")+QString("<span style='color:%1;font-size:%2px'><b>%3</b></span>")
            .arg(color).arg(layout==0 ? 22 : layout==1 ? 19 : 15).arg(reading(k,data).toHtmlEscaped());
    }
    QList<QLabel*> cards, widgets;
    QWidget *rail = new QWidget;
    QLabel *brandName = new QLabel;
    QLabel *providerCaption = nullptr;
    QGridLayout *strip = new QGridLayout;
    int tileColumns = 0;
    void fitOverview() {
        if (columns->currentIndex()!=0 || table->columnCount()==0) return;
        auto h=table->horizontalHeader();
        // Leave the model/session readable. Narrow viewports scroll other fields.
        const int available=table->viewport()->width()-(h->length()-h->sectionSize(0));
        table->setColumnWidth(0,qMax(215,available));
    }
    bool eventFilter(QObject *obj,QEvent *event) override {
        if (event->type()==QEvent::Resize && obj==table->viewport()) fitOverview();
        return QWidget::eventFilter(obj,event);
    }
    void resizeEvent(QResizeEvent *event) override {
        QWidget::resizeEvent(event);
        // Use logical pixels. Windows display scaling can leave only 680 available.
        const bool narrow=width()<1100;
        rail->setFixedWidth(narrow ? 182 : 280);
        brandName->setText(TestProfile::interactive() ? "<b>AgentMeter</b><br><b style='color:#ffc65b'>TEST PROFILE</b>" :
            narrow ? "<b style='font-size:16px'>AgentMeter</b>" :
            "<b style='font-size:19px'>AgentMeter</b><br><span style='color:#a4a8b4'>Task Manager for AI</span>");
        providerCaption->setText(narrow ? "TOKENS TODAY" : "TOKENS TODAY   ·   QUOTA LEFT");
        const int count=width()-rail->width()<815 ? 2 : 4;
        if (tileColumns==count) return;
        tileColumns=count;
        for (auto card : cards) strip->removeWidget(card);
        for (int i=0;i<4;++i) {
            strip->setColumnStretch(i,i<count ? 1 : 0);
            strip->addWidget(cards[i],i/count,i%count);
        }
    }
    QList<QAction*> lines;
    QLabel *status = new QLabel, *summary = new QLabel, *panelState = new QLabel;
    QTableWidget *table = new QTableWidget;
    QLabel *footnote=new QLabel;
    QPushButton *clear=new QPushButton("Clear filters");
    QComboBox *columns=new QComboBox;
    ResourceTrend *cpu=new ResourceTrend;
    QList<QPair<qint64,double>> recentCPU;
    QLabel *cpuHeading=new QLabel("AI CPU   ·   live");
    QLabel *trafficHeading=new QLabel("Token traffic   ·   last hour");
    QFrame *cpuBox=new QFrame, *usageBox=new QFrame;
    QComboBox *group = new QComboBox, *range = new QComboBox;
    Bars *bars = new Bars;
    ModelProfilePanel *profile = new ModelProfilePanel;
    QComboBox *metric = new QComboBox;
    qint64 first = -1, end = -1;
    QLabel *selection = new QLabel, *legend = new QLabel;
    void resetSlice() { first = end = -1; bars->clear(); fill(); }
    QTimer timer;
    std::shared_ptr<Reader> reader = std::make_shared<Reader>();
    QFutureWatcher<Snapshot> watcher;
    bool testing;
    QString chosen;
    QComboBox *view = new QComboBox;
    QLineEdit *agentSearch = new QLineEdit;
    QLabel *evidence = new QLabel;
    QScrollArea *detailPane = new QScrollArea;
    QWidget *triage = new QWidget;
    QString reviewLabel(const QString &key) const {
        const auto a=data.agentReview(key);
        QStringList parts;
        for (const QString k : {"failed","blocked","limited"})
            if (a[k].toInt()) parts<<QString::number(a[k].toInt())+" "+k;
        if (a.contains("cacheBeforePct")) parts<<QString("Cache %1% → %2%").arg(a["cacheBeforePct"].toInt()).arg(a["cacheAfterPct"].toInt());
        if (a["longRun"].toBool()) parts<<"Busy ≥15 min";
        return parts.join(" · ");
    }
    QTabBar *sources = new QTabBar;
    QTabBar *breakdown = new QTabBar;
    QString source;
    QMap<QString,Metrics> scoped;
    Metrics sourceTotal;
    QString providerTip(const QString &name) const {
        const auto m = data.providers.value(name);
        QStringList text{name+" · "+QLocale().toString(m.total())+" tokens today",
            QString("Input excl. reads %1   ·   Output %2").arg(m.fresh).arg(m.output),
            QString("Cache reads %1   ·   Input hit rate %2").arg(m.cached)
                .arg(m.cacheLabel())};
        const int i = Limits::providers().indexOf(name);
        if (i>=0) for (int minutes : {300,10080}) {
            const auto w = data.quotas[Limits::key(i,minutes)];
            const QString left = w["uncapped"].toBool() ? w["plan"].toString()+" · Unlimited" :
                w["remainingPct"].isDouble() ? QString("%1% left · resets %2").arg(w["remainingPct"].toDouble())
                    .arg(QDateTime::fromSecsSinceEpoch(w["reset"].toInteger()).toString("ddd hh:mm")) : "—";
            text << (minutes==300 ? "5h  " : "7d  ") + left;
        }
        return text.join("\n");
    }
    void updateSources() {
        QStringList names = data.providers.keys();
        for (const auto &name : data.detected) if (!names.contains(name)) names << name;
        for (const auto &name : past.providers.keys()) if (!names.contains(name)) names << name;
        for (int i=0;i<Accounts::all().size();++i) {
            const auto name = Limits::providers()[i];
            if (!names.contains(name) && (data.quotas.contains(Limits::key(i,300)) ||
                                          data.quotas.contains(Limits::key(i,10080)))) names << name;
        }
        if (!source.isEmpty() && !names.contains(source)) names << source;
        names.sort();
        const auto order=Limits::providers();
        for (int i=order.size()-1;i>=0;--i) if (names.removeOne(order[i])) names.prepend(order[i]);
        while (providers.size()>names.size()) delete providers.takeLast();
        while (providers.size()<names.size()) {
            auto button=new ProviderButton;
            providerLayout->addWidget(button);
            providers<<button;
            connect(button,&QAbstractButton::clicked,this,[this,button]{
                sources->setCurrentIndex(providers.indexOf(button)+1);
                highlight();
            });
        }
        QSignalBlocker block(sources);
        while (sources->count()>names.size()+1) sources->removeTab(sources->count()-1);
        for (int j=0;j<names.size();++j) {
            const auto name = names[j];
            if (j+1==sources->count()) sources->addTab("");
            sources->setTabData(j+1,name);
            const auto id = Limits::providers().indexOf(name);
            const auto quota = id>=0 && id<4 ? reading(16+id,data) : QString("—");
            sources->setTabText(j+1,QString(name).replace("&","&&")+"  "+compact(data.providers.value(name).total())+
                (quota=="—" ? QString() : "   "+quota));
            sources->setTabToolTip(j+1,providerTip(name));
            const bool known=data.providers.contains(name);
            const QString hint=known ? providerTip(name) : name+" detected. No token records today. Check the log location and quota connections in Settings.";
            providers[j]->refresh(name,known ? compact(data.providers.value(name).total()) : QString("No logs"),data.quotas,hint);
        }
        sources->setCurrentIndex(source.isEmpty() ? 0 : names.indexOf(source)+1);
        highlight();
    }
    void rebuildScope() {
        auto &snapshot = scopeData();
        scoped.clear();
        sourceTotal = source.isEmpty() ? snapshot.all : snapshot.providers.value(source);
        if (!source.isEmpty() && group->currentIndex()==0) {
            for (auto [minute,bucket] : std::as_const(sourceTotal.minutes).asKeyValueRange()) {
                auto &day = scoped[QDateTime::fromSecsSinceEpoch(minute*60).date().toString(Qt::ISODate)];
                day.combine(bucket);
                day.minutes.insert(minute,bucket);
            }
            return;
        }
        if (group->currentIndex()==3) {
            const auto active=snapshot.agents(view->currentData().toString());
            const auto term=agentSearch->text().trimmed();
            for (auto [key,m] : active.asKeyValueRange()) {
                if (!source.isEmpty() && !key.startsWith(source+" · ")) continue;
                if (term.isEmpty() || Snapshot::matchesAgent(key,snapshot.agentInfo(key),term)) scoped.insert(key,m);
            }
            return;
        }
        const auto &items = group->currentIndex()==1 ? snapshot.models :
            group->currentIndex()==2 ? snapshot.sessions : snapshot.providers;
        if (source.isEmpty()) { scoped=items; return; }
        const auto prefix = source+" · ";
        for (auto [key,m] : items.asKeyValueRange()) {
            if (key.startsWith(prefix)) scoped.insert(key,m);
        }
    }
    int slotId(QString key, int i) const {
        const QList<int> defaults=key=="dashboard" ? QList<int>{25,0,4,5} : key=="widget" ? QList<int>{0,25,4,5} : QList<int>{0,3,4,5};
        return qBound(-1,prefs.value(key+QString::number(i),defaults[i]).toInt(),int(fields.size())-1);
    }
    void reveal() { showNormal(); raise(); activateWindow(); }
    void scan() {
        if (watcher.isRunning()) return;
        const auto path = prefs.value("local").toString();
        const auto read = [ptr=reader,path,windows=cliLimits] {
            ptr->setQuotaObservations(windows);
            return ptr->scan(TestProfile::home(),path,false,false,false,true);
        };
        watcher.setFuture(QtConcurrent::run(read));
    }
    void schedule() {
        const int seconds = data.nextPollSeconds(!isVisible() && !panel.isVisible(),prefs.value("interval",15).toInt());
        timer.start(seconds*1000);
    }
    void customize() {
        if (TestProfile::interactive()) return;
        QDialog dialog(this);
        dialog.setWindowTitle("AgentMeter settings");
        auto layout=new QVBoxLayout(&dialog);
        auto sections=new QTabWidget;
        auto scroll=new QScrollArea;
        scroll->setWidgetResizable(true);
        scroll->setFrameShape(QFrame::NoFrame);
        scroll->setWidget(sections);
        layout->addWidget(scroll);
        auto form=new QFormLayout;
        auto sourcesPage=new QWidget;
        sourcesPage->setLayout(form);
        sections->addTab(sourcesPage,"Sources and pricing");
        auto displayPage=new QWidget;
        auto displayForm=new QFormLayout(displayPage);
        sections->addTab(displayPage,"Widget and tray");
        auto children=new QCheckBox("Include tools launched by AI clients");
        children->setChecked(prefs.value("includeChildren",true).toBool());
        auto health=new QWidget;
        auto thresholds=new QFormLayout(health);
        thresholds->addRow(children);
        auto threshold=[&](QString label,QString id,int fallback,int maximum,QString suffix) {
            auto spin=new QSpinBox;
            spin->setRange(1,maximum);
            spin->setValue(prefs.value(id,fallback).toInt());
            spin->setSuffix(suffix);
            thresholds->addRow(label,spin);
            return spin;
        };
        auto cpuLimit=threshold("AI CPU","warnCPU",60,100," %");
        auto ramLimit=threshold("AI memory","warnRAM",25,100," % of RAM");
        auto writeLimit=threshold("AI write rate","warnWrite",25,1000," MB/s");
        auto guidance=new QLabel("Diagnostics flags a sample at or above a threshold. Windows process I/O includes network and device transfers. Host disk rates are separate.");
        guidance->setWordWrap(true);
        thresholds->addRow(guidance);
        auto priceButton=new QPushButton("API prices…");
        form->addRow(priceButton);
        connect(priceButton,&QPushButton::clicked,&dialog,[&]{editPrices(&dialog);});
        QList<QComboBox*> picks;
        auto stylePage=new QWidget;
        auto styleForm=new QFormLayout(stylePage);
        sections->addTab(stylePage,"Appearance");
        sections->addTab(health,"Diagnostics");
        auto colors=new QComboBox;
        colors->addItems({"Mint","Sky","Iris","Amber","Rose"});
        for (int n=0;n<accents.size();++n) {
            QPixmap dot(14,14); dot.fill(QColor(tint(n))); colors->setItemIcon(n,QIcon(dot));
        }
        colors->setCurrentIndex(qBound(0,prefs.value("accentIndex",0).toInt(),4));
        styleForm->addRow("Accent",colors);
        auto compact=new QCheckBox("Compact cards and rows");
        compact->setChecked(dense);
        styleForm->addRow(compact);
        auto hideTraffic=new QCheckBox("Hide token traffic");
        auto hideCPU=new QCheckBox("Hide CPU chart");
        hideTraffic->setChecked(prefs.value("hideTraffic").toBool());
        hideCPU->setChecked(prefs.value("hideCPU").toBool());
        styleForm->addRow(hideTraffic,hideCPU);
        const QStringList areas{"widget","tray","dashboard"};
        for (const auto &key : areas) {
            auto target=key=="dashboard" ? styleForm : displayForm;
            target->addRow(new QLabel(key=="dashboard" ? "AGENTS  ·  overview cards" : key=="tray" ? "TRAY  ·  menu and tooltip" : "WIDGET  ·  floating panel"));
            auto row = new QGridLayout;
            for (int i = 0; i < 4; ++i) {
                auto combo = new QComboBox;
                combo->addItem("Off");
                combo->addItems(fields);
                combo->setCurrentIndex(slotId(key,i)+1);
                row->addWidget(combo,i/2,i%2);
                picks.append(combo);
            }
            target->addRow(row);
        }
        auto checkCodex = new QCheckBox("Check Codex account limits");
        auto checkAgy = new QCheckBox("Check Antigravity limits");
        auto checkClaude = new QCheckBox("Check Claude subscription limits with /usage");
        checkClaude->setChecked(prefs.value("checkClaude",false).toBool());
        checkClaude->setToolTip("Open a separate CLI for each profile. Requires a compatible signed-in Claude Code and a supported terminal.");
        checkCodex->setChecked(prefs.value("checkCodex").toBool());
        checkAgy->setChecked(prefs.value("checkAgy").toBool());
        form->addRow(checkCodex,checkAgy);
        form->addRow(checkClaude);
        auto checkNote = new QLabel("Optional checks contact signed-in CLIs at most once every 3 minutes per profile. Existing sessions are left alone.");
        checkNote->setWordWrap(true);
        form->addRow(checkNote);
        for (auto it = planWarnings.cbegin(); it != planWarnings.cend(); ++it) {
            auto message = new QLabel(it.key() + " · " + it.value());
            message->setTextFormat(Qt::PlainText);
            message->setWordWrap(true);
            form->addRow(message);
        }
        auto sourcesHint=new QLabel("Token counts use local sessions. A running app can have no logs for today. Codex uses CODEX_HOME or ~/.codex. Claude uses CLAUDE_CONFIG_DIR or ~/.claude. Sessions in WSL need a Linux reporter.");
        sourcesHint->setWordWrap(true); sourcesHint->setMinimumWidth(320);
        form->addRow(sourcesHint);
        auto manage=new QPushButton("Manage Claude and Codex accounts…");
        form->addRow(manage);
        connect(manage,&QPushButton::clicked,&dialog,[&dialog]{
            const auto profiles=Accounts::load();
            if (profiles.isEmpty()) return;
            QStringList options{"Add Claude Code…","Add Codex…"};
            QList<int> indexes;
            for (int i=0;i<profiles.size();++i) if (profiles[i].kind<=1) {
                indexes<<i;
                options<<profiles[i].name()+" · "+profiles[i].key+(profiles[i].link.isEmpty()?"":" · linked");
            }
            auto choose=[&](QString prompt,QStringList choices) {
                return QInputDialog::getItem(&dialog,"Accounts",prompt,choices,0,false);
            };
            int selection=options.indexOf(choose("Use a separate log folder for each login.",options));
            if (selection<0) return;
            QStringList args;
            if (selection<2) {
                auto label=QInputDialog::getText(&dialog,"Add account","Short local label");
                if (label.isEmpty()) return;
                auto folder=QFileDialog::getExistingDirectory(&dialog,selection ? "Choose CODEX_HOME / sessions" : "Choose CLAUDE_CONFIG_DIR / projects");
                if (folder.isEmpty()) return;
                args={"add",selection ? "codex":"claude",label,folder};
            } else {
                const int i=indexes[selection-2];
                const auto &p=profiles[i];
                QStringList actions{"Link subscription across machines"};
                if (!p.link.isEmpty()) actions<<"Unlink";
                if (i>=4) actions<<"Remove profile";
                if (p.kind==1 && Accounts::index(p.name())==i && Accounts::all().at(i).key==p.key)
                    actions<<"Connect limits"<<"Disconnect limits";
                auto action=choose(p.name()+"\n"+p.folder,actions);
                if (action.isEmpty()) return;
                if (action.endsWith("limits")) {
                    const auto state=ClaudeConnection::status(action.startsWith("Connect")?"connect":"disconnect",i);
                    QMessageBox::information(&dialog,"Claude status line",state["configuration"].toString());
                    return;
                }
                if (action.startsWith("Link")) {
                    bool ok=false;
                    auto code=QInputDialog::getText(&dialog,"Link subscription","Paste the code from the same plan or leave blank to generate one.",QLineEdit::Normal,p.link,&ok);
                    if (!ok) return;
                    args={"link",p.key};
                    if (!code.isEmpty()) args<<code;
                } else if (action=="Unlink") args={"unlink",p.key};
                else {
                    if (QMessageBox::question(&dialog,"Remove profile","Stop monitoring this folder? Disconnect any Claude status line first. Logs stay on disk.")!=QMessageBox::Yes) return;
                    args={"remove",p.key};
                }
            }
            auto result=Accounts::edit(args);
            if (result.contains("error")) { QMessageBox::warning(&dialog,"Accounts",result["error"].toString()); return; }
            QMessageBox box(QMessageBox::Information,"Accounts",result["account"].toString()+" · Reopen AgentMeter to apply.\n"+result["link"].toString(),QMessageBox::Ok,&dialog);
            box.setTextInteractionFlags(Qt::TextSelectableByMouse);
            box.exec();
        });
        auto connectClaude=new QPushButton;
        auto receipt=new QLabel;
        receipt->setWordWrap(true);
        receipt->setMinimumWidth(340);
        receipt->setTextFormat(Qt::PlainText);
        auto refreshClaude=[=]{
            const auto r=ClaudeConnection::status();
            const auto state=r["configuration"].toString();
            const bool linked=state=="configured";
            connectClaude->setText(linked ? "Disconnect Claude quotas" : "Connect Claude quotas");
            connectClaude->setEnabled(linked || state=="off");
            QString description=linked ? "Status line configured." : state=="off" ? "Token logs and subscription limits are separate." :
                state=="custom" ? "A custom status line is already installed. AgentMeter will preserve it." :
                "Check the installed CLI and Claude settings file ("+state+").";
            QStringList reports;
            if (r.contains("five_hour")) reports<<"5h";
            if (r.contains("seven_day")) reports<<"7d";
            if (!reports.isEmpty()) description+=" Receiving "+reports.join(" and ")+" limits.";
            else if (linked) description+=r.contains("lastReceipt") ? " No fresh limits. Check your Claude Code subscription." :
                " Waiting for a quota report. Use Claude Code in a new terminal with your subscription. Desktop alone may not send limits.";
            receipt->setText(description);
        };
        connectClaude->setToolTip(ClaudeConnection::path());
        form->addRow(connectClaude);
        form->addRow(receipt);
        refreshClaude();
        QTimer receiptTimer;
        connect(&receiptTimer,&QTimer::timeout,&dialog,refreshClaude);
        receiptTimer.start(5000);
        connect(connectClaude,&QPushButton::clicked,&dialog,[&]{
            const bool remove=ClaudeConnection::status()["configuration"]=="configured";
            const auto question=remove ? "Remove only AgentMeter’s Claude Code status line?" :
                "Add AgentMeter to your personal Claude Code status line? It receives local status data and stores only quota windows. Existing commands are preserved.";
            if (QMessageBox::question(&dialog,"Claude Code subscription",question+QString("\n\n")+ClaudeConnection::path())!=QMessageBox::Yes) return;
            const auto r=ClaudeConnection::status(remove?"disconnect":"connect");
            if (r["configuration"]!=(remove?"off":"configured"))
                QMessageBox::warning(&dialog,"Claude Code","Could not change the connection. Check settings and try again.");
            refreshClaude();
        });
        auto badge = new QComboBox;
        badge->addItems({"AgentMeter dial","AI CPU %","Cache hit %","Codex left","Claude left","AG Gemini left","AG Claude/GPT left"});
        badge->setCurrentIndex(prefs.value("badge",0).toInt());
        displayForm->addRow("Tray icon",badge);
        auto ringOnly=new QCheckBox("Ring only for percentage icons");
        ringOnly->setChecked(prefs.value("ringOnly").toBool());
        displayForm->addRow(ringOnly);
        auto mode=new QComboBox;
        mode->addItems({"Grid","List","Compact"});
        mode->setCurrentIndex(panelLayout);
        styleForm->addRow("Widget layout",mode);
        auto opacity=new QSpinBox;
        opacity->setRange(60,100); opacity->setSuffix("%");
        opacity->setValue(prefs.value("panelOpacity",94).toInt());
        styleForm->addRow("Widget opacity",opacity);
        auto preview=new QGridLayout;
        auto iconPreview=new QLabel;
        auto menuPreview=new QLabel;
        styleForm->addRow("Live widget and tray preview",iconPreview);
        styleForm->addRow(preview);
        styleForm->addRow(menuPreview);
        auto reset=new QPushButton("Reset appearance");
        styleForm->addRow(reset);
        auto interval = new QComboBox;
        for (int n : {5,15,30,60}) interval->addItem(QString::number(n)+" seconds",n);
        interval->setCurrentIndex(interval->findData(prefs.value("interval",15).toInt()));
        form->addRow("Refresh",interval);
        auto top = new QCheckBox("Keep widget above windows");
        top->setChecked(prefs.value("top",true).toBool());
        displayForm->addRow(top);
        auto showSavings=new QCheckBox("Show local AI at Claude API prices when available");
        showSavings->setChecked(prefs.value("panelSavings",true).toBool());
        displayForm->addRow(showSavings);
        QList<QLabel*> samples;
        for (int i=0;i<4;++i) {
            auto sample=new QLabel(stylePage);
            sample->setObjectName("tile");
            samples.append(sample);
        }
        auto updatePreview=[&] {
            auto color=tint(colors->currentIndex());
            iconPreview->setPixmap(trayImage(badge->currentIndex(),color,ringOnly->isChecked()).pixmap(30,30));
            int cols=mode->currentIndex()==0 ? 2 : 1;
            QStringList trayText;
            int position=0;
            for (auto label:samples) preview->removeWidget(label);
            for (int i=0;i<4;++i) {
                int k=picks[i]->currentIndex()-1;
                samples[i]->setVisible(k>=0);
                if (k>=0) {
                    samples[i]->setText(widgetValue(k,mode->currentIndex(),color));
                    samples[i]->setStyleSheet("QLabel#tile {padding:6px;}");
                    preview->addWidget(samples[i],position/cols,position%cols);
                    ++position;
                }
                int t=picks[i+4]->currentIndex()-1;
                if (t>=0) trayText<<fields[t]+"  "+reading(t,data);
            }
            preview->invalidate();
            preview->activate();
            menuPreview->setWordWrap(true);
            menuPreview->setTextFormat(Qt::PlainText);
            menuPreview->setText(trayText.join("    ·    "));
        };
        for (auto combo:picks) connect(combo,&QComboBox::currentIndexChanged,&dialog,updatePreview);
        for (auto combo:{colors,mode,badge}) connect(combo,&QComboBox::currentIndexChanged,&dialog,updatePreview);
        connect(ringOnly,&QCheckBox::toggled,&dialog,updatePreview);
        connect(reset,&QPushButton::clicked,&dialog,[&] {
            colors->setCurrentIndex(0); mode->setCurrentIndex(0); badge->setCurrentIndex(0);
            opacity->setValue(94); top->setChecked(true);
            for (auto check:{compact,hideTraffic,hideCPU,ringOnly}) check->setChecked(false);
            const QList<int> ids{0,25,4,5,0,3,4,5,25,0,4,5};
            for (int i=0;i<picks.size();++i) picks[i]->setCurrentIndex(ids[i]+1);
        });
        updatePreview();
        auto path = new QLineEdit(prefs.value("local").toString());
        path->setPlaceholderText("Optional local model JSONL folder");
        auto browse = new QPushButton("Browse…");
        connect(browse,&QPushButton::clicked,&dialog,[&]{
            QString p = QFileDialog::getExistingDirectory(&dialog,"Dedicated usage folder");
            if (!p.isEmpty()) path->setText(p);
        });
        form->addRow(path,browse);
        auto feeds = new QPushButton("Open API usage folders…");
        connect(feeds,&QPushButton::clicked,&dialog,[]{
            const auto path = QDir::homePath()+"/.agentmeter/feeds";
            if (QDir().mkpath(path)) QDesktopServices::openUrl(QUrl::fromLocalFile(path));
        });
        auto addFeed = new QPushButton("Add provider…");
        connect(addFeed,&QPushButton::clicked,&dialog,[&dialog]{
            const auto name = QInputDialog::getText(&dialog,"Add provider",
                "Name the new local JSONL folder for this provider or account.").trimmed();
            if (name.isEmpty()) return;
            const auto base = QDir::homePath()+"/.agentmeter/feeds";
            if (!QRegularExpression("^[A-Za-z0-9][A-Za-z0-9 _.-]{0,47}$").match(name).hasMatch() ||
                name.endsWith('.') || !QDir().mkpath(base) || !QDir(base).mkdir(name)) {
                QMessageBox::warning(&dialog,"Could not add folder","Use a new name of 1–48 characters starting with a letter or digit.");
                return;
            }
            QDesktopServices::openUrl(QUrl::fromLocalFile(base+"/"+name));
        });
        form->addRow(addFeed,feeds);
        form->addRow(new QLabel("One folder per provider, with JSONL usage logs. Examples: DeepSeek and Qwen."));
        form->addRow(new QLabel("Default logs  ·  Claude Code, Codex, Grok and Antigravity\nChoose a dedicated folder for local AI usage logs only."));
        auto buttons = new QDialogButtonBox(QDialogButtonBox::Save|QDialogButtonBox::Cancel);
        layout->addWidget(buttons);
        connect(buttons,&QDialogButtonBox::accepted,&dialog,[&]{
            if (!path->text().isEmpty() && path->text()!=prefs.value("local").toString()) {
                const auto plan=Engine::query({"local-config","--folder",path->text()});
                if (!plan.value("folder").isString()) {
                    QMessageBox::warning(&dialog,"Folder unavailable",plan.value("error").toString("Choose a dedicated usage folder."));
                    return;
                }
                path->setText(plan.value("folder").toString());
            }
            dialog.accept();
        });
        connect(buttons,&QDialogButtonBox::rejected,&dialog,&QDialog::reject);
        const auto room=screen()->availableGeometry().size()-QSize(40,85);
        dialog.resize(QSize(620,720).boundedTo(room));
        if (testing) QTimer::singleShot(0,&dialog,[&] {
            sections->setCurrentWidget(stylePage);
            colors->setCurrentIndex(2);
            mode->setCurrentIndex(2);
            compact->setChecked(true);
            hideCPU->setChecked(true);
            picks[8]->setCurrentIndex(27);
            picks[1]->setCurrentIndex(31);
            badge->setCurrentIndex(1);
            auto prefix=qEnvironmentVariable("AGENTMETER_TEST_VIEW");
            QTimer::singleShot(0,&dialog,[&dialog,prefix] {
                if (!prefix.isEmpty()) dialog.grab().save(prefix+"-appearance.png");
                dialog.accept();
            });
        });
        if (dialog.exec()!=QDialog::Accepted) return;
        for (int i = 0; i < picks.size(); ++i)
            prefs.setValue(areas[i/4]+QString::number(i%4),picks[i]->currentIndex()-1);
        prefs.setValue("accentIndex",colors->currentIndex());
        prefs.setValue("panelLayout",mode->currentIndex());
        prefs.setValue("panelOpacity",opacity->value());
        prefs.setValue("denseCards",compact->isChecked());
        prefs.setValue("hideTraffic",hideTraffic->isChecked());
        prefs.setValue("hideCPU",hideCPU->isChecked());
        prefs.setValue("ringOnly",ringOnly->isChecked());
        appearance();
        const auto updateCheck = [this](const QString &setting, int kind, bool enabled) {
            if (prefs.value(setting,false).toBool() == enabled) return;
            prefs.setValue(setting,enabled);
            if (enabled) return;
            planSchedule.revoke(kind);
            const auto &profiles = Accounts::all();
            for (int i=0;i<profiles.size();++i) {
                const auto &profile = profiles.at(i);
                if (profile.kind != kind && !(kind==2 && profile.kind==3)) continue;
                planWarnings.remove(profile.key);
                for (int minutes : {300,10080}) cliLimits.remove(Limits::key(i,minutes));
            }
        };
        updateCheck("checkCodex",0,checkCodex->isChecked());
        updateCheck("checkClaude",1,checkClaude->isChecked());
        updateCheck("checkAgy",2,checkAgy->isChecked());
        checkLimits();
        prefs.setValue("badge",badge->currentIndex());
        prefs.setValue("interval",interval->currentData());
        prefs.setValue("includeChildren",children->isChecked());
        prefs.setValue("warnCPU",cpuLimit->value());
        prefs.setValue("warnRAM",ramLimit->value());
        prefs.setValue("warnWrite",writeLimit->value());
        prefs.setValue("top",top->isChecked());
        prefs.setValue("panelSavings",showSavings->isChecked());
        bool visible = panel.isVisible();
        panel.setWindowFlag(Qt::WindowStaysOnTopHint,top->isChecked());
        if (visible) panel.show();
        if (path->text()!=prefs.value("local").toString()) {
            prefs.setValue("local",path->text());
            ++rangeRevision;
            past = {};
            watcher.waitForFinished();
            reader = std::make_shared<Reader>();
            data = {};
            scan();
        }
        display(data);
    }
    void plot() {
        const auto &groups = scoped;
        auto it = groups.constFind(chosen);
        const bool live=group->currentIndex()==3 && !historic();
        triage->setVisible(live);
        detailPane->setVisible(live && (it!=groups.cend() || groups.isEmpty() || view->currentIndex()==2));
        if (live) {
            QStringList lines;
            if (it==groups.cend()) {
                lines << (groups.isEmpty() ? "No matching sessions in this sample." : QString("%1 matches · Select a session to inspect its activity.").arg(groups.size()));
                if (groups.isEmpty() && !data.sessions.isEmpty() && view->currentIndex()==0 && agentSearch->text().isEmpty())
                    lines=QStringList{"No busy or recent sessions. Select All sessions today to see earlier usage."};
                if (view->currentIndex()==2) lines<<"Recent stops, sharp cache drops and long runs. A long run can be healthy.";
            } else {
                const auto info=data.agentInfo(chosen);
                if (data.sessionNames.contains(chosen)) lines<<data.sessionNames.value(chosen);
                lines<<chosen;
                if (info.contains("pid")) lines<<"PID "+QString::number(info["pid"].toInteger());
                if (info.contains("lastActivity")) lines<<"Last activity "+QDateTime::fromSecsSinceEpoch(info["lastActivity"].toInteger()).toString("hh:mm:ss");
                if (!reviewLabel(chosen).isEmpty()) lines<<reviewLabel(chosen);
                lines<<QString("%1 reported stops in 15 min").arg(info["review"]["reported"].toInt());
                for (const auto &child : info["children"].toArray()) lines<<"Child "+child.toString();
                for (QJsonValue job : info["jobs"].toArray())
                    lines<<QString("%1 · PID %2 · %3").arg(job["id"].toString()).arg(job["pid"].toInt()).arg(job["tools"].toVariant().toStringList().join(" + "));
            }
            auto text=lines.join("   ·   ");
            const auto prefix=chosen+"/";
            QStringList ids;
            for (auto i=data.helpers.lowerBound(prefix); i!=data.helpers.end() && i.key().startsWith(prefix); ++i)
                ids<<i.key();
            if (it!=groups.cend() && !ids.isEmpty()) {
                std::sort(ids.begin(),ids.end(),[&](const QString &a,const QString &b){
                    return data.helpers.constFind(a)->total()>data.helpers.constFind(b)->total();
                });
                text+="\nToday · included in session · estimated API cost (* partial)";
                for (const auto &key : std::as_const(ids)) {
                    const auto &usage=*data.helpers.constFind(key);
                    auto label=key.mid(prefix.size());
                    if (label=="unattributed") label="Parent / unattributed";
                    text+=QString("\n%1   %2 total   %3 uncached   %4 cache reads   %5 out   %6   %7")
                        .arg(label).arg(usage.total()).arg(usage.fresh+usage.output).arg(usage.cached).arg(usage.output)
                        .arg(usage.money(),data.helperModels.value(key).values().join(", "));
                }
            }
            detailPane->setMaximumHeight(ids.isEmpty() ? 76 : 175);
            evidence->setText(text);
        }
        const auto &m = it==groups.cend() ? sourceTotal : it.value();
        if (group->currentIndex()==1 && it!=groups.cend()) {
            const auto &snap=scopeData();
            if (first<0) profile->inspect(m,snap.periodStart,snap.periodEnd,chosen,groups,first,end);
            else profile->inspect(m.slice(first,end),qMax(first*60,snap.periodStart),qMin(end*60,snap.periodEnd),chosen,groups,first,end);
        } else profile->hide();
        if (first<0 && group->currentIndex()==1 && !historic() && !period->currentIndex())
            selection->setText(profile->comparing() ? "Today  ·  choose No comparison to restore timeline" : "Today  ·  select a bar or row");
        // Reuse the timeline area for comparisons on compact displays.
        const bool home=tabs->currentIndex()==0;
        usageBox->setVisible(!profile->comparing() && (!home || !prefs.value("hideTraffic").toBool()));
        trafficHeading->setVisible(home);
        cpuBox->setVisible(home && !prefs.value("hideCPU").toBool());
        group->setVisible(!home && source.isEmpty());
        bars->setVisible(!profile->comparing());
        legend->setVisible(!profile->comparing() && !home);
        summary->setVisible(!home);
        footnote->setVisible(!home);
        clear->setVisible(!home || first>=0 || !chosen.isEmpty() || !agentSearch->text().isEmpty());
        metric->setVisible(!home && !profile->comparing());
        range->setVisible(!profile->comparing() && !period->currentIndex() && (!home || !prefs.value("hideTraffic").toBool()));
        const auto endAt = historic() ? qMin(past.now,through->date().addDays(1).startOfDay().toSecsSinceEpoch()-1) : data.now;
        const auto rangeStart = period->currentIndex()==4 && !past.all.minutes.isEmpty() ?
             past.all.minutes.firstKey()*60 : from->date().startOfDay().toSecsSinceEpoch();
        const auto step = historic() ? qMax(1,int((endAt-rangeStart)/3600)+1) :
                          range->currentIndex()==0 ? 1 : range->currentIndex()==1 ? 5 : 30;
        legend->setText(metric->currentIndex()==0
            ? "<span style='color:#50cdb8'>● Fresh input</span>　<span style='color:#9e92fa'>● Cache reads</span>　<span style='color:#f0b579'>● Output</span>　 ·　Hover for precise values"
            : "Clock intervals today    ·    Amber marks the current interval or missing data    ·    Hover for details");
        bars->set(m,endAt,step,home?0:metric->currentIndex(),home?"Total":metric->currentText(),first,historic() ? rangeStart/60 : -1);
        trafficHeading->setText((chosen.isEmpty() ? QString("Token traffic") : QString("Selected session"))+
            "   ·   "+QStringList{"last hour","last 5 hours","today"}.value(range->currentIndex()));
        summary->setText((it==groups.cend() ? (source.isEmpty() ? QString("All sources") : source) : chosen) + "    ·    " +
            QLocale().toString(m.total()) + (historic() ? " in range    ·    " : " today    ·    ") + QString::number(m.minutes.size()) +
            " active min    ·    " + compact(m.peakMinute()) + " peak/min   ·   API est. "+m.money());
        if (historic() && !past.collectionError.isEmpty()) {
            summary->setText("Range unavailable · "+past.collectionError);
            selection->setText("Could not read the selected range");
            bars->hide();
            legend->hide();
            profile->hide();
        } else if (historic() && past.partial) {
            summary->setText(past.coverageMessage()+"   ·   "+summary->text());
        }
        if (historic()) selection->setToolTip(selection->text()+"\n"+summary->text());
    }
    void fill() {
        if (tabs->currentIndex()==8) return;
        rebuildScope();
        const auto &groups = scoped;
        QSignalBlocker block(table);
        table->setSortingEnabled(false);
        table->clearSelection();
        const auto scope = first<0 ? sourceTotal : sourceTotal.slice(first,end);
        if (tabs->currentIndex()==5) {
            // Scope every number in the header to the selected provider and range.
            const bool known=scope.records>0;
            auto amount=[&](qint64 n){ return known ? compact(n) : QString("—"); };
            const QStringList names{first>=0 ? "Selected tokens" : historic() ? "Range tokens" : "Tokens today",
                "Fresh input","Cache reads","API estimate"};
            const QStringList values{amount(scope.total()),amount(scope.fresh),amount(scope.cached),scope.money()};
            const auto missing = !scopeData().collectionError.isEmpty() ? "Unavailable" :
                                 scopeData().partial ? "Check coverage" : "No matching logs";
            const QStringList notes{known ? compact(scope.fresh+scope.output)+" excluding reads" : QString(missing),
                amount(scope.output)+" output",scope.cacheRate() >= 0 ? scope.cacheLabel()+" input hit rate" : "Cache rate unknown",
                QString("%1 / %2 priced").arg(scope.priced).arg(scope.records)};
            const QStringList colors{accentColor,"#60b6ff","#bb94fc","#ff9e70"};
            for (int i=0;i<cards.size();++i) {
                cards[i]->setText(names[i]+"<br><span style='font-size:22px;color:"+colors[i]+"'><b>"+
                    values[i].toHtmlEscaped()+"</b></span><br><span style='font-size:12px;color:#a7a8b3'>"+notes[i]+"</span>");
                cards[i]->setToolTip(names[i]+" · "+values[i]+" · "+notes[i]);
                cards[i]->show();
            }
        }
        selection->setText(first<0 ? (historic() ? QString("Range  ·  %1  ·  %2")
                           .arg(scope.records==1 ? QString("1 record") : QString("%1 records").arg(scope.records),
                                past.unreadable==1 ? QString("1 read error") : QString("%1 read errors").arg(past.unreadable)) : QString("Today  ·  select a bar or row")) :
                           QDateTime::fromSecsSinceEpoch(first*60).toString(historic() ? "dd MMM hh:mm" : "hh:mm")+"   ·   "+
                           QLocale().toString(scope.total())+" tokens   ·   "+QString::number(scope.records)+" records");
        if (historic() && past.partial && past.collectionError.isEmpty())
            selection->setText("Partial range   ·   "+selection->text());
        if (group->currentIndex()==3 && !historic()) {
            const auto estimates=data.estimates();
            QStringList counts;
            for (auto it=estimates.begin();it!=estimates.end();++it) counts<<it.key()+" "+QString::number(it.value().toInt());
            if (source.isEmpty()) selection->setText(counts.isEmpty() ? "No active agents detected" : "Estimated active   ·   "+counts.join("   ·   "));
            selection->setToolTip("Larger of recent or busy sessions plus recent subagents, or nested AI commands per provider. Waiting commands can count.");
        }
        table->setRowCount(int(groups.size()));
        const bool liveSession = !historic() && group->currentIndex()>=2;
        const int prices=15+int(detailNames().size()), live=prices+5;
        auto header=table->horizontalHeader();
        for (int j=0;j<table->columnCount();++j) {
            bool show=j<=1;
            const auto detailName=detailNames().value(j-15);
            switch (columns->currentIndex()) {
            case 0: show|=liveSession ? j==live || j==live+3 || j==14 : j==2 || j==3 || j==4 || j==prices; break;
            case 1: show|=j<15 || j==15 || j==16 || j>=live; break;
            case 2: show|=j==6 || detailName.endsWith("-ms") || detailName.endsWith("-tps"); break;
            case 3: show|=j==6 || detailName=="tool-calls" || outcomes().contains(detailName); break;
            case 4: show|=j>=prices && j<live; break;
            default: show=true;
            }
            table->setColumnHidden(j,!show || (!liveSession && j>=live));
        }
        header->setSectionResizeMode(0,columns->currentIndex()==0 ? QHeaderView::Fixed : QHeaderView::Interactive);
        fitOverview();
        table->horizontalHeaderItem(0)->setTextAlignment(Qt::AlignLeft|Qt::AlignVCenter);
        table->horizontalHeaderItem(0)->setText(liveSession ? "Activity   ·   model   ·   session" : !source.isEmpty() && group->currentIndex()==0 ? "Day" : group->currentText());
        table->verticalHeader()->setDefaultSectionSize(liveSession ? (dense?42:50) : (dense?30:38));
        if (table->isColumnHidden(header->sortIndicatorSection())) table->sortByColumn(1,Qt::DescendingOrder);
        int r = 0;
        for (auto [name,source] : groups.asKeyValueRange()) {
            const auto m = first < 0 ? source : source.slice(first,end);
            if (first>=0 && !m.records) continue;
            auto title = new QTableWidgetItem(name);
            title->setData(Qt::UserRole,name);
            if (!historic() && group->currentIndex()>=2) {
                const auto busy = data.busy.contains(name);
                const auto t = busy ? data.busy.value(name) : data.lastSeen.value(name);
                auto state = busy ? "Busy" : t>=data.now-120 ? "Recent" : "Quiet";
                auto detail = QString("%1 · %2s · %3 · %4").arg(state).arg(qMax<qint64>(0,data.now-t))
                    .arg(data.sessionModels.value(name,"—"),name);
                if (data.jobs.contains(name)) detail.prepend(QString("%1 jobs · ").arg(data.jobs.value(name).size()));
                if (!data.subagents.value(name).isEmpty()) detail.prepend(QString("%1 subs · ").arg(data.subagents.value(name).size()));
                const auto reasons=reviewLabel(name);
                if (!reasons.isEmpty()) detail.prepend(reasons+" · ");
                const auto displayName=data.sessionNames.contains(name) ? data.sessionNames.value(name)+" · "+name : name;
                if (data.sessionNames.contains(name)) detail.prepend(data.sessionNames.value(name)+" · ");
                title->setText(QString("%1 · %2s    %3").arg(state).arg(qMax<qint64>(0,data.now-t))
                    .arg(data.sessionModels.value(name,"—"))+"\n"+displayName+(reasons.isEmpty()?QString():"  ·  "+reasons));
                title->setData(Qt::UserRole+1,detail);
                title->setForeground(QColor(!reasons.isEmpty() ? "#f4be76" : busy ? "#62ddbd" : "#abc5dd"));
            }
            QStringList hints{liveSession ? title->data(Qt::UserRole+1).toString() : title->text()};
            for (QJsonValue job : data.jobs.value(name))
                hints<<QString("%1 · PID %2 · %3").arg(job["id"].toString()).arg(job["pid"].toInt()).arg(job["tools"].toArray().toVariantList().isEmpty() ? "Shell" : job["tools"].toVariant().toStringList().join(" + "));
            title->setToolTip(hints.join("\n"));
            table->setItem(r,0,title);
            int c = 1;
            auto cell = [&](qint64 n, qint64 known = -1) {
                auto item = new QTableWidgetItem;
                item->setTextAlignment(Qt::AlignRight|Qt::AlignVCenter);
                if (known==0 || n<0) item->setText("—");
                else item->setData(Qt::DisplayRole,n);
                if (known>=0) {
                    item->setToolTip(QString("%1 of %2 records report this field").arg(known).arg(m.records));
                    if (known<m.records) item->setForeground(QColor("#f4be76"));
                }
                table->setItem(r,c++,item);
            };
            cell(m.total()); cell(m.fresh); cell(m.cached); cell(m.output); cell(m.fresh+m.output);
            cell(m.records); cell(m.write,m.writesKnown); cell(m.thinking,m.thinkingKnown);
            cell(m.minutes.size()); cell(m.peakMinute()); cell(m.peak); cell(m.longInput);
            cell(m.metric(11)); cell(m.metric(10),m.cacheKnown());
            for (int k=0;k<detailNames().size();++k) cell(m.metric(k+12),m.samples.value(detailNames()[k]));
            for (double dollars : {m.usd(),m.inputUSD,m.cachedUSD,m.writeUSD,m.outputUSD}) {
                auto price=new QTableWidgetItem;
                if (m.priced) price->setData(Qt::DisplayRole,qRound64(dollars*1e9)/1e9);
                else price->setText("—");
                if (m.priced<m.records) price->setForeground(QColor("#f4be76"));
                price->setToolTip(QString("Standard API equivalent in USD · %1/%2 priced · %3 assumptions · excludes plan fees").arg(m.priced).arg(m.records).arg(m.assumed));
                table->setItem(r,c++,price);
            }
            if (liveSession) {
                const auto activity = data.activity.value(name);
                cell(activity.value("last15mUncached").toInteger());
                cell(activity.value("last15mOutput").toInteger());
                cell(activity.value("last15mRecords").toInteger());
                auto delta = new QTableWidgetItem;
                delta->setData(Qt::DisplayRole,activity.value("delta15mUncached").toInteger());
                delta->setTextAlignment(Qt::AlignRight|Qt::AlignVCenter);
                table->setItem(r,c,delta);
            }
            ++r;
        }
        table->setRowCount(r);
        table->setSortingEnabled(true);
        if (period->currentIndex() && !historic())
            selection->setText(history.isRunning() ? "Reading history…   ·   Today shown" : "Today shown   ·   Load range to apply dates");
        if (!groups.contains(chosen)) chosen.clear();
        for (int i=0;i<table->rowCount();++i)
            if (table->item(i,0)->data(Qt::UserRole).toString()==chosen) table->selectRow(i);
        selection->setToolTip(selection->text());
        plot();
    }
    void toggleWidget() {
        panel.setVisible(!panel.isVisible());
        prefs.setValue("shown",panel.isVisible());
    }
    void closeEvent(QCloseEvent *e) override {
        if (!testing && tray.isVisible() && QSystemTrayIcon::isSystemTrayAvailable()) {
            e->ignore();
            hide();
        } else {
            e->accept();
            qApp->quit();
        }
    }
public:
    explicit Window(bool test=false)
        : prefs(test || TestProfile::interactive() ? QSettings::IniFormat : QSettings::NativeFormat, QSettings::UserScope,
                QCoreApplication::organizationName(), QCoreApplication::applicationName()), testing(test) {
        if (TestProfile::interactive()) prefs.setFallbacksEnabled(false);
        setMinimumWidth(660);
        setWindowTitle(TestProfile::interactive() ? "AgentMeter  ·  Test profile" : "AgentMeter  ·  Task Manager for AI");
        setWindowIcon(icon());
        auto shell=new QHBoxLayout(this);
        shell->setSpacing(0);
        shell->setContentsMargins(0,0,0,0);
        rail->setObjectName("rail");
        rail->setFixedWidth(280);
        shell->addWidget(rail);
        auto side=new QVBoxLayout(rail);
        side->setContentsMargins(12,17,12,12);
        auto brand=new QHBoxLayout;
        auto logo=new QLabel;
        logo->setPixmap(icon().pixmap(38,38));
        brand->addSpacing(5);
        brand->addWidget(logo);
        brand->addWidget(brandName,1);
        side->addLayout(brand);
        auto scroll=new QScrollArea;
        scroll->setObjectName("navigationScroll");
        scroll->setWidgetResizable(true);
        scroll->setFrameShape(QFrame::NoFrame);
        scroll->setHorizontalScrollBarPolicy(Qt::ScrollBarAlwaysOff);
        auto menu=new QWidget;
        auto nav=new QVBoxLayout(menu);
        nav->setContentsMargins(0,8,0,0);
        nav->setSpacing(3);
        scroll->setWidget(menu);
        side->addWidget(scroll,1);
        auto section=[&](QString label){
            auto caption=new QLabel(label);
            caption->setObjectName("caption");
            caption->setSizePolicy(QSizePolicy::Ignored,QSizePolicy::Fixed);
            nav->addWidget(caption);
            return caption;
        };
        section("MONITOR");
        // The two tab models retain selection and handle keyboard shortcuts.
        tabs->setParent(this);
        tabs->setObjectName("dashboardPages");
        sources->setParent(this);
        tabs->hide(); sources->hide();
        for (QString page : {"Agents","Performance","Disk I/O","Local AI","Diagnostics","History","Quotas","Fleet","Workspace"}) {
            int i=tabs->addTab(page);
            auto link=new QPushButton(sectionIcon(i),"  "+page);
            link->setObjectName("nav");
            link->setCheckable(true);
            link->setIconSize(QSize(19,19));
            link->setCursor(Qt::PointingHandCursor);
            auto shortcut=new QShortcut(QKeySequence("Ctrl+"+QString::number(i+1)),this);
            link->setToolTip(page+"   "+shortcut->key().toString(QKeySequence::NativeText));
            shortcut->setAutoRepeat(false);
            connect(shortcut,&QShortcut::activated,link,&QPushButton::click);
            links<<link;
            nav->addWidget(link);
            connect(link,&QPushButton::clicked,this,[this,i,scroll,link]{
                if (!source.isEmpty()) sources->setCurrentIndex(0);
                tabs->setCurrentIndex(i);
                scroll->ensureWidgetVisible(link,0,2);
                highlight();
            });
        }
        nav->addSpacing(10);
        providerCaption=section("TOKENS TODAY   ·   QUOTA LEFT");
        nav->addLayout(providerLayout);
        nav->addStretch();
        auto settings=new QPushButton("Settings");
        settings->setObjectName("dashboardSettings");
        settings->setEnabled(!TestProfile::interactive());
        auto widget=new QPushButton("Widget");
        widget->setObjectName("toggleWidget");
        auto actions=new QHBoxLayout;
        actions->addWidget(settings,1);
        actions->addWidget(widget,1);
        side->addLayout(actions);
        connect(widget,&QPushButton::clicked,this,&Window::toggleWidget);
        connect(settings,&QPushButton::clicked,this,&Window::customize);
        auto page=new QWidget;
        workspace->setObjectName("dashboardScroll");
        workspace->setWidgetResizable(true);
        workspace->setFrameShape(QFrame::NoFrame);
        workspace->setWidget(page);
        shell->addWidget(workspace,1);
        auto layout = new QVBoxLayout(page);
        layout->setContentsMargins(20,16,20,14);
        layout->setSpacing(12);
        auto head=new QHBoxLayout;
        heading->setObjectName("heading");
        heading->setTextFormat(Qt::PlainText);
        heading->setSizePolicy(QSizePolicy::Ignored,QSizePolicy::Preferred);
        head->addWidget(heading,1);
        status->setSizePolicy(QSizePolicy::Preferred,QSizePolicy::Preferred);
        status->setMinimumWidth(68);
        status->setObjectName("status");
        auto connection=new QPushButton("Connect usage…");
        connection->setEnabled(!TestProfile::interactive());
        connection->setToolTip("Connect Claude Code, Codex and Antigravity usage in Settings");
        connect(connection,&QPushButton::clicked,this,&Window::customize);
        connect(tabs,&QTabBar::currentChanged,connection,[connection](int index){connection->setVisible(index==6);});
        connection->hide();
        head->addWidget(connection);
        head->addWidget(status);
        layout->addLayout(head);
        strip->setHorizontalSpacing(10);
        for (int i=0;i<4;++i) {
            auto label = new QLabel;
            label->setSizePolicy(QSizePolicy::Ignored,QSizePolicy::Preferred);
            label->setMinimumWidth(174);
            label->setObjectName("tile");
            label->setWordWrap(true);
            strip->addWidget(label,0,i);
            cards.append(label);
        }
        layout->addLayout(strip);
        sources->setAccessibleName("Usage by provider today");
        sources->addTab("All sources");
        sources->setExpanding(false);
        sources->setUsesScrollButtons(true);

        for (const auto &label : {"Daily","Models","Sessions","Live agents"}) breakdown->addTab(label);
        breakdown->setAccessibleName("Provider breakdown");
        breakdown->hide();
        layout->addWidget(insights,1);
        layout->addWidget(traffic,1);
        auto fleetLayout=new QVBoxLayout(fleetPage);
        auto fleetHead=new QHBoxLayout;
        auto chooseFolder=new QPushButton("Choose reports folder…");
        fleetHead->addWidget(fleetBanner,1);
        auto methods=new QHBoxLayout;
        auto folders=new QHBoxLayout;
        methods->addWidget(addConnection);
        auto setupButton=new QPushButton("Remote setup…");
        methods->addWidget(setupButton);
        connect(setupButton,&QPushButton::clicked,this,&Window::remoteSetup);
        auto hubButton=new QPushButton("Aggregator…");
        methods->addWidget(hubButton);
        connect(hubButton,&QPushButton::clicked,this,&Window::configureHub);
        methods->addStretch();
        folders->addWidget(chooseFolder);
        folders->addWidget(folderState,1);
        folderState->setTextFormat(Qt::PlainText);
        folderState->setMinimumWidth(0);
        folderState->setSizePolicy(QSizePolicy::Ignored,QSizePolicy::Preferred);
        folders->addWidget(disconnectFolder);
        connect(disconnectFolder,&QPushButton::clicked,this,[this]{prefs.remove("fleetFolder");refreshFleet();});
        fleetLayout->addLayout(methods);
        fleetLayout->addLayout(folders);
        fleetLayout->addWidget(new DiscoveryPanel(fleetPage));
        fleetBanner->setTextFormat(Qt::PlainText);
        fleetBanner->setWordWrap(true);
        fleetLayout->addLayout(fleetHead);
        auto manage=new QHBoxLayout;

        connections->setAccessibleName("SSH hosts");
        connect(connections,&QComboBox::currentTextChanged,this,&Window::connectionButtons);
        connect(pausePolling,&QPushButton::clicked,this,[this]{
            const auto host=connections->currentText();
            if (host.isEmpty()) return;
            changeRegistration([host,pause=!pollingPaused(host)]{return Hub::setPaused(host,pause);},
                               "Could not update polling.",host);
        });
        pausePolling->setToolTip("Pause polling here. Running tasks on the other computer continue.");
        retryPolling->setToolTip("Refresh the selected SSH connection");
        connectionButtons();
        connections->setSizeAdjustPolicy(QComboBox::AdjustToMinimumContentsLengthWithIcon);
        manage->addWidget(connections,1); manage->addWidget(retryPolling); manage->addWidget(pausePolling); manage->addWidget(forgetConnection);
        fleetLayout->addLayout(manage);
        connectionState->setWordWrap(true);
        connectionState->setTextFormat(Qt::PlainText);
        fleetLayout->addWidget(connectionState);
        connect(addConnection,&QPushButton::clicked,this,&Window::addComputer);
        connect(retryPolling,&QPushButton::clicked,this,[this]{
            const auto name=connections->currentText();
            if (!name.isEmpty()) pollSelected(name);
            refreshFleet();
        });
        connect(forgetConnection,&QPushButton::clicked,this,[this]{
            const auto name=connections->currentText();
            if (!name.isEmpty() && QMessageBox::question(this,"Disconnect "+name,"Stop polling and remove the cached report?")==QMessageBox::Yes) {
                changeRegistration([name]{return Hub::remove(name);},"Could not remove the connection.");
            }
        });
        connect(&pollTimer,&QTimer::timeout,this,&Window::pollFleet);
        hosts->setHeaderLabels({"Host / Tool","OS / Source","Status / Est.","CPU %","RAM","Writes","Input","Cached","Output","API est. $"});
        hosts->setColumnWidth(0,165);
        hosts->setColumnWidth(1,145);
        hosts->setColumnWidth(2,105);
        hosts->setColumnWidth(3,68);
        hosts->setMinimumHeight(150);
        auto trendControls=new QHBoxLayout;
        fleetHost->setAccessibleName("History host");
        fleetField->addItems({"AI CPU","AI memory","AI write rate","Runtime CPU"});
        trendControls->addWidget(fleetHost);
        trendControls->addWidget(fleetField);
        trendControls->addStretch();
        fleetLayout->addLayout(trendControls);
        fleetLayout->addWidget(fleetChart);
        costHost->setAccessibleName("Local cost comparisons by machine");
        fleetLayout->addWidget(costHost);
        fleetLayout->addWidget(costTable);
        connect(costHost,&QComboBox::currentIndexChanged,this,[this]{costTable->load(comparisons.value(costHost->currentData().toString()));});
        fleetLayout->addWidget(hosts,1);
        connect(fleetHost,&QComboBox::currentIndexChanged,this,[this]{drawHistory();});
        connect(fleetField,&QComboBox::currentIndexChanged,this,[this]{drawHistory();});
        drawHistory();
        layout->addWidget(fleetPage,1);
        if (TestProfile::interactive()) {
            fleetPage->setEnabled(false);
            fleetBanner->setText("Test profile  ·  Discovery and remote access are disabled.");
        }
        fleetPage->hide();
        layout->addWidget(analysis,1);
        analysis->sectionChanged = [this] { resetScroll(); };
        analysis->hide();
        connect(chooseFolder,&QPushButton::clicked,this,[this] {
            auto path=QFileDialog::getExistingDirectory(this,"Private Fleet reports folder");
            if (!path.isEmpty()) { prefs.setValue("fleetFolder",path); refreshFleet(); }
        });
        connect(&fleetReader,&QFutureWatcher<FleetView>::finished,this,[this]{
            const auto view=fleetReader.result();
            readingFleet=false;
            if (view.folder==prefs.value("fleetFolder").toString()) renderFleet(view);
            if (readAgain) { readAgain=false; refreshFleet(); }
        });
        auto body = new QVBoxLayout(traffic);
        body->setSpacing(8);
        body->setContentsMargins(0,0,0,0);
        auto dates = new QHBoxLayout;
        period->addItems({"Today","7 days","Month","30 days","All time","Custom"});
        dates->addWidget(period);
        for (auto *date : {from,through}) {
            date->setCalendarPopup(true);
            date->setDisplayFormat("yyyy-MM-dd");
            date->setMaximumDate(QDate::currentDate());
            dates->addWidget(date);
        }
        load->setToolTip("Read saved measurements for the selected dates. The live collector keeps importing in the background.");
        dates->addWidget(load);
        dates->addStretch();
        body->addLayout(dates);
        body->addWidget(breakdown);
        auto chartHead = new QHBoxLayout;
        summary->setTextFormat(Qt::PlainText);
        selection->setTextFormat(Qt::PlainText);
        summary->setMinimumWidth(120);
        summary->setSizePolicy(QSizePolicy::Ignored,QSizePolicy::Preferred);
        chartHead->addWidget(summary,1);
        metric->addItems({"Total","Fresh input","Cache reads","Output","Excl. reads","Records","Writes","Thinking","Max excl.","Long input","Cache hit %","Avg output"});
        metric->addItems({"5m cache writes","1h cache writes","Web searches","Web fetches","Mean turn (ms)","Mean first token (ms)",
                          "Mean load (ms)","Mean decode (ms)","Mean prefill (ms)","Mean total (ms)"});
        metric->addItems({"Decode tok/s","Prefill tok/s","Mean reported tok/s","Audio input","Audio output","Prediction accepted","Prediction rejected","Tool prompt tokens",
                          "Tool calls","Normal stops","Limit stops","Tool stops","Safety stops","Failed records","Other stops","Mean queue (ms)"});
        metric->addItem("API cost");
        chartHead->addWidget(metric);
        range->addItems({"Last hour  ·  1 min","Last 5 hours  ·  5 min","Today  ·  30 min"});
        chartHead->addWidget(range);
        body->addLayout(chartHead);
        auto charts=new QHBoxLayout;
        auto left=new QVBoxLayout(usageBox);
        auto right=new QVBoxLayout(cpuBox);
        for (auto box : {usageBox,cpuBox}) {
            box->setObjectName("chartBox");
            charts->addWidget(box,1);
        }
        for (auto title : {trafficHeading,cpuHeading}) {
            title->setObjectName("chartTitle");
            title->setWordWrap(true);
            title->setSizePolicy(QSizePolicy::Ignored,QSizePolicy::Preferred);
        }
        left->addWidget(trafficHeading);
        left->addWidget(legend);
        left->addWidget(bars);
        right->addWidget(cpuHeading);
        right->addWidget(cpu);
        cpu->setMinimumHeight(110);
        cpu->setAccessibleName("AI CPU history. Click a sample to inspect performance.");
        cpu->inspect=[this](qint64){ tabs->setCurrentIndex(1); };
        body->addLayout(charts);
        selection->setSizePolicy(QSizePolicy::Ignored,QSizePolicy::Preferred);
        selection->setMinimumWidth(65);
        auto controls = new QHBoxLayout;
        group->addItems({"Providers","Models","Sessions","Live agents"});
        controls->addWidget(group);
        controls->addWidget(selection);
        bars->inspect = [this](qint64 lo,qint64 hi){first=lo; end=hi; if (group->currentIndex()!=1) chosen.clear(); fill();};
        controls->setStretchFactor(selection,1);
        columns->addItems({"Overview","Tokens","Timing","Outcomes","Cost","All columns"});
        columns->setAccessibleName("Table columns");
        if (!testing) columns->setCurrentIndex(qBound(0,prefs.value("columnSet",0).toInt(),5));
        controls->addWidget(columns);
        connect(columns,&QComboBox::currentIndexChanged,this,[this](int i){
            if (!testing) prefs.setValue("columnSet",i);
            fill();
        });
        controls->addWidget(clear);
        body->addLayout(controls);
        auto filters=new QHBoxLayout(triage);
        filters->setContentsMargins(0,0,0,0);
        view->addItem("Busy or recent","recent");
        view->addItem("Running","running");
        view->addItem("Needs attention","attention");
        view->addItem("All sessions today","today");
        if (!testing) view->setCurrentIndex(qBound(0,prefs.value("agentView",0).toInt(),3));
        agentSearch->setPlaceholderText("Search provider, model, session, PID, job or child");
        agentSearch->setClearButtonEnabled(true);
        filters->addWidget(view);
        filters->addWidget(agentSearch);
        body->addWidget(triage);
        evidence->setTextFormat(Qt::PlainText);
        evidence->setTextInteractionFlags(Qt::TextSelectableByMouse|Qt::TextSelectableByKeyboard);
        evidence->setWordWrap(true);
        detailPane->setFrameShape(QFrame::NoFrame);
        detailPane->setWidgetResizable(true);
        detailPane->setWidget(evidence);
        detailPane->setMaximumHeight(76);
        detailPane->setMinimumHeight(50);
        body->addWidget(detailPane);
        connect(view,&QComboBox::currentIndexChanged,this,[this](int i){
            if (!testing) prefs.setValue("agentView",i);
            resetSlice();
        });
        connect(agentSearch,&QLineEdit::textChanged,this,[this]{fill();});
        profile->onComparison([this]{ plot(); });
        body->addWidget(profile);
        table->setMinimumHeight(145);
        table->viewport()->installEventFilter(this);
        body->addWidget(table,1);
        table->verticalHeader()->hide();
        table->verticalHeader()->setDefaultSectionSize(37);
        table->setEditTriggers(QAbstractItemView::NoEditTriggers);
        table->setSelectionMode(QAbstractItemView::SingleSelection);
        table->setSelectionBehavior(QAbstractItemView::SelectRows);
        table->setShowGrid(false);
        table->setAlternatingRowColors(true);
        table->setColumnCount(24+int(detailNames().size()));
        table->setHorizontalHeaderLabels(QStringList{"Source","Total","Fresh input","Cache reads","Output","Excl. reads",
            "Records","Writes","Thinking","Active min","Peak / min","Max excl.","Long input","Avg output","Cache hit %"}+detailNames()+QStringList{"API est. $","Input $","Read $","Write $","Output $","15m excl.","15m output","15m records","Δ 15m excl."});
        table->horizontalHeader()->moveSection(15+int(detailNames().size()),2);
        table->setColumnWidth(0,205);
        table->setHorizontalScrollMode(QAbstractItemView::ScrollPerPixel);
        table->horizontalHeader()->setDefaultSectionSize(112);
        table->horizontalHeader()->setSectionsMovable(true);
        table->sortByColumn(1,Qt::DescendingOrder);
        for (int j=0;j<4;++j) table->horizontalHeader()->moveSection(table->columnCount()-1,1);
        auto note=footnote;
        note->setText("Amber or * means partial reporting. Hover over a value to see coverage.");
        note->setWordWrap(true);
        note->setStyleSheet("color:#a6b9ca");
        body->addWidget(note);
        connect(table,&QTableWidget::itemSelectionChanged,this,[this]{
            int i = table->currentRow();
            if (i >= 0 && table->item(i,0)) chosen = table->item(i,0)->data(Qt::UserRole).toString();
            plot();
        });
        connect(clear,&QPushButton::clicked,this,[this]{ table->clearSelection(); chosen.clear(); agentSearch->clear(); resetSlice(); });
        connect(group,&QComboBox::currentIndexChanged,this,[this]{
            chosen.clear();
            table->clearSelection();
            table->setColumnWidth(0,group->currentIndex()>=2 ? 365 : 215);
            fill();
        });
        connect(range,&QComboBox::currentIndexChanged,this,[this]{ resetSlice(); });
        connect(metric,&QComboBox::currentIndexChanged,this,[this]{ plot(); });
        insights->diskSelection=[this](QJsonObject sample) {
            if (tabs->currentIndex()!=2) return;
            const QStringList keys{"readBps","writeBps","diskReadBps","diskWriteBps"};
            const QStringList labels{"AI reads","AI writes","Disk reads","Disk writes"};
            const QStringList colors{accentColor,"#60b6ff","#bb94fc","#ff9e70"};
            for (int i=0;i<cards.size();++i) {
                auto n=sample.value(keys[i]);
                QString caption=i>=2 ? "Whole machine" : sample.value("includeChildren").toBool() ? "Clients + tools" : "Direct clients";
                if (!n.isDouble()) caption=sample.value("sampleSeconds").toDouble()<0.1 ? "Warming up" :
                    (i<2 && !sample.value("linkedProcesses").toInt()) ? "No AI processes" : "No paired data";
                cards[i]->setText(labels[i]+"<br><span style='font-size:21px;color:"+colors[i]+"'><b>"+
                    byteLabel(n,true)+"</b></span><br><span style='font-size:12px;color:#a7a8b3'>"+caption+"</span>");
                cards[i]->setToolTip(sample.value(i<2 ? "ioSource" : "diskSource").toString());
                cards[i]->show();
            }
        };
        insights->inspectFinding=[this](const QString &target) {
            if (target=="settings") { customize(); return; }
            if (target=="agents") {
                tabs->setCurrentIndex(0); agentSearch->clear(); view->setCurrentIndex(view->findData("attention"));
            } else if (target=="history") tabs->setCurrentIndex(5);
            else if (target=="quotas") tabs->setCurrentIndex(6);
            else if (target=="disk") tabs->setCurrentIndex(2);
            else { tabs->setCurrentIndex(1); insights->focusMetric(target=="ram" ? 1 : 0); }
        };
        insights->openProvider = [this](const QString &name) {
            for (int i=1;i<sources->count();++i) if (sources->tabData(i).toString()==name) {
                sources->setCurrentIndex(i);
                return;
            }
        };
        insights->compareAll = [this]{
            tabs->setCurrentIndex(5);
            group->setCurrentIndex(0);
            metric->setCurrentIndex(0);
        };
        connect(sources,&QTabBar::currentChanged,this,[this](int index) {
            if (index<0) return;
            const auto name = sources->tabData(index).toString();
            if (tabs->currentIndex()!=5) tabs->setCurrentIndex(5);
            source = name;
            highlight();
            updateCards();
            resetScroll();
            { QSignalBlocker block(sources); sources->setCurrentIndex(index); }
            chosen.clear();
            group->setVisible(source.isEmpty());
            breakdown->setVisible(!source.isEmpty());
            breakdown->setCurrentIndex(1);
            group->setCurrentIndex(source.isEmpty() ? 0 : 1);
            resetSlice();
        });
        connect(breakdown,&QTabBar::currentChanged,this,[this](int index) {
            if (source.isEmpty()) return;
            if (index==3) period->setCurrentIndex(0);
            group->setCurrentIndex(index);
            resetSlice();
        });
        connect(table,&QTableWidget::cellClicked,this,[this](int row,int) {
            if (!source.isEmpty() || group->currentIndex()!=0 || !table->item(row,0)) return;
            const auto name = table->item(row,0)->data(Qt::UserRole).toString();
            for (int i=1;i<sources->count();++i) if (sources->tabData(i).toString()==name) {
                sources->setCurrentIndex(i);
                return;
            }
        });
        connect(tabs,&QTabBar::currentChanged,this,[this](int page) {
            QSignalBlocker block(sources);
            source.clear();
            highlight();
            updateCards();
            resetScroll();
            sources->setCurrentIndex(0);
            breakdown->hide();
            group->show();
            const bool usage = page==0 || page==5;
            traffic->setVisible(usage);
            fleetPage->setVisible(page==7);
            insights->setVisible(!usage && page!=7 && page!=8);
            analysis->setVisible(page==8);
            if (page==8) {
                for (auto *card : std::as_const(cards)) card->hide();
                insights->showPage(0);
                return;
            }
            if (page==7) { insights->showPage(0); refreshFleet(); return; }
            insights->showPage(QList<int>{0,1,2,3,5,0,4}[page]);
            if (usage) {
                period->setCurrentIndex(0);
                period->setVisible(page==5);
                group->setCurrentIndex(page==0 ? 3 : 0);
                resetSlice();
            }
        });
        connect(period,&QComboBox::currentIndexChanged,this,[this](int index){
            ++rangeRevision;
            const auto today = QDate::currentDate();
            const auto start = index==1 ? today.addDays(-6) : index==2 ? QDate(today.year(),today.month(),1) :
                index==3 ? today.addDays(-29) : index==4 ? QDate(1970,1,1) : today;
            for (auto *date : {from,through}) {
                date->setMaximumDate(today);
                date->setVisible(index>0);
                date->setEnabled(index==5);
            }
            from->setDate(start);
            through->setDate(today);
            load->setVisible(index>0);
            range->setVisible(!index);
            past = {};
            if (index>0 && group->currentIndex()==3) {
                group->setCurrentIndex(0);
                breakdown->setCurrentIndex(0);
            }
            if (index>0) {
                group->removeItem(3);
                selection->setText("Choose Load range to read indexed history");
            } else if (group->count()==3) group->addItem("Live agents");
            resetSlice();
        });
        for (auto *date : {from,through}) connect(date,&QDateEdit::dateChanged,this,[this]{
            ++rangeRevision;
            past = {};
            resetSlice();
        });
        connect(load,&QPushButton::clicked,this,[this]{
            if (history.isRunning() || through->date()<from->date()) {
                selection->setText("Check dates or wait for the current scan.");
                return;
            }
            chosen.clear();
            const auto start = from->date(), stop = through->date();
            requestedRange = rangeRevision;
            auto path = prefs.value("local").toString();
            load->setEnabled(false);
            load->setText("Reading…");
            period->setEnabled(false);
            from->setEnabled(false);
            through->setEnabled(false);
            history.setFuture(QtConcurrent::run([start,stop,path]{
                return Reader::history(TestProfile::home(),path,start,stop);
            }));
        });
        connect(&history,&QFutureWatcher<Snapshot>::finished,this,[this]{
            if (period->currentIndex() && requestedRange == rangeRevision) past = history.result();
            updateSources();
            load->setText("Load range");
            load->setEnabled(true);
            period->setEnabled(true);
            from->setEnabled(period->currentIndex()==5);
            through->setEnabled(period->currentIndex()==5);
            resetSlice();
        });
        connect(&planWatcher,&QFutureWatcher<QJsonObject>::finished,this,[this]{
            const auto result = planWatcher.result();
            const auto activeCheck = planSchedule.finished();
            if (!activeCheck.isEmpty()) {
                const auto issue = result.value("warning").toString(result.value("error").toString());
                if (issue.isEmpty()) planWarnings.remove(activeCheck);
                else planWarnings.insert(activeCheck,issue);
                cliLimits = Limits::merge(cliLimits,result.value("windows").toObject(),QDateTime::currentSecsSinceEpoch());
            }
            display(data);
        });
        tabs->setCurrentIndex(5);
        from->hide(); through->hide(); load->hide();
        tabs->setCurrentIndex(0);
        resize(1260,810);
        panel.setWindowTitle(TestProfile::interactive() ? "AgentMeter  ·  Test profile widget" : "AgentMeter  ·  Today");
        panel.setWindowIcon(icon());
        panel.setWindowFlag(Qt::WindowStaysOnTopHint,prefs.value("top",true).toBool());
        panel.setMinimumWidth(250);
        tiles->addWidget(panelState);
        tiles->addLayout(metricGrid);
        panelCosts->setTextFormat(Qt::RichText);
        panelCosts->hide();
        tiles->addWidget(panelCosts);
        tiles->setSizeConstraint(QLayout::SetFixedSize);
        popup.addAction(TestProfile::interactive() ? "Open AgentMeter test profile" : "Open AgentMeter",this,&Window::reveal);
        popup.addSeparator();
        for (int i=0;i<4;++i) {
            auto label = new QLabel;
            label->setMinimumWidth(238);
            label->setObjectName("tile");

            widgets.append(label);
            auto line = popup.addAction("…");
            line->setEnabled(false);
            lines.append(line);
        }
        auto open = new QPushButton("Open dashboard");
        connect(open,&QPushButton::clicked,this,&Window::reveal);
        tiles->addWidget(open);
        appearance();
        popup.addSeparator();
        popup.addAction("Show / hide widget",this,&Window::toggleWidget);
        if (!TestProfile::interactive()) popup.addAction("Customize…",this,&Window::customize);
        popup.addAction(TestProfile::interactive() ? "Quit test profile" : "Quit",qApp,&QApplication::quit);
        connect(&tray,&QSystemTrayIcon::activated,this,[this](auto reason){
            if (reason==QSystemTrayIcon::Trigger || reason==QSystemTrayIcon::DoubleClick) reveal();
        });
        if (testing) return;
        if (!serve(server,data,meterSocket(),[this]{reveal();})) status->setToolTip("Another dashboard owns the CLI connection or local IPC is unavailable.");
        if (!TestProfile::interactive()) {
            pollTimer.start(60000);
            pollFleet();
        } else {
            tray.setToolTip("AgentMeter  ·  Test profile");
        }
        tray.setContextMenu(&popup);
        tray.show();
        connect(qApp,&QCoreApplication::aboutToQuit,this,[this]{
            planSchedule.stop();
            prefs.setValue("geometry",saveGeometry());
            prefs.setValue("widgetGeometry",panel.saveGeometry());
            prefs.setValue("shown",panel.isVisible());
            prefs.setValue("columns",table->horizontalHeader()->saveState());
            watcher.waitForFinished();
        });
        restoreGeometry(prefs.value("geometry").toByteArray());
        if (screen() && !isMaximized()) resize(size().boundedTo(screen()->availableGeometry().size()-QSize(24,50)));
        panel.restoreGeometry(prefs.value("widgetGeometry").toByteArray());
        table->horizontalHeader()->restoreState(prefs.value("columns").toByteArray());
        if (prefs.value("shown",false).toBool()) panel.show();
        timer.setSingleShot(true);
        connect(&timer,&QTimer::timeout,this,&Window::scan);
        connect(&watcher,&QFutureWatcher<Snapshot>::finished,this,[this]{display(watcher.result()); schedule();});
        status->setText(TestProfile::interactive() ? "Reading test profile…" : "Reading local logs…");
        scan();
    }
    void display(const Snapshot &snapshot) {
        data = snapshot;
        const auto windows = Limits::merge(data.quotas,cliLimits,QDateTime::currentSecsSinceEpoch());
        if (data.quotas != windows) {
            data.quotas = windows;
            data.preparedFindings = QJsonValue::Undefined;
        }
        if (!data.preparedFindings.isArray()) data.preparedFindings = data.diagnostics();
        checkLimits();
        insights->reading(data);
        if (data.now && (recentCPU.isEmpty() || recentCPU.last().first<data.now)) {
            recentCPU.append({data.now,data.impact.value("cpuPct").toDouble(-1)});
            if (recentCPU.size()>60) recentCPU.removeFirst();
            cpu->set(recentCPU,"%","AI processes");
        }
        refreshFleet();
        updateSources();
        if (!testing && !server.isListening() && data.now && !data.partial &&
            (data.now-lastSummary>=30 || data.now<lastSummary)) {
            lastSummary = data.now;
            if (!saveSummary(data)) status->setToolTip("Local CLI snapshot unavailable. Use --scan.");
        }
        const auto reason = data.coverageMessage();
        const auto state = !data.now ? QString("Starting…") : !data.collectionError.isEmpty() ? QString("Unavailable") :
                           !reason.isEmpty() ? reason : QDateTime::fromSecsSinceEpoch(data.now).toString("hh:mm:ss");
        const auto description = TestProfile::interactive()
            ? (data.files==1 ? QString("Test profile · 1 file") : QString("Test profile · %1 files").arg(data.files))
            : data.files==1 ? QString("1 local file")
            : data.files ? QString("%1 local files").arg(data.files) : QString("No logs today · see Settings");
        status->setToolTip(!reason.isEmpty() ? reason : !server.isListening() && !testing
                           ? QString("Live dashboard IPC is unavailable. Reading cached counts.") : QString());
        status->setText("●  "+state+"    ·    "+description);
        if (TestProfile::interactive()) setProperty("profileReady",data.now && data.collectionError.isEmpty());
        int flags=0;
        for (QJsonValue note:data.diagnostics()) if (note["severity"]=="warning") ++flags;
        links[4]->setText(flags ? QString("  Diagnostics     %1").arg(flags) : "  Diagnostics");
        links[0]->setText("  Agents     "+reading(25,data));
        panelState->setText((TestProfile::interactive() ? "AgentMeter test profile   /   " : "AgentMeter   /   ") + state);
        updatePanelCosts();
        QStringList tooltip{(TestProfile::interactive() ? "AgentMeter test profile  ·  " : "AgentMeter  ·  ")+state};
        for (int i=0;i<4;++i) {
            int k = slotId("widget",i);
            widgets[i]->setText(widgetValue(k,panelLayout,accentColor));
            widgets[i]->setVisible(k>=0);
            k = slotId("tray",i);
            lines[i]->setVisible(k>=0);
            if (k>=0) {
                const auto text = fields[k]+"    "+reading(k,data);
                lines[i]->setText(text);
                tooltip << text;
            }
        }
        tray.setToolTip(tooltip.join("\n"));
        const auto badge = prefs.value("badge",0).toInt();
        tray.setIcon(trayImage(badge,accentColor,prefs.value("ringOnly").toBool()));

        const auto impact = data.impact;
        if (tabs->currentIndex()!=5) updateCards();
        noteCoverage(impact);
        fill();
    }
    void updateCards() {
        if (tabs->currentIndex()==2 || tabs->currentIndex()==7 || tabs->currentIndex()==8) return;
        const bool quotas=tabs->currentIndex()==6;
        for (int i=0;i<cards.size();++i) {
            const QStringList colors{accentColor,"#60b6ff","#bb94fc","#ff9e70"};
            static const QStringList details{"Including cache reads","Fresh input and output","Share of input","15 complete minutes",
                "Share of CPU capacity","AI processes","AI processes","AI processes"};
            int k=quotas ? QList<int>{0,31,3,26}[i] : slotId("dashboard",i);
            auto note=details.value(k,k>=16 && k<=19 ? "Remaining" : "Current sample");
            if (k==25) note=reading(20,data)+" busy · "+reading(27,data)+" jobs · "+reading(28,data)+" subs";
            if (k==0) note=reading(1,data)+" excluding reads";
            if (k==4 && data.impact.value("cpuPct").isDouble()) {
                const int cores=qMax(1,QThread::idealThreadCount());
                note=QString("%1 of %2 cores").arg(data.impact.value("cpuPct").toDouble()*cores/100,0,'f',2).arg(cores);
            }
            if (k==5) note=reading(8,data)+(reading(8,data)=="1" ? " linked process" : " linked processes");
            if (k==31) note="Last full 60 minutes";
            if (k==26) note=QString("%1 / %2 priced").arg(data.all.priced).arg(data.all.records);
            if (k==12 || k==13) note="Reported records only";
            if (k>=0) cards[i]->setText((quotas && i==1 ? QString("Next hour") : fields[k])+"<br><span style='font-size:22px;color:"+colors[i]+"'><b>"+
                reading(k,data).toHtmlEscaped()+"</b></span><br><span style='font-size:12px;color:#a7a8b3'>"+
                note+"</span>");
            cards[i]->setVisible(k>=0);
            if (k>=0) cards[i]->setToolTip(fields[k]+" · "+reading(k,data)+" · "+note);
        }
    }
    void noteCoverage(const QJsonObject &v) {
        const auto info = QString("Linked processes: %1. Measured CPU %2, memory %3, reads %4, writes %5.")
            .arg(v["linkedProcesses"].toInt()).arg(v["cpuSamples"].toInt()).arg(v["memorySamples"].toInt())
            .arg(v["readSamples"].toInt()).arg(v["writeSamples"].toInt());
        for (int i=0;i<4;++i) {
            const auto k = slotId("widget",i);
            const auto tip = k==3 ? "Previous 15 complete clock minutes" : k>=4 && k<=8 ? info : "";
            widgets[i]->setToolTip(tip);

        }
    }
    bool failure(int line) {
        auto path=qEnvironmentVariable("AGENTMETER_TEST_VIEW");
        if (!path.isEmpty()) {
            QFile report(path+"-failure.txt");
            if (report.open(QIODevice::WriteOnly)) report.write("Dashboard assertion failed at main.cpp line "+QByteArray::number(line));
        }
        return false;
    }
    bool exercise(const Snapshot &s) {
        display(s);
        if (panelCosts->isHidden() || !panelCosts->text().contains("Month") ||
            !panelCosts->text().contains("Opus")) return failure(__LINE__);
        show();
        if (tabs->currentIndex()!=0 || group->currentIndex()!=3) return failure(__LINE__);
        const auto render=qEnvironmentVariable("AGENTMETER_TEST_VIEW");
        if (!render.isEmpty()) {
            qApp->processEvents(); grab().save(render+"-agents.png");
            resize(1024,650); qApp->processEvents(); grab().save(render+"-compact.png");
            resize(690,540); qApp->processEvents(); grab().save(render+"-narrow.png");
            if (tileColumns!=2 || table->columnWidth(0)<215 || rail->width()>200) return failure(__LINE__);
            resize(490,600); qApp->processEvents();
            if (render.size()) {
                QFile sizes(render+"-dimensions.txt");
                if (sizes.open(QIODevice::WriteOnly)) {
                    QTextStream log(&sizes);
                    log << width() << " card " << cards.first()->width() << " horizontal " << workspace->horizontalScrollBar()->maximum();
                }
            }
            if (width()<660 || cards.first()->width()<174 || workspace->horizontalScrollBar()->maximum()>0) return failure(__LINE__);
            resize(1260,810);
        }
        if (providers.isEmpty() || icon().pixmap(32,32).isNull() || !cards.first()->text().contains("Est. active agents")) return failure(__LINE__);
        const auto shortcuts=findChildren<QShortcut*>();
        for (int page : {1,0,4,0}) {
            const auto key=QKeySequence("Ctrl+"+QString::number(page+1));
            for (auto shortcut : shortcuts) if (shortcut->key()==key)
                QMetaObject::invokeMethod(shortcut,"activated",Qt::DirectConnection);
            if (tabs->currentIndex()!=page) return failure(__LINE__);
        }
        for (auto button : providers) if (button->accessibleName().isEmpty()) return failure(__LINE__);
        providers.first()->click();
        if (source!=providers.first()->text() || tabs->currentIndex()!=5) return failure(__LINE__);
        links.first()->click();
        if (!source.isEmpty() || tabs->currentIndex()!=0) return failure(__LINE__);
        for (int i=0;i<columns->count();++i) {
            columns->setCurrentIndex(i);
            if (table->isColumnHidden(0) || table->isColumnHidden(1)) return failure(__LINE__);
            if (i==2 || i==3) {
                for (const auto &key : detailNames()) {
                    const bool timing=key.endsWith("-ms") || key.endsWith("-tps");
                    const bool outcome=key=="tool-calls" || outcomes().contains(key);
                    if (table->isColumnHidden(15+int(detailNames().indexOf(key))) == (i==2 ? timing : outcome))
                        return failure(__LINE__);
                }
            }
        }
        columns->setCurrentIndex(0);
        for (const int index : {0,1,2,3,4,6,7,5}) {
            links.at(index)->click();
            qApp->processEvents();
            if (heading->text()!=tabs->tabText(index)) return failure(__LINE__);
            if (index==7) {
                fleetReader.waitForFinished();
                qApp->processEvents();
                if (!cards[0]->text().contains("No live remotes")) return failure(__LINE__);
                if (costHost->count()!=2 || hosts->topLevelItemCount()!=1) return failure(__LINE__);
                const auto complete=fleetReader.result();
                auto failed=complete;
                failed.inventory={{"error","Synthetic inventory failure"}};
                renderFleet(failed);
                if (!fleetBanner->text().contains("Synthetic inventory failure") ||
                    !cards[0]->text().contains("Unavailable") || hosts->topLevelItemCount()!=1)
                    return failure(__LINE__);
                failed.inventory={{"hosts",0},{"machines",QJsonArray{}},{"incomplete",true}};
                renderFleet(failed);
                if (!fleetBanner->text().contains("inventory unavailable") ||
                    cards[0]->text().contains("No live remotes")) return failure(__LINE__);
                renderFleet(complete);
                QJsonArray peers;
                for (int i=0;i<16;++i)
                    peers.append(QJsonObject{{"host","fixture-"+QString::number(i)},{"paused",i==1}});
                // Exercise the real worker and completion path with fixture
                // rows. Never read personal registrations or run SSH here.
                const auto completed=std::make_shared<std::atomic<bool>>(false);
                const auto owner=QThread::currentThread();
                fleetTask([peers,owner]{
                    return QThread::currentThread()==owner ? QJsonObject{} : QJsonObject{{"connections",peers}};
                },[this,completed,owner](const QJsonObject &reply){
                    if (QThread::currentThread()==owner) showRegistrations(reply);
                    completed->store(true);
                });
                const QDeadlineTimer timeout(std::chrono::seconds(5));
                while (!completed->load() && !timeout.hasExpired()) {
                    QCoreApplication::processEvents(QEventLoop::AllEvents,20);
                    QThread::msleep(1);
                }
                if (connections->count()!=16) return failure(__LINE__);
                connections->setCurrentIndex(1);
                if (pausePolling->text()!="Resume" || retryPolling->isEnabled()) return failure(__LINE__);
                pending.insert("fixture-2");
                connections->setCurrentIndex(2);
                describeHost();
                if (retryPolling->isEnabled() || !connectionState->text().contains("Refreshing…")) return failure(__LINE__);
                pending.clear();
                describeHost();
                if (!retryPolling->isEnabled() || connections->count()!=16) return failure(__LINE__);
                showRegistrations({{"connections",QJsonArray{}}});
                costHost->setCurrentIndex(1);
                if (costTable->isHidden() || costTable->rowCount()!=12) return failure(__LINE__);
                qApp->processEvents();
            }
            if (!render.isEmpty() && (index==1 || index==2 || index==3 || index==4 || index==7))
                grab().save(render+"-page"+QString::number(index)+".png");
        }
        panel.show();
        qApp->processEvents();
        if (table->rowCount()!=s.providers.size()) return failure(__LINE__);
        table->selectRow(0);
        if (chosen.isEmpty()) return failure(__LINE__);
        if (sources->count()<2 || sources->tabToolTip(1).isEmpty()) return failure(__LINE__);
        tabs->setCurrentIndex(6);
        const auto preview = qEnvironmentVariable("AGENTMETER_TEST_VIEW");
        if (!preview.isEmpty()) { qApp->processEvents(); grab().save(preview+"-quota.png"); }
        tabs->setCurrentIndex(1);
        if (!insights->checkSelection()) return failure(__LINE__);
        tabs->setCurrentIndex(6);
        insights->openProvider("Grok");
        if (!preview.isEmpty()) { qApp->processEvents(); grab().save(preview+"-provider.png"); }
        if (!cards[0]->text().contains(">9</b>") || !cards[1]->text().contains("Fresh input")) return failure(__LINE__);
        if (source!="Grok" || sources->currentIndex()<=0 || sourceTotal.total()!=9) return failure(__LINE__);
        tabs->setCurrentIndex(6);
        insights->compareAll();
        if (tabs->currentIndex()!=5 || sourceTotal.total()!=s.all.total()) return failure(__LINE__);
        for (int i=1;i<sources->count();++i) if (sources->tabData(i).toString()=="Claude Code") sources->setCurrentIndex(i);
        if (source!="Claude Code" || breakdown->isHidden() || sourceTotal.total()!=s.providers.value(source).total()) return failure(__LINE__);
        for (int index : {1,2,0,3}) {
            breakdown->setCurrentIndex(index);
            if (!index && table->horizontalHeaderItem(0)->text()!="Day") return failure(__LINE__);
            qint64 sum = 0;
            for (const auto &item : std::as_const(scoped)) sum+=item.total();
            if (index!=3 && sum!=sourceTotal.total()) return failure(__LINE__);
        }
        sources->setCurrentIndex(0);
        if (!source.isEmpty() || sourceTotal.total()!=s.all.total()) return failure(__LINE__);
        group->setCurrentIndex(1);
        range->setCurrentIndex(1);
        if (table->rowCount()!=s.models.size() || metric->count()!=13+detailNames().size()) return failure(__LINE__);
        table->selectRow(0);
        if (profile->isHidden()) return failure(__LINE__);
        if (!preview.isEmpty()) { qApp->processEvents(); grab().save(preview+"-model.png"); }
        auto compare=profile->findChild<QComboBox*>("modelCompare");
        if (!compare || compare->count()!=s.models.size() || compare->findData(chosen)>=0) return failure(__LINE__);
        compare->setCurrentIndex(1);
        const auto baseline=compare->currentData().toString();
        fill();
        if (!profile->comparing() || baseline.isEmpty() || baseline!=compare->currentData().toString()) return failure(__LINE__);
        if (!preview.isEmpty()) { qApp->processEvents(); grab().save(preview+"-compare.png"); }
        compare->setCurrentIndex(0);
        if (profile->comparing() || bars->isHidden()) return failure(__LINE__);
        bars->inspect(s.now/60,s.now/60+1);
        if (profile->isHidden() || chosen.isEmpty()) return failure(__LINE__);
        resetSlice();
        group->setCurrentIndex(3);
        if (table->rowCount()!=s.agents().size()) return failure(__LINE__);
        view->setCurrentIndex(1);
        if (table->rowCount()!=s.busy.size()) return failure(__LINE__);
        agentSearch->setText("unmatched-zzzz");
        if (table->rowCount()) return failure(__LINE__);
        agentSearch->clear();
        view->setCurrentIndex(2);
        if (table->rowCount()!=s.agents("attention").size()) return failure(__LINE__);
        view->setCurrentIndex(0);
        group->setCurrentIndex(0);
        metric->setCurrentIndex(3);
        bars->inspect(s.now/60,s.now/60+1);
        if (table->rowCount()!=s.providers.size()) return failure(__LINE__);
        resetSlice();
        metric->setCurrentIndex(0);
        // An unavailable range is not a successful empty result. A bounded
        // projection remains visible with the reason it is incomplete.
        period->setCurrentIndex(1);
        past.now=s.now;
        past.collectionError="Synthetic archive failure";
        resetSlice();
        if (!bars->isHidden() || !legend->isHidden() || !profile->isHidden() ||
            table->rowCount() || !summary->text().contains(past.collectionError) ||
            !selection->toolTip().contains(past.collectionError)) return failure(__LINE__);
        past=s;
        past.partial=true;
        past.coverage.insert("truncated",true);
        resetSlice();
        if (bars->isHidden() || legend->isHidden() || table->rowCount()!=s.providers.size() ||
            !summary->text().contains("Display limit reached") || !selection->toolTip().contains("Partial"))
            return failure(__LINE__);
        period->setCurrentIndex(0);
        tabs->setCurrentIndex(6);
        if (!cards[1]->text().contains("Next hour") || !cards[3]->text().contains("API estimate")) return failure(__LINE__);
        tabs->setCurrentIndex(0);
        customize();
        if (!dense || accentColor!=tint(2) || !cpuBox->isHidden() || panelLayout!=2 ||
            !cards[0]->text().contains("API estimate") || !widgets[1]->text().contains("Cache reads") ||
            tray.icon().isNull()) return failure(__LINE__);
        if (!render.isEmpty()) { panel.show(); qApp->processEvents(); panel.grab().save(render+"-widget.png"); panel.hide(); }
        prefs.setValue("tray0",9);
        prefs.setValue("widget3",-1);
        display(s);
        if (qEnvironmentVariableIsSet("AGENTMETER_TEST_RENDER"))
            grab().save(qEnvironmentVariable("AGENTMETER_TEST_RENDER"));
        return lines[0]->text().startsWith("Output") && widgets[3]->isHidden() && !grab().isNull();
    }
};

int selfTest()
{
    if (am_usage_percentage("12")>=0 || am_usage_percentage("1%2")>=0 ||
        am_usage_percentage(" 4.5 % ")!=4.5 || am_usage_percentage("0%")!=0) return 48;
    QJsonArray processes{
        QJsonObject{{"pid",42},{"parentAI",41},{"cpuPct",8}},
        QJsonObject{{"pid",43},{"parentAI",41},{"cpuPct",12}},
        QJsonObject{{"pid",41},{"cpuPct",4}},
        QJsonObject{{"pid",44},{"parentAI",45}},
        QJsonObject{{"pid",45},{"parentAI",44}}};
    const auto branch=processTree(processes,"cpuPct",41);
    if (branch.size()!=3 || branch[1]["pid"].toInt()!=43 || branch[2]["depth"].toInt()!=1 ||
        processTree(processes).size()!=5 || !processTree(processes,"cpuPct",99).isEmpty()) return 47;
    Metrics sample;
    for (const auto &pair : QList<QPair<int,int>>{{61,9999},{120,60},{179,120},{240,30},{300,9999}}) {
        Bucket fixture;
        fixture.output=pair.second;
        fixture.records=1;
        fixture.shape.append(AMModelProfile{});
        am_observe(&fixture.shape[0],1,fixture.output);
        sample.minutes[pair.first/60].combine(fixture);
        sample.combine(fixture);
    }
    const auto pace=sample.observedOutput(61,310);
    if (pace["lastMinuteTPS"].toDouble()!=.5 || pace["peakMinuteTPS"].toDouble()!=3 ||
        qAbs(pace["averageTPS"].toDouble()-210./180.)>1e-8 || !sample.observedOutput(0,59).isEmpty()) return 41;
    const auto partial=sample.slice(2,5).distributions()["output"].toObject();
    if (partial["samples"].toInt()!=3 || partial["max"].toInt()!=120 ||
        partial["tokensByBin"].toArray().at(0).toInt()!=90) return 42;
    QTemporaryDir dir;
    if (!dir.isValid()) return 1;
    if (!ClaudeConnection::test(dir.path())) return 51;
    QSettings::setDefaultFormat(QSettings::IniFormat);
    QSettings::setPath(QSettings::IniFormat,QSettings::UserScope,dir.path());
    auto write = [&](QString name,QByteArray data) {
        QFile f(dir.filePath(name));
        return QDir().mkpath(QFileInfo(f).absolutePath()) && f.open(QIODevice::Append) && f.write(data)==data.size();
    };
    const auto ts = QDateTime::currentDateTimeUtc().toString(Qt::ISODate).toUtf8();
    QByteArray head = "{\"timestamp\":\""+ts+"\",";
    auto cc = head + R"("type":"assistant","message":{"id":"m","model":"opus","usage":{"input_tokens":1,"cache_creation_input_tokens":2,"cache_read_input_tokens":100,"output_tokens":5}}})" + "\n";
    auto cx = head + R"("type":"token_usage_record","payload":{"model":"gpt","turn_id":"t","response_id":"r","usage":{"input_tokens":20,"cached_input_tokens":10,"output_tokens":4,"reasoning_output_tokens":2}}})";
    if (!write(".claude/projects/a.jsonl",cc+cc) || !write(".codex/sessions/a.jsonl",cx)
        || !write("local/a.jsonl",head+R"("id":"l","model":"small","done":true,"prompt_eval_count":6,"eval_count":7})"+"\n")) return 2;
    auto r = Reader::usageFixture();
    auto scan = [&]{return r.scan(dir.path(),dir.filePath("local"));};
    if (scan().all.total()!=121 || !write(".codex/sessions/a.jsonl","\n")) return 3;
    auto s = scan();
    if (s.all.total()!=145 || scan().all.records!=3 || s.all.cached!=110 || s.all.thinking!=2
        || s.all.thinkingKnown!=1 || s.all.write!=2 || s.all.minutes.size()!=1) return 4;
    // Check the shared engine's SQLite archive using the same isolated
    // directory and account mapping as the reader that created it.
    const auto verified = Engine::query({"index","verify"}, {}, s.engineContext);
    if (verified.value("integrity") != "ok") return 40;
    QJsonArray points;
    auto host=Fleet::report(s,"test-node",1.0);
    for (int i=61;i>=0;--i) {
        host["timestamp"]=s.now-i*60;
        Fleet::includeHistory(host,points);
    }
    Fleet::includeHistory(host,points);
    if (points.size()!=60) return 51;
    if (!Fleet::write(dir.path(),host) ||
        Fleet::read(dir.path())["machines"].toArray().at(0)["history"].toArray().size()!=60 || Fleet::valid("../bad")) return 22;
    const auto extra = head + R"("id":"deep","model":"deepseek","usage":{"prompt_tokens":20,"prompt_cache_hit_tokens":15,"completion_tokens":5}})" + "\n";
    if (!write(".agentmeter/feeds/DeepSeek/usage.jsonl",extra+extra)) return 8;
    const auto grok = QByteArray("{\"timestamp\":")+QByteArray::number(s.now)+R"(,"params":{"update":{"sessionUpdate":"turn_completed","usage":{"inputTokens":5,"outputTokens":4}}}})"+"\n";
    if (!QDir().mkpath(dir.filePath(".agentmeter/feeds/Waiting")) ||
        !QDir().mkpath(dir.filePath(".grok/sessions"))) return 26;
    const auto detected = scan().detected;
    if (!detected.contains("API / Waiting") || !detected.contains("Grok")) return 27;
    if (!write(".grok/sessions/test/updates.jsonl",grok)) return 9;
    if (!write(".codex/sessions/a.jsonl",head+R"("type":"event_msg","payload":{"type":"task_started","turn_id":"older"}})"+"\n"
        +head+R"("type":"event_msg","payload":{"type":"task_started","turn_id":"t"}})"+"\n"
        +head+R"("type":"event_msg","payload":{"type":"task_complete","turn_id":"older"}})"+"\n")) return 10;
    s = scan();
    if (s.all.total()!=179 || s.busy.size()!=1 || s.models.size()!=5 || s.all.cached!=125) {
        // Only synthetic counters. Never log profile paths, sessions or error text.
        QJsonObject counters{{"exit",11},{"total",s.all.total()},{"cached",s.all.cached},
            {"records",s.all.records},{"models",int(s.models.size())},{"busy",int(s.busy.size())},
            {"files",s.files},{"unreadable",s.unreadable},{"partial",s.partial},
            {"collectionFailed",!s.collectionError.isEmpty()},
            {"grokTokens",s.providers.value("Grok").total()},
            {"codexTokens",s.providers.value("Codex").total()},
            {"feedTokens",s.providers.value("API / DeepSeek").total()}};
        for (const auto *field : {"bytes","events","offline","unfinished","oversized"})
            counters.insert(field,s.coverage.value(field));
        for (const auto *field : {"busy","budgetExhausted","truncated","cacheError"})
            counters.insert(QString("index-")+field,s.coverage.value(field));
        const auto bytes=QJsonDocument(counters).toJson(QJsonDocument::Compact);
        qWarning().noquote() << bytes;
        const auto preview=qEnvironmentVariable("AGENTMETER_TEST_VIEW");
        if (!preview.isEmpty()) {
            QFile report(preview+"-collection.txt");
            if (report.open(QIODevice::WriteOnly)) report.write(bytes);
        }
        return 11;
    }
    if (!write(".codex/sessions/a.jsonl",head+R"("type":"event_msg","payload":{"type":"task_complete","turn_id":"t","duration_ms":550}})"+"\n")) return 12;
    s = scan();
    if (!s.busy.isEmpty() || s.all.metric(16)!=550) return 13;
    const auto estimates=s.estimates();
    if (estimates.contains("Codex") || estimates.contains("Local AI") || estimates.contains("API / DeepSeek")) return 31;
    if (nestedRunner("ChatGPT","Codex",0) || !nestedRunner("Claude","Codex",0) || !nestedRunner("ChatGPT","Codex",1)) return 51;
    if (byteLabel(3240000000.)!="3.24 GB" || byteLabel(1500000000.,true)!="1.50 GB/s" ||
        byteLabel(QJsonValue::Null)!="—" || compact(3240000000LL)!="3.24B") return 52;
    if (!s.detected.contains("Codex") || s.agents("today").size()<s.sessions.size()) return 53;
    auto helper = cc;
    helper.replace("\"id\":\"m\"", "\"id\":\"child\"");
    if (!write(".claude/projects/a/subagents/worker.jsonl",helper)) return 32;
    const auto child=scan();
    if (child.estimates()["Claude"].toInt()!=1 || child.helpers.size()!=2) return 32;
    Metrics history;
    history.minutes[100].output=120;
    if (history.observedOutput(0,6125)["averageTPS"].toDouble()!=1) return 33;
    Processes a{{1,{"codex",11,0,120,90,3}}}, b{{1,{"codex",11,14,135,100,15}}};
    auto impact = rates(a,b,2,16);
    if (impact["cpuPct"].toDouble()!=43.75 || impact["writeBps"].toDouble()!=6) return 5;
    b[1].born = 12;
    if (!rates(a,b,2,16)["cpuPct"].isNull()) return 6;
    AMGPUStats gpu{};
    if (am_client("python").provider || am_client("not-ollama").provider) return 23;
    am_gpu_add(&gpu,am_client("Codex (Aperitif)").role,33.5);
    am_gpu_add(&gpu,am_client("Claude Helper").role,0.5);
    am_gpu_add(&gpu,am_client("LM Studio Helper (GPU)").role,10);
    if (gpu.workerCount || gpu.measuredWorkers || gpu.linked!=44) return 24;
    am_gpu_add(&gpu,am_client("llama-server.EXE").role,-1);
    am_gpu_add(&gpu,am_client("ollama-runner").role,0);
    am_gpu_add(&gpu,am_client("mlx_lm.generate").role,15);
    if (gpu.workerCount!=3 || gpu.measuredWorkers!=2 || gpu.workers!=15 || gpu.linked!=59) return 25;
    // Fixture scans don't wait for a sampling interval. Supply the exact
    // two-second interval used by the synthetic rates above.
    s.sampleSeconds = 2;
    s.impact = impact;
    const auto now = s.now;
    QJsonObject limits;
    Limits::observe(limits,1,10080,20,now+9000,now,"test","Ultra");
    Limits::observe(limits,2,10080,25,now+9000,now,"test","Ultra");
    const auto feed = QJsonObject{{"primary",QJsonObject{{"windowDurationMins",10080},{"usedPercent",23},{"resetsAt",now+9000}}},
        {"secondary",QJsonValue::Null},{"planType","promax"}};
    Limits::codex(limits,feed,now,true);
    const auto valid = Limits::fresh(limits,now);
    if (!valid["1/300"]["uncapped"].toBool() || valid["0/300"]["plan"]!="Pro Max" || valid.contains("2/300")) return 18;
    if (!Limits::fresh(limits,now+1800).isEmpty()) return 19;
    Limits::observe(limits,1,300,82,now+3600,now,"test");
    s.quotas = Limits::fresh(limits,now);
    if (reading(17,s)!="18.0% 5h") return 20;
    const auto prev = QDate::currentDate().addDays(-1);
    const auto prior = prev.startOfDay().toUTC().toString(Qt::ISODate).toUtf8();
    auto old = cc;
    old.replace(ts,prior).replace("\"m\"","\"older\"");
    if (!write(".claude/projects/a.jsonl",old)) return 21;
    // The GUI reads only saved events. It must not steal a pending line or
    // a backfill cursor from the live collector when changing dates.
    const auto beforeImport = Reader::history(dir.path(),dir.filePath("local"),prev,prev);
    if (!beforeImport.collectionError.isEmpty() || beforeImport.all.records ||
        !beforeImport.coverage.value("archiveOnly").toBool()) return 54;
    const auto archive = Reader::usageFixture(prev,prev).scan(dir.path(),dir.filePath("local"),true);
    if (archive.all.total()!=108 || archive.models.size()!=1) return 22;
    const auto afterImport = Reader::history(dir.path(),dir.filePath("local"),prev,prev);
    if (afterImport.all.total()!=108 || !afterImport.coverage.value("archiveOnly").toBool() ||
        !afterImport.impact.value("processes").toArray().isEmpty()) return 55;
    const auto fallback = dir.filePath("test-summary.json");
    if (!saveSummary(s,fallback)) return 16;
    const auto cache = readSummary("models","deepseek",fallback);
    if (cache.contains("sessions") || cache["models"].toObject().size()!=1 ||
        cache["models"]["API / DeepSeek · deepseek"]["total"].toInt()!=25) return 17;
    Window w(true);
    if (!w.exercise(s)) return 7;
    qInfo("PASS: snapshot query, model selection, provider details, incremental reads, deduplication, partial lines, CPU normalization, PID reuse, widgets and filters");
    return 0;
}

int ipcTest()
{
    Snapshot s;
    s.now = QDateTime::currentSecsSinceEpoch();
    s.sampleSeconds=10;
    auto &demo = s.models["API / DeepSeek · deepseek"];
    demo.fresh=5;
    demo.cached=15;
    demo.output=5;
    demo.records=1;
    demo.last=s.now;
    demo.minutes.insert(s.now/60,static_cast<const Bucket &>(demo));
    QLocalServer server;
    const auto socketName = "am-test-"+QUuid::createUuid().toString(QUuid::WithoutBraces).left(12);
    bool revealed=false;
    if (!serve(server,s,socketName,[&revealed]{revealed=true;})) {
        qWarning() << "Local socket unavailable" << server.errorString();
        return 14;
    }
    auto request = QtConcurrent::run([socketName]{ return liveQuery("models","deepseek",15,socketName); });
    while (!request.isFinished()) {
        QCoreApplication::processEvents(QEventLoop::AllEvents,20);
        QThread::msleep(1);
    }
    const auto report = request.result();
    if (!report["liveDashboard"].toBool() || report["models"].toObject().size()!=1 ||
        report["models"]["API / DeepSeek · deepseek"]["total"].toInt()!=25) return 15;
    auto remote = QtConcurrent::run([socketName]{return liveQuery("fleet","lab",0,socketName);});
    while (!remote.isFinished()) {
        QCoreApplication::processEvents(QEventLoop::AllEvents,20);
        QThread::msleep(1);
    }
    auto r=remote.result();
    if (r["id"]!="lab" || r["sampleSeconds"].toInt()!=10 || r.contains("models") ||
        r.contains("sessions") || r.contains("quotas") || r.contains("impact")) return 16;
    auto reopen=QtConcurrent::run([socketName]{return liveQuery("showDashboard",{},0,socketName);});
    while (!reopen.isFinished()) { QCoreApplication::processEvents(QEventLoop::AllEvents,20); QThread::msleep(1); }
    if (!reopen.result()["shown"].toBool() || !revealed) return 17;
    qInfo("PASS: live dashboard query, private fleet snapshot and second launch activation");
    return 0;
}
} // namespace

int main(int argc, char **argv)
{
    QCoreApplication::setOrganizationName("AgentMeter");
    QCoreApplication::setApplicationName("AgentMeterDesktop");
    const bool exercise = argc == 2 && QByteArray(argv[1]) == "--test-dashboard";
    const auto startupFailure = [exercise](const char *stage) {
        if (exercise) QTextStream(stderr) << "Isolated dashboard startup failed at " << stage << Qt::endl;
        return 2;
    };
    if (argc > 1 && !exercise && QByteArray(argv[1]) != "--ipc-test" && QByteArray(argv[1]) != "--self-test")
        return runQuery(argc,argv);
    if (!TestProfile::initialize(true)) return startupFailure("profile-validation");
    if (exercise && (!TestProfile::interactive() || qEnvironmentVariable("QT_QPA_PLATFORM") != "offscreen"))
        return startupFailure("offscreen-request");
    if (TestProfile::interactive() && argc > 1 && !exercise) return 2;
    if (argc>1 && QByteArray(argv[1])=="--ipc-test") {
        QCoreApplication app(argc,argv);
        return ipcTest();
    }
    QApplication app(argc,argv);
    if (exercise && app.platformName() != "offscreen") return startupFailure("offscreen-plugin");
    if (TestProfile::interactive() && !Engine::query({"index","status"}).value("testProfile").toBool())
        return startupFailure("engine-profile");
    app.setStyle(new DashboardStyle);
    app.setStyleSheet(dashboardTheme());
    if (app.arguments().contains("--self-test")) {
        const int code=selfTest();
        auto path=qEnvironmentVariable("AGENTMETER_TEST_VIEW");
        if (code && !path.isEmpty()) {
            QFile report(path+"-result.txt");
            if (report.open(QIODevice::WriteOnly)) report.write("Desktop test exit "+QByteArray::number(code));
        }
        return code;
    }
    // Serialize simultaneous launches. Keep the lock for the GUI lifetime only.
    const auto dir=TestProfile::data();
    QLockFile instance(dir+"/dashboard.lock");
    instance.setStaleLockTime(0);
    if (!dir.isEmpty() && QDir().mkpath(dir) && !instance.tryLock(0) &&
        instance.error()==QLockFile::LockFailedError) {
        for (int i=0;i<15;++i) {
            if (liveQuery("showDashboard",{},0)["shown"].toBool()) return 0;
            if (instance.tryLock(100)) break;
        }
        if (!instance.isLocked()) {
            if (TestProfile::interactive()) return startupFailure("instance-reopen");
            QMessageBox::information(nullptr,"AgentMeter","AgentMeter is already open. Use its tray icon to restore the dashboard.");
            return 0;
        }
    }
    if (TestProfile::interactive() && !instance.isLocked()) return startupFailure("instance-lock");
    Window window;
    window.show();
    if (exercise) new DesktopExercise(&window);
    return app.exec();
}
