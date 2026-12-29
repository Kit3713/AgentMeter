#pragma once

#include "dashboardtheme.h"
#include "limits.h"
#include <QtWidgets>
#include <algorithm>

// Each logo is a packaged raster, read only when the source changes.
class ProviderButton final : public QAbstractButton {
    Q_DISABLE_COPY_MOVE(ProviderButton)
    QPixmap logo, secondary;
    QString total, window;
    double remaining = -1;

public:
    ProviderButton()
    {
        setCheckable(true);
        setFocusPolicy(Qt::StrongFocus);
        setFixedHeight(2 * Dashboard::typeSize(16) + 17);
        setSizePolicy(QSizePolicy::Expanding, QSizePolicy::Fixed);
        setCursor(Qt::PointingHandCursor);
    }

    void refresh(const QString &name, const QString &tokens, const QJsonObject &quotas, const QString &tip)
    {
        const int i = Limits::providers().indexOf(name);
        if (text() != name) {
            setText(name);
            static const QStringList files = {"codex", "claude", "antigravity", "antigravity", "grok"};
            const int j = name == "Grok" ? 4 : i >= 0 ? Accounts::all().at(i).kind : -1;
            logo = j >= 0 ? QPixmap(":/icons/" + files.at(j) + ".png") : QPixmap();
            secondary = (i == 2 || i == 3) ? QPixmap(i == 2 ? ":/icons/gemini.png" : ":/icons/claude.png") : QPixmap();
        }
        total = tokens;
        remaining = -1;
        window.clear();
        if (i >= 0) {
            for (int span : {300, 10080}) {
                const auto row = quotas.value(Limits::key(i, span)).toObject();
                const double n = row.value("remainingPct").toDouble(-1);
                if (n < 0 || (remaining >= 0 && n >= remaining)) continue;
                remaining = n;
                window = QLocale().toString(n, 'f', n > 0 && n < 1 ? 1 : 0)
                         + (span == 300 ? tr("% · 5h") : tr("% · 7d"));
            }
        }
        setAccessibleName(name + ", " + total + (total == "No logs" ? QString() : tr(" tokens today")));
        setAccessibleDescription(tip);
        setToolTip(Qt::convertFromPlainText(tip));
        update();
    }

protected:
    void paintEvent(QPaintEvent *) override
    {
        QPainter p(this);
        p.setRenderHint(QPainter::Antialiasing);
        p.setRenderHint(QPainter::SmoothPixmapTransform);
        const auto accent = Dashboard::activeColor();
        p.setPen(hasFocus() ? QPen(accent) : QPen(Qt::NoPen));
        p.setBrush(isChecked() ? QColor("#293747") : underMouse() ? QColor("#222b37") : Qt::transparent);
        p.drawRoundedRect(rect().adjusted(1,1,-1,-1), 7, 7);
        const auto mid = height() / 2;
        const bool compact = width() < 100;
        const auto area = [&](const QRect &r) { return QStyle::visualRect(layoutDirection(), rect(), r); };
        const auto alignment = QStyle::visualAlignment(layoutDirection(), Qt::AlignLeft | Qt::AlignVCenter);
        auto font = this->font();
        font.setPixelSize(Dashboard::typeSize(14));
        font.setWeight(QFont::Medium);
        p.setFont(font);
        const auto mark = area(QRect(compact ? width()/2 - 10 : 10, mid - 10, 20, 20));
        if (logo.isNull()) {
            p.setPen(Qt::NoPen);
            p.setBrush(QColor("#303d4e"));
            p.drawRoundedRect(mark, 5, 5);
            p.setPen(Dashboard::text);
            p.drawText(mark, Qt::AlignCenter, text().section('/', -1).trimmed().left(1).toUpper());
        } else {
            p.drawPixmap(mark, logo);
        }
        if (!secondary.isNull()) p.drawPixmap(area(QRect(compact ? width()/2 + 2 : 22, mid, 12, 12)), secondary);
        if (compact) return;
        const auto title = Accounts::base(text()) != text() ? text().section(" / ", 1) :
                           text().startsWith("API / ") ? text().mid(6) : text();
        const int free = (std::max)(0, width() - (remaining >= 0 ? 77 : 49));
        p.setPen(isChecked() ? accent : Dashboard::text);
        p.drawText(area(QRect(41, 2, free, mid)), alignment, p.fontMetrics().elidedText(title, Qt::ElideRight, free));
        font.setPixelSize(Dashboard::typeSize(12));
        font.setWeight(QFont::Normal);
        p.setFont(font);
        p.setPen(Dashboard::muted);
        const auto usage = total == "No logs" ? total : total + tr(" tokens");
        const auto summary = window.isEmpty() ? usage : total + "   ·   " + window;
        p.drawText(area(QRect(41, mid - 2, free, mid - 1)), alignment,
                   p.fontMetrics().horizontalAdvance(summary) <= free ? summary :
                   p.fontMetrics().horizontalAdvance(usage) <= free ? usage : total);
        if (remaining >= 0) {
            const QRectF circle = area(QRect(width() - 29, mid - 10, 20, 20));
            p.setPen(QPen(QColor("#445163"), 3));
            p.setBrush(Qt::NoBrush);
            p.drawEllipse(circle);
            if (remaining > 0) {
                p.setPen(QPen(remaining < 20 ? Dashboard::warning : accent, 3, Qt::SolidLine, Qt::RoundCap));
                p.drawArc(circle, 90 * 16, -qRound(remaining * 57.6));
            }
        }
    }
};

