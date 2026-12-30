#pragma once
#include "../Desktop/executionpanel.h"
#include "../Desktop/financepanel.h"
#include "../Desktop/testprofile.h"
#include <algorithm>
#include <cstdio>

// The Python test first checks the installed client's numeric output against
// independent, fixed expectations. Compare the actual visible widget cells
// and links with that output. Nothing in this header ships in the app.
namespace ExecutionFinancePanels {
inline QString bytes(QJsonValue value) {
    return value.isDouble() ? QLocale().formattedDataSize(value.toInteger(),1,QLocale::DataSizeSIFormat)
                            : QStringLiteral("—");
}

inline QString price(const QJsonObject &amounts) {
    const auto value=amounts.value("estimatedUSD");
    if (!value.isDouble()) return QStringLiteral("—");
    const auto label=value.toDouble()>0 && value.toDouble()<.01
        ? QString("<$0.01") : "$"+QLocale().toString(value.toDouble(),'f',2);
    return amounts.value("records").toInteger()>amounts.value("pricedRecords").toInteger() ? label+"*" : label;
}

template<class Wait>
bool check(Wait wait) {
#define VERIFY_MIXED(expr) do { if (!(expr)) { qWarning()<<"Mixed panel check failed at"<<__LINE__<<#expr; return false; } } while (false)
    VERIFY_MIXED(TestProfile::active());
    QFile source(TestProfile::home()+"/execution-parity.json");
    VERIFY_MIXED(source.open(QIODevice::ReadOnly) && source.size()<256*1024);
    const auto expected=QJsonDocument::fromJson(source.readAll()).object();
    const auto document=expected.value("tree").toObject();
    const auto items=document.value("rows").toArray();
    VERIFY_MIXED(items.size()==13 && document.value("overall")["total"]==204200);
    ExecutionPanel panel;
    panel.resize(1120,780);
    panel.show();
    VERIFY_MIXED(wait([&] { return panel.readyForTest(); }));
    auto *tree=panel.findChild<QTreeWidget *>("executionTree");
    auto *selector=panel.findChild<QComboBox *>("executionCounterScope");
    auto *detail=panel.findChild<QLabel *>("executionDetails");
    auto *summary=panel.findChild<QLabel *>("tile");
    VERIFY_MIXED(tree && selector && detail && summary);
    VERIFY_MIXED(summary->text().contains(QLocale().toString(204200)) && summary->text().contains("4/6"));
    VERIFY_MIXED(tree->isVisible() && !tree->isColumnHidden(6) && tree->topLevelItemCount()==4);
    QMap<QString,QTreeWidgetItem *> displayed;
    for (QTreeWidgetItemIterator it(tree); *it; ++it)
        displayed.insert((*it)->data(0,Qt::UserRole).toJsonObject().value("id").toString(),*it);
    VERIFY_MIXED(displayed.size()==items.size());
    for (const auto &name : {"inclusive","direct"}) {
        selector->setCurrentIndex(QString::fromLatin1(name)=="direct" ? 1 : 0);
        for (const auto &element : items) {
            const auto model=element.toObject();
            const auto key=model.value("id").toString();
            auto *node=displayed.value(key);
            VERIFY_MIXED(node && node->parent()==displayed.value(model.value("parent").toString()));
            VERIFY_MIXED(node->text(0)==model.value("label").toString());
            VERIFY_MIXED(node->text(1)==model.value("outcome").toString(model.value("state").toString()));
            const auto values=model.value(name).toObject();
            VERIFY_MIXED(node->data(0,Qt::UserRole).toJsonObject().value(name)==values);
            const auto tokens=values.value("total"), cpu=values.value("cpuPercent");
            VERIFY_MIXED(node->text(2)==(tokens.isDouble() ? QLocale().toString(tokens.toInteger()) : QString("—")));
            VERIFY_MIXED(node->text(3)==price(values));
            VERIFY_MIXED(node->text(4)==(cpu.isDouble() ? QLocale().toString(cpu.toDouble(),'f',1)+"%" : QString("—")));
            VERIFY_MIXED(node->text(5)==bytes(values.value("memoryBytes")));
            VERIFY_MIXED(node->text(6)==bytes(values.value("writtenBytes")));
            tree->setCurrentItem(node);
            VERIFY_MIXED(detail->text().contains(node->text(0)));
            if (values.value("processes").toInt()>0) {
                VERIFY_MIXED(detail->text().contains(bytes(values.value("readBytes"))+" read"));
                VERIFY_MIXED(detail->text().contains(bytes(values.value("writtenBytes"))+" written"));
            }
        }
    }
    panel.hide();

    const auto finance=expected.value("finance").toObject();
    const auto sections=finance.value("sections").toArray();
    const auto month=QDate::fromString(finance.value("month").toString()+"-01","yyyy-MM-dd");
    VERIFY_MIXED(sections.size()==4 && finance.value("by")=="agent" && month.isValid());
    VERIFY_MIXED(month.addMonths(1)<=QDate::currentDate());
    FinancePanel costs;
    auto *period=costs.findChild<QDateEdit *>();
    VERIFY_MIXED(period);
    period->setDate(month);
    costs.resize(1120,780);
    costs.show();
    auto *rows=costs.findChild<QTableWidget *>("financeRows");
    auto *tabs=costs.findChild<QTabBar *>("financeSections");
    auto *group=costs.findChild<QComboBox *>("financeGroup");
    VERIFY_MIXED(rows && tabs && group);
    VERIFY_MIXED(wait([&] { return group->isEnabled() && rows->rowCount()>0; }));
    group->setCurrentIndex(group->findData("agent"));
    VERIFY_MIXED(wait([&] { return group->isEnabled() && rows->rowCount()==6; }));
    const auto cards=finance.value("cards").toArray();
    VERIFY_MIXED(period->date()==month && cards.size()==4 && tabs->count()==4);
    VERIFY_MIXED(cards.at(3).toObject().value("title")=="Local costs" && tabs->tabText(3)=="Local AI");
    const auto labels=costs.findChildren<QLabel *>("tile");
    const auto allLabels=costs.findChildren<QLabel *>();
    const auto financeDisplayed = [&](const QString &text) {
        return !text.isEmpty() && std::any_of(allLabels.cbegin(),allLabels.cend(),[&](const QLabel *label) {
            return label->isVisible() && label->text()==text;
        });
    };
    VERIFY_MIXED(financeDisplayed(finance.value("coverage").toString()));
    VERIFY_MIXED(financeDisplayed(finance.value("notice").toString()));
    for (int i=0;i<cards.size();++i) {
        const auto card=cards.at(i).toObject();
        const auto text=card.value("title").toString()+" "+card.value("value").toString()+" "+card.value("note").toString();
        VERIFY_MIXED(std::any_of(labels.cbegin(),labels.cend(),[&](const QLabel *label){
            return label->isVisible() && label->accessibleName()==text &&
                   label->text().contains(card.value("title").toString().toHtmlEscaped()) &&
                   label->text().contains(card.value("value").toString().toHtmlEscaped()) &&
                   label->text().contains(card.value("note").toString().toHtmlEscaped());
        }));
    }
    for (int index=0;index<sections.size();++index) {
        tabs->setCurrentIndex(index);
        const auto section=sections.at(index).toObject();
        VERIFY_MIXED(tabs->currentIndex()==index && tabs->tabText(index)==section.value("title").toString());
        VERIFY_MIXED(financeDisplayed(section.value("note").toString()));
        const auto wanted=section.value("rows").toArray();
        VERIFY_MIXED(!wanted.isEmpty() && rows->rowCount()==wanted.size());
        if (index==3) {
            VERIFY_MIXED(wanted.size()==3 && wanted.at(0).toObject().value("title")=="Energy");
            VERIFY_MIXED(wanted.at(1).toObject().value("title")=="Recent energy use");
            VERIFY_MIXED(wanted.at(2).toObject().value("title")=="example-main");
        }
        for (int i=0;i<wanted.size();++i) {
            const auto row=wanted.at(i).toObject();
            VERIFY_MIXED(rows->item(i,0) && rows->item(i,1));
            VERIFY_MIXED(rows->item(i,0)->text()==row.value("title").toString());
            VERIFY_MIXED(rows->item(i,1)->text()==row.value("value").toString());
            VERIFY_MIXED(rows->item(i,0)->data(Qt::AccessibleDescriptionRole).toString()==row.value("note").toString());
            rows->setCurrentCell(i,0);
            const auto info=row.value("detail").toString();
            VERIFY_MIXED(!info.isEmpty());
            const auto full=row.value("title").toString()+"   ·   "+row.value("value").toString()+
                "\n"+row.value("note").toString()+"\n"+info;
            VERIFY_MIXED(financeDisplayed(full));
        }
    }
    std::puts("PASS Qt execution hierarchy, direct and inclusive cells, 4 cards, 4 sections, electricity, hardware and API difference");
    return true;
#undef VERIFY_MIXED
}
} // namespace ExecutionFinancePanels
