#pragma once

#include "dashboardtheme.h"
#include "engine.h"
#include <QtConcurrent/QtConcurrentRun>
#include <QtWidgets>
#include <functional>

namespace Dashboard {
// Retain the date in the fixed row header when many Fleet columns scroll.
// Each bar uses the normalization chosen for this report by the Swift engine.
class DayBar final : public QStyledItemDelegate {
    Q_DISABLE_COPY_MOVE(DayBar)
public:
    using QStyledItemDelegate::QStyledItemDelegate;
    void paint(QPainter *p,const QStyleOptionViewItem &option,const QModelIndex &index) const override {
        QStyledItemDelegate::paint(p,option,index);
        const auto fraction=index.data(Qt::UserRole).toDouble();
        if (!(fraction>0 && fraction<=1)) return;
        auto line=option.rect.adjusted(9,0,-9,-3);
        line.setTop(line.bottom()-2);
        line.setWidth(qMax(1,qRound(line.width()*fraction)));
        p->fillRect(line,index.column()==0 ? activeColor() : QColor("#77b7e8"));
    }
};

class DayHistoryDialog final : public QDialog {
    Q_DISABLE_COPY_MOVE(DayHistoryDialog)
    Q_DECLARE_TR_FUNCTIONS(DayHistoryDialog)
public:
    using Query=std::function<QJsonObject(const QStringList &)>;
    enum class Scope { Local, Selected, Fleet };
private:
    const Scope scope;
    const QString key;
    Query query;
    QComboBox *period=new QComboBox;
    QPushButton *reload=new QPushButton(tr("Refresh"));
    QTabBar *mode=new QTabBar;
    QTableWidget *days=new QTableWidget;
    QLabel *heading=new QLabel, *subtitle=new QLabel, *summary=new QLabel;
    QLabel *detail=new QLabel, *footnote=new QLabel;
    QPushButton *coverage=new QPushButton(tr("Coverage notes…"));
    QJsonObject report;
    quint64 revision=0;
    int cellWidth=0;

    void fitColumns() {
        if (days->columnCount()<1) return;
        // A common scale needs equal column widths, including the last host.
        const int width=qMax(cellWidth,days->viewport()->width()/days->columnCount());
        if (days->horizontalHeader()->defaultSectionSize()!=width)
            days->horizontalHeader()->setDefaultSectionSize(width);
    }
    bool eventFilter(QObject *object,QEvent *event) override {
        if (object==days->viewport() && event->type()==QEvent::Resize) fitColumns();
        return QDialog::eventFilter(object,event);
    }

