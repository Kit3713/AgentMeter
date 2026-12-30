#pragma once
#include <QtConcurrent/QtConcurrentRun>
#include <QtWidgets>
#include <functional>
#include <utility>

// A shortcut names a revision of a local record. Never replay an argument
// string from that record or substitute a different host on a failed lookup.
struct FleetSavedRoute {
    QString name, revision, host, target, tool, detail, filterBy, filter;
    bool liveOnly = false, wholeSamples = false;
    QJsonObject explanationFilters;
    QJsonObject timerFilters;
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
            if (!key.startsWith("--") || key.size()<3) continue;
            key.remove(0,2);
            key[0] = key.at(0).toUpper();
            if (i+1>=args.size() || args.at(i+1).toString().startsWith("--")) {
                out << key;
                continue;
            }
            auto value = args.at(++i).toString();
            if (validID(value) || key=="Filter") value = value.left(8)+"…";
            if (value.toLongLong()>0 && (key=="Since" || key=="Until" || key=="At" ||
                key=="Compare-since" || key=="Compare-until"))
                value = QLocale().toString(QDateTime::fromSecsSinceEpoch(value.toLongLong()),QLocale::ShortFormat);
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
        QJsonObject explanation;
        if (tool=="quotas" && args.contains("--explain")) {
            explanation["--explain"]=QString();
            if (args.contains("--latest")) explanation["--latest"]=QString();
            for (qsizetype i=0;i<args.size();++i) if (args.at(i)=="--account") {
                if (i+1>=args.size() || !validID(args.at(i+1).toString())) return {};
                explanation["--account"]=args.at(i+1);
            }
        }
        QJsonObject timers;
        if (tool=="timers") {
            if (args.contains("--details")) timers["--details"]=QString();
            for (qsizetype i=0;i<args.size();++i) {
                const auto key=args.at(i).toString();
                if (key!="--timer" && key!="--offset") continue;
                if (++i>=args.size() || timers.contains("--timer") || timers.contains("--offset")) return {};
                const auto value=args.at(i).toString();
                if (key=="--timer") {
                    if (!validID(value)) return {};
                } else if (value!=QString::number(value.toInt()) || value.toInt()<0 || value.toInt()>255) return {};
                timers[key]=value;
            }
        }
        return {name,revision,machine,identity,tool,describe(args),q.value("filterBy").toString(),q.value("filter").toString(),
            row.value("liveOnly").toBool() || args.contains("--sample") || args.contains("--plan-windows"),
            tool=="storage writers" && args.contains("--whole-samples"),explanation,timers};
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
        use->setText(selected && entries.at(rows->currentRow()).liveOnly ? tr("Select view") : tr("Open cached"));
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
                const auto live = view.liveOnly ? tr(" · Live only") : QString();
                auto *item = new QListWidgetItem(view.name + "  ·  " + view.tool + live + "\n" + view.detail,rows);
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
            auto detail = FleetSavedRoute::describe(value.value("arguments").toArray());
            if (value.value("liveOnly").toBool()) detail += tr("\nLive only. A separate confirmation is required on every read.");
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
                                          "Opening a view checks the local cache when available. Live reads always require confirmation."));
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

