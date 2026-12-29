#pragma once

#include "engine.h"
#include "testprofile.h"
#include "storagepanel.h"
#include <QtConcurrent/QtConcurrentRun>
#include <QtWidgets>
#include <functional>
#include <utility>

// One controller-created report at a time. The selected installation and the
// exact query survive a live review. Remote values never become commands.
class FleetToolsPanel final : public QWidget {
    Q_DISABLE_COPY_MOVE(FleetToolsPanel)
    Q_DECLARE_TR_FUNCTIONS(FleetToolsPanel)
public:
    using Query = std::function<QJsonObject(const QStringList &)>;
    using Return = std::function<void(bool)>;
private:
    struct Selection {
        QString name, since = "7d", until, group, metric, month, filterBy, filter;
        static Selection initial(const QString &tool) {
            Selection value;
            value.name = tool;
            if (tool == "tree") value.since = "1h";
            return value;
        }
        QString interval() const {
            if (until.isEmpty()) return since;
            return moment(since.toLongLong()) + " – " + moment(until.toLongLong()-1);
        }
    };
    Query query;
    Return leave;
    QString initialHost, area, page, host, identity, reason;
    bool direct = false, running = false, checking = false;
    quint64 revision = 0;
    qint64 nextCheck = 0;
    QJsonObject report;
    QJsonArray choices;
    Selection selected;
    QList<Selection> previous;
    QComboBox *machines = new QComboBox;
    QComboBox *tools = new QComboBox;
    QComboBox *period = new QComboBox;
    QComboBox *group = new QComboBox;
    QComboBox *metric = new QComboBox;
    QComboBox *month = new QComboBox;
    QPushButton *back = new QPushButton(tr("Back"));
    QPushButton *cache = new QPushButton(tr("Read cache"));
    QPushButton *contact = new QPushButton(tr("Review live read…"));
    QPushButton *refresh = new QPushButton(tr("Refresh list"));
    QLabel *context = new QLabel;
    QLabel *notice = new QLabel;
    QLabel *age = new QLabel;
    QScrollArea *body = new QScrollArea;
    QPointer<QMessageBox> review;
    QTimer clock;

    static QString moment(qint64 stamp) {
        return QLocale().toString(QDateTime::fromSecsSinceEpoch(stamp),QLocale::ShortFormat);
    }
    static QStringList strings(const QJsonValue &raw) {
        QStringList list;
        for (const auto &value : raw.toArray()) if (value.isString()) list << value.toString();
        return list;
    }
    static bool validName(const QString &name) {
        static const QRegularExpression allowed("\\A[A-Za-z0-9][A-Za-z0-9_-]{0,31}\\z");
        return allowed.match(name).hasMatch();
    }
    static bool validID(const QString &id, int length) {
        static const QRegularExpression hex("\\A[0-9a-f]+\\z");
        return id.size() == length && hex.match(id).hasMatch();
    }
    static QString key(const QJsonObject &entry) {
        return (entry.contains("reason") ? "local/" : "") + entry.value("name").toString();
    }
    static QJsonArray entries(const QJsonObject &catalog) {
        QJsonArray out = catalog.value("tools").toArray();
        for (const auto &entry : catalog.value("unsupported").toArray()) out.append(entry);
        return out;
    }
    QJsonObject find(const QString &name) const {
        for (const auto &value : choices) if (key(value.toObject()) == name) return value.toObject();
        return {};
    }
    QJsonObject choice() const { return find(selected.name); }

