#pragma once

#include "dashboardtheme.h"
#include "limits.h"
#include "glancemark.h"
#include "performance.h"
#include <QtWidgets>
#include <algorithm>
#include <cmath>

// Keep the real push button's menu, shortcuts, checked state and accessible
// role. Only its drawing is shared by the full-size and compact sidebar.
class SidebarButton final : public QPushButton {
    Q_DISABLE_COPY_MOVE(SidebarButton)
public:
    enum class Role { Section, Machine, Action };
    explicit SidebarButton(Role role = Role::Action) : kind(role)
    {
        setSizePolicy(QSizePolicy::Ignored, QSizePolicy::Fixed);
        setFocusPolicy(Qt::StrongFocus);
        setCursor(Qt::PointingHandCursor);
        setAttribute(Qt::WA_Hover);
    }
    QSize sizeHint() const override
    {
        const int pixels = kind == Role::Machine ? 40 : kind == Role::Section ? 37 : 33;
        return {170, Dashboard::typeSize(pixels)};
    }
    void setWarnings(int n)
    {
        if (warnings == n) return;
        warnings = n;
        update();
    }
protected:
    void paintEvent(QPaintEvent *) override
    {
        using namespace Dashboard;
        const bool machine = kind == Role::Machine;
        const bool small = text().isEmpty();
        const bool selected = isChecked();
        const bool hover = isEnabled() && underMouse();
        const bool contrast = accessibility.increaseContrast;
        const auto accent = activeColor();
        const auto area = [this](QRect r) { return QStyle::visualRect(layoutDirection(), rect(), r); };
        const auto alignment = QStyle::visualAlignment(layoutDirection(), Qt::AlignLeft | Qt::AlignVCenter);
        const int center = height()/2;
        QPainter painter(this);
        painter.setRenderHint(QPainter::Antialiasing);
        QColor fill = machine ? panelColor() : QColor(Qt::transparent);
        QColor stroke = machine ? edgeColor() : QColor(Qt::transparent);
        if (hover || isDown()) {
            fill = isDown() ? tinted(panelColor(),accent,10) : hoverColor();
            stroke = machine ? detailColor() : edgeColor();
        }
        if (selected) {
            fill = contrast ? QColor("#134f80") : tinted(panelColor(),accent,hover ? 19 : 12);
            stroke = contrast ? focusColor() : tinted(panelColor(),accent,29);
        }
        painter.setBrush(fill);
        painter.setPen(hasFocus() ? QPen(focusColor(),2) : QPen(stroke,1));
        painter.drawRoundedRect(QRectF(rect()).adjusted(1,1,-1,-1),8,8);
        if (selected) {
            painter.setPen(Qt::NoPen);
            painter.setBrush(contrast ? focusColor() : accent);
            painter.drawRoundedRect(area(QRect(4,center-9,3,18)),1.5,1.5);
        }
        const int side = typeSize(kind == Role::Section ? 19 : 18);
        const int x = small ? (width()-side)/2 : 12;
        icon().paint(&painter,area(QRect(x,center-side/2,side,side)),Qt::AlignCenter,
                     isEnabled() ? QIcon::Normal : QIcon::Disabled, selected ? QIcon::On : QIcon::Off);
        int tail = 10;
        if (machine) {
            // The marker remains visible beside the monitor in icon-only mode.
            const int arrow = width()-(small ? 7 : 17);
            painter.setPen(QPen(detailColor(),1.6,Qt::SolidLine,Qt::RoundCap,Qt::RoundJoin));
            const int radius = small ? 2 : 4;
            const auto chevron = area(QRect(arrow-radius,center-radius/2,2*radius,radius));
            painter.drawPolyline(QPolygon{chevron.topLeft(),QPoint(chevron.center().x(),chevron.bottom()),
                                          chevron.topRight()});
            tail = 29;
        }
        auto type = font();
        if (warnings > 0) {
            const QString badge = small ? QStringLiteral("!") :
                warnings > 99 ? QStringLiteral("99+") : QLocale().toString(warnings);
            type.setPixelSize(typeSize(12));
            type.setWeight(QFont::DemiBold);
            painter.setFont(type);
            const int h = typeSize(small ? 14 : 19);
            const int w = qMax(h,painter.fontMetrics().horizontalAdvance(badge)+(small ? 3 : 10));
            const auto box = area(QRect(width()-w-(small ? 2 : 9),small ? 2 : center-h/2,w,h));
            painter.setPen(Qt::NoPen);
            painter.setBrush(warning);
            painter.drawRoundedRect(box,h/2.,h/2.);
            painter.setPen(QColor("#251907"));
            painter.drawText(box,Qt::AlignCenter,badge);
            tail += w+5;
        }
        if (small) return;
        type.setPixelSize(typeSize(14));
        type.setWeight(selected || machine ? QFont::DemiBold : QFont::Medium);
        painter.setFont(type);
        painter.setPen(!isEnabled() ? detailColor() : selected && !contrast ? accent :
                       machine || hover || selected || contrast ? labelColor() : QColor("#c6d0dd"));
        const int left = x+side+10;
        const auto bounds = area(QRect(left,0,qMax(0,width()-left-tail),height()));
        painter.drawText(bounds,alignment,painter.fontMetrics().elidedText(accessibleName(),Qt::ElideRight,bounds.width()));
    }
private:
    Role kind;
    int warnings = 0;
};

