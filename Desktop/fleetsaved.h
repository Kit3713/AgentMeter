#pragma once
#include <QtConcurrent/QtConcurrentRun>
#include <QtWidgets>
#include <functional>
#include <utility>

// A shortcut names a revision of a local record. Never replay an argument
// string from that record or substitute a different host on a failed lookup.
struct FleetSavedRoute {
    QString name, revision, host, target, tool, detail, filterBy, filter;
    static bool validName(const QString &value) {
        static const QRegularExpression pattern("\\A[a-z][a-z0-9_-]{0,47}\\z");
        return pattern.match(value).hasMatch();
    }
    static bool validID(const QString &value) {
        static const QRegularExpression pattern("\\A[0-9a-f]{32}\\z");
        return pattern.match(value).hasMatch();
    }
    static QString describe(const QJsonArray &args) {
        QStringList out;
        for (qsizetype i=0; i<args.size(); ++i) {
            auto key = args.at(i).toString();
            if (!key.startsWith("--") || key.size()<3 || i+1>=args.size()) continue;
            key.remove(0,2);
            key[0] = key.at(0).toUpper();
            auto value = args.at(++i).toString();
            if (validID(value) || key=="Filter") value = value.left(8)+"…";
            out << key + " " + value;
        }
        return out.join(" · ");
    }
    static FleetSavedRoute from(const QJsonObject &row,const QString &machine,const QString &identity) {
        const auto name = row.value("name").toString(), revision = row.value("revision").toString();
        const auto tool = row.value("tool").toString();
        const auto args = row.value("arguments").toArray();
        QStringList words;
        for (const auto &v : args) {
            if (v.toString().startsWith("--")) break;
            words << v.toString();
        }
        if (!validName(name) || !validID(revision) || !validID(identity) || machine.isEmpty() ||
            row.value("state")!="ready" || row.value("host")!=machine || row.value("machineID")!=identity ||
            tool.isEmpty() || words.join(' ')!=tool) return {};
        const auto q = row.value("query").toObject();
        return {name,revision,machine,identity,tool,describe(args),q.value("filterBy").toString(),q.value("filter").toString()};
    }
    bool active() const { return !name.isEmpty(); }
    bool matches(const QJsonObject &result) const {
        if (!active()) return !result.contains("view");
        return result.value("view")==name && result.value("revision")==revision;
    }
};

class FleetSavedDialog final : public QDialog {
    Q_DISABLE_COPY_MOVE(FleetSavedDialog)
    Q_DECLARE_TR_FUNCTIONS(FleetSavedDialog)
    using Query = std::function<QJsonObject(const QStringList &)>;
    using Reply = std::function<void(const QJsonObject &)>;
    const Query query;
    const QString host, target, tool;
    const QStringList arguments;
    QLineEdit *name = new QLineEdit;
    QListWidget *rows = new QListWidget;
    QPushButton *add = new QPushButton(tr("Review save…"));
    QPushButton *remove = new QPushButton(tr("Remove…"));
    QPushButton *use = new QPushButton(tr("Open cached"));
    QPushButton *apply = new QPushButton;
    QLabel *status = new QLabel;
    QLabel *preview = new QLabel;
    QWidget *editor = new QWidget;
    QWidget *confirmation = new QWidget;
    QList<FleetSavedRoute> entries;
    FleetSavedRoute opened;
    QStringList pending;

