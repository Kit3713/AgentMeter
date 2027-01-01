#pragma once

#include "diagnosticwidgets.h"
#include <QtWidgets>

namespace Dashboard::PrivacySettings {

// Map categories only. No report supplies a URI, executable, argument or
// clickable link. A successful launch is never evidence of a permission.
struct Target {
    QString uri;
    QString program;
    QStringList arguments;
    QString route;
    bool available() const { return !uri.isEmpty() || !program.isEmpty(); }
};

inline Target target(const QString &platform, const QString &category, const QString &desktop = {})
{
    // https://learn.microsoft.com/windows/apps/develop/launch/launch-settings
    if (platform == "Windows") {
        static const QMap<QString,QPair<QString,QString>> pages = {
            {"privacy",{"ms-settings:privacy",QObject::tr("Privacy")}},
            {"camera",{"ms-settings:privacy-webcam",QObject::tr("Camera")}},
            {"microphone",{"ms-settings:privacy-microphone",QObject::tr("Microphone")}},
            {"screen",{"ms-settings:privacy-graphicscaptureprogrammatic",QObject::tr("Screen capture")}},
            {"files",{"ms-settings:privacy-broadfilesystemaccess",QObject::tr("File system")}},
            {"applications",{"ms-settings:appsfeatures",QObject::tr("Installed apps")}}
        };
        const auto page = pages.value(category);
        if (!page.first.isEmpty())
            return {page.first,{},{},QObject::tr("Windows Settings · Search for %1").arg(page.second)};
    }
    if (platform != "Linux") return {};
    const bool apps = category == "applications" || category == "files";
    if (!apps && category != "privacy" && category != "camera" && category != "microphone" &&
        category != "screen" && category != "local-network") return {};
    // Use the desktop's own Settings launcher only. An unknown desktop or a
    // headless session gets instructions instead of a guessed command.
    // https://gitlab.gnome.org/GNOME/gnome-control-center/-/tree/main/panels
    // https://invent.kde.org/plasma/systemsettings/-/blob/master/app/systemsettings.desktop
    const auto sessions = desktop.toLower().split(':');
    if (sessions.contains("gnome"))
        return {{},"/usr/bin/gnome-control-center",{apps ? "applications" : "privacy"},
                apps ? QObject::tr("Settings → Apps") : QObject::tr("Settings → Privacy & Security")};
    if (sessions.contains("kde"))
        return {{},"/usr/bin/systemsettings",{},QObject::tr("System Settings · Search for permissions")};
    return {{},{},{},QObject::tr("Review application permissions in your desktop settings.")};
}

inline Target localTarget(const QString &platform,const QString &category)
{
#ifdef Q_OS_WIN
    if (platform=="Windows") return target(platform,category);
#elif defined(Q_OS_LINUX)
    const auto plugin = QGuiApplication::platformName();
    if (platform=="Linux" && (plugin=="xcb" || plugin.startsWith("wayland"))) {
        auto item=target(platform,category,qEnvironmentVariable("XDG_CURRENT_DESKTOP"));
        if (!item.program.isEmpty() && !QFileInfo(item.program).isExecutable()) item.program.clear();
        return item;
    }
#else
    Q_UNUSED(platform);
    Q_UNUSED(category);
#endif
    return {};
}

inline bool review(const QString &platform,const QString &category)
{
    const auto target=localTarget(platform,category);
    if (!target.uri.isEmpty()) return QDesktopServices::openUrl(QUrl(target.uri));
    if (target.program.isEmpty()) return false;
    // Do not inject AppImage libraries or plug-ins into the desktop's copy
    // of Settings. There is no shell and no search in the current directory.
    auto environment=QProcessEnvironment::systemEnvironment();
    for (const auto key : {"LD_LIBRARY_PATH","LD_PRELOAD","QT_PLUGIN_PATH","QT_QPA_PLATFORM_PLUGIN_PATH",
                           "QML2_IMPORT_PATH","QML_IMPORT_PATH","APPDIR","APPIMAGE"}) environment.remove(key);
    QProcess process;
    process.setProgram(target.program);
    process.setArguments(target.arguments);
    process.setProcessEnvironment(environment);
    process.setWorkingDirectory("/");
    return process.startDetached();
}

// Native list navigation and item descriptions stay available to screen
// readers. A visible selection marker accompanies the change in colour.
class ToolDelegate final : public QStyledItemDelegate {
    Q_DISABLE_COPY_MOVE(ToolDelegate)
public:
    using QStyledItemDelegate::QStyledItemDelegate;
    QSize sizeHint(const QStyleOptionViewItem &,const QModelIndex &) const override
    {
        return {0,typeSize(58)};
    }
    void paint(QPainter *p,const QStyleOptionViewItem &option,const QModelIndex &item) const override
    {
        p->save();
        p->setRenderHint(QPainter::Antialiasing);
        const bool selected=option.state & QStyle::State_Selected;
        const bool focus=option.state & QStyle::State_HasFocus;
        const auto accent=activeColor();
        const auto box=option.rect.adjusted(2,2,-2,-2);
        const auto area=[&](QRect r){return QStyle::visualRect(option.direction,box,r.translated(box.topLeft()));};
        const auto align=QStyle::visualAlignment(option.direction,Qt::AlignLeft|Qt::AlignVCenter);
        p->setPen(focus ? QPen(focusColor(),2) : QPen(Qt::NoPen));
        p->setBrush(selected ? tinted(panelColor(),accent,14) :
                    (option.state & QStyle::State_MouseOver) ? hoverColor() : QColor(Qt::transparent));
        p->drawRoundedRect(box,8,8);
        const int middle=box.height()/2;
        if (selected) {
            p->setBrush(accent);
            p->setPen(Qt::NoPen);
            p->drawRoundedRect(area({3,middle-10,3,20}),1.5,1.5);
        }
        const int side=typeSize(23);
        const auto mark=area({13,middle-side/2,side,side});
        const auto icon=item.data(Qt::DecorationRole).value<QIcon>();
        if (!icon.isNull()) icon.paint(p,mark);
        else {
            p->setPen(Qt::NoPen);
            p->setBrush(tinted(panelColor(),detailColor(),18));
            p->drawRoundedRect(mark,5,5);
            p->setPen(labelColor());
            p->drawText(mark,Qt::AlignCenter,item.data().toString().left(1).toUpper());
        }
        auto font=option.font;
        const int left=13+side+10;
        const int space=qMax(0,box.width()-left-10);
        const auto draw=[&](const QString &s,int y,int size,const QColor &color,QFont::Weight weight) {
            font.setPixelSize(typeSize(size));
            font.setWeight(weight);
            p->setFont(font);
            p->setPen(color);
            p->drawText(area({left,y,space,typeSize(19)}),align,p->fontMetrics().elidedText(s,Qt::ElideRight,space));
        };
        draw(item.data().toString(),middle-typeSize(19),14,selected ? accent : labelColor(),QFont::DemiBold);
        draw(item.data(Qt::UserRole).toString(),middle,13,
             item.data(Qt::UserRole+1).toBool() ? warning : detailColor(),QFont::Normal);
        p->restore();
    }
};

} // namespace Dashboard::PrivacySettings

