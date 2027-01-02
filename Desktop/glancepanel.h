#pragma once

#include "glance.h"

namespace Dashboard::Glance {

// Native picker controls surround a single custom-painted, read-only summary.
// The same plain-text readings are available to screen readers and tooltips.
class Readout final : public QWidget {
    Q_DISABLE_COPY_MOVE(Readout)
    Q_DECLARE_TR_FUNCTIONS(Readout)
    Report report;
    Style style;
    int offset=0;
    static constexpr int pageSize=6;
    bool plans() const {return report.target.preset=="quota";}
    int count() const {return int(report.quotas.size());}
    QString reset(const Limit &limit) const {
        if (!limit.reset) return limit.period();
        return tr("%1 · resets %2").arg(limit.period(),Watchdogs::timeLabel(limit.reset));
    }
    QStringList readings(qint64 time) const {
        QStringList parts{report.target.title(),report.evidence(time)};
        if (!report.current(time) || !plans() || !count()) parts<<report.headline(time);
        if (!report.current(time)) return parts;
        if (!plans() && !report.detail.isEmpty()) parts<<report.detail;
        if (plans()) {
            for (const auto &q:report.quotas)
                parts<<q.label+" · "+percentage(q.left)+" · "+reset(q)+
                    (q.forecast.isEmpty() ? QString() : " · "+q.forecast);
        } else {
            for (const auto &row:report.metrics) parts<<row.label+" · "+row.text;
        }
        return parts;
    }
    QRect place(int x,int y,int w,int h) const {
        return QStyle::visualRect(layoutDirection(),rect(),QRect(x,y,qMax(0,w),h));
    }
    void line(QPainter &p,const QRect &area,const QString &s,int size,const QColor &color,
              QFont::Weight weight=QFont::Normal,bool trailing=false) const {
        auto font=this->font();
        font.setPixelSize(typeSize(size));
        font.setWeight(weight);
        p.setFont(font);
        p.setPen(color);
        const auto align=QStyle::visualAlignment(layoutDirection(),trailing ? Qt::AlignTrailing:Qt::AlignLeading);
        p.drawText(area,align|Qt::AlignVCenter,p.fontMetrics().elidedText(s,Qt::ElideRight,area.width()));
    }
    void plan(QPainter &p,const Limit &q,int y) const {
        const int side=typeSize(32),inset=typeSize(10),row=typeSize(60);
        const int start=side+2*inset,w=width()-start-inset;
        const auto badge=place(inset,y+(row-typeSize(6)-side)/2,side,side);
        p.setPen(Qt::NoPen);
        p.setBrush(panelColor());
        p.drawRoundedRect(place(0,y,width(),row-typeSize(5)),typeSize(8),typeSize(8));
        if (style.view==Style::Gauge) {
            const QRectF dial=badge.adjusted(2,2,-2,-2);
            p.setPen(QPen(edgeColor(),typeSize(3)));
            p.setBrush(Qt::NoBrush);
            p.drawEllipse(dial);
            if (q.left>0) {
                p.setPen(QPen(activeColor(),typeSize(3),Qt::SolidLine,Qt::RoundCap));
                p.drawArc(dial,90*16,-qRound(q.left*57.6));
            }
        } else {
            const int px=qBound(12,qRound(side*devicePixelRatioF()),256);
            p.drawImage(badge,mark(q.provider,q.left,px,style));
        }
        const auto alert=caution(q.left);
        const bool numeric=style.percent || style.view==Style::Gauge;
        const auto value=numeric ? (alert.isEmpty() ? QString() : "! ")+percentage(q.left) : alert;
        const auto suffix=value.isEmpty() ? 0 : typeSize(62);
        const bool strip=style.view==Style::LogoBar;
        QFont small=font();
        small.setPixelSize(typeSize(13));
        small.setWeight(QFont::DemiBold);
        const int forecastWidth=q.forecast.isEmpty() ? 0 :
            qMin(w/2,QFontMetrics(small).horizontalAdvance(q.forecast)+typeSize(8));
        line(p,place(start,y+typeSize(3),w-forecastWidth,typeSize(19)),q.label,14,labelColor(),QFont::DemiBold);
        if (forecastWidth)
            line(p,place(width()-inset-forecastWidth,y+typeSize(3),forecastWidth,typeSize(19)),
                 q.forecast,13,activeColor(),QFont::DemiBold,true);
        if (suffix)
            line(p,place(width()-inset-suffix,y+typeSize(strip ? 35 : 23),suffix,typeSize(17)),
                 value,13,alert.isEmpty() ? labelColor() : warning,QFont::Bold,true);
        line(p,place(start,y+typeSize(strip ? 19 : 23),w-(strip ? 0 : suffix),typeSize(17)),reset(q),12,detailColor());
        if (strip)
            bar(p,place(start,y+typeSize(41),w-suffix,typeSize(5)),q.provider,q.left,isRightToLeft(),style.scheme());
    }
protected:
    void paintEvent(QPaintEvent *) override {
        const auto time=now();
        QPainter p(this);
        p.setRenderHint(QPainter::Antialiasing);
        p.setRenderHint(QPainter::SmoothPixmapTransform);
        const int pad=typeSize(4),w=width()-pad*2;
        const bool valid=report.current(time);
        const auto color=valid && report.state=="fresh" ? activeColor() : warning;
        line(p,place(pad,0,w,typeSize(19)),report.target.title(),14,labelColor(),QFont::DemiBold);
        line(p,place(pad,typeSize(21),w,typeSize(18)),report.evidence(time),12,color);
        if (plans() && valid && count()) {
            for (int i=0;i<pageSize && i+offset<count();++i)
                plan(p,report.quotas.at(i+offset),typeSize(46)+i*typeSize(60));
            return;
        }
        const auto headline=plans() && valid ? tr("No current allowance") : report.headline(time);
        line(p,place(pad,typeSize(47),w,typeSize(29)),headline,19,labelColor(),QFont::DemiBold);
        if (!valid || report.metrics.isEmpty() || plans()) {
            line(p,place(pad,typeSize(77),w,typeSize(20)),valid && !report.detail.isEmpty() ? report.detail :
                 tr("Only saved readings are shown."),13,detailColor());
            return;
        }
        const int gap=typeSize(6),col=(width()-gap)/2;
        for (int i=0;i<report.metrics.size();++i) {
            const auto &row=report.metrics.at(i);
            const int x=(i%2)*(col+gap),y=typeSize(82)+(i/2)*typeSize(63);
            const int room=i%2==0 && i+1==report.metrics.size() ? width() : col;
            p.setBrush(panelColor());
            p.setPen(Qt::NoPen);
            p.drawRoundedRect(place(x,y,room,typeSize(57)),typeSize(8),typeSize(8));
            const int inset=typeSize(9);
            line(p,place(x+inset,y+typeSize(5),room-2*inset,typeSize(19)),row.label,12,detailColor());
            const bool allowance=row.id=="quota.left" && !report.quotas.isEmpty();
            const bool attention=((row.id=="agents.waiting" || row.id=="timers.expired") && row.value>0) ||
                (allowance && !caution(row.value).isEmpty());
            if (allowance)
                bar(p,place(x+inset,y+typeSize(49),room-2*inset,typeSize(4)),
                    report.tightest(-1,time).provider,row.value,isRightToLeft(),style.scheme());
            line(p,place(x+inset,y+typeSize(23),room-2*inset,typeSize(26)),row.text,17,
                 attention ? warning : labelColor(),QFont::DemiBold);
        }
    }
public:
    Readout() {
        setObjectName("glanceReadout");
        setSizePolicy(QSizePolicy::Expanding,QSizePolicy::Fixed);
    }
    int pages() const {return plans() && report.current(now()) ? (count()+pageSize-1)/pageSize : 0;}
    int page() const {return offset/pageSize+1;}
    void advance() {if (pages()>1) {offset=(offset+pageSize)%int(pages()*pageSize);set(report,style);}}
    void set(const Report &next,const Style &marks) {
        if (!(next.target==report.target)) offset=0;
        report=next;
        style=marks;
        if (offset>=count()) offset=0;
        const auto time=now();
        int h=typeSize(102);
        if (report.current(time)) {
            if (plans() && count()) h=typeSize(46)+typeSize(60)*qMin(pageSize,count()-offset);
            else if (!plans() && !report.metrics.isEmpty()) h=typeSize(82)+typeSize(63)*((int(report.metrics.size())+1)/2);
        }
        setFixedHeight(h);
        const auto summary=readings(time);
        setAccessibleName(summary.value(0)+" · "+summary.value(1));
        setAccessibleDescription(summary.mid(2).join(". "));
        setToolTip(Qt::convertFromPlainText(summary.join("\n")));
        update();
    }
};

class Panel final : public QWidget {
    Q_DISABLE_COPY_MOVE(Panel)
    Q_DECLARE_TR_FUNCTIONS(Panel)
    QComboBox *scope=new QComboBox;
    QComboBox *preset=new QComboBox;
    QPushButton *more=new QPushButton;
    Readout *content=new Readout;
    void pageLabel() {
        more->setVisible(content->isVisibleTo(this) && content->pages()>1);
        more->setText(tr("Next plans · %1 of %2").arg(content->page()).arg(content->pages()));
    }
public:
    std::function<void(QString)> changeScope,changeView;
    Panel() {
        setObjectName("glancePanel");
        auto *layout=new QVBoxLayout(this);
        layout->setContentsMargins(0,0,0,0);
        layout->setSpacing(typeSize(8));
        auto *row=new QHBoxLayout;
        row->setSpacing(typeSize(6));
        scope->setObjectName("glanceScope");
        scope->setAccessibleName(tr("Widget and tray source"));
        scope->addItems(scopeTitles.mid(0,3));
        preset->setObjectName("glancePreset");
        preset->setAccessibleName(tr("Widget readings"));
        preset->addItems(presetTitles);
        for (auto *picker:{scope,preset}) {
            picker->setSizePolicy(QSizePolicy::Ignored,QSizePolicy::Fixed);
            picker->setMinimumWidth(typeSize(92));
            picker->setSizeAdjustPolicy(QComboBox::AdjustToMinimumContentsLengthWithIcon);
            row->addWidget(picker,1);
        }
        layout->addLayout(row);
        layout->addWidget(content);
        layout->addWidget(more);
        connect(more,&QPushButton::clicked,this,[this]{content->advance();pageLabel();});
        connect(scope,&QComboBox::activated,this,[this](int index){if (changeScope) changeScope(scopes.value(index));});
        connect(preset,&QComboBox::activated,this,[this](int index){if (changeView) changeView(presets.value(index));});
    }
    void set(const Report &data,const Settings &settings) {
        int longest=0;
        for (auto *picker:{scope,preset})
            for (int i=0;i<picker->count();++i)
                longest=qMax(longest,picker->fontMetrics().horizontalAdvance(picker->itemText(i)));
        setMinimumWidth(qMax(typeSize(366),2*longest+typeSize(112)));
        preset->setCurrentIndex(int(presets.indexOf(settings.preset)));
        showSource(scope,settings.scope);
        scope->setToolTip(tr("Follow dashboard tracks the selected computer or the Fleet overview. Custom slots are local."));
        preset->setToolTip(preset->currentText());
        content->setVisible(!settings.legacy());
        content->set(data,settings.marks);
        pageLabel();
    }
};

// Copies reuse the same report and never start their own reader. Desktop
// compositors can choose to ignore placement or always-on-top hints.
class Copies final : public QObject {
    Q_DISABLE_COPY_MOVE(Copies)
    QHash<QScreen *,QPointer<Panel>> panels;
public:
    Copies() {
        connect(qApp,&QGuiApplication::screenRemoved,this,[this](QScreen *screen){
            if (auto *panel=panels.take(screen).data()) panel->deleteLater();
        });
    }
    ~Copies() override {clear();}
    void clear() {
        for (const auto &panel:std::as_const(panels)) if (panel) {
            panel->hide();
            panel->deleteLater();
        }
        panels.clear();
    }
    void sync(QWidget &owner,Panel &prototype,const Report &data,const Settings &settings) {
        if (!settings.copies || settings.legacy() || !owner.isVisible()) {clear();return;}
        const auto screens=QGuiApplication::screens();
        for (auto *screen:screens) {
            if (screen==owner.screen()) {
                if (auto *item=panels.take(screen).data()) {item->hide();item->deleteLater();}
                continue;
            }
            auto &item=panels[screen];
            const bool added=!item;
            if (added) {
                item=new Panel;
                item->setWindowTitle(tr("AgentMeter · Mirror"));
                item->setWindowFlags(Qt::Tool | Qt::WindowTitleHint | Qt::CustomizeWindowHint);
                item->setAttribute(Qt::WA_ShowWithoutActivating);
                item->setContentsMargins(12,10,12,10);
                item->layout()->setSizeConstraint(QLayout::SetFixedSize);
                item->changeScope=prototype.changeScope;
                item->changeView=prototype.changeView;
                item->setScreen(screen);
            }
            item->setWindowOpacity(owner.windowOpacity());
            const bool top=owner.windowFlags().testFlag(Qt::WindowStaysOnTopHint);
            item->setWindowFlag(Qt::WindowStaysOnTopHint,top);
            item->set(data,settings);
            item->adjustSize();
            if (added) {
                const auto area=screen->availableGeometry();
                item->move(area.right()-item->width()-14,area.top()+14);
            }
            if (!item->isVisible()) item->show();
        }
    }
};
} // namespace Dashboard::Glance