    QStringList arguments(const Selection &s) const {
        const auto entry = find(s.name);
        auto args = strings(entry.value("arguments"));
        if (args.isEmpty() || args.join(' ') != s.name) return {};
        if (entry.value("range").toBool()) {
            args << "--since" << s.since;
            if (!s.until.isEmpty()) args << "--until" << s.until;
        } else if (!s.until.isEmpty()) return {};
        const auto groups = strings(entry.value("groups"));
        if (!s.group.isEmpty()) {
            if (!groups.contains(s.group)) return {};
            args << "--by" << s.group;
        }
        if (!s.metric.isEmpty()) {
            if (!strings(entry.value("metrics")).contains(s.metric)) return {};
            args << "--metric" << s.metric;
        }
        if (!s.month.isEmpty() && s.name=="finance") args << "--month" << s.month;
        if (s.name=="storage writers") {
            args << "--limit" << "100";
            if (!s.filter.isEmpty()) {
                if (!validID(s.filter,16) || !groups.contains(s.filterBy)) return {};
                args << "--filter-by" << s.filterBy << "--filter" << s.filter;
            }
        }
        return args;
    }

    // The existing storage widgets can ask for an interval or an opaque
    // writer drill. Reconstruct a typed selection and always start in cache.
    void drill(const QStringList &args) {
        if (report.isEmpty() || args.value(0)!="storage") return;
        const bool writers = args.value(1)=="writers";
        QMap<QString,QString> fields;
        const QStringList valid{"--since","--until","--by","--filter-by","--filter","--limit"};
        for (int i = writers ? 2:1; i < args.size(); ++i) {
            const auto flag = args.at(i);
            if (flag == "--json") continue;
            if (!valid.contains(flag) || fields.contains(flag) || ++i >= args.size()) return;
            const auto value = args.at(i);
            if (value.isEmpty() || value.startsWith('-') || value.size()>128 || value.contains(QChar::Null)) return;
            fields[flag] = value;
        }
        bool fromOK = false, endOK = false;
        const auto from = fields.value("--since").toLongLong(&fromOK);
        const auto until = fields.value("--until").toLongLong(&endOK);
        if (!fromOK || !endOK || from < report.value("from").toInteger() || until <= from ||
            until > report.value("until").toInteger() || (!writers && fields.size()!=2) ||
            fields.contains("--filter") != fields.contains("--filter-by") || fields.value("--limit","100")!="100")
            return;
        auto next = Selection::initial(writers ? "storage writers":"storage");
        next.since = QString::number(from);
        next.until = QString::number(until);
        next.group = fields.value("--by");
        next.filterBy = fields.value("--filter-by");
        next.filter = fields.value("--filter");
        const auto nextArgs = arguments(next);
        if (nextArgs.isEmpty() || nextArgs == arguments(selected)) return;
        previous.append(selected);
        if (previous.size() > 12) previous.removeFirst();
        selected = next;
        read();
    }

    void reset() {
        ++revision;
        if (review) review->reject();
        report = {};
        age->hide();
        notice->hide();
        body->hide();
        if (auto *old = body->takeWidget()) { old->hide(); old->deleteLater(); }
        running = checking = false;
    }

    void status(const QString &text) {
        notice->setText(text);
        notice->setVisible(!text.isEmpty());
    }

    void enable() {
        const auto current = choice();
        const bool allowed = !running && !identity.isEmpty() && !arguments(selected).isEmpty();
        cache->setEnabled(allowed);
        contact->setEnabled(allowed && direct && current.value("access")!="blocked");
        refresh->setEnabled(!running);
        back->setVisible(!previous.isEmpty());
        tools->setVisible(!choices.isEmpty());
        cache->setVisible(current.contains("arguments"));
        contact->setVisible(current.contains("arguments"));
        group->setVisible(!current.value("groups").toArray().isEmpty() &&
                          (selected.name!="storage writers" || report.isEmpty()));
        metric->setVisible(!current.value("metrics").toArray().isEmpty());
        month->setVisible(selected.name=="finance" && !current.isEmpty());
        period->setVisible(current.value("range").toBool());
        QStringList lines;
        if (current.contains("arguments")) {
            lines << tr("Requires %1 · %2").arg(current.value("permission").toString(),current.value("access").toString());
            const auto description = current.value("description").toString();
            if (!description.isEmpty()) lines << description;
        } else if (!current.isEmpty()) lines << current.value("reason").toString();
        if (!reason.isEmpty()) lines << reason;
        context->setText(lines.join("   ·   "));
        context->setVisible(!lines.isEmpty());
    }