// Two device pixels per logical pixel keep the 20px glyphs sharp at 125–200%.
inline QIcon sectionIcon(int index)
{
    QIcon icon;
    for (const auto state : {QIcon::Off, QIcon::On}) {
        QPixmap map(48, 48);
        map.fill(Qt::transparent);
        QPainter p(&map);
        p.scale(2, 2);
        p.setRenderHint(QPainter::Antialiasing);
        p.setPen(QPen(state == QIcon::On ? Dashboard::activeColor() : QColor("#b5c3d3"),
                      1.7, Qt::SolidLine, Qt::RoundCap, Qt::RoundJoin));
        switch (index) {
        case 0:
            p.drawPolyline(QPolygon{{2,12},{6,12},{9,4},{14,20},{17,12},{22,12}});
            break;
        case 1:
            p.drawLine(4,20,20,20);
            for (const auto &bar : {QRect(4,11,3,5), QRect(11,4,3,12), QRect(18,8,3,8)})
                p.drawRoundedRect(bar, 1, 1);
            break;
        case 2:
            p.drawRoundedRect(5,5,14,14,3,3);
            p.drawRoundedRect(9,9,6,6,1,1);
            for (int t : {9,15}) {p.drawLine(t,2,t,5);p.drawLine(2,t,5,t);p.drawLine(t,19,t,22);p.drawLine(19,t,22,t);}
            break;
        case 3:
            p.drawRoundedRect(2,12,20,7,2,2);
            p.drawPolyline(QPolygon{{2,14},{6,5},{18,5},{22,14}});
            p.drawPoint(6,16); p.drawPoint(9,16);
            break;
        case 4:
            p.drawRoundedRect(3,4,18,13,2,2);
            p.drawLine(8,21,16,21); p.drawLine(12,17,12,21);
            p.drawPolyline(QPolygon{{8,8},{11,10},{8,12}}); p.drawLine(13,13,16,13);
            break;
        case 5:
            p.drawRoundedRect(8,2,8,6,1,1);
            for (int x : {2,14}) {p.drawRoundedRect(x,15,8,6,1,1);p.drawLine(x+4,15,x+4,11);}
            p.drawLine(6,11,18,11);p.drawLine(12,8,12,11);
            break;
        case 6:
            p.drawEllipse(3,3,18,18);
            p.drawLine(12,7,12,12);
            p.drawPoint(12,16);
            break;
        case 7: // Settings
            p.drawEllipse(5,5,14,14);
            p.drawEllipse(9,9,6,6);
            for (int i = 0; i < 8; ++i) {
                p.drawLine(12,2,12,5);
                p.translate(12,12); p.rotate(45); p.translate(-12,-12);
            }
            break;
        case 8: // Desktop widget
            p.drawRoundedRect(3,4,15,12,2,2);
            p.setBrush(QColor("#161c25"));
            p.drawRoundedRect(7,8,14,12,2,2);
            break;
        case 9: // Memory
            p.drawRoundedRect(3,6,18,11,2,2);
            for (int i = 6; i < 21; i += 3) p.drawLine(i,17,i,20);
            break;
        case 10: // Toggle sidebar
            p.drawRoundedRect(2,4,20,16,2,2);
            p.drawLine(9,4,9,20);
            p.drawLine(5,8,6,8);
            p.drawLine(5,11,6,11);
            break;
        case 11: // Search
            p.drawEllipse(3,3,13,13);
            p.drawLine(14,14,21,21);
            break;
        }
        p.end();
        map.setDevicePixelRatio(2);
        icon.addPixmap(map,QIcon::Normal,state);
    }
    return icon;
}


