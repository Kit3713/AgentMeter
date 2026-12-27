#pragma once

#include "engine.h"
#include "testprofile.h"
#include <QtConcurrent/QtConcurrentRun>
#include <QtWidgets>
#include <functional>

class FleetMinuteChart final : public QWidget {
    Q_DISABLE_COPY_MOVE(FleetMinuteChart)
    QJsonArray values;
    qint64 from = 0;

    void paintEvent(QPaintEvent *) override {
        if (values.isEmpty()) return;
        QPainter painter(this);
        const double unit=double(width())/values.size();
        painter.setPen(Qt::NoPen);
        for (int i=0;i<values.size();++i) {
            const auto sample=values.at(i);
            const double ratio=qBound(0.0,sample.toDouble()/100,1.0);
            const double h=sample.isDouble() ? qMax(3.,height()*ratio) : 1.;
            const QRectF bar(i*unit,height()-h,qMax(1.,unit-2.),h);
            painter.fillRect(bar,sample.isDouble() ? QColor("#4bc9b4") : QColor("#727b89"));
        }
    }
    bool event(QEvent *event) override {
        if (event->type()==QEvent::ToolTip && width()>0 && !values.isEmpty()) {
            const auto *hover=static_cast<QHelpEvent *>(event);
            const int i=qBound(0,int(hover->x()*values.size()/width()),int(values.size())-1);
            const auto stamp=QDateTime::fromSecsSinceEpoch(from+i*60).toString("hh:mm");
            const auto value=values.at(i);
            const auto label=value.isDouble() ? QString::number(value.toDouble(),'f',1)+"%" : QString("No reading");
            QToolTip::showText(hover->globalPos(),stamp+"  ·  "+label,this);
            return true;
        }
        return QWidget::event(event);
    }
public:
    FleetMinuteChart() { setFixedHeight(58); }
    void showSeries(const QJsonObject &series) {
        from=series.value("from").toInteger();
        values=series.value("values").toArray();
        setVisible(values.size()==60);
        setAccessibleName(series.value("label").toString());
        setAccessibleDescription(series.value("tooltip").toString());
        update();
    }
};

// All commands are explicit. Showing the panel performs a cached query only.
class FleetControlPanel final : public QWidget {
    Q_DISABLE_COPY_MOVE(FleetControlPanel)
    QLabel *summary = new QLabel;
    QLabel *note = new QLabel;
    QLabel *detail = new QLabel;
    QLabel *coverage = new QLabel;
    FleetMinuteChart *minutes = new FleetMinuteChart;
    QLabel *message = new QLabel;
    QTableWidget *table = new QTableWidget;
    QTabBar *tabs = new QTabBar;
    QComboBox *actions = new QComboBox;
    QPushButton *refresh = new QPushButton("Refresh");
    QPushButton *review = new QPushButton("Review…");
    QJsonArray sections;
    QJsonArray forms;
    bool busy = false;

    using Reply = std::function<void(const QJsonObject &)>;