    static void showText(QLabel *field,const QString &value) {
        field->setText(value);
        field->setVisible(!value.isEmpty());
    }
    void reset(const QString &message) {
        report={};
        days->clear();
        days->setRowCount(0);
        days->setColumnCount(0);
        showText(heading,message);
        coverage->hide();
        footnote->setToolTip({});
        for (auto *line : {subtitle,summary,detail,footnote}) showText(line,{});
    }
    QJsonArray rows() const {
        return report.value(mode->currentIndex()==1 ? "weekdays" : "dates").toArray();
    }
    void selectDay() {
        const auto list=rows();
        const auto row=days->currentRow();
        const auto day=row<0 || row>=list.size() ? QJsonObject{} : list.at(row).toObject();
        const auto note=day.value("note").toString();
        showText(detail,note.isEmpty() ? QString() : day.value("label").toString()+" · "+note);
    }
    void populate() {
        const auto columns=report.value("columns").toArray(), list=rows();
        if (columns.isEmpty()) return;
        const QSignalBlocker block(days);
        days->setUpdatesEnabled(false);
        days->clear();
        days->setRowCount(int(list.size()));
        days->setColumnCount(int(columns.size()));
        cellWidth=typeSize(112);
        const auto metrics=days->fontMetrics();
        for (int column=0;column<columns.size();++column) {
            const auto name=columns.at(column).toString();
            auto *header=new QTableWidgetItem(name);
            header->setToolTip(Qt::convertFromPlainText(name));
            days->setHorizontalHeaderItem(column,header);
            cellWidth=qMax(cellWidth,qMin(typeSize(220),metrics.horizontalAdvance(name)+typeSize(24)));
        }
        for (int row=0;row<list.size();++row) {
            const auto day=list.at(row).toObject();
            const auto name=day.value("label").toString(), note=day.value("note").toString();
            auto *label=new QTableWidgetItem(name);
            label->setToolTip(Qt::convertFromPlainText(note));
            days->setVerticalHeaderItem(row,label);
            const auto cells=day.value("cells").toArray(), bars=day.value("bars").toArray();
            for (int column=0;column<columns.size();++column) {
                const auto text=cells.at(column).toString("—");
                cellWidth=qMax(cellWidth,metrics.horizontalAdvance(text)+typeSize(24));
                auto *item=new QTableWidgetItem(text);
                item->setTextAlignment(Qt::AlignRight|Qt::AlignVCenter);
                item->setData(Qt::UserRole,bars.at(column).toDouble(-1));
                item->setData(Qt::AccessibleDescriptionRole,note);
                item->setToolTip(Qt::convertFromPlainText(name+" · "+columns.at(column).toString()+" · "+text+"\n"+note));
                if (column==0) item->setForeground(activeColor());
                days->setItem(row,column,item);
            }
        }
        fitColumns();
        if (!list.isEmpty()) days->setCurrentCell(0,0);
        days->scrollToTop();
        days->setUpdatesEnabled(true);
        selectDay();
    }
    void read() {
        if (!isVisible()) return;
        const auto ticket=++revision;
        reset(tr("Reading day history…"));
        QStringList args{"days","--days",period->currentData().toString()};
        if (scope==Scope::Fleet) args<<"--fleet";
        if (scope==Scope::Selected) {
            if (key.isEmpty()) { reset(tr("Choose an available computer to read day history.")); return; }
            args<<"--machine"<<key;
        }
        args<<"--json";
        reload->setEnabled(false);
        period->setEnabled(false);
        auto *job=new QFutureWatcher<QJsonObject>(this);
        connect(job,&QFutureWatcher<QJsonObject>::finished,this,[this,job,ticket] {
            const auto result=job->result();
            job->deleteLater();
            if (ticket!=revision || !isVisible()) return;
            reload->setEnabled(true);
            period->setEnabled(true);
            report=result.value("display").toObject();
            if (result.contains("error") || report.value("columns").toArray().isEmpty()) {
                reset(result.value("error").toString(tr("Day history is unavailable for this selection.")));
                return;
            }
            showText(heading,report.value("title").toString());
            showText(summary,report.value("summary").toString());
            showText(subtitle,report.value("subtitle").toString());
            QStringList notes;
            for (const auto &row : report.value("notes").toArray()) notes << row.toString();
            notes.removeAll(QString());
            const auto visible=scope==Scope::Fleet && notes.size()>2 ? QStringList{notes.first(),notes.last()} : notes.mid(0,2);
            showText(footnote,visible.join('\n'));
            footnote->setToolTip(Qt::convertFromPlainText(notes.join("\n\n")));
            coverage->setVisible(visible.size()<notes.size());
            populate();
        });
        job->setFuture(QtConcurrent::run([run=query,args]{return run(args);}));
    }
    void showEvent(QShowEvent *event) override {
        QDialog::showEvent(event);
        read();
    }
    void hideEvent(QHideEvent *event) override {
        ++revision;
        reset({});
        QDialog::hideEvent(event);
    }
public:
    DayHistoryDialog(QWidget *parent,Scope source,const QString &target,const QString &label,Query request={})
        : QDialog(parent),scope(source),key(target),query(std::move(request)) {
        if (!query) query=[](const auto &args){return Engine::query(args);};
        setWindowTitle(tr("Day history · %1").arg(label));
        setObjectName("dayHistory");
        auto *layout=new QVBoxLayout(this);
        layout->setSpacing(8);
        auto *controls=new QHBoxLayout;
        period->setObjectName("daysPeriod");
        period->setAccessibleName(tr("Number of days"));
        for (const int count : {7,28,84}) period->addItem(tr("%1 days").arg(count),QString::number(count));
        period->setCurrentIndex(1);
        reload->setObjectName("daysRefresh");
        mode->setObjectName("daysMode");
        mode->setAccessibleName(tr("History grouping"));
        mode->addTab(tr("Dates"));
        mode->addTab(tr("Weekdays"));
        mode->setUsesScrollButtons(true);
        controls->addWidget(mode,1);
        controls->addWidget(period);
        controls->addWidget(reload);
        layout->addLayout(controls);
        for (auto *line : {heading,subtitle,summary,detail,footnote}) {
            line->setTextFormat(Qt::PlainText);
            line->setSizePolicy(QSizePolicy::Ignored,QSizePolicy::Preferred);
            line->setWordWrap(true);
            line->setObjectName(line==heading ? "chartTitle" : line==summary ? "daysSummary" : "subtle");
        }
        layout->addWidget(heading);
        layout->addWidget(subtitle);
        layout->addWidget(summary);
        days->setObjectName("daysGrid");
        days->setAccessibleName(tr("Day history for %1").arg(label));
        days->setItemDelegate(new DayBar(days));
        days->setShowGrid(false);
        days->setAlternatingRowColors(true);
        days->setHorizontalScrollMode(QAbstractItemView::ScrollPerPixel);
        days->setEditTriggers(QAbstractItemView::NoEditTriggers);
        days->setSelectionMode(QAbstractItemView::SingleSelection);
        days->setSelectionBehavior(QAbstractItemView::SelectRows);
        days->setWordWrap(false);
        days->verticalHeader()->setDefaultSectionSize(typeSize(36));
        days->verticalHeader()->setDefaultAlignment(Qt::AlignLeft|Qt::AlignVCenter);
        days->horizontalHeader()->setMinimumSectionSize(typeSize(112));
        days->horizontalHeader()->setSectionResizeMode(QHeaderView::Fixed);
        days->viewport()->installEventFilter(this);
        layout->addWidget(days,1);
        layout->addWidget(detail);
        layout->addWidget(footnote);
        auto *buttons=new QDialogButtonBox(QDialogButtonBox::Close);
        buttons->addButton(coverage,QDialogButtonBox::HelpRole);
        connect(coverage,&QPushButton::clicked,this,[this] {
            QStringList text;
            for (const auto &line : report.value("notes").toArray()) text << line.toString();
            QMessageBox info(QMessageBox::Information,tr("Day history coverage"),text.join("\n\n"),QMessageBox::Close,this);
            info.setTextFormat(Qt::PlainText);
            info.exec();
        });
        layout->addWidget(buttons);
        connect(buttons,&QDialogButtonBox::rejected,this,&QDialog::reject);
        connect(days,&QTableWidget::currentCellChanged,this,&DayHistoryDialog::selectDay);
        connect(reload,&QPushButton::clicked,this,&DayHistoryDialog::read);
        connect(period,&QComboBox::currentIndexChanged,this,&DayHistoryDialog::read);
        connect(mode,&QTabBar::currentChanged,this,&DayHistoryDialog::populate);
        resize(QSize(typeSize(945),typeSize(705)).boundedTo(screen()->availableGeometry().size()-QSize(30,60)));
    }
};
} // namespace Dashboard