// Options come from the local catalog. Each supported field has a fixed
// input type. IDs can be chosen from this report without exposing labels.
class FleetFiltersDialog final : public QDialog {
    Q_DISABLE_COPY_MOVE(FleetFiltersDialog)
    Q_DECLARE_TR_FUNCTIONS(FleetFiltersDialog)
public:
    using Selections = QMap<QString,QString>;
    static QStringList fields(const QJsonObject &entry) {
        static const QStringList choices{"--account","--timer","--session","--helper","--model","--agent","--project",
            "--task","--provider","--hour","--weekday","--state","--scope","--sort","--runtime","--left",
            "--right","--vary","--root","--rule","--severity","--bucket","--pid"};
        static const QStringList flags{"--calendar","--latest","--models","--details","--sample","--plan-windows","--unassigned-project",
            "--unassigned-task","--unassigned-agent","--unassigned-helper","--compare"};
        QStringList list;
        const auto options = entry.value("filters").toObject();
        const auto switches = entry.value("switches").toArray();
        const auto bounds = entry.value("bounds").toObject();
        for (const auto &field : choices) if (options.value(field).isArray()) list << field;
        for (const auto &field : flags) if (switches.contains(field)) list << field;
        if (entry.value("name")=="quotas" && switches.contains("--explain")) list << "--explain";
        if (entry.value("name")=="storage writers" && switches.contains("--whole-samples")) list << "--whole-samples";
        for (const auto &field : {"--at","--offset","--compare-since","--compare-until"})
            if (bounds.value(field).toArray().size()==2) list << field;
        if (entry.value("timeZone").toBool()) list << "--timezone";
        list.sort();
        return list;
    }
    static QString issue(const QJsonObject &entry, const Selections &selected, const QString &group,
                         const QString &metric, const QString &period, const QString &until) {
        if (!until.isEmpty()) {
            const auto start = period.toLongLong(), end = until.toLongLong();
            if (!entry.value("range").toBool() || selected.contains("--at") || start<=0 || end<=start ||
                end>QDateTime::currentSecsSinceEpoch()+1 || end-start>90*86400)
                return tr("Use a past period of up to 90 days, or use At on its own.");
        }
        if (selected.isEmpty()) return {};
        const auto options = entry.value("filters").toObject(), bounds = entry.value("bounds").toObject();
        const auto flags = entry.value("switches").toArray();
        const auto allowed = fields(entry);
        const auto now = QDateTime::currentSecsSinceEpoch();
        for (auto it=selected.cbegin(); it!=selected.cend(); ++it) {
            const auto key = it.key(), value = it.value();
            if (!allowed.contains(key)) return tr("This option is unavailable for the selected report.");
            const auto reason = entry.value("unavailableSwitches").toObject().value(key).toString();
            if (!reason.isEmpty()) return reason;
            if (flags.contains(key)) {
                if (!value.isEmpty()) return tr("Invalid selection.");
                if (key.startsWith("--unassigned-") && selected.contains("--"+key.mid(13)))
                    return tr("Clear the matching ID before selecting unassigned usage.");
            } else if (bounds.contains(key)) {
                bool ok = false;
                const auto number = value.toLongLong(&ok);
                const auto range = bounds.value(key).toArray();
                if (!ok || number<range.first().toInteger() || number>range.last().toInteger())
                    return tr("Choose a value in the permitted range.");
                if (key=="--at" && number>now) return tr("Choose an observation time in the past.");
            } else if (key=="--timezone") {
                if (value!="UTC" && !QTimeZone::isTimeZoneIdAvailable(value.toUtf8())) return tr("Choose a listed time zone.");
            } else {
                const auto allowedValues = options.value(key).toArray();
                if (allowedValues.isEmpty() ? !FleetSavedRoute::validID(value) : !allowedValues.contains(value))
                    return tr("Use the listed choices or a 32-character ID from this machine’s report.");
            }
        }
        if (entry.value("name")=="accounts" && selected.contains("--account") && selected.contains("--provider"))
            return tr("Choose either an account or a provider.");
        if (entry.value("name")=="timers" && selected.contains("--timer") && selected.contains("--offset"))
            return tr("Clear the offset before selecting one timer.");
        if (selected.contains("--left") || selected.contains("--right")) {
            if (selected.contains("--details")) return tr("Clear details before comparing model groups.");
            if (!selected.contains("--left") || !selected.contains("--right") || selected.value("--left")==selected.value("--right"))
                return tr("Choose two different model group IDs from the same report.");
            if ((group!="model" && group!="account-model" && group!="provider-model") ||
                (!metric.isEmpty() && entry.value("metrics").toArray().first()!=metric))
                return tr("For a comparison, group by model, provider-model or account-model and use the default metric.");
        }
        if (selected.contains("--compare") && (selected.contains("--details") || selected.contains("--left")))
            return tr("Clear the pair and details before selecting Compare.");
        if (selected.contains("--compare-since") || selected.contains("--compare-until")) {
            const auto start = selected.value("--compare-since").toLongLong();
            const auto end = selected.value("--compare-until").toLongLong();
            if (!start || end<=start || end-start>90*86400 || end>now+1)
                return tr("Choose two past comparison dates, up to 90 days apart.");
        }
        if (selected.value("--bucket")=="hour") {
            if (until.isEmpty() ? period.endsWith('d') && period.chopped(1).toInt()>31 :
                until.toLongLong()-period.toLongLong()>31*86400)
                return tr("Use a period of 31 days or less for hourly buckets.");
        }
        return {};
    }
private:
    const QJsonObject entry;
    const QString group, metric;
    QString period, until;
    Selections values;
    QPushButton *acceptFilters = new QPushButton(tr("Use filters"));
    QLabel *warning = new QLabel;
    QFormLayout *form = new QFormLayout;
    void updateControls() {
        const auto problem = issue(entry,values,group,metric,period,until);
        warning->setText(problem);
        warning->setVisible(!problem.isEmpty());
        acceptFilters->setEnabled(problem.isEmpty());
    }
    void set(const QString &key, const QString &value) {
        if (value.isEmpty()) values.remove(key);
        else values[key] = value;
        updateControls();
    }
    void rangeControls() {
        auto *custom = new QCheckBox(tr("Custom period"));
        custom->setObjectName("fleetCustomPeriod");
        custom->setChecked(!until.isEmpty());
        auto *start = new QDateTimeEdit;
        auto *end = new QDateTimeEdit;
        const auto now = QDateTime::currentDateTime();
        for (auto *edit : {start,end}) {
            edit->setCalendarPopup(true);
            edit->setMaximumDateTime(now.addSecs(1));
            edit->setDisplayFormat("yyyy-MM-dd HH:mm:ss");
        }
        start->setObjectName("fleetCustomStart");
        end->setObjectName("fleetCustomEnd");
        start->setDateTime(until.isEmpty() ? now.addSecs(-7*86400) : QDateTime::fromSecsSinceEpoch(period.toLongLong()));
        end->setDateTime(until.isEmpty() ? now : QDateTime::fromSecsSinceEpoch(until.toLongLong()));
        form->addRow("",custom);
        form->addRow(tr("Start"),start);
        form->addRow(tr("End"),end);
        const auto relative = until.isEmpty() ? period : entry.value("name")=="tree" ? QStringLiteral("1h") : QStringLiteral("7d");
        const auto change = [this,custom,start,end,relative] {
            const bool use = custom->isChecked();
            start->setEnabled(use);
            end->setEnabled(use);
            period = use ? QString::number(start->dateTime().toSecsSinceEpoch()) : relative;
            until = use ? QString::number(end->dateTime().toSecsSinceEpoch()) : QString();
            updateControls();
        };
        connect(custom,&QCheckBox::toggled,this,change);
        connect(start,&QDateTimeEdit::dateTimeChanged,this,change);
        connect(end,&QDateTimeEdit::dateTimeChanged,this,change);
        change();
    }
    void dateField(const QString &key, const QString &label) {
        auto *check = new QCheckBox(label);
        auto *editor = new QDateTimeEdit;
        editor->setObjectName("fleetFilter"+key);
        editor->setCalendarPopup(true);
        editor->setAccessibleName(label);
        editor->setDisplayFormat("yyyy-MM-dd HH:mm:ss");
        editor->setDateTime(values.contains(key) ? QDateTime::fromSecsSinceEpoch(values.value(key).toLongLong()) :
                            QDateTime::currentDateTime().addDays(key=="--compare-since" ? -7:0));
        const auto bounds = entry.value("bounds").toObject().value(key).toArray();
        editor->setDateTimeRange(QDateTime::fromSecsSinceEpoch(bounds.first().toInteger()),
                                 QDateTime::fromSecsSinceEpoch(bounds.last().toInteger()));
        check->setChecked(values.contains(key));
        editor->setEnabled(check->isChecked());
        const auto change = [this,key,check,editor] {
            editor->setEnabled(check->isChecked());
            set(key,check->isChecked() ? QString::number(editor->dateTime().toSecsSinceEpoch()) : QString());
        };
        connect(check,&QCheckBox::toggled,this,change);
        connect(editor,&QDateTimeEdit::dateTimeChanged,this,change);
        form->addRow(check,editor);
    }
    void field(const QString &key, const QJsonArray &rows) {
        QString label = key.mid(2).replace('-',' ');
        label[0] = label.at(0).toUpper();
        const auto choices = entry.value("filters").toObject().value(key).toArray();
        if (entry.value("switches").toArray().contains(key)) {
            if (key=="--plan-windows") label = tr("Plan windows (costs + insights)");
            if (key=="--explain") label = tr("Explain allowance changes");
            if (key=="--details" && entry.value("name")=="timers") label = tr("Condition timers (timers + insights)");
            if (key=="--whole-samples") label = tr("Use only samples entirely inside the period");
            if (entry.value("liveOnlySwitches").toArray().contains(key)) label += tr(" · Live read only");
            auto *flag = new QCheckBox(label);
            flag->setObjectName("fleetFilter"+key);
            flag->setChecked(values.contains(key));
            connect(flag,&QCheckBox::toggled,this,[this,key](bool on) {
                if (on) values.insert(key,QString()); else values.remove(key);
                updateControls();
            });
            form->addRow("",flag);
            const auto reason = entry.value("unavailableSwitches").toObject().value(key).toString();
            if (!reason.isEmpty()) {
                flag->setEnabled(false);
                auto *note = new QLabel(reason);
                note->setWordWrap(true);
                note->setTextFormat(Qt::PlainText);
                form->addRow(note);
            }
        } else if (key=="--offset") {
            auto *offset = new QSpinBox;
            offset->setObjectName("fleetFilter"+key);
            const auto range = entry.value("bounds").toObject().value(key).toArray();
            offset->setRange(range.first().toInt(),range.last().toInt());
            offset->setValue(values.value(key).toInt());
            offset->setSpecialValueText(tr("Default"));
            connect(offset,&QSpinBox::valueChanged,this,[this,key](int n){ set(key,n ? QString::number(n):QString()); });
            form->addRow(label,offset);
        } else if (entry.value("bounds").toObject().contains(key)) {
            dateField(key,label);
        } else if (!choices.isEmpty() || key=="--timezone") {
            auto *box = new QComboBox;
            box->setObjectName("fleetFilter"+key);
            box->addItem(key=="--timezone" ? tr("Machine time zone") : tr("Default"),"");
            if (key=="--timezone") {
                box->addItem("UTC","UTC");
                for (const auto &zone : QTimeZone::availableTimeZoneIds()) {
                    if (zone!="UTC") box->addItem(QString::fromUtf8(zone),QString::fromUtf8(zone));
                }
            } else for (const auto &option : choices) box->addItem(option.toString(),option.toString());
            box->setCurrentIndex((std::max)(0,box->findData(values.value(key))));
            connect(box,&QComboBox::currentIndexChanged,this,[this,key,box] { set(key,box->currentData().toString()); });
            form->addRow(label,box);
        } else {
            auto *box = new QComboBox;
            box->setObjectName("fleetFilter"+key);
            box->setEditable(true);
            box->setInsertPolicy(QComboBox::NoInsert);
            box->setMaxVisibleItems(10);
            box->lineEdit()->setMaxLength(33);
            box->lineEdit()->setPlaceholderText(tr("32-character ID"));
            box->lineEdit()->setClearButtonEnabled(true);
            for (const auto &row : rows) {
                const auto id = row.toObject().value("filters").toObject().value(key).toString();
                if (FleetSavedRoute::validID(id) && box->findText(id)<0) box->addItem(id);
            }
            box->setCurrentIndex(-1);
            box->setEditText(values.value(key));
            connect(box,&QComboBox::editTextChanged,this,[this,key](const auto &value){ set(key,value); });
            form->addRow(label,box);
        }
    }
public:
    Selections selection() const { return values; }
    QString from() const { return period; }
    QString to() const { return until; }
    FleetFiltersDialog(QWidget *parent,const QString &host,const QJsonObject &item,const QJsonArray &rows,
                       const Selections &current,const QString &by,const QString &measurement,
                       const QString &since,const QString &end,bool dashboardReads=false)
        : QDialog(parent), entry(item),group(by),metric(measurement),period(since),until(end),values(current) {
        setObjectName("fleetFilters");
        setWindowTitle(item.value("title").toString()+" · "+host);
        auto *layout = new QVBoxLayout(this);
        layout->setContentsMargins(18,18,18,18);
        QString intro = tr("Leave fields blank for defaults. Pick IDs from this report or use IDs shown on this machine.");
        intro += dashboardReads ? tr(" Applying filters can request an authorized report from %1.").arg(host)
                                : tr(" Changing filters checks only the local cache.");
        if (entry.value("filters").toObject().contains("--left"))
            intro += tr(" Compare different model group IDs from the same report with the default metric.");
        if (entry.value("range").toBool() || !entry.value("bounds").toObject().isEmpty())
            intro += tr(" Enter dates in this computer’s local time. End times are exclusive.");
        auto *hint = new QLabel(intro);
        hint->setWordWrap(true);
        layout->addWidget(hint);
        auto *area = new QScrollArea;
        auto *page = new QWidget;
        area->setFrameShape(QFrame::NoFrame);
        area->setWidgetResizable(true);
        page->setLayout(form);
        form->setFieldGrowthPolicy(QFormLayout::AllNonFixedFieldsGrow);
        if (entry.value("range").toBool()) rangeControls();
        for (const auto &key : fields(entry)) field(key,rows);
        area->setWidget(page);
        layout->addWidget(area,1);
        warning->setWordWrap(true);
        layout->addWidget(warning);
        auto *buttons = new QHBoxLayout;
        auto *clear = new QPushButton(tr("Clear filters"));
        auto *cancel = new QPushButton(tr("Cancel"));
        clear->setObjectName("fleetFiltersClear");
        acceptFilters->setObjectName("fleetFiltersUse");
        buttons->addWidget(clear);
        buttons->addStretch();
        buttons->addWidget(cancel);
        buttons->addWidget(acceptFilters);
        layout->addLayout(buttons);
        connect(cancel,&QPushButton::clicked,this,&QDialog::reject);
        connect(clear,&QPushButton::clicked,this,[this] {
            values.clear();
            if (!until.isEmpty()) { period = entry.value("name")=="tree" ? "1h" : "7d"; until.clear(); }
            accept();
        });
        connect(acceptFilters,&QPushButton::clicked,this,&QDialog::accept);
        resize(542,qBound(272,170+int(fields(entry).size())*39+(entry.value("range").toBool()?125:0),530));
        updateControls();
    }
};