    using Reply = std::function<void(const QJsonObject &)>;
    void ask(const QStringList &args, const QString &message, Reply done) {
        if (!isVisible()) return;
        const bool validation = message.isEmpty();
        if (!validation) { running = true; status(message); enable(); }
        auto *job = new QFutureWatcher<QJsonObject>(this);
        connect(job,&QFutureWatcher<QJsonObject>::finished,this,[this,job,ticket=revision,validation,done=std::move(done)] {
            const auto value = job->result();
            job->deleteLater();
            if (!isVisible() || ticket != revision) return;
            if (!validation) {
                running = false;
                status({});
                enable();
                if (value.contains("error")) { status(value.value("error").toString()); return; }
            }
            done(value);
        });
        job->setFuture(QtConcurrent::run([run=query,args] { return run(args); }));
    }

    void reload() {
        const auto wanted = host.isEmpty() ? initialHost : host;
        reset();
        direct = false;
        identity.clear();
        choices = {};
        previous.clear();
        reason.clear();
        const QSignalBlocker quiet(machines);
        machines->clear();
        machines->addItem(tr("Choose a machine…"),"");
        ask({"manage","list","--json"},tr("Reading cached inventory…"),[this,wanted](const auto &result) {
            const QSignalBlocker quiet(machines);
            for (const auto &v : result.value("rows").toArray()) {
                const auto row = v.toObject();
                const auto name = row.value("host").toString();
                if (!validName(name)) continue;
                const auto caption = QStringList{name,row.value("platform").toString(),row.value("state").toString()}.join(" · ");
                machines->addItem(caption,name);
                machines->setItemData(machines->count()-1,row.value("machineID").toString(),Qt::UserRole+1);
            }
            const int i = machines->findData(wanted);
            if (i>0) { machines->setCurrentIndex(i); selectMachine(); }
            else {
                host.clear();
                status(machines->count()>1 ? tr("Choose a machine to read cached reports. Only a confirmed live request contacts a machine.")
                                          : tr("No machines in the local inventory. Open Fleet to connect a reporter."));
            }
        });
    }

    void selectMachine() {
        const auto name = machines->currentData().toString();
        const auto id = machines->currentData(Qt::UserRole+1).toString();
        if (!validName(name)) { reload(); return; }
        const bool same = host == name;
        reset();
        host = name;
        machines->setToolTip(machines->currentText());
        direct = false;
        identity.clear();
        choices = {};
        reason.clear();
        previous.clear();
        ask({"manage","tools",name,"--json"},tr("Checking local permissions…"),[this,id,same](const auto &catalog) {
            choices = entries(catalog);
            const QSignalBlocker quiet(tools);
            tools->clear();
            QString first, exact;
            for (const auto &raw : std::as_const(choices)) {
                const auto item = raw.toObject();
                const auto name = key(item);
                const bool active = item.contains("arguments");
                const auto section = item.value("area").toString();
                const auto title = item.value("title").toString(item.value("name").toString());
                tools->addItem((active ? section : tr("Restricted")) + " · " + title, name);
                if (active && section==area) {
                    if (first.isEmpty()) first = name;
                    if (exact.isEmpty() && item.value("page")==page) exact = name;
                }
            }
            if (tools->count()==0) { status(tr("No report catalog is available.")); return; }
            if (!same || tools->findData(selected.name)<0) {
                if (first.isEmpty()) first = tools->findData("storage")>=0 ? QStringLiteral("storage") : tools->itemData(0).toString();
                selected = Selection::initial(exact.isEmpty() ? first:exact);
            }
            if (catalog.value("host")==host && catalog.value("enrolled").toBool() &&
                validID(id,32) && catalog.value("machineID")==id) {
                identity = id;
                direct = catalog.value("controlRoute").toBool();
            }
            if (!direct) reason = catalog.value("reason").toString(tr("Check enrollment and the machine identity in Fleet management."));
            read();
        });
    }

