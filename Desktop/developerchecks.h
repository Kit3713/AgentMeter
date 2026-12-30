#pragma once

#include "dashboardtheme.h"
#include "engine.h"
#include "fleet.h"
#include <QtConcurrent/QtConcurrentRun>
#include <functional>

namespace Dashboard {
// The engine owns device detection, supported release sources and installer
// verification. A displayed remote report never yields a local update action.
class DeveloperChecksDialog final : public QDialog {
    Q_DISABLE_COPY_MOVE(DeveloperChecksDialog)
    Q_DECLARE_TR_FUNCTIONS(DeveloperChecksDialog)
public:
    using Query=std::function<QJsonObject(const QStringList &)>;
private:
    const bool remote;
    const QString host,identity,label;
    Query query;
    QScrollArea *scroll=new QScrollArea;
    QPushButton *refresh=new QPushButton(tr("Check official releases…"));
    QPushButton *closeButton=new QPushButton(tr("Close"));
    QPointer<QMessageBox> review;
    QTimer expiry;
    qint64 expires=0, observed=0, nextCheck=0, freshUntil=0;
    QPointer<QLabel> receipt;
    quint64 revision=0;
    bool applying=false, checking=false;

    static QLabel *line(const QString &value,const QString &name={}) {
        auto *label=new QLabel;
        label->setObjectName(name);
        label->setTextFormat(Qt::PlainText);
        label->setText(value);
        label->setSizePolicy(QSizePolicy::Ignored,QSizePolicy::Preferred);
        label->setWordWrap(true);
        label->setTextInteractionFlags(Qt::TextSelectableByMouse);
        return label;
    }
    static QLabel *status(const QString &state) {
        auto *item=line(state=="ok" ? tr("OK") : state=="warning" ? tr("Review") :
                        state=="info" ? tr("Info") : state=="update" ? tr("Update") : tr("Unknown"),"checkState");
        const auto color=state=="ok" ? activeColor() : state=="warning" || state=="update" ? warning : muted;
        item->setStyleSheet("color:"+color.name()+";font-weight:600;");
        return item;
    }
    static QVBoxLayout *content(const QString &title,const QString &detail={}) {
        auto *body=new QWidget;
        auto *layout=new QVBoxLayout(body);
        layout->setSizeConstraint(QLayout::SetMinimumSize);
        layout->setContentsMargins(4,4,10,6);
        layout->setSpacing(8);
        layout->addWidget(line(title,"chartTitle"));
        if (!detail.isEmpty()) layout->addWidget(line(detail,"subtle"));
        return layout;
    }
    void publish(QVBoxLayout *layout) {
        // Give the scroll area the complete layout. Installing the title
        // alone causes a short first frame and can compress every card.
        layout->addStretch();
        auto *body=layout->parentWidget();
        body->ensurePolished();
        layout->activate();
        scroll->setWidget(body);
        scroll->verticalScrollBar()->setValue(0);
    }
    void message(const QString &title,const QString &detail={}) {
        publish(content(title,detail));
    }
    static bool offerValid(const QJsonObject &offer) {
        static const QRegularExpression digest("\\A[0-9a-f]{64}\\z");
        for (const auto *key : {"title","detail","action","asset","version"})
            if (offer.value(key).toString().trimmed().isEmpty()) return false;
        return digest.match(offer.value("sha256").toString()).hasMatch();
    }
    void render(const QJsonObject &result) {
        const auto display=result.value("display").toObject();
        const auto title=display.value("title").toString(tr("Developer checks"));
        const auto origin=display.value("source").toString();
        auto *layout=content(origin.startsWith(label+" · ") ? title : title+" · "+label,origin);
        if (remote && expires>0) {
            receipt=line(result.value("source")=="live" ? tr("Insights · Live read") : tr("Insights · Cached report"),"subtle");
            layout->addWidget(receipt);
        }
        const auto summary=display.value("summary").toString();
        if (!summary.isEmpty()) layout->addWidget(line(summary,"checksSummary"));
        const auto offer=result.value("update").toObject();
        if (!remote && offerValid(offer)) {
            auto *update=new QPushButton(offer.value("action").toString());
            update->setObjectName("checkUpdate");
            update->setToolTip(Qt::convertFromPlainText(offer.value("detail").toString()));
            layout->addWidget(update,0,Qt::AlignLeft);
            connect(update,&QPushButton::clicked,this,[this,offer] { confirm(offer); });
        }
        QMap<QString,QGridLayout *> groups;
        for (const QJsonValue raw : display.value("rows").toArray()) {
            const auto row=raw.toObject();
            const auto group=row.value("section").toString(tr("Other checks"));
            auto *grid=groups.value(group);
            if (!grid) {
                auto *box=new QFrame;
                box->setObjectName("chartBox");
                box->setSizePolicy(QSizePolicy::Expanding,QSizePolicy::Minimum);
                grid=new QGridLayout(box);
                grid->setContentsMargins(12,10,12,10);
                grid->setHorizontalSpacing(10);
                grid->setVerticalSpacing(7);
                grid->setColumnStretch(0,3);
                grid->setColumnStretch(1,7);
                grid->addWidget(line(group,"chartTitle"),0,0,1,2);
                groups.insert(group,grid);
                layout->addWidget(box);
            }
            auto *left=new QVBoxLayout, *right=new QVBoxLayout;
            for (auto *stack : {left,right}) {
                stack->setAlignment(Qt::AlignTop);
                stack->setSpacing(2);
            }
            left->addWidget(line(row.value("title").toString(),"checkName"));
            left->addWidget(status(row.value("state").toString()));
            right->addWidget(line(row.value("value").toString(),"checkValue"));
            const auto note=row.value("note").toString();
            if (!note.isEmpty()) right->addWidget(line(note,"subtle"));
            const int at=grid->rowCount();
            grid->addLayout(left,at,0);
            grid->addLayout(right,at,1);
        }
        for (const QJsonValue note : display.value("notes").toArray())
            if (!note.toString().isEmpty()) layout->addWidget(line(note.toString(),"checkNote"));
        publish(layout);
    }
    void replace(const QString &message) {
        ++revision;
        expiry.stop();
        expires=0;
        observed=0;
        freshUntil=0;
        if (review) review->reject();
        this->message(message);
    }
    void finish(const QJsonObject &result,const QJsonObject &offer) {
        if (result.contains("error")) {
            message(tr("Developer checks · %1").arg(label),result.value("error").toString());
            return;
        }
        if (!offer.isEmpty()) {
            if (remote || !result.value("verified").toBool() || result.value("state")!="verified" ||
                result.value("version")!=offer.value("version") || result.value("asset")!=offer.value("asset") ||
                result.value("title").toString().isEmpty()) {
                message(tr("Could not verify the update result."),tr("Check the downloaded file before trying again."));
                return;
            }
            auto *layout=content(result.value("title").toString(),result.value("detail").toString());
            const auto action=result.value("action").toString();
            if (action=="revealed") layout->addWidget(line(tr("The downloaded file is selected in your file manager.")));
            if (action=="downloaded") layout->addWidget(line(tr("The verified download is ready.")));
            if (!result.value("path").toString().isEmpty()) layout->addWidget(line(result.value("path").toString(),"updatePath"));
            publish(layout);
            return;
        }
        // A report can win deduplication under a different name than
        // the enrollment. Only its exact installation ID can bind that alias.
        const auto source=result.value("host").toString();
        const bool same=identity.isEmpty() ? source==host && result.value("machineID").toString().isEmpty() :
                                            result.value("machineID")==identity;
        if (result.value("display").toObject().isEmpty() || (remote && (!Fleet::valid(source) || !same))) {
            message(tr("Developer checks are unavailable for %1.").arg(label));
            return;
        }
        if (remote && result.value("expiresAt").isDouble()) {
            expires=result.value("expiresAt").toInteger();
            observed=result.value("asOf").toInteger();
            freshUntil=result.value("freshUntil").toInteger();
            if (identity.isEmpty() || result.value("machineID")!=identity || observed<=0 ||
                expires<=QDateTime::currentSecsSinceEpoch()) { revoke(); return; }
            nextCheck=QDateTime::currentSecsSinceEpoch()+15;
            expiry.start();
        }
        render(result);
    }
    void read(bool online,const QJsonObject &offer={}) {
        if (!isVisible() || applying || (remote && !offer.isEmpty())) return;
        QStringList args{"doctor","--json"};
        if (remote) {
            if (host.isEmpty()) { replace(tr("Choose an available machine.")); return; }
            args<<"--machine"<<(identity.isEmpty() ? host : identity);
        }
        if (online) args<<"--refresh";
        if (!offer.isEmpty()) {
            if (!offerValid(offer)) return;
            args=QStringList{"update","--version",offer.value("version").toString(),
                             "--sha256",offer.value("sha256").toString(),"--apply","--json"};
            applying=true;
        }
        replace(applying ? tr("Downloading and verifying %1…").arg(offer.value("asset").toString()) :
            online ? tr("Checking official releases…") : tr("Reading developer checks…"));
        refresh->setEnabled(false);
        closeButton->setEnabled(!applying);
        auto *job=new QFutureWatcher<QJsonObject>(this);
        connect(job,&QFutureWatcher<QJsonObject>::finished,this,[this,job,ticket=revision,offer] {
            const auto result=job->result();
            job->deleteLater();
            if (ticket!=revision || !isVisible()) return;
            applying=false;
            closeButton->setEnabled(true);
            refresh->setEnabled(true);
            finish(result,offer);
        });
        job->setFuture(QtConcurrent::run([run=query,args]{return run(args);}));
    }
    void confirm(const QJsonObject &offer={}) {
        if (review || !isVisible() || !refresh->isEnabled() || (remote && !offer.isEmpty())) return;
        const bool update=!offer.isEmpty();
        QString body;
        if (update) {
            body=tr("%1\n\nVersion · %2\nFile · %3\nSHA-256 · %4")
                .arg(offer.value("detail").toString(),offer.value("version").toString(),
                     offer.value("asset").toString(),offer.value("sha256").toString());
        } else {
            body=tr("Check available releases for %1? This computer contacts GitHub, npm, PyPI and LM Studio "
                    "at official addresses. AgentMeter sends no machine identifiers or installed version list to those sites.").arg(label);
            if (remote) body+=tr("\n\nThis also requests a current inspection from the selected machine with its existing permissions.");
        }
        auto *box=new QMessageBox(QMessageBox::Question,update ? offer.value("title").toString() :
                                  tr("Check official releases"),{},QMessageBox::Yes|QMessageBox::Cancel,this);
        review=box;
        box->setObjectName("developerReview");
        box->setAttribute(Qt::WA_DeleteOnClose);
        box->setTextFormat(Qt::PlainText);
        box->setTextInteractionFlags(Qt::TextSelectableByMouse);
        box->setText(body);
        box->button(QMessageBox::Yes)->setText(update ? offer.value("action").toString() : tr("Check releases"));
        box->setDefaultButton(QMessageBox::Cancel);
        box->setEscapeButton(QMessageBox::Cancel);
        connect(box,&QDialog::finished,this,[this,box,offer,ticket=revision](int answer) {
            if (review!=box) return;
            review.clear();
            if (answer==QMessageBox::Yes && ticket==revision && isVisible()) read(offer.isEmpty(),offer);
        });
        box->open();
    }
    void validate() {
        const auto now=QDateTime::currentSecsSinceEpoch();
        if (expires<=now) { revoke(); return; }
        if (receipt && freshUntil>0 && now>=freshUntil) receipt->setText(tr("Insights · Historical report"));
        if (checking || now<nextCheck || !isVisible()) return;
        nextCheck=now+15;
        checking=true;
        // Require the original tool's cached and scoped reply. Revalidation
        // never repeats a release lookup or requests a remote inspection.
        auto *job=new QFutureWatcher<QJsonObject>(this);
        connect(job,&QFutureWatcher<QJsonObject>::finished,this,[this,job,ticket=revision] {
            checking=false;
            const auto result=job->result();
            job->deleteLater();
            if (revision!=ticket || !isVisible()) return;
            const auto meta=result.value("fleet").toObject();
            if (result.value("tool")=="doctor" && meta.value("permission")=="insights" && meta.value("source")=="cached" &&
                meta.value("host")==host && meta.value("machineID")==identity && meta.value("expiresAt").toInteger()>=expires &&
                result.value("asOf").toInteger()==observed) return;
            revoke();
        });
        job->setFuture(QtConcurrent::run([run=query,alias=host,id=identity]{
            return run({"manage","inspect",alias,"doctor","--expected-id",id,"--source","cached","--json"});
        }));
    }
    void showEvent(QShowEvent *event) override {
        QDialog::showEvent(event);
        read(false);
    }
    void hideEvent(QHideEvent *event) override {
        ++revision;
        expiry.stop();
        if (review) review->reject();
        QDialog::hideEvent(event);
    }
public:
    explicit DeveloperChecksDialog(QWidget *parent,const QJsonObject &machine,Query request={})
        : QDialog(parent),remote(!machine.isEmpty()),host(machine.value("host").toString()),
          identity(machine.value("machineID").toString()),label(remote ? machine.value("label").toString(host) :
                                                            tr("This computer")),query(std::move(request)) {
        if (!query) query=[](const auto &args){return Engine::query(args);};
        setWindowTitle(tr("Developer checks · %1").arg(label));
        setObjectName("developerChecks");
        auto *layout=new QVBoxLayout(this);
        scroll->setFrameShape(QFrame::NoFrame);
        scroll->setWidgetResizable(true);
        layout->addWidget(scroll,1);
        auto *buttons=new QDialogButtonBox;
        refresh->setObjectName("checkReleases");
        buttons->addButton(refresh,QDialogButtonBox::ActionRole);
        buttons->addButton(closeButton,QDialogButtonBox::RejectRole);
        connect(refresh,&QPushButton::clicked,this,[this]{confirm();});
        connect(buttons,&QDialogButtonBox::rejected,this,&DeveloperChecksDialog::reject);
        layout->addWidget(buttons);
        expiry.setInterval(1000);
        connect(&expiry,&QTimer::timeout,this,&DeveloperChecksDialog::validate);
        resize(QSize(typeSize(680),typeSize(605)).boundedTo(screen()->availableGeometry().size()-QSize(30,60)));
    }
    void reject() override { if (!applying) QDialog::reject(); }
    void revoke() {
        if (!remote) return;
        replace(tr("Access to this machine’s developer checks changed. Reopen the report to check access."));
        refresh->setEnabled(false);
    }
};
} // namespace Dashboard