namespace Dashboard {

class PrivacyReport final : public QWidget {
    Q_DISABLE_COPY_MOVE(PrivacyReport)
    Q_DECLARE_TR_FUNCTIONS(PrivacyReport)
    const bool remote;
    const bool historical;
    const QString platform;
    QListWidget *apps = new QListWidget(this);
    QComboBox *compact = new QComboBox(this);
    QHBoxLayout *columns = new QHBoxLayout;
    QWidget *detail = nullptr;
    QList<QJsonObject> items;
    QSet<QString> expanded;

    void fit()
    {
        const bool small = width() < typeSize(715);
        const bool multiple = items.size() > 1;
        const bool focused = apps->hasFocus() || compact->hasFocus();
        apps->setVisible(multiple && !small);
        compact->setVisible(multiple && small);
        if (focused && multiple) (small ? static_cast<QWidget *>(compact) : apps)->setFocus();
    }
    void resizeEvent(QResizeEvent *event) override
    {
        QWidget::resizeEvent(event);
        fit();
    }

    // A disclosure may open in an already crowded scroll area. Preserve
    // every wrapped line so the page scrolls instead of clipping evidence.
    bool eventFilter(QObject *object,QEvent *event) override
    {
        const auto *resize = event->type()==QEvent::Resize ? static_cast<QResizeEvent *>(event) : nullptr;
        if (event->type()==QEvent::Show || (resize && resize->oldSize().width()!=resize->size().width())) {
            auto *field=qobject_cast<QLabel *>(object);
            if (field && field->width()>0 && field->wordWrap() && !field->text().isEmpty()) {
                // heightForWidth honours the previous minimum. Clear it
                // when widening so short notes return to a single line.
                field->setMinimumHeight(0);
                const int required=field->heightForWidth(field->width());
                if (required>0) field->setMinimumHeight(required);
            }
        }
        return QWidget::eventFilter(object,event);
    }