    void controls() {
        const QSignalBlocker a(tools), b(period), c(group), d(metric), e(month);
        tools->setCurrentIndex(tools->findData(selected.name));
        tools->setToolTip(tools->currentText());
        period->clear();
        for (const auto &item : QStringList{"1h","6h","24h","7d","30d","90d"}) period->addItem(item,item);
        if (!selected.until.isEmpty()) { period->addItem(selected.interval(),QString()); period->setCurrentIndex(period->count()-1); }
        else period->setCurrentIndex(period->findData(selected.since));
        period->setToolTip(selected.interval());
        const auto entry = choice();
        group->clear(); metric->clear();
        group->addItems(strings(entry.value("groups")));
        metric->addItems(strings(entry.value("metrics")));
        if (!selected.group.isEmpty()) group->setCurrentText(selected.group);
        if (!selected.metric.isEmpty()) metric->setCurrentText(selected.metric);
        month->setCurrentIndex((std::max)(0,month->findData(selected.month)));
        enable();
    }

    void read(const QStringList &approved = {}) {
        reset();
        controls();
        const auto args = arguments(selected);
        if (identity.isEmpty() || args.isEmpty()) return;
        if (!approved.isEmpty() && (!direct || args != approved)) return;
        const QString source = approved.isEmpty() ? "cached":"live";
        auto request = QStringList{"manage","inspect",host} + args;
        request << "--expected-id" << identity << "--source" << source << "--json";
        const auto prompt = approved.isEmpty() ? tr("Reading local cache…") : tr("Reading %1 over restricted SSH…").arg(host);
        ask(request,prompt,[this,source](const auto &value) {
            const auto info = value.value("fleet").toObject();
            const auto now = QDateTime::currentSecsSinceEpoch();
            const auto stamp = info.value("sampledAt").toInteger();
            if (info.value("host")!=host || info.value("machineID")!=identity ||
                info.value("source")!=source || info.value("expiresAt").toInteger()<=now ||
                stamp<=0 || stamp>now+10 || value.value("tool")!=selected.name) {
                status(tr("Report expired or did not match this machine and tool. Check access and try again."));
                return;
            }
            report = value;
            if (!selected.filter.isEmpty()) {
                report["filter"] = selected.filter;
                report["filterBy"] = selected.filterBy;
            }
            nextCheck = now + 15;
            enable();
            render();
            tick();
        });
    }

    void liveReview() {
        if (!contact->isEnabled() || !isVisible() || review) return;
        const auto ticket = revision;
        const auto args = arguments(selected);
        if (args.isEmpty()) return;
        const auto item = choice();
        QStringList lines{tr("Machine · %1").arg(host),tr("Installation · %1").arg(identity),
                          item.value("description").toString()};
        if (item.value("range").toBool()) lines << tr("Period · %1").arg(selected.interval());
        if (!selected.group.isEmpty()) lines << tr("Group · %1").arg(selected.group);
        if (!selected.month.isEmpty()) lines << tr("Month · %1").arg(selected.month);
        if (!selected.metric.isEmpty()) lines << tr("Metric · %1").arg(selected.metric);
        if (!selected.filter.isEmpty()) lines << tr("Includes the selected private group ID.");
        lines << tr("This contacts the selected machine over restricted SSH and caches its reply here. "
                    "The target must grant %1 access. This request cannot change settings or start a scan.")
                 .arg(item.value("permission").toString());
        auto *box = new QMessageBox(QMessageBox::Question,tr("Read %1 from %2?").arg(item.value("title").toString(),host),
                                    {},QMessageBox::Cancel|QMessageBox::Yes,this);
        review = box;
        box->setAttribute(Qt::WA_DeleteOnClose);
        box->setTextFormat(Qt::PlainText);
        box->setText(lines.join('\n'));
        box->button(QMessageBox::Yes)->setText(tr("Read from %1").arg(host));
        box->setDefaultButton(QMessageBox::Cancel);
        box->setEscapeButton(QMessageBox::Cancel);
        const auto end = QDateTime::currentSecsSinceEpoch()+120;
        connect(box,&QDialog::finished,this,[this,box,ticket,args,end](int code) {
            if (box!=review) return;
            review.clear();
            if (code==QMessageBox::Yes && ticket==revision && isVisible() && contact->isEnabled()
                && QDateTime::currentSecsSinceEpoch()<end) read(args);
        });
        QTimer::singleShot(120000,box,&QDialog::reject);
        box->open();
    }

