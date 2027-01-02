#pragma once

#include "glancepanel.h"

namespace Dashboard::Glance {
// Only reviewed, fixed documentation links are offered. No installer, shell,
// package manager or external data source is launched by enabling a widget.
inline void guides(QMenu &menu) {
    const auto add=[&menu](const QString &title,const QString &guide){
        menu.addAction(title,&menu,[guide]{
            QDesktopServices::openUrl(QUrl("https://github.com/Kit3713/AgentMeter/blob/main/docs/"+guide+".md"));
        });
    };
#ifdef Q_OS_WIN
    add(QObject::tr("PowerToys Run setup ↗"),"powertoys");
    add(QObject::tr("Windows widgets ↗"),"windows-widgets");
#elif defined(Q_OS_LINUX)
    add(QObject::tr("Linux desktop bars ↗"),"linux-widgets");
#endif
    add(QObject::tr("All widgets and integrations ↗"),"widgets");
}

class Menu final : public QMenu {
    Q_DISABLE_COPY_MOVE(Menu)
    Q_DECLARE_TR_FUNCTIONS(Menu)
    Settings current;
    struct Option { QAction *action; std::function<bool(const Settings &)> chosen; };
    QList<Option> options;
    void group(const QString &label,const QStringList &choices,
               std::function<int(const Settings &)> get,std::function<void(Settings &,int)> put) {
        auto *submenu=addMenu(label);
        auto *items=new QActionGroup(submenu);
        for (int i=0;i<choices.size();++i) {
            auto *action=submenu->addAction(choices.at(i));
            action->setCheckable(true);
            items->addAction(action);
            connect(action,&QAction::triggered,this,[this,put,i]{
                auto next=current;
                put(next,i);
                if (apply) apply(next);
            });
            options.append({action,[get,i](const Settings &s){return get(s)==i;}});
        }
    }
    QAction *toggle(const QString &label,std::function<bool&(Settings &)> field) {
        auto *action=addAction(label);
        action->setCheckable(true);
        connect(action,&QAction::triggered,this,[this,field](bool checked){
            auto next=current;
            field(next)=checked;
            if (apply) apply(next);
        });
        options.append({action,[field](Settings next){return field(next);}});
        return action;
    }
    QAction *notify=nullptr,*repeat=nullptr,*mirror=nullptr,*quiet=nullptr,*resume=nullptr;
    QMenu *snooze=nullptr;
public:
    std::function<void(const Settings &)> apply;
    std::function<void()> reload;
    QAction *status=addAction(tr("Saved readings"));
    QAction *refresh=addAction(tr("Reread saved data"));
    Menu():QMenu(tr("Widget and tray")) {
        status->setEnabled(false);
        connect(refresh,&QAction::triggered,this,[this]{if (reload) reload();});
        addSeparator();
        group(tr("Source"),scopeTitles.mid(0,3),[](const Settings &s){return scopes.indexOf(s.scope);},
              [](Settings &s,int i){s.chooseScope(scopes.at(i));});
        group(tr("Preset"),presetTitles,[](const Settings &s){return presets.indexOf(s.preset);},
              [](Settings &s,int i){s.chooseView(presets.at(i));});
        group(tr("Tray icon"),trayChoices,[](const Settings &s){return s.badge;},
              [](Settings &s,int i){s.badge=i;});
        group(tr("Allowance style"),views,[](const Settings &s){return s.marks.view;},
              [](Settings &s,int i){s.marks.view=i;});
        group(tr("Logo colors"),palettes,[](const Settings &s){return s.marks.palette;},
              [](Settings &s,int i){s.marks.palette=i;});
        toggle(tr("Show percentage with logos"),[](Settings &s)->bool&{return s.marks.percent;});
        mirror=toggle(tr("Mirror presets on every display"),[](Settings &s)->bool&{return s.copies;});
        addSeparator();
        notify=toggle(tr("Notify when an agent starts waiting"),[](Settings &s)->bool&{return s.notify;});
        repeat=toggle(tr("Remind me every 30 minutes"),[](Settings &s)->bool&{return s.repeat;});
        quiet=toggle(tr("Notify when agent activity goes quiet"),[](Settings &s)->bool&{return s.quiet;});
        toggle(tr("Hide routine banners while active"),[](Settings &s)->bool&{return s.hideActive;});
        snooze=addMenu(tr("Snooze routine banners"));
        for (int minutes:{15,60,0}) {
            auto *choice=snooze->addAction(minutes==15 ? tr("15 minutes") : minutes ? tr("1 hour") : tr("Resume now"));
            connect(choice,&QAction::triggered,this,[this,minutes] {
                auto next=current;
                next.snoozeUntil=minutes ? now()+60*minutes : 0;
                if (apply) apply(next);
            });
            if (!minutes) resume=choice;
        }
        addSeparator();
        guides(*addMenu(tr("Other widgets")));
    }
    void set(const Settings &s,const Report &report) {
        current=s;
        for (const auto &option:std::as_const(options)) option.action->setChecked(option.chosen(s));
        status->setText(s.legacy() ? tr("Custom slots · This computer") :
            (report.target.title()+" · "+report.evidence(now())).replace('&',"&&"));
        refresh->setVisible(!s.legacy());
        mirror->setEnabled(!s.legacy());
        notify->setEnabled(Watchdogs::canNotify());
        repeat->setEnabled(notify->isEnabled() && s.notify);
        quiet->setEnabled(notify->isEnabled());
        resume->setEnabled(s.snoozeUntil>now());
        snooze->setTitle(s.snoozeUntil>now() ? tr("Snoozed until %1").arg(Watchdogs::timeLabel(s.snoozeUntil)) :
                         tr("Snooze routine banners"));
    }
};

// A private copy backs the settings sheet. The tray menu is intentionally
// immediate, whereas closing this sheet without Save discards the example.
class Options final : public QWidget {
    Q_DISABLE_COPY_MOVE(Options)
    Q_DECLARE_TR_FUNCTIONS(Options)
    Settings pending;
    QComboBox *scope=new QComboBox,*view=new QComboBox,*shape=new QComboBox,
              *colors=new QComboBox,*background=new QComboBox;
    QCheckBox *numbers=new QCheckBox(tr("Show percentage with logos")),
              *mirror=new QCheckBox(tr("Mirror presets on every display")),
              *waiting=new QCheckBox(tr("Notify when an agent starts waiting")),
              *reminder=new QCheckBox(tr("Remind me every 30 minutes while waiting"));
    QCheckBox *quiet=new QCheckBox(tr("Notify when agent activity goes quiet"));
    QCheckBox *active=new QCheckBox(tr("Hide routine banners while AgentMeter is active"));
    QComboBox *snooze=new QComboBox;
    QLabel *example=new QLabel;
    void updateSample() {
        showSource(scope,pending.scope);
        view->setCurrentIndex(int(presets.indexOf(pending.preset)));
        mirror->setEnabled(!pending.legacy());
        reminder->setEnabled(waiting->isEnabled() && waiting->isChecked());
        const auto state=value();
        const int side=typeSize(36),gap=typeSize(10);
        const QSize logical((side+gap)*5,side+typeSize(16));
        QPixmap preview(logical*devicePixelRatioF());
        preview.setDevicePixelRatio(devicePixelRatioF());
        preview.fill(state.marks.dark() ? QColor("#141A22") : QColor("#F2F4F6"));
        QPainter painter(&preview);
        painter.setRenderHint(QPainter::Antialiasing);
        for (int i=0;i<5;++i) {
            const int x=i*(side+gap)+gap/2;
            const QRect rect(x,3,side,side);
            if (state.marks.view==Style::Gauge) {
                painter.setBrush(Qt::NoBrush);
                painter.setPen(QPen(edgeColor(),3));
                painter.drawEllipse(rect.adjusted(2,2,-2,-2));
                painter.setPen(QPen(activeColor(),3));
                painter.drawArc(rect.adjusted(2,2,-2,-2),90*16,-360*16*65/100);
            } else {
                const auto icon=trayLogo(i,65,state.marks);
                icon.paint(&painter,rect);
                if (state.marks.view==Style::LogoBar)
                    bar(painter,{double(x),double(side+6),double(side),4},i,65,false,state.marks.scheme());
            }
        }
        painter.end();
        example->setPixmap(preview);
        example->setMinimumHeight(logical.height());
    }
protected:
    void resizeEvent(QResizeEvent *event) override {
        QWidget::resizeEvent(event);
        // The containing tab lives in a scroll area. Grow the page rather
        // than clipping wrapped descriptions or high-DPI preview marks.
        if (layout() && layout()->hasHeightForWidth())
            setMinimumHeight(layout()->totalHeightForWidth(event->size().width()));
    }
public:
    Settings value() const {
        auto result=pending;
        result.marks={colors->currentIndex(),shape->currentIndex(),background->currentIndex(),numbers->isChecked()};
        result.notify=waiting->isChecked();
        result.repeat=reminder->isChecked();
        result.quiet=quiet->isChecked();
        result.hideActive=active->isChecked();
        if (snooze->currentIndex()>0) {
            const auto minutes=snooze->currentData().toInt();
            result.snoozeUntil=minutes ? now()+60*minutes : 0;
        }
        result.copies=mirror->isChecked();
        return result;
    }
    void displayOnly(const Settings &next) {
        pending=next;
        colors->setCurrentIndex(next.marks.palette);
        shape->setCurrentIndex(next.marks.view);
        background->setCurrentIndex(next.marks.background);
        numbers->setChecked(next.marks.percent);
        mirror->setChecked(next.copies);
        updateSample();
    }
    explicit Options(const Settings &s):pending(s) {
        auto *form=new QFormLayout(this);
        form->setRowWrapPolicy(QFormLayout::WrapLongRows);
        const auto combo=[form](QComboBox *picker,const QString &title,const QStringList &items,int index) {
            picker->setAccessibleName(title);
            picker->addItems(items);
            picker->setCurrentIndex(index);
            form->addRow(title,picker);
        };
        const auto description=[form](const QString &note) {
            auto *label=new QLabel(note);
            label->setWordWrap(true);
            label->setMinimumWidth(typeSize(320));
            form->addRow(label);
        };
        combo(scope,tr("Source"),scopeTitles,int(scopes.indexOf(s.scope)));
        combo(view,tr("Widget preset"),presetTitles,int(presets.indexOf(s.preset)));
        description(tr("Follow dashboard shows the selected machine or Fleet. Presets reread saved data every 30 seconds. Custom slots show this computer only."));
        mirror->setChecked(s.copies);
        form->addRow(mirror);
        combo(shape,tr("Allowance style"),views,s.marks.view);
        combo(colors,tr("Logo colors"),palettes,s.marks.palette);
        combo(background,tr("Tray background"),{tr("Automatic"),tr("Dark"),tr("Light")},s.marks.background);
        numbers->setChecked(s.marks.percent);
        form->addRow(numbers);
        example->setAccessibleName(tr("Five allowance icons with 65% remaining"));
        form->addRow(tr("Example · 65% left"),example);
        waiting->setChecked(s.notify);
        reminder->setChecked(s.repeat);
        waiting->setEnabled(Watchdogs::canNotify());
        form->addRow(waiting);
        form->addRow(reminder);
        quiet->setChecked(s.quiet);
        quiet->setEnabled(waiting->isEnabled());
        active->setChecked(s.hideActive);
        form->addRow(quiet);
        form->addRow(active);
        snooze->addItem(s.snoozeUntil>now() ? tr("Until %1").arg(Watchdogs::timeLabel(s.snoozeUntil)) : tr("Off"));
        snooze->addItem(tr("15 minutes"),15);
        snooze->addItem(tr("1 hour"),60);
        if (s.snoozeUntil>now()) snooze->addItem(tr("Resume now"),0);
        form->addRow(tr("Snooze routine banners"),snooze);
        description(tr("A quiet alert needs a minute of activity and two idle samples. This cannot confirm completion. Snoozing leaves timers and security warnings on."));
        description(waiting->isEnabled() ?
            tr("A new wait requires a current reading with no waits first. Waiting alerts are at least 15 minutes apart.") :
            tr("This desktop does not offer tray notifications."));
        auto *integrations=new QPushButton(tr("Other widgets and setup guides"));
        auto *menu=new QMenu(integrations);
        guides(*menu);
        integrations->setMenu(menu);
        form->addRow(integrations);
        connect(scope,&QComboBox::activated,this,[this](int i){pending.chooseScope(scopes.at(i));updateSample();});
        connect(view,&QComboBox::activated,this,[this](int i){pending.chooseView(presets.at(i));updateSample();});
        for (auto *picker:{shape,colors,background}) connect(picker,&QComboBox::currentIndexChanged,this,&Options::updateSample);
        for (auto *choice:{numbers,waiting}) connect(choice,&QCheckBox::toggled,this,&Options::updateSample);
        updateSample();
    }
};
} // namespace Dashboard::Glance