    QLabel *reading(QVBoxLayout *rows,const QJsonObject &row)
    {
        using namespace Diagnostics;
        const auto name = row.value("title").toString();
        if (name.isEmpty()) return nullptr;
        const auto value = row.value("value").toString();
        const auto state = row.value("state").toString();
        auto *line = new QHBoxLayout;
        line->setSpacing(12);
        auto *caption = title(name,14);
        line->addWidget(caption,2,Qt::AlignTop);
        auto *measurement = label(value.isEmpty() ? tr("Unknown") : value,"privacyValue");
        const auto highlight = !historical && (state=="review" || state=="ask") ? warning : labelColor();
        measurement->setStyleSheet("QLabel {color:"+highlight.name()+";font-weight:500;} "
            "QLabel:focus {color:"+focusColor().name()+";text-decoration:underline;}");
        measurement->setAccessibleName(name+" · "+measurement->text());
        line->addWidget(measurement,3,Qt::AlignTop);
        rows->addLayout(line);
        const auto note = row.value("note").toString();
        if (!note.isEmpty()) {
            rows->addWidget(label(note));
            measurement->setAccessibleDescription(note);
        }

        const auto category = row.value("control").toString();
        if (remote || historical || category.isEmpty()) return measurement;
        const auto target = PrivacySettings::localTarget(platform,category);
        if (target.route.isEmpty()) return measurement;
        auto *route = label(target.route,"privacyManualRoute");
        if (target.available()) {
            auto *button = action("privacySettingAction",tr("Open Settings"));
            button->setAccessibleName(tr("Open Settings · %1").arg(target.route));
            button->setToolTip(tr("Opens Settings on this computer. You decide whether to change access."));
            rows->addWidget(button,0,Qt::AlignLeading);
            connect(button,&QPushButton::clicked,this,[this,category,route,target] {
                if (isVisible() && !remote && !historical && !PrivacySettings::review(platform,category)) {
                    route->setText(tr("Couldn’t open Settings. %1").arg(target.route));
                    route->setStyleSheet("color:"+warning.name()+";");
                }
            });
        }
        rows->addWidget(route);
        return measurement;
    }