    void tick() {
        if (report.isEmpty()) return;
        const auto meta = report.value("fleet").toObject();
        const auto expires = meta.value("expiresAt").toInteger();
        const auto now = QDateTime::currentSecsSinceEpoch();
        const auto sampled = meta.value("sampledAt").toInteger();
        if (now>=expires || now+10<sampled) {
            reset();
            enable();
            status(tr("Report access expired. Check the grant before reading again."));
            return;
        }
        const auto seconds = qMax<qint64>(0,now-sampled);
        const auto stale = meta.value("stale").toBool() || seconds>150;
        const auto text = seconds<60 ? tr("%1 s ago").arg(seconds) : tr("%1 min ago").arg(seconds/60);
        QStringList parts{meta.value("source")=="live" ? tr("Live read"):tr("Cache"),host,
                          stale ? tr("Stale · %1").arg(text) : text};
        if (report.value("display").toObject().value("partial").toBool()) parts << tr("Partial coverage");
        parts << tr("Access until %1").arg(moment(expires));
        age->setText(parts.join("   ·   "));
        age->setToolTip(tr("Captured %1 · %2 · AgentMeter %3").arg(moment(sampled),
                            meta.value("platform").toString(),meta.value("version").toString()));
        age->show();
        if (now<nextCheck || checking) return;
        nextCheck = now + 15;
        checking = true;
        // Read only the current controller policy. Never renew a grant or
        // contact the reporter in a timer or an event handler for showing a page.
        ask({"manage","tools",host,"--json"},{},[this,expires](const auto &latest) {
            checking = false;
            QJsonObject access;
            for (const auto &raw : latest.value("tools").toArray()) {
                const auto entry = raw.toObject();
                if (entry.value("name")==selected.name) { access = entry; break; }
            }
            if (latest.value("host")!=host || !latest.value("enrolled").toBool() ||
                latest.value("machineID")!=identity || access.value("access")!="authorized" ||
                access.value("expiresAt").toInteger()<expires) {
                reset();
                direct = false;
                enable();
                status(tr("Report access changed. Refresh the machine list to check permissions."));
                return;
            }
            direct = latest.value("controlRoute").toBool();
            reason = direct ? QString() : latest.value("reason").toString(tr("Cached reads only."));
            choices = entries(latest);
            enable();
        });
    }

    static QLabel *label(const QString &value) {
        auto *line = new QLabel;
        line->setTextFormat(Qt::PlainText);
        line->setWordWrap(true);
        line->setSizePolicy(QSizePolicy::Ignored,QSizePolicy::Preferred);
        line->setTextInteractionFlags(Qt::TextSelectableByMouse|Qt::TextSelectableByKeyboard);
        line->setText(value);
        return line;
    }