    void enable() {
        add->setEnabled(!arguments.isEmpty() && FleetSavedRoute::validName(name->text()));
        const auto selected = rows->currentRow()>=0 && rows->currentRow()<entries.size();
        use->setEnabled(selected);
        remove->setEnabled(selected);
    }
    void ask(QStringList args, Reply done) {
        if (!isEnabled() || !FleetSavedRoute::validID(target) || host.isEmpty()) return;
        setEnabled(false);
        status->setText(tr("Checking local views…"));
        auto *watch = new QFutureWatcher<QJsonObject>(this);
        connect(watch,&QFutureWatcher<QJsonObject>::finished,this,[this,watch,done=std::move(done)] {
            const auto result = watch->result();
            watch->deleteLater();
            if (!isVisible()) return;
            setEnabled(true);
            status->clear();
            if (result.contains("error")) { status->setText(result.value("error").toString()); return; }
            done(result);
        });
        args << "--json";
        watch->setFuture(QtConcurrent::run([run=query,args]{ return run(args); }));
    }
    void edit() {
        pending.clear();
        confirmation->hide();
        editor->show();
        enable();
    }
    void load() {
        rows->clear();
        entries.clear();
        edit();
        ask({"manage","views","--host",host,"--expected-id",target},[this](const auto &value) {
            for (const auto &raw : value.value("rows").toArray()) {
                const auto view = FleetSavedRoute::from(raw.toObject(),host,target);
                if (!view.active()) continue;
                entries << view;
                auto *item = new QListWidgetItem(view.name + "  ·  " + view.tool + "\n" + view.detail,rows);
                item->setToolTip(view.detail);
            }
            if (entries.isEmpty()) status->setText(tr("No saved views for this installation."));
            else rows->setCurrentRow(0);
            enable();
        });
    }
    void review(const QStringList &request, const QString &label, const QString &detail) {
        pending = request + QStringList{"--apply"};
        apply->setText(label);
        preview->setText(tr("%1 “%2”?\n\nMachine · %3\nInstallation · %4\n\n%5")
                         .arg(label,request.value(2),host,target,detail));
        editor->hide();
        confirmation->show();
    }
    void reviewSave() {
        const auto id = name->text();
        if (!FleetSavedRoute::validName(id) || arguments.isEmpty()) return;
        const auto command = QStringList{"manage","save-view",id,host} + arguments + QStringList{"--expected-id",target};
        ask(command,[this,id,command](const auto &value) {
            const auto pin = value.value("enrollmentRevision").toString();
            if (value.value("applied")!=false || value.value("name")!=id || value.value("host")!=host ||
                value.value("machineID")!=target || value.value("tool")!=tool || !FleetSavedRoute::validID(pin)) {
                status->setText(tr("The machine or selection changed. Reopen saved views."));
                return;
            }
            const auto detail = FleetSavedRoute::describe(value.value("arguments").toArray());
            review(command+QStringList{"--enrollment-revision",pin},tr("Save view"),tool+"\n"+detail);
        });
    }
    void reviewRemoval() {
        const auto item = entries.value(rows->currentRow());
        if (!item.active()) return;
        const QStringList command{"manage","remove-view",item.name,"--expected-id",target,"--revision",item.revision};
        ask(command,[this,item,command](const auto &value) {
            if (value.value("applied")!=false || value.value("name")!=item.name || value.value("revision")!=item.revision) {
                status->setText(tr("This saved view changed. Reopen saved views."));
                return;
            }
            review(command,tr("Remove view"),
                   tr("Removes this shortcut from this computer. Its report history and Fleet permissions stay unchanged."));
        });
    }
public:
    FleetSavedRoute selection() const { return opened; }
    FleetSavedDialog(QWidget *parent, Query engine, QString machine, QString identity, QString report, QStringList args)
        : QDialog(parent), query(std::move(engine)), host(std::move(machine)), target(std::move(identity)),
          tool(std::move(report)), arguments(std::move(args)) {
        setObjectName("fleetSavedViews");
        setWindowTitle(tr("Saved views · %1").arg(host));
        resize(530,390);
        auto *root = new QVBoxLayout(this);
        root->setContentsMargins(18,18,18,18);
        auto *explanation = new QLabel(tr("Views remember the report and filters on this computer. "
                                          "Opening a view checks the local cache only."));
        for (auto *line : {explanation,status,preview}) {
            line->setWordWrap(true);
            line->setTextFormat(Qt::PlainText);
            line->setTextInteractionFlags(Qt::TextSelectableByMouse);
        }
        root->addWidget(explanation);
        root->addWidget(status);
        root->addWidget(editor,1);
        auto *form = new QVBoxLayout(editor);
        form->setContentsMargins(0,0,0,0);
        name->setObjectName("fleetSavedName");
        name->setAccessibleName(tr("Saved view name"));
        name->setMaxLength(48);
        name->setPlaceholderText(tr("Name for this report"));
        auto *save = new QHBoxLayout;
        add->setObjectName("fleetSavedAdd");
        save->addWidget(name,1);
        save->addWidget(add);
        form->addLayout(save);
        auto *hint = new QLabel(tr("Start with a lowercase letter. Use up to 48 lowercase letters, digits, hyphens or underscores."));
        hint->setWordWrap(true);
        hint->setObjectName("subtle");
        form->addWidget(hint);
        name->setVisible(!arguments.isEmpty());
        add->setVisible(!arguments.isEmpty());
        hint->setVisible(!arguments.isEmpty());
        rows->setObjectName("fleetSavedRows");
        rows->setAccessibleName(tr("Saved views for this installation"));
        rows->setHorizontalScrollBarPolicy(Qt::ScrollBarAlwaysOff);
        rows->setTextElideMode(Qt::ElideRight);
        form->addWidget(rows,1);
        auto *buttons = new QHBoxLayout;
        auto *close = new QPushButton(tr("Done"));
        use->setObjectName("fleetSavedOpen");
        remove->setObjectName("fleetSavedRemove");
        buttons->addWidget(use);
        buttons->addWidget(remove);
        buttons->addStretch();
        buttons->addWidget(close);
        form->addLayout(buttons);
        root->addWidget(confirmation,1);
        auto *approval = new QVBoxLayout(confirmation);
        approval->setContentsMargins(0,0,0,0);
        approval->addWidget(preview);
        auto *confirm = new QHBoxLayout;
        auto *cancel = new QPushButton(tr("Cancel"));
        apply->setObjectName("fleetSavedApply");
        cancel->setObjectName("fleetSavedCancel");
        confirm->addStretch();
        confirm->addWidget(cancel);
        confirm->addWidget(apply);
        approval->addLayout(confirm);
        for (auto *button : {close,use,remove,add,cancel,apply}) button->setAutoDefault(false);
        connect(close,&QPushButton::clicked,this,&QDialog::reject);
        connect(name,&QLineEdit::textChanged,this,[this] { enable(); });
        connect(rows,&QListWidget::currentRowChanged,this,[this] { enable(); });
        connect(add,&QPushButton::clicked,this,&FleetSavedDialog::reviewSave);
        connect(remove,&QPushButton::clicked,this,&FleetSavedDialog::reviewRemoval);
        connect(use,&QPushButton::clicked,this,[this] {
            opened = entries.value(rows->currentRow());
            if (opened.active()) accept();
        });
        connect(cancel,&QPushButton::clicked,this,&FleetSavedDialog::edit);
        connect(apply,&QPushButton::clicked,this,[this] {
            if (pending.isEmpty()) return;
            const auto id = pending.value(2);
            const auto request = pending;
            edit();
            ask(request,[this,id](const auto &result) {
                if (result.value("name")!=id || !result.value("applied").toBool()) {
                    status->setText(tr("Could not verify the change. Check the local views list before retrying."));
                    return;
                }
                name->clear();
                load();
            });
        });
        load();
    }
};