// Each logo is a packaged raster, read only when the source changes.
class ProviderButton final : public QAbstractButton {
    Q_DISABLE_COPY_MOVE(ProviderButton)
    QPixmap logo;
    Dashboard::Glance::Style marks;
    int provider=-1;
    QString total,forecast;
    qint64 forecastUntil=0;
    QTimer forecastTimer;
    double remaining = -1;

public:
    ProviderButton()
    {
        forecastTimer.setSingleShot(true);
        forecastTimer.setTimerType(Qt::PreciseTimer);
        connect(&forecastTimer,&QTimer::timeout,this,[this] {
            forecast.clear();
            updateGeometry();
            update();
        });
        setCheckable(true);
        setFocusPolicy(Qt::StrongFocus);
        setSizePolicy(QSizePolicy::Expanding, QSizePolicy::Fixed);
        setCursor(Qt::PointingHandCursor);
    }
    QSize sizeHint() const override { return {0,Dashboard::typeSize(forecast.isEmpty() ? 47 : 64)}; }

    void refresh(const QString &name, const QString &tokens, const QJsonObject &quotas, const QString &tip,
                 Dashboard::Glance::Style style={})
    {
        const int i = Limits::providers().indexOf(name);
        if (text()!=name) setText(name);
        total = tokens;
        const auto quota=Limits::tightest(quotas,i);
        const int kind=name=="Grok" ? 4 : i>=0 ? Accounts::all().at(i).kind : -1;
        const int scheme=style.scheme();
        const bool gauge=style.view==Dashboard::Glance::Style::Gauge;
        if (provider!=kind || quota.left!=remaining || marks.palette!=scheme || marks.view!=style.view) {
            provider=kind;
            logo=QPixmap::fromImage(Dashboard::Glance::mark(kind,gauge ? 100 : quota.left,72,style));
        }
        marks=style;
        marks.palette=scheme;
        remaining=quota.left;
        const bool hadForecast=!forecast.isEmpty();
        const auto plan=quota.minutes ? quotas.value(Limits::key(i,quota.minutes)).toObject() : QJsonObject{};
        forecastTimer.stop();
        forecastUntil=plan.value("forecastUntil").toInteger();
        const auto time=QDateTime::currentMSecsSinceEpoch();
        forecast=forecastUntil>time/1000 && forecastUntil<=plan.value("reset").toInteger() &&
            forecastUntil<=4102444800LL ? plan.value("forecast").toString().left(64) : QString();
        if (!forecast.isEmpty()) {
            forecast=(quota.minutes==300 ? tr("5h · ") : tr("7d · "))+forecast;
            forecastTimer.start(int(qMin(qint64(86400000),forecastUntil*1000-time)));
        }
        if (hadForecast!=!forecast.isEmpty()) updateGeometry();
        setAccessibleName(name + ", " + total + (total == "No logs" ? QString() : tr(" tokens today")));
        setAccessibleDescription(tip+" "+Dashboard::Glance::caution(remaining));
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
        p.setPen(hasFocus() ? QPen(Dashboard::focusColor(),2) :
                 isChecked() ? QPen(accent) : QPen(Qt::NoPen));
        p.setBrush(isChecked() ? Dashboard::tinted(Dashboard::panelColor(),accent,12) :
                   underMouse() ? Dashboard::hoverColor() : QColor(Qt::transparent));
        p.drawRoundedRect(QRectF(rect()).adjusted(1,1,-1,-1), 8, 8);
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
        if (compact) return;
        const auto title = Accounts::base(text()) != text() ? text().section(" / ", 1) :
                           text().startsWith("API / ") ? text().mid(6) : text();
        const bool gauge=remaining>=0 && marks.view==Dashboard::Glance::Style::Gauge;
        const bool number=remaining>=0 && marks.percent;
        const int free = (std::max)(0, width() - (gauge ? 77 : 49));
        const auto caution=Dashboard::Glance::caution(remaining);
        const auto badge=(caution.isEmpty() ? QString() : QStringLiteral("! "))+
            (number ? Dashboard::Glance::percentage(remaining) : QString());
        const bool pace=!forecast.isEmpty() && forecastUntil>QDateTime::currentSecsSinceEpoch();
        const int step=Dashboard::typeSize(19);
        p.setPen(isChecked() ? accent : Dashboard::labelColor());
        p.drawText(area(QRect(41, 3, free, step)), alignment, p.fontMetrics().elidedText(title, Qt::ElideRight, free));
        font.setPixelSize(Dashboard::typeSize(12));
        if (pace) {
            p.setFont(font);
            p.setPen(caution.isEmpty() ? accent : Dashboard::warning);
            p.drawText(area(QRect(41,2+step,free,step)),alignment,
                       p.fontMetrics().elidedText(forecast,Qt::ElideRight,free));
        }
        const auto badgeWidth=badge.isEmpty() ? 0 : QFontMetrics(font).horizontalAdvance(badge)+5;
        const int row=pace ? 1+step*2 : 2+step;
        if (!badge.isEmpty()) {
            p.setFont(font);
            p.setPen(caution.isEmpty() ? Dashboard::labelColor() : Dashboard::warning);
            p.drawText(area(QRect(41+free-badgeWidth,row,badgeWidth,step)),
                       QStyle::visualAlignment(layoutDirection(),Qt::AlignTrailing|Qt::AlignVCenter),badge);
        }
        font.setWeight(QFont::Normal);
        p.setFont(font);
        p.setPen(Dashboard::detailColor());
        const auto usage = total == "No logs" ? total : total + tr(" tokens");
        const bool strip=remaining>=0 && marks.view==Dashboard::Glance::Style::LogoBar;
        p.drawText(area(QRect(41,row,free-badgeWidth,step)),alignment,
                   p.fontMetrics().elidedText(usage,Qt::ElideRight,free-badgeWidth));
        if (strip) Dashboard::Glance::bar(p,area(QRect(41,height()-5,free,3)),provider,remaining,isRightToLeft(),marks.palette);
        if (gauge) {
            const QRectF circle = area(QRect(width() - 29, mid - 10, 20, 20));
            p.setPen(QPen(Dashboard::accessibility.increaseContrast ? Dashboard::edgeColor() : QColor("#526477"), 3));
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
inline QIcon sectionIcon(int index, const QColor &active = Dashboard::activeColor())
{
    QIcon icon;
    for (const auto state : {QIcon::Off, QIcon::On}) {
        QPixmap map(48, 48);
        map.fill(Qt::transparent);
        QPainter p(&map);
        p.scale(2, 2);
        p.setRenderHint(QPainter::Antialiasing);
        p.setPen(QPen(state == QIcon::On ? active :
                      Dashboard::accessibility.increaseContrast ? QColor(Qt::white) : QColor("#b5c3d3"),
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
        case 7: { // Security & Privacy
            QPainterPath shield;
            shield.moveTo(12,2); shield.lineTo(20,5); shield.lineTo(20,10);
            shield.cubicTo(20,16,16,20,12,22);
            shield.cubicTo(8,20,4,16,4,10);
            shield.lineTo(4,5); shield.closeSubpath();
            p.drawPath(shield);
            p.drawEllipse(10,8,4,4);
            p.drawLine(12,12,12,15);
            break;
        }
        case 15: // Settings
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
        case 12: // Computer
            p.drawRoundedRect(2,4,20,13,2,2);
            p.drawLine(12,17,12,21);
            p.drawLine(7,21,17,21);
            break;
        case 13: // Read
        case 14: // Write
            if (index == 14) { p.translate(24,24); p.rotate(180); }
            p.drawLine(12,2,12,17);
            p.drawPolyline(QPolygon{{5,10},{12,17},{19,10}});
            p.drawLine(4,21,20,21);
            break;
        }
        p.end();
        map.setDevicePixelRatio(2);
        icon.addPixmap(map,QIcon::Normal,state);
    }
    return icon;
}


// Values and labels stay available as plain text at every width. Performance
// pairs system and AI readings while preserving their independent scopes.
class SummaryReading final : public QWidget {
    Q_DISABLE_COPY_MOVE(SummaryReading)
    QString title, number, note;
    QPixmap icon;
    QColor accent;
    int glyph = -1;
    bool dense = false, tight = false, separator = false;
    bool performance = false, linked = false, standalone = false;
    QList<QPair<qint64,double>> trend;
    Dashboard::Performance::TimeBuckets trendBuckets;

    void sizeReading()
    {
        const int px = performance ? (standalone ? 86 : linked ? 51 : (tight || dense ? 74 : 79)) :
                                    tight ? 44 : dense ? 56 : 66;
        setFixedHeight(Dashboard::typeSize(px));
    }

    void trace(QPainter &p,const QRect &rect) const
    {
        // Use the same whole-machine samples as the full plot. Draw gaps
        // explicitly and skip traces too narrow to convey actual change.
        if (rect.width() < Dashboard::typeSize(48) || trend.size() < 2 || number=="—") return;
        const double first = double(trend.first().first);
        const double duration = double(trend.last().first)-first;
        if (duration <= 0) return;
        double peak = 0;
        for (const auto &point : trend)
            if (std::isfinite(point.second)) peak = qMax(peak,point.second);
        if (peak <= 0) return;
        p.save();
        p.setPen(QPen(accent,1.7,Qt::SolidLine,Qt::RoundCap,Qt::RoundJoin));
        p.setBrush(Qt::NoBrush);
        QPolygonF line;
        const auto flush = [&] {
            if (line.size() > 1) p.drawPolyline(line);
            else if (!line.isEmpty()) p.drawPoint(line.first());
            line.clear();
        };
        qint64 previous = trend.first().first;
        for (const auto &[stamp,value] : trend) {
            const auto now = double(stamp);
            if (!trendBuckets.adjacent(previous,stamp)) flush();
            previous = stamp;
            if (!std::isfinite(value) || value < 0) { flush(); continue; }
            line.append(QPointF(rect.left()+rect.width()*(now-first)/duration,
                                 rect.bottom()-rect.height()*value/peak));
        }
        flush();
        p.restore();
    }

public:
    explicit SummaryReading(QWidget *parent) : QWidget(parent)
    {
        setSizePolicy(QSizePolicy::Ignored, QSizePolicy::Fixed);
    }
    QString value() const { return number; }
    QString text() const { return title + " · " + number + " · " + note; }
    void setTrend(const QList<QPair<qint64,double>> &samples,Dashboard::Performance::TimeBuckets buckets={})
    {
        if (performance && !linked && title!="Installed memory" && title!="Total memory" &&
            (trend!=samples || buckets.seconds!=trendBuckets.seconds || buckets.origin!=trendBuckets.origin)) {
            trend = samples;
            trendBuckets = buckets;
            trendBuckets.observe(int(trend.size()),[this](int i){return trend.at(i).first;});
            update();
        }
    }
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
        performance = property("performance").toBool();
        standalone = property("standalone").toBool();
        linked = objectName()=="resourceAI" || property("aiScope").toBool();
        const int metric = property("metricIndex").isValid() ? property("metricIndex").toInt() : -1;
        const auto color = performance && metric >= 0 ? Dashboard::performanceColor(metric) : Dashboard::activeColor();
        if (!performance || linked || label != title) trend.clear();
        if (performance && metric >= 2) symbol = metric == 2 ? 13 : 14;
        const auto side = Dashboard::typeSize(16);
        if (glyph != symbol || accent != color) {
            glyph = symbol;
            accent = color;
            icon = sectionIcon(glyph,accent).pixmap(QSize(side,side), devicePixelRatioF(), QIcon::Normal, QIcon::On);
        }
        title = label;
        number = value;
        note = detail;
        dense = compact;
        sizeReading();
        setAccessibleName(text());
        setFocusPolicy(performance ? Qt::TabFocus : Qt::NoFocus);
        setAccessibleDescription(performance ? tr("Press F2 for the full reading and coverage note.") : QString());
        setToolTip(Qt::convertFromPlainText(text()));
        update();
    }

protected:
    void keyPressEvent(QKeyEvent *key) override
    {
        if (key->key()==Qt::Key_F2 && key->modifiers()==Qt::NoModifier) {
            QToolTip::showText(mapToGlobal(rect().bottomLeft()),toolTip(),this);
            return;
        }
        QWidget::keyPressEvent(key);
    }
    void paintEvent(QPaintEvent *) override
    {
        QPainter painter(this);
        const int pad = width() < 175 ? 8 : performance ? 14 : 12;
        const auto area = [&](QRect r) { return QStyle::visualRect(layoutDirection(), rect(), r); };
        const auto alignment = QStyle::visualAlignment(layoutDirection(), Qt::AlignLeft | Qt::AlignVCenter);
        const int captionHeight = Dashboard::typeSize(17);
        int top = 0, bottom = height();
        if (performance) {
            const bool first = standalone || !linked, last = standalone || linked;
            painter.setRenderHint(QPainter::Antialiasing);
            painter.setPen(QPen(Dashboard::edgeColor(),1));
            painter.setBrush(Dashboard::panelColor());
            // Align the two halves on their common edge, even when the
            // layout wraps four comparisons into two columns.
            const auto box = QRectF(rect()).adjusted(.5,first ? 4.5 : -12,-.5,last ? -4.5 : 12);
            painter.drawRoundedRect(box,10,10);
            if (!first) painter.fillRect(QRect(pad,0,width()-2*pad,1),Dashboard::edgeColor());
            if (hasFocus()) {
                painter.setBrush(Qt::NoBrush);
                painter.setPen(QPen(Dashboard::focusColor(),2));
                painter.drawRoundedRect(QRectF(rect()).adjusted(2,first ? 6 : 1,-2,last ? -6 : -1),7,7);
            }
            top = first ? 12 : 5;
            bottom -= last ? 10 : 5;
        } else if (separator) {
            painter.fillRect(area(QRect(0,6,1,height()-12)), Dashboard::edgeColor());
        }
        const auto side = Dashboard::typeSize(16);
        const bool inlineAI = performance && linked && !standalone;
        if (!inlineAI) painter.drawPixmap(area(QRect(pad,top+(captionHeight-side)/2,side,side)),icon);
        const auto line = [&](const QString &text, int y, int h, int px, int inset, QFont::Weight weight, const QColor &color) {
            auto type = font();
            type.setPixelSize(Dashboard::typeSize(px));
            type.setWeight(weight);
            const auto bounds = area(QRect(pad + inset, y, qMax(0,width()-2*pad-inset), h));
            if (px>17 && weight==QFont::DemiBold && QFontMetrics(type).horizontalAdvance(text)>bounds.width())
                type.setPixelSize(Dashboard::typeSize(17));
            painter.setFont(type);
            painter.setPen(color);
            const auto elision = text.endsWith("(est.)") ? Qt::ElideMiddle : Qt::ElideRight;
            painter.drawText(bounds, alignment, painter.fontMetrics().elidedText(text, elision, bounds.width()));
        };
        const bool showNote = performance || !tight;
        if (inlineAI) {
            auto type = font();
            type.setPixelSize(Dashboard::typeSize(14));
            type.setWeight(QFont::DemiBold);
            painter.setFont(type);
            const int space = qMax(0,width()-2*pad), h = bottom-top-captionHeight;
            const int valueWidth = qMin(painter.fontMetrics().horizontalAdvance(number)+1,space*2/3);
            painter.setPen(number=="—" ? Dashboard::detailColor() : accent);
            painter.drawText(area({width()-pad-valueWidth,top,valueWidth,h}),
                QStyle::visualAlignment(layoutDirection(),Qt::AlignRight|Qt::AlignVCenter),
                painter.fontMetrics().elidedText(number,Qt::ElideRight,valueWidth));
            type.setPixelSize(Dashboard::typeSize(13));
            type.setWeight(QFont::Medium);
            painter.setFont(type);
            painter.setPen(Dashboard::labelColor());
            const int labelWidth = qMax(0,space-valueWidth-5);
            painter.drawText(area({pad,top,labelWidth,h}),alignment,
                             painter.fontMetrics().elidedText(title,Qt::ElideRight,labelWidth));
        } else {
            line(title,top,captionHeight,13,side+5,performance ? QFont::DemiBold : QFont::Medium,
                 performance ? Dashboard::labelColor() : Dashboard::detailColor());
            const int h = bottom-top-(showNote ? 2 : 1)*captionHeight;
            line(number,top+captionHeight,h,tight || dense ? 18 : performance ? 22 : 24,0,QFont::DemiBold,
                 number=="—" ? Dashboard::detailColor() : Dashboard::labelColor());
            if (performance && !linked && !trend.isEmpty()) {
                const int x = pad+painter.fontMetrics().horizontalAdvance(number)+14;
                const int amount = qMin(width()-x-pad,width()*2/5);
                trace(painter,area({width()-pad-amount,top+captionHeight+5,amount,h-10}));
            }
        }
        if (showNote) line(note,bottom-captionHeight,captionHeight,12,0,QFont::Normal,Dashboard::detailColor());
    }
};