    QWidget *table() {
        const auto display = report.value("display").toObject();
        auto *page = new QWidget;
        page->setObjectName("fleetToolTable");
        auto *layout = new QVBoxLayout(page);
        layout->setSpacing(10);
        auto *title = label(display.value("title").toString(tr("Report")));
        title->setObjectName("heading");
        layout->addWidget(title);
        const auto subtitle = display.value("subtitle").toString();
        if (!subtitle.isEmpty()) layout->addWidget(label(subtitle));
        for (const auto &n : display.value("notes").toArray()) {
            auto *note = label(n.toString());
            note->setObjectName("subtle");
            layout->addWidget(note);
        }
        const auto rows = display.value("rows").toArray();
        if (rows.isEmpty()) layout->addWidget(label(tr("No measurements in this report.")));
        else {
            auto *grid = new QGridLayout;
            grid->setHorizontalSpacing(18);
            grid->setVerticalSpacing(12);
            grid->setColumnStretch(0,3);
            grid->setColumnStretch(1,2);
            grid->setColumnStretch(2,5);
            const QStringList titles{tr("Measurement"),tr("Value"),tr("Evidence")};
            for (int i=0; i<titles.size(); ++i) {
                auto *caption = label(titles.at(i));
                caption->setObjectName("subtle");
                grid->addWidget(caption,0,i);
            }
            int line = 1;
            for (const auto &raw : rows) {
                const auto row = raw.toObject();
                auto *name = label(row.value("title").toString(tr("—")));
                auto *number = label(row.value("value").toString(tr("—")));
                auto *detail = label(row.value("note").toString());
                number->setStyleSheet("font-weight:600;color:"+Dashboard::activeColor().name());
                detail->setObjectName("subtle");
                number->setAccessibleName(name->text()+" · "+number->text());
                grid->addWidget(name,line,0);
                grid->addWidget(number,line,1);
                grid->addWidget(detail,line,2);
                ++line;
            }
            layout->addLayout(grid);
        }
        layout->addStretch();
        return page;
    }

