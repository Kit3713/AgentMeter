#pragma once

#include "dashboardtheme.h"
#include "meter.h"
#include <QtWidgets>
#include <array>

// The table keeps numeric DisplayRole data for sorting. Format only visible
// cells, and draw session history directly rather than allocating row widgets.
class ActivityDelegate final : public QStyledItemDelegate {
    Q_DISABLE_COPY_MOVE(ActivityDelegate)
    QTableWidget *table;
    int modelColumn;
    QMap<QString, Metrics> timelines;
    qint64 minute = -1;

    void trend(QPainter *p, const QRect &box, const QString &id, const QColor &tint) const
    {
        const auto it = timelines.constFind(id);
        if (it == timelines.cend()) return;
        std::array<qint64, 15> tokens = {};
        const auto &series = it->minutes;
        const auto first = minute - qint64(tokens.size()) + 1;
        qint64 peak = 0;
        for (auto point = series.lowerBound(first); point != series.cend() && point.key() <= minute; ++point) {
            const auto n = point->fresh + point->output;
            tokens[size_t(point.key() - first)] = n;
            peak = (std::max)(peak, n);
        }
        if (box.width() < 15) return;
        const double stride = double(box.width()) / tokens.size();
        for (size_t i = 0; i < tokens.size(); ++i) {
            const double h = tokens[i] ? (std::max)(3., box.height() * double(tokens[i]) / peak) : 2.;
            p->fillRect(QRectF(box.left() + i * stride, box.bottom() - h, (std::max)(1., stride - 2), h),
                        tokens[i] ? tint : QColor("#405064"));
        }
    }

public:
    enum Role : int { State = Qt::UserRole + 2, Subtitle, Attention, Format, Partial, };
    enum Number : int { Plain, Delta, Percentage, Dollars, };
    explicit ActivityDelegate(QTableWidget *parent, int modelIndex)
        : QStyledItemDelegate(parent), table(parent), modelColumn(modelIndex) {}

    void setTrends(const QMap<QString, Metrics> &groups, qint64 now)
    {
        timelines = groups;
        minute = now / 60;
    }

    void paint(QPainter *p, const QStyleOptionViewItem &option, const QModelIndex &index) const override
    {
        QStyleOptionViewItem cell(option);
        initStyleOption(&cell, index);
        const auto state = index.data(State).toString();
        auto *style = cell.widget ? cell.widget->style() : QApplication::style();
        if (state.isEmpty()) {
            const auto value = index.data();
            const auto format = index.data(Format).toInt();
            if (value.typeId() == QMetaType::LongLong) {
                auto locale = cell.locale;
                locale.setNumberOptions(locale.numberOptions() & ~QLocale::OmitGroupSeparator);
                cell.text = locale.toString(value.toLongLong());
            }
            if (format == Dollars && value.typeId() == QMetaType::Double) {
                const auto amount = value.toDouble();
                cell.text = amount > 0 && amount < .01 ? QStringLiteral("<$0.01")
                            : "$" + cell.locale.toString(amount, 'f', 2);
            }
            if (format == Percentage && value.typeId() != QMetaType::QString)
                cell.text = cell.locale.toString(value.toDouble(), 'f', 1) + "%";
            if (format == Delta && value.toLongLong() > 0) cell.text.prepend('+');
            if (index.data(Partial).toBool() && cell.text != "—") cell.text += '*';
            style->drawControl(QStyle::CE_ItemViewItem, &cell, p, cell.widget);
            return;
        }

        cell.text.clear();
        style->drawControl(QStyle::CE_ItemViewItem, &cell, p, cell.widget);
        p->save();
        p->setClipRect(option.rect);
        p->setRenderHint(QPainter::Antialiasing);
        const auto rect = option.rect.adjusted(12, 0, -12, 0);
        const auto area = [&](QRect r) { return QStyle::visualRect(option.direction, rect, r); };
        const auto align = QStyle::visualAlignment(option.direction, Qt::AlignLeft | Qt::AlignVCenter);
        const bool selected = option.state.testFlag(QStyle::State_Selected);
        const auto tint = index.data(Attention).toBool() ? Dashboard::warning :
                          state == "Busy" ? Dashboard::activeColor() :
                          state == "Recent" ? QColor("#90bffd") : Dashboard::muted;
        const int mid = rect.center().y();
        auto font = option.font;
        font.setPixelSize(Dashboard::typeSize(12));
        font.setWeight(QFont::Medium);
        p->setFont(font);
        if (index.column() == modelColumn + 2) {
            trend(p, area(QRect(rect.left(), mid - 12, rect.width(), 24)), index.data(Qt::UserRole).toString(), tint);
        } else if (index.column() == modelColumn + 1) {
            p->setPen(Qt::NoPen);
            p->setBrush(tint);
            p->drawEllipse(area(QRect(rect.left(), mid - 3, 7, 7)));
            p->setPen(tint);
            p->drawText(area(rect.adjusted(13,0,0,0)), align, state);
        } else {
            const bool inlineState = table->isColumnHidden(modelColumn + 1);
            const bool inlineModel = table->isColumnHidden(modelColumn);
            const auto line = [&](int top, const QString &value) {
                const auto label = area(QRect(rect.left(), top, rect.width(), rect.height() / 2));
                p->drawText(label, align, p->fontMetrics().elidedText(value, Qt::ElideRight, rect.width()));
            };
            font.setPixelSize(Dashboard::typeSize(16));
            p->setFont(font);
            p->setPen(Dashboard::text);
            const auto model = index.siblingAtColumn(modelColumn).data().toString();
            const auto name = index.data().toString();
            line(rect.top() + 3, inlineModel && !model.isEmpty() && model != name ? name + "   ·   " + model : name);
            font.setPixelSize(Dashboard::typeSize(12));
            font.setWeight(QFont::Normal);
            p->setFont(font);
            p->setPen(inlineState ? tint : selected ? QColor("#d6e5ee") : Dashboard::muted);
            line(mid - 2, (inlineState ? state + "   ·   " : QString()) + index.data(Subtitle).toString());
        }
        p->restore();
    }
};
