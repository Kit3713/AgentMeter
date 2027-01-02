#pragma once

#include "glance.h"

namespace Dashboard::Glance {
// Presentation and notification controls never travel with a layout. Only
// names and display choices are stored here, never measurements or aliases.
inline const QStringList metricIDs{
    "tokens","fresh-input-total","cache-hit","tokens-per-minute","ai-cpu","ai-memory",
    "ai-reads","ai-writes","ai-processes","output","active-minutes","peak-minute","cache-writes",
    "thinking","records","long-input","codex-left","claude-left","ag-gemini-left","ag-claude-left",
    "busy-agents","recent-agents","linked-gpu","worker-gpu","system-gpu","active-estimate","api-cost",
    "terminal-jobs","subagents","fresh-input","cache-reads","previous-hour","disk-reads","disk-writes",
    "direct-writes","child-writes"};
inline const QStringList iconIDs{"dial","ai-cpu","cache-hit","codex","claude","ag-gemini","ag-claude","lowest"};
inline const QStringList paletteIDs{"monochrome","gray","mint","sky","amber","contrast"};
inline const QStringList styleIDs{"logo-bar","logo","gauge"};
inline const QStringList backgroundIDs{"auto","dark","light"};
inline const QStringList layoutIDs{"grid","list","compact"};

struct Layout {
    QString id,name;
    Settings display;
    int arrangement=0,opacity=94;
    bool top=true,savings=true;
    QList<int> fields{0,25,4,5,0,3,4,5};