    void render() {
        const auto ticket = revision;
        const auto follow = [this,ticket](const QStringList &next) {
            if (ticket==revision && isVisible()) drill(next);
        };
        const auto type = choice().value("displayType").toString();
        QWidget *screen;
        if (type=="storage") screen = new StoragePanel(this,report,follow);
        else if (type=="writers") screen = new StorageWriterDialog(this,report,follow);
        else screen = table();
        body->setWidget(screen);
        body->show();
        screen->show();
    }
protected:
    void showEvent(QShowEvent *event) override {
        QWidget::showEvent(event);
        clock.start(1000);
        reload();
    }
    void hideEvent(QHideEvent *event) override {
        clock.stop();
        reset();
        identity.clear();
        direct = false;
        QWidget::hideEvent(event);
    }
public:
    FleetToolsPanel(QWidget *parent, QString machine, QString initialArea, QString initialPage,
                    Return close, Query request = {})
        : QWidget(parent), query(std::move(request)), leave(std::move(close)),
          initialHost(std::move(machine)), area(std::move(initialArea)), page(std::move(initialPage)) {
        if (!query) query = [](const auto &args) {
            if (TestProfile::active() && args.value(1)=="inspect" && args.contains("live"))
                return QJsonObject{{"error","Live reads are disabled in a test profile."}};
            return Engine::query(args);
        };
        setObjectName("fleetToolsPanel");
        auto *root = new QVBoxLayout(this);
        root->setContentsMargins(16,14,16,14);
        root->setSpacing(9);
        const auto combo = [](QComboBox *widget,const char *name,const QString &label) {
            widget->setObjectName(name);
            widget->setAccessibleName(label);
            widget->setSizeAdjustPolicy(QComboBox::AdjustToMinimumContentsLengthWithIcon);
            widget->setSizePolicy(QSizePolicy::Ignored,QSizePolicy::Fixed);
            widget->setMinimumContentsLength(3);
            widget->setMinimumWidth(68);
        };
        combo(machines,"fleetToolMachine",tr("Managed machine"));
        combo(tools,"fleetToolSelector",tr("Report"));
        combo(period,"fleetToolPeriod",tr("Report period"));
        combo(group,"fleetToolGroup",tr("Group by"));
        combo(metric,"fleetToolMetric",tr("Metric"));
        combo(month,"fleetToolMonth",tr("Report month"));
        tools->setMinimumWidth(130);
        period->setMaximumWidth(185);
        group->setMaximumWidth(165);
        metric->setMaximumWidth(205);
        month->setMaximumWidth(200);
        month->addItem(tr("Current month"),"");
        for (int i=0; i<24; ++i) {
            const auto date = QDate::currentDate().addMonths(-i);
            month->addItem(QLocale().toString(date,"MMMM yyyy"),date.toString("yyyy-MM"));
        }
        auto *header = new QHBoxLayout;
        auto *here = new QPushButton(tr("This computer"));
        here->setObjectName("fleetToolLocal");
        here->setIcon(style()->standardIcon(QStyle::SP_ArrowBack));
        auto *heading = new QLabel(tr("Fleet tools"));
        heading->setObjectName("heading");
        auto *access = new QPushButton(tr("Fleet access"));
        access->setObjectName("fleetToolAccess");
        access->setToolTip(tr("Return to Fleet management on this computer."));
        refresh->setObjectName("fleetToolReload");
        refresh->setToolTip(tr("Refresh cached inventory without contacting any machine."));
        header->addWidget(here);
        header->addWidget(heading);
        header->addWidget(machines,1);
        header->addWidget(refresh);
        header->addWidget(access);
        root->addLayout(header);
        auto *selection = new QHBoxLayout;
        back->setObjectName("fleetToolBack");
        back->setToolTip(tr("Previous selection"));
        cache->setObjectName("fleetToolCached");
        contact->setObjectName("fleetToolLive");
        selection->addWidget(back);
        selection->addWidget(tools,4);
        selection->addWidget(period,2);
        selection->addWidget(cache);
        selection->addWidget(contact);
        root->addLayout(selection);
        auto *options = new QHBoxLayout;
        options->addWidget(group,1);
        options->addWidget(metric,1);
        options->addWidget(month,1);
        options->addStretch(1);
        root->addLayout(options);
        context->setObjectName("subtle");
        notice->setObjectName("fleetToolMessage");
        age->setObjectName("fleetToolAge");
        age->setStyleSheet("font-weight:600;color:"+Dashboard::activeColor().name());
        for (auto *text : {context,notice,age}) {
            text->setTextFormat(Qt::PlainText);
            text->setWordWrap(true);
            text->setSizePolicy(QSizePolicy::Ignored,QSizePolicy::Preferred);
            text->setTextInteractionFlags(Qt::TextSelectableByMouse|Qt::TextSelectableByKeyboard);
            root->addWidget(text);
        }
        body->setObjectName("fleetToolBody");
        body->setWidgetResizable(true);
        body->setFrameShape(QFrame::NoFrame);
        root->addWidget(body,1);
        root->setAlignment(Qt::AlignTop);
        connect(&clock,&QTimer::timeout,this,&FleetToolsPanel::tick);
        connect(machines,&QComboBox::currentIndexChanged,this,[this](int index) {
            if (index>0) selectMachine();
            else if (index==0) { host.clear(); initialHost.clear(); reload(); }
        });
        connect(tools,&QComboBox::currentIndexChanged,this,[this](int index) {
            if (index<0) return;
            previous.clear();
            selected = Selection::initial(tools->currentData().toString());
            read();
        });
        connect(period,&QComboBox::currentIndexChanged,this,[this](int index) {
            if (index<0 || period->currentData().toString().isEmpty()) return;
            previous.clear();
            selected.since = period->currentData().toString();
            selected.until.clear();
            selected.filter.clear();
            selected.filterBy.clear();
            read();
        });
        connect(group,&QComboBox::currentTextChanged,this,[this](const auto &value) { selected.group = value; read(); });
        connect(metric,&QComboBox::currentTextChanged,this,[this](const auto &value) { selected.metric = value; read(); });
        connect(month,&QComboBox::currentIndexChanged,this,[this] { selected.month = month->currentData().toString(); read(); });
        connect(back,&QPushButton::clicked,this,[this] {
            if (previous.isEmpty()) return;
            selected = previous.takeLast();
            read();
        });
        connect(refresh,&QPushButton::clicked,this,&FleetToolsPanel::reload);
        connect(cache,&QPushButton::clicked,this,[this]{ read(); });
        connect(contact,&QPushButton::clicked,this,&FleetToolsPanel::liveReview);
        connect(here,&QPushButton::clicked,this,[this]{ leave(false); });
        connect(access,&QPushButton::clicked,this,[this]{ leave(true); });
        auto *escape = new QShortcut(QKeySequence(Qt::Key_Escape),this);
        connect(escape,&QShortcut::activated,this,[this]{ if (!review) leave(false); });
        reset();
        enable();
    }
};
