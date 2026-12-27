#pragma once

#include "engine.h"
#include <QtConcurrent/QtConcurrentRun>
#include <QtWidgets>
#include <functional>

// All commands are explicit. Showing the panel performs a cached query only.
class FleetControlPanel final : public QWidget {
    Q_DISABLE_COPY_MOVE(FleetControlPanel)
    QLabel *summary = new QLabel;
    QLabel *note = new QLabel;
    QLabel *detail = new QLabel;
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
        if (busy) return;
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
        job->setFuture(QtConcurrent::run([arguments] { return Engine::query(arguments); }));
    }
    void reload() {
        ask({"panel"}, [this](const QJsonObject &model) {
            sections = model.value("sections").toArray();
            summary->setText(model.value("summary").toString());
            note->setText(model.value("note").toString());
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
                    if (value=="fresh" || value=="verified") item->setForeground(QColor("#60e4c7"));
                    if (value=="stale" || value=="missing" || value=="revoked" || value=="uncertain")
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
        detail->setText(row.value("detail").toString("No entries here yet."));
        forms = row.value("actions").toArray();
        actions->clear();
        for (const auto &form : std::as_const(forms))
            actions->addItem(form.toObject().value("title").toString());
        actions->setVisible(!forms.isEmpty());
        review->setEnabled(!busy && !forms.isEmpty());
        review->setVisible(!forms.isEmpty());
    }
    void reviewSelection() {
        const int index = actions->currentIndex();
        if (index < 0 || index >= forms.size()) return;
        const auto form = forms.at(index).toObject();
        QStringList args;
        for (const auto &entry : form.value("arguments").toArray()) args << entry.toString();
        if (args.isEmpty()) return;
        if (form.value("readOnly").toBool()) {
            ask(args,[this](const QJsonObject &result) {
                message->setText(QString("%1 sampled minutes in this page. Open Analytics for comparisons.")
                                 .arg(result.value("rows").toArray().size()));
                message->show();
            });
            return;
        }
        if (args != QStringList{"identity"}) return;
        if (QMessageBox::question(this,"Enable identity?",form.value("effect").toString(),
                                  QMessageBox::Yes|QMessageBox::No,QMessageBox::No) != QMessageBox::Yes) return;
        args << "--apply";
        ask(args,[this](const QJsonObject &) { reload(); });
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
        for (auto *label : {summary,note,detail,message}) {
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
        body->addWidget(detail);
        auto *controls = new QHBoxLayout;
        controls->addWidget(actions,1);
        actions->setAccessibleName("Available operations");
        controls->addWidget(review);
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