    void select(int index)
    {
        if (index < 0 || index >= items.size()) return;
        const QSignalBlocker quietList(apps), quietChooser(compact);
        apps->setCurrentRow(index);
        compact->setCurrentIndex(index);
        const auto app = items.at(index);
        if (detail) {
            columns->removeWidget(detail);
            delete detail;
        }
        detail = new QWidget;
        detail->setSizePolicy(QSizePolicy::Ignored,QSizePolicy::Preferred);
        detail->setObjectName("privacyDetails");
        auto *body = new QVBoxLayout(detail);
        body->setSizeConstraint(QLayout::SetMinimumSize);
        body->setContentsMargins(0,0,0,0);
        body->setSpacing(8);
        const auto name = app.value("name").toString();
        const auto version = app.value("version").toString();
        auto *heading = Diagnostics::title(name+(version.isEmpty() ? QString() : "  ·  "+version),19);
        heading->setObjectName("privacyToolName");
        auto *headingRow = new QHBoxLayout;
        headingRow->addWidget(heading,1);
        auto *jump = Diagnostics::action("privacyReview",tr("Show review"));
        headingRow->addWidget(jump);
        body->addLayout(headingRow);
        QStringList facts;
        if (historical) facts << tr("Historical report");
        const auto status = app.value("status").toString();
        if (!historical && !status.isEmpty()) facts << status;
        const auto summary = app.value("summary").toString();
        if (!summary.isEmpty() && summary!=status) facts << summary;
        if (!facts.isEmpty()) body->addWidget(Diagnostics::label(facts.join(" · "),"privacyToolSummary"));

        // Scope each disclosure to the selected tool. Selecting another
        // tool operates on the already authorised report, with no query.
        bool hasSections = false;
        QList<QPair<QAbstractButton *,QLabel *>> targets;
        for (const QJsonValue entry : app.value("sections").toArray()) {
            const auto section = entry.toObject();
            const auto id = section.value("id").toString();
            const auto title = section.value("title").toString();
            if ((id!="settings" && id!="activity" && id!="permissions") || title.isEmpty()) continue;
            const auto key = "privacy-"+QString::number(index)+"-"+id;
            const auto data = section.value("rows").toArray();
            int reviews = 0;
            if (!historical) for (const QJsonValue item : data)
                if (item["state"]=="review") ++reviews;
            auto *group = Diagnostics::group(body);
            auto *rows = Diagnostics::disclosure(group,expanded,key,title,section.value("note").toString(),
                reviews ? tr("%1 to review").arg(QLocale().toString(reviews)) : QString(), "warning");
            auto *toggle = group->parentWidget()->findChild<QAbstractButton *>(key);
            for (const QJsonValue item : data) {
                auto *value = reading(rows,item.toObject());
                if (!historical && item["state"]=="review" && value && toggle) {
                    value->setFocusPolicy(Qt::ClickFocus);
                    targets.append({toggle,value});
                }
            }
            if (data.isEmpty()) rows->addWidget(Diagnostics::label(tr("No readings for this category.")));
            hasSections = true;
        }
        jump->setVisible(!targets.isEmpty());
        if (targets.size()>1) jump->setText(tr("Next review"));
        connect(jump,&QPushButton::clicked,jump,[targets,position=0]() mutable {
            if (targets.isEmpty()) return;
            const auto target=targets.at(position);
            position=(position+1)%targets.size();
            target.first->setChecked(true);
            auto *field=target.second;
            // Let the disclosure settle before scrolling to its value.
            QTimer::singleShot(0,field,[field] {
                field->setFocus(Qt::ShortcutFocusReason);
                for (auto *p=field->parentWidget();p;p=p->parentWidget())
                    if (auto *view=qobject_cast<QScrollArea *>(p)) view->ensureWidgetVisible(field,8,typeSize(55));
            });
        });
        if (!hasSections) body->addWidget(Diagnostics::label(tr("No detailed observations for this tool.")));
        for (auto *field : detail->findChildren<QLabel *>()) field->installEventFilter(this);
        columns->addWidget(detail,1,Qt::AlignTop);
        detail->show();
    }
public:
    QString selectedTool() const { return compact->currentData().toString(); }
    void setSelectedTool(const QString &key)
    {
        const auto index = compact->findData(key);
        if (index >= 0) compact->setCurrentIndex(index);
    }
    void restoreSelection(const PrivacyReport &previous)
    {
        // On refresh an app may move or disappear. Carry disclosure state
        // over by app ID instead of applying it to the same row number.
        const auto index=compact->findData(previous.selectedTool());
        if (index<0) return;
        const auto prior=previous.compact->currentIndex();
        for (const auto *section : {"settings","activity","permissions"}) {
            const auto key=[section](int row) {return "privacy-"+QString::number(row)+"-"+section;};
            if (previous.expanded.contains(key(prior))) expanded.insert(key(index));
            else expanded.remove(key(index));
        }
        select(index);
    }
    PrivacyReport(QWidget *parent, const QJsonObject &privacy, bool isRemote)
        : QWidget(parent), remote(isRemote),
          historical(privacy.value("historical").toBool() || privacy.value("state")=="historical"),
          platform(privacy.value("platform").toString())
    {
        setObjectName("privacyReport");
        setAccessibleName(tr("Privacy & permissions"));
        setSizePolicy(QSizePolicy::Expanding,QSizePolicy::Preferred);
        auto *body = new QVBoxLayout(this);
        body->setSizeConstraint(QLayout::SetMinimumSize);
        body->setContentsMargins(0,0,0,0);
        body->setSpacing(10);
        body->setAlignment(Qt::AlignTop);
        compact->setObjectName("privacyPicker");
        compact->setSizePolicy(QSizePolicy::Ignored,QSizePolicy::Fixed);
        compact->setAccessibleName(tr("AI tool to review"));
        body->addWidget(compact);
        body->addLayout(columns);
        columns->setSpacing(16);
        apps->setObjectName("privacyApps");
        apps->setAccessibleName(compact->accessibleName());
        apps->setFrameShape(QFrame::NoFrame);
        apps->setMouseTracking(true);
        apps->setHorizontalScrollBarPolicy(Qt::ScrollBarAlwaysOff);
        apps->setVerticalScrollMode(QAbstractItemView::ScrollPerPixel);
        apps->setItemDelegate(new PrivacySettings::ToolDelegate(apps));
        apps->setStyleSheet("QListWidget#privacyApps {background:"+panelColor().name()+
                            ";border:1px solid "+edgeColor().name()+";border-radius:10px;padding:4px;}");
        columns->addWidget(apps,0,Qt::AlignTop);
        const auto all = privacy.value("detailed").toBool() ? privacy.value("apps").toArray() : QJsonArray();
        for (const QJsonValue raw : all) {
            const auto app = raw.toObject();
            const auto key = app.value("id").toString();
            const auto name = app.value("name").toString();
            if (key.isEmpty() || name.isEmpty() || compact->findData(key)>=0) continue;
            const auto status = historical ? tr("Last seen") : app.value("status").toString();
            const auto summary = app.value("summary").toString();
            QStringList description{name,status,summary};
            description.removeAll(QString());
            auto *item = new QListWidgetItem(name,apps);
            if (key=="claude" || key=="codex" || key=="antigravity" || key=="gemini" || key=="grok")
                item->setIcon(QIcon(":/icons/"+key+".png"));
            item->setData(Qt::UserRole,status.isEmpty() ? summary : status);
            item->setData(Qt::UserRole+1,!historical && app.value("state")=="review");
            item->setData(Qt::AccessibleTextRole,description.join(" · "));
            item->setToolTip(Qt::convertFromPlainText(description.join(" · ")));
            compact->addItem(item->icon(),name,key);
            const auto sections = app.value("sections").toArray();
            if (!sections.isEmpty() && sections.first()["rows"].toArray().size()<=5)
                expanded.insert("privacy-"+QString::number(items.size())+"-"+
                                sections.first().toObject().value("id").toString());
            items.append(app);
        }
        // Leave the list shrinkable until resizeEvent swaps in the compact
        // picker. A fixed list width can block the change at large text sizes.
        apps->setSizePolicy(QSizePolicy::Preferred,QSizePolicy::Fixed);
        apps->setMaximumWidth(typeSize(226));
        apps->setFixedHeight(typeSize(58)*qMin(7,int(items.size()))+10);
        connect(apps,&QListWidget::currentRowChanged,this,&PrivacyReport::select);
        connect(compact,&QComboBox::currentIndexChanged,this,&PrivacyReport::select);
        if (!items.isEmpty()) select(0);
        auto note = privacy.value("note").toString();
        if (note.isEmpty() && items.isEmpty())
            note = remote ? tr("No permission observations from the selected computer.") :
                            tr("No local permission observations.");
        if (!note.isEmpty()) {
            auto *notice = Diagnostics::label(note,"privacyNotice");
            notice->installEventFilter(this);
            body->addWidget(notice);
        }
        fit();
    }
};

} // namespace Dashboard