    void ask(QStringList arguments, Reply reply) {
        if (busy || (TestProfile::interactive() && arguments != QStringList{"panel"})) return;
        arguments.prepend("manage");
        busy = true;
        refresh->setEnabled(false);
        review->setEnabled(false);
        note->setText("Checking…");
        auto *job = new QFutureWatcher<QJsonObject>(this);
        const auto finish = [this,job,reply=std::move(reply)] {
            const auto result = job->result();
            job->deleteLater();
            busy = false;
            refresh->setEnabled(true);
            note->setText("Cached inventory   ·   Only an explicit request contacts a selected machine");
            updateSelection();
            if (!isVisible()) return;
            if (result.contains("error")) {
                message->setText(result.value("error").toString());
                message->show();
                return;
            }
            reply(result);
        };
        connect(job,&QFutureWatcher<QJsonObject>::finished,this,finish);
        const auto run = [arguments] { return Engine::query(arguments,{{"display",true}}); };
        job->setFuture(QtConcurrent::run(run));
    }
    void reload() {
        ask({"panel"}, [this](const QJsonObject &model) {
            sections = model.value("sections").toArray();
            summary->setText(model.value("summary").toString());
            note->setText(model.value("note").toString());
            if (TestProfile::interactive()) note->setText("Test profile  ·  Fleet management is disabled.");
            const QSignalBlocker quiet(tabs);
            const int selected = tabs->currentIndex();
            while (tabs->count()) tabs->removeTab(0);
            for (const auto &section : std::as_const(sections))
                tabs->addTab(section.toObject().value("title").toString());
            if (!sections.isEmpty()) tabs->setCurrentIndex(qBound(0,selected,tabs->count()-1));
            showSection();
        });
    }
    void showSection() {
        const int section = tabs->currentIndex();
        if (section < 0 || section >= sections.size()) return;
        const auto spec = sections.at(section).toObject();
        const auto headers = spec.value("headers").toArray().toVariantList();
        QStringList titles;
        for (const auto &entry : headers) titles << entry.toString();
        const auto rows = spec.value("rows").toArray();
        const auto *old = table->item(table->currentRow(),0);
        const auto id = old ? old->data(Qt::UserRole).toString() : QString();
        const QSignalBlocker block(table);
        table->clear();
        table->setColumnCount(int(titles.size()));
        table->setHorizontalHeaderLabels(titles);
        table->setRowCount(int(rows.size()));
        int chosen = 0;
        for (int i = 0; i < rows.size(); ++i) {
            const auto row = rows.at(i).toObject();
            const auto cells = row.value("cells").toArray();
            if (row.value("id").toString() == id) chosen = i;
            for (int j = 0; j < titles.size(); ++j) {
                const auto value = cells.at(j).toString();
                auto *item = new QTableWidgetItem(value);
                item->setToolTip(value.toHtmlEscaped());
                if (j == 0) item->setData(Qt::UserRole,row.value("id").toString());
                if (j == 1) {
                    if (value=="Fresh" || value=="Verified") item->setForeground(QColor("#60e4c7"));
                    if (value=="Stale" || value=="Missing" || value=="Revoked" || value=="Uncertain")
                        item->setForeground(QColor("#ffac76"));
                }
                table->setItem(i,j,item);
            }
        }
        if (!rows.isEmpty()) table->setCurrentCell(chosen,0);
        updateSelection();
    }
    void updateSelection() {
        const int section = tabs->currentIndex();
        if (section < 0 || section >= sections.size()) return;
        const auto rows = sections.at(section).toObject().value("rows").toArray();
        const int index = table->currentRow();
        const auto row = index >= 0 && index < rows.size() ? rows.at(index).toObject() : QJsonObject{};
        const auto fallback = sections.at(section).toObject().value("empty").toString("No entries here yet.");
        detail->setText(row.value("detail").toString(fallback));
        const auto timeline = row.value("timeline").toObject();
        coverage->setVisible(!timeline.isEmpty());
        coverage->setText(timeline.value("label").toString());
        coverage->setToolTip(timeline.value("tooltip").toString());
        minutes->showSeries(timeline);
        forms = TestProfile::interactive() ? QJsonArray{} : row.value("actions").toArray();
        actions->clear();
        for (const auto &form : std::as_const(forms))
            actions->addItem(form.toObject().value("title").toString());
        actions->setVisible(!forms.isEmpty());
        review->setEnabled(!busy && !forms.isEmpty());
        review->setVisible(!forms.isEmpty());
    }
    static bool acceptReview(QWidget *parent, const QString &title, const QString &description) {
        QMessageBox box(QMessageBox::Question,title,QString(),QMessageBox::Yes|QMessageBox::No,parent);
        box.setTextFormat(Qt::PlainText);
        box.setText(description);
        box.setDefaultButton(QMessageBox::No);
        box.button(QMessageBox::Yes)->setText("Apply");
        return box.exec()==QMessageBox::Yes;
    }
    bool collect(const QJsonObject &form, QStringList &args) {
        const auto fields=form.value("fields").toArray();
        QDialog dialog(this);
        dialog.setWindowTitle(form.value("title").toString());
        QFormLayout body(&dialog);
        QLabel explanation(form.value("effect").toString());
        explanation.setTextFormat(Qt::PlainText);
        explanation.setTextInteractionFlags(Qt::TextSelectableByMouse);
        explanation.setWordWrap(true);
        explanation.setMinimumWidth(350);
        body.addRow(&explanation);
        QList<std::function<QString()>> readers;
        for (const auto &entry : fields) {
            const auto field=entry.toObject();
            const auto name=field.value("label").toString();
            const auto choices=field.value("choices").toArray();
            const auto value=field.value("value").toString();
            if (choices.isEmpty()) {
                auto *input=new QLineEdit(value,&dialog);
                input->setMaxLength(256);
                input->setAccessibleName(name);
                readers.append([input] { return input->text().trimmed(); });
                body.addRow(name,input);
            } else {
                auto *input=new QComboBox(&dialog);
                for (const auto &choice : choices) input->addItem(choice.toString());
                input->setCurrentText(value);
                input->setAccessibleName(name);
                readers.append([input] { return input->currentText(); });
                body.addRow(name,input);
            }
        }
        QDialogButtonBox buttons(QDialogButtonBox::Cancel|QDialogButtonBox::Ok);
        buttons.button(QDialogButtonBox::Ok)->setText(args.value(0)=="sync" ? "Synchronize" : "Review");
        connect(&buttons,&QDialogButtonBox::accepted,&dialog,&QDialog::accept);
        connect(&buttons,&QDialogButtonBox::rejected,&dialog,&QDialog::reject);
        body.addRow(&buttons);
        if (dialog.exec()!=QDialog::Accepted) return false;
        for (int i=0;i<fields.size();++i) {
            const auto field=fields.at(i).toObject();
            const auto value=readers.at(i)();
            if (value.isEmpty() && field.value("optional").toBool()) continue;
            if (value.isEmpty() || value.startsWith("--") || value.contains(QChar::Null)) {
                message->setText("Check the value for "+field.value("label").toString());
                message->show();
                return false;
            }
            const auto flag=field.value("flag").toString();
            if (!flag.isEmpty()) args<<flag;
            args<<value;
        }
        return true;
    }
    void resultMessage(const QJsonObject &result, bool refreshList) {
        const auto text=result.value("description").toString("Operation complete.");
        message->setText(text);
        message->show();
        if (refreshList) reload();
    }
    void reviewSelection() {
        if (TestProfile::interactive()) return;
        const int index=actions->currentIndex();
        if (index<0 || index>=forms.size()) return;
        const auto form=forms.at(index).toObject();
        const auto action=form.value("title").toString();
        QStringList args;
        for (const auto &entry : form.value("arguments").toArray()) args<<entry.toString();
        if (args.isEmpty()) return;
        const auto verb=args.first();
        message->hide();
        if (verb=="identity") {
            if (!acceptReview(this,action,form.value("effect").toString())) return;
            ask({"identity","--apply"},[this](const QJsonObject &result) { resultMessage(result,true); });
            return;
        }
        if (verb!="history" && !collect(form,args)) return;
        ask(args,[this,args,action,verb](const QJsonObject &result) {
            if (verb=="history" || verb=="sync" || verb=="status") {
                resultMessage(result,verb=="sync");
                return;
            }
            const auto description=result.value("description").toString();
            if (description.isEmpty()) return;
            QStringList next;
            if (verb=="preview" || verb=="recover") {
                const auto id=result.value("request").toString();
                if (id.isEmpty() || result.value("phase")!="prepared") return;
                next<<"apply"<<args.value(1)<<id<<"--apply";
            } else {
                const auto revision=result.value("revision").toString();
                if (revision.isEmpty()) return;
                next=args;
                next<<"--expected"<<revision<<"--apply";
                if (verb=="approve-update") next<<"--manifest"<<result.value("manifest").toString();
            }
            if (!acceptReview(this,action,description)) return;
            ask(next,[this](const QJsonObject &verified) { resultMessage(verified,true); });
        });
    }
    void showEvent(QShowEvent *event) override {
        QWidget::showEvent(event);
        reload();
    }
public:
    FleetControlPanel() {
        auto *body = new QVBoxLayout(this);
        body->setContentsMargins(12,12,12,12);
        auto *top = new QHBoxLayout;
        summary->setStyleSheet("font-size:18px;font-weight:600;color:#60e4c7;");
        for (auto *label : {summary,note,coverage,detail,message}) {
            label->setTextFormat(Qt::PlainText);
            label->setSizePolicy(QSizePolicy::Ignored,QSizePolicy::Preferred);
            label->setWordWrap(true);
        }
        detail->setTextInteractionFlags(Qt::TextSelectableByMouse|Qt::TextSelectableByKeyboard);
        detail->setObjectName("tile");
        message->hide();
        top->addWidget(summary,1);
        top->addWidget(refresh);
        body->addLayout(top);
        body->addWidget(note);
        body->addWidget(tabs);
        table->setAccessibleName("Fleet machines, permissions and action history");
        table->setObjectName("fleetControlRows");
        table->setSelectionBehavior(QAbstractItemView::SelectRows);
        table->setSelectionMode(QAbstractItemView::SingleSelection);
        table->setEditTriggers(QAbstractItemView::NoEditTriggers);
        table->setAlternatingRowColors(true);
        table->horizontalHeader()->setSectionResizeMode(QHeaderView::Stretch);
        table->verticalHeader()->hide();
        body->addWidget(table,1);
        body->addWidget(coverage);
        body->addWidget(minutes);
        body->addWidget(detail);
        auto *controls = new QHBoxLayout;
        controls->addWidget(actions,1);
        actions->setAccessibleName("Available operations");
        controls->addWidget(review);
        if (TestProfile::interactive()) { actions->hide(); review->hide(); }
        body->addLayout(controls);
        body->addWidget(message);
        connect(refresh,&QPushButton::clicked,this,[this] { message->hide(); reload(); });
        connect(tabs,&QTabBar::currentChanged,this,[this] { showSection(); });
        connect(table,&QTableWidget::itemSelectionChanged,this,[this] { updateSelection(); });
        connect(review,&QPushButton::clicked,this,[this] { reviewSelection(); });
    }
    bool readyForTest() const { return !busy && table->rowCount() > 1; }
    bool selfTest() {
        if (!readyForTest() || table->columnCount() < 3) return false;
        table->setCurrentCell(1,0);
        return table->item(1,0)->text()=="demo" && detail->text().contains("Linux");
    }
};