    // Resolve “Follow dashboard” exactly once, when the user saves.
    bool pin(const Selection &selection) {
        if (!selection.valid) return false;
        display.pin.clear();
        if (selection.scope=="machine") {
            if (!installationID(selection.id)) return false;
            display.pin=selection.id;
            display.chooseScope("pinned");
        } else if (selection.scope=="fleet" || selection.scope=="local") display.chooseScope(selection.scope);
        else return false;
        return true;
    }
    static bool validName(const QString &name) {
        return name==name.trimmed() && !name.isEmpty() && name.size()<=36 &&
            std::all_of(name.cbegin(),name.cend(),[](QChar ch){return ch.isPrint();});
    }
    bool valid() const {
        if (!installationID(id) || !validName(name) || !presets.contains(display.preset) ||
            !QStringList{"local","pinned","fleet"}.contains(display.scope) ||
            (display.scope=="pinned" ? !installationID(display.pin) : !display.pin.isEmpty()) ||
            (display.legacy() && display.scope!="local") || (display.preset=="fleet" && display.scope!="fleet") ||
            display.badge<0 || display.badge>=iconIDs.size() || display.marks.view<0 || display.marks.view>=styleIDs.size() ||
            display.marks.palette<0 || display.marks.palette>=paletteIDs.size() ||
            display.marks.background<0 || display.marks.background>=backgroundIDs.size() ||
            arrangement<0 || arrangement>=layoutIDs.size() || opacity<60 || opacity>100 || fields.size()!=8) return false;
        return std::all_of(fields.cbegin(),fields.cend(),[](int field){return field>=-1 && field<metricIDs.size();});
    }
    QJsonObject encode() const {
        QJsonArray metrics;
        for (int field:fields) metrics.append(field<0 ? QString("off") : metricIDs.value(field));
        return {{"id",id},{"name",name},{"scope",display.scope},{"pin",display.pin},{"preset",display.preset},
            {"icon",iconIDs.value(display.badge)},{"style",styleIDs.value(display.marks.view)},
            {"colors",paletteIDs.value(display.marks.palette)},{"background",backgroundIDs.value(display.marks.background)},
            {"numbers",display.marks.percent},{"copies",display.copies},{"ring",display.ringOnly},
            {"arrangement",layoutIDs.value(arrangement)},{"opacity",opacity},{"top",top},{"savings",savings},{"items",metrics}};
    }
    static Layout decode(const QJsonObject &raw) {
        Layout item;
        for (const auto *key:{"numbers","copies","ring","top","savings"}) if (!raw[key].isBool()) return {};
        item.id=raw["id"].toString();
        item.name=raw["name"].toString();
        item.display.scope=raw["scope"].toString();
        item.display.pin=raw["pin"].toString();
        item.display.preset=raw["preset"].toString();
        item.display.badge=int(iconIDs.indexOf(raw["icon"].toString()));
        item.display.marks={int(paletteIDs.indexOf(raw["colors"].toString())),
            int(styleIDs.indexOf(raw["style"].toString())),int(backgroundIDs.indexOf(raw["background"].toString())),
            raw["numbers"].toBool()};
        item.display.copies=raw["copies"].toBool();
        item.display.ringOnly=raw["ring"].toBool();
        item.arrangement=int(layoutIDs.indexOf(raw["arrangement"].toString()));
        item.opacity=raw["opacity"].toInt();
        item.top=raw["top"].toBool();
        item.savings=raw["savings"].toBool();
        item.fields.clear();
        for (QJsonValue value:raw["items"].toArray()) {
            int index=int(metricIDs.indexOf(value.toString()));
            if (index<0 && value!="off") return {};
            item.fields.append(index);
        }
        return item;
    }
    Settings applyTo(const Settings &current) const {
        Settings next=current;
        next.preset=display.preset;
        next.scope=display.scope;
        next.pin=display.pin;
        next.badge=display.badge;
        next.copies=display.copies;
        next.ringOnly=display.ringOnly;
        next.marks=display.marks;
        return next;
    }
};

struct Layouts {
    static constexpr int limit=8;
    QList<Layout> entries;
    QString active;
    int position(const QString &id) const {
        for (int i=0;i<entries.size();++i) if (entries.at(i).id==id) return i;
        return -1;
    }
    bool put(Layout entry,bool update=false) {
        const int i=position(active);
        if (update ? i<0 : entries.size()>=limit) return false;
        entry.id=update ? active : QUuid::createUuid().toString(QUuid::Id128);
        if (!entry.valid()) return false;
        for (const auto &other:std::as_const(entries))
            if (other.id!=entry.id && other.name.compare(entry.name,Qt::CaseInsensitive)==0) return false;
        if (update) entries[i]=entry; else entries.append(entry);
        active=entry.id;
        return true;
    }
    void erase() {
        const auto index=position(active);
        if (index>=0) entries.removeAt(index);
        active.clear();
    }
    void save(QSettings &prefs) const {
        QJsonArray items;
        for (const auto &entry:entries) if (entry.valid()) items.append(entry.encode());
        prefs.setValue("glanceLayoutsV1",QJsonDocument(items).toJson(QJsonDocument::Compact));
        prefs.setValue("glanceLayoutID",active);
    }
    static Layouts read(const QSettings &prefs) {
        Layouts result;
        const auto bytes=prefs.value("glanceLayoutsV1").toByteArray();
        if (bytes.size()>32768) return result;
        for (QJsonValue row:QJsonDocument::fromJson(bytes).array()) {
            const auto entry=Layout::decode(row.toObject());
            if (entry.valid() && result.position(entry.id)<0) result.entries.append(entry);
            if (result.entries.size()>=limit) break;
        }
        const auto id=prefs.value("glanceLayoutID").toString();
        if (result.position(id)>=0) result.active=id;
        return result;
    }
    QString label(int i,bool presenting) const {
        return presenting ? QObject::tr("Layout %1").arg(i+1) : entries.at(i).name;
    }
    bool store(QWidget *window,Layout item,bool update) {
        const int index=position(active);
        if (update && index<0) return false;
        bool ok=update;
        item.name=update ? entries.at(index).name :
            QInputDialog::getText(window,QObject::tr("Save layout"),QObject::tr("Layout name (1–36 characters)"),
                                  QLineEdit::Normal,{},&ok).trimmed();
        if (!ok) return false;
        if (put(item,update)) return true;
        QMessageBox::information(window,QObject::tr("Saved layouts"),QObject::tr("Use a unique name of up to 36 characters and a registered computer, this computer or Fleet."));
        return false;
    }
    bool remove(QWidget *window) {
        if (position(active)<0 || QMessageBox::question(window,QObject::tr("Delete layout"),
            QObject::tr("Delete the selected saved layout? The current display stays in place."),
            QMessageBox::Yes|QMessageBox::Cancel,QMessageBox::Cancel)!=QMessageBox::Yes) return false;
        erase();
        return true;
    }
};

class LayoutEditor final : public QWidget {
    Q_DISABLE_COPY_MOVE(LayoutEditor)
    Q_DECLARE_TR_FUNCTIONS(LayoutEditor)
    QComboBox *picker=new QComboBox;
    QPushButton *save=new QPushButton(tr("Save as…"));
    QPushButton *updateSaved=new QPushButton(tr("Update layout"));
    QPushButton *remove=new QPushButton(tr("Delete…"));
    void sync() {
        const bool hidden=presentation->isChecked();
        QSignalBlocker quiet(picker);
        picker->clear();
        picker->addItem(tr("Current display"));
        for (int i=0;i<layouts.entries.size();++i) picker->addItem(layouts.label(i,hidden));
        const int index=layouts.position(layouts.active);
        picker->setCurrentIndex(index+1);
        save->setEnabled(!hidden && layouts.entries.size()<Layouts::limit);
        updateSaved->setEnabled(!hidden && index>=0);
        remove->setEnabled(!hidden && index>=0);
    }
public:
    Layouts layouts;
    QCheckBox *presentation=new QCheckBox(tr("Presentation mode"));
    std::function<Layout()> capture;
    std::function<void(const Layout &)> choose;
    LayoutEditor(const Layouts &items,bool presenting):layouts(items) {
        auto *column=new QVBoxLayout(this);
        column->setContentsMargins(12,12,12,12);
        column->setAlignment(Qt::AlignTop);
        presentation->setChecked(presenting);
        auto *note=new QLabel(tr("Hide tray and widget readings while sharing your screen. The main dashboard remains visible."));
        note->setWordWrap(true);
        note->setMinimumWidth(typeSize(295));
        column->addWidget(presentation);
        column->addWidget(note);
        auto *form=new QFormLayout;
        picker->setAccessibleName(tr("Saved layouts"));
        picker->setObjectName("savedGlanceLayouts");
        form->addRow(tr("Saved layouts"),picker);
        column->addLayout(form);
        auto *reset=new QPushButton(tr("Reset appearance"));
        auto *buttons=new QGridLayout;
        buttons->addWidget(save,0,0);
        buttons->addWidget(updateSaved,0,1);
        buttons->addWidget(remove,1,0);
        buttons->addWidget(reset,1,1);
        column->addLayout(buttons);
        auto *hint=new QLabel(tr("Save up to eight local layouts. Follow dashboard saves the current computer by installation ID or the Fleet overview. No permissions or notification choices are included."));
        hint->setWordWrap(true);
        hint->setMinimumWidth(typeSize(295));
        column->addWidget(hint);
        connect(picker,&QComboBox::activated,this,[this](int index) {
            if (!index) {layouts.active.clear();sync();return;}
            const auto item=layouts.entries.at(index-1);
            layouts.active=item.id;
            if (choose) choose(item);
            sync();
        });
        for (auto *button:{save,updateSaved}) connect(button,&QPushButton::clicked,this,[this,button] {
            if (capture && layouts.store(this,capture(),button==updateSaved)) {
                if (choose) choose(layouts.entries.at(layouts.position(layouts.active)));
                sync();
            }
        });
        connect(remove,&QPushButton::clicked,this,[this]{if (layouts.remove(this)) sync();});
        connect(reset,&QPushButton::clicked,this,[this] {
            layouts.active.clear();if (choose) choose(Layout{});sync();
        });
        connect(presentation,&QCheckBox::toggled,this,&LayoutEditor::sync);
        sync();
    }
};
} // namespace Dashboard::Glance