// One low-contrast band of equal-width readings. Values and labels are kept as
// plain text for accessibility, including when a narrow window elides a note.
class SummaryReading final : public QWidget {
    Q_DISABLE_COPY_MOVE(SummaryReading)
    QString title, number, note;
    QPixmap icon;
    QColor accent;
    int glyph = -1;
    bool dense = false, tight = false, separator = false;

    void sizeReading() { setFixedHeight(Dashboard::typeSize(tight ? 44 : dense ? 56 : 66)); }

public:
    explicit SummaryReading(QWidget *parent) : QWidget(parent)
    {
        setSizePolicy(QSizePolicy::Ignored, QSizePolicy::Fixed);
    }
    QString value() const { return number; }
    QString text() const { return title + " · " + number + " · " + note; }
    void setCompact(bool compact)
    {
        if (tight == compact) return;
        tight = compact;
        sizeReading();
        update();
    }
    void setDivider(bool enabled)
    {
        if (separator == enabled) return;
        separator = enabled;
        update();
    }
    void display(int symbol, const QString &label, const QString &value, const QString &detail, bool compact)
    {
        const auto color = Dashboard::activeColor();
        if (glyph != symbol || accent != color) {
            glyph = symbol;
            accent = color;
            icon = sectionIcon(glyph).pixmap(QSize(16,16), devicePixelRatioF(), QIcon::Normal, QIcon::On);
        }
        title = label;
        number = value;
        note = detail;
        dense = compact;
        sizeReading();
        setAccessibleName(text());
        setToolTip(Qt::convertFromPlainText(text()));
        update();
    }

protected:
    void paintEvent(QPaintEvent *) override
    {
        QPainter painter(this);
        const int pad = width() < 175 ? 8 : 12;
        const auto area = [&](QRect r) { return QStyle::visualRect(layoutDirection(), rect(), r); };
        const auto alignment = QStyle::visualAlignment(layoutDirection(), Qt::AlignLeft | Qt::AlignVCenter);
        if (separator) painter.fillRect(area(QRect(0,6,1,height()-12)), QColor("#303b47"));
        painter.drawPixmap(area(QRect(pad,1,16,16)), icon);
        const auto line = [&](const QString &text, int y, int h, int px, int inset, QFont::Weight weight, const QColor &color) {
            auto type = font();
            type.setPixelSize(Dashboard::typeSize(px));
            type.setWeight(weight);
            painter.setFont(type);
            painter.setPen(color);
            const auto bounds = area(QRect(pad + inset, y, width() - 2*pad - inset, h));
            painter.drawText(bounds, alignment, painter.fontMetrics().elidedText(text, Qt::ElideRight, bounds.width()));
        };
        const int captionHeight = Dashboard::typeSize(17);
        line(title,0,captionHeight,13,21,QFont::Medium,Dashboard::muted);
        line(number,captionHeight,height()-(tight ? 1 : 2)*captionHeight,tight || dense ? 19 : 24,0,QFont::DemiBold,Dashboard::text);
        if (!tight) line(note,height()-captionHeight,captionHeight,12,0,QFont::Normal,Dashboard::muted);
    }
};
