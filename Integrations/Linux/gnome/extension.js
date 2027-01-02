import Cairo from "cairo";
import Clutter from "gi://Clutter";
import Gio from "gi://Gio";
import GLib from "gi://GLib";
import St from "gi://St";
import {Extension, gettext as _} from "resource:///org/gnome/shell/extensions/extension.js";
import * as Main from "resource:///org/gnome/shell/ui/main.js";
import * as PanelMenu from "resource:///org/gnome/shell/ui/panelMenu.js";
import * as PopupMenu from "resource:///org/gnome/shell/ui/popupMenu.js";

// The offline packager includes the shared Glance and Stream functions here.

export default class AgentMeter extends Extension {
    enable() {
        this._settings = this.getSettings();
        this._item = new PanelMenu.Button(0, "AgentMeter", false);
        const box = new St.BoxLayout({style_class: "agentmeter-panel"});
        const icon = new St.DrawingArea({
            style_class: "agentmeter-mark", y_align: Clutter.ActorAlign.CENTER,
        });
        this._logo = logoRenderer(icon, this.path);
        this._label = new St.Label({y_align: Clutter.ActorAlign.CENTER});
        box.add_child(icon);
        box.add_child(this._label);
        this._item.add_child(box);
        this._section = new PopupMenu.PopupMenuSection();
        this._item.menu.addMenuItem(this._section);
        this._item.menu.addMenuItem(new PopupMenu.PopupSeparatorMenuItem());
        this._computers = new PopupMenu.PopupSubMenuMenuItem(_("Computer"));
        this._item.menu.addMenuItem(this._computers);
        this._item.menu.addAction(_("Preferences…"), () => this.openPreferences());

        this._openSignal = this._item.menu.connect("open-state-changed", (_menu, opened) => {
            if (opened && this._frame)
                this._refreshMenu();
        });
        Main.panel.addToStatusArea(this.uuid, this._item);
        this._settingsSignal = this._settings.connect("changed", (_settings, key) =>
            this._load(key === "target" ? "" : this._config?.target));
        this._load();
    }

    _load(choice) {
        const target = this._settings.get_string("target");
        const computers = scopeChoices(target);
        if (this._savedTarget !== target) {
            this._savedTarget = target;
            this._computers.menu.removeAll();
            for (const name of computers)
                this._computers.menu.addAction(scopeName(name, _), () => this._load(name));
        }
        const config = {
            target: computers.includes(choice) ? choice : target,
            preset: presets()[this._settings.get_uint("preset")],
            provider: this._settings.get_uint("provider") - 1,
            minutes: [0, 300, 10080][this._settings.get_uint("window")],
            palette: this._settings.get_uint("palette"),
            summaryOnly: this._settings.get_boolean("summary-only"),
            hideIdle: this._settings.get_boolean("hide-idle"),
            showReset: this._settings.get_boolean("reset"),
            showPercentage: this._settings.get_boolean("percentage")
        };
        const sameStream = this._config && this._config.target === config.target
            && this._config.preset === config.preset;
        this._config = config;
        if (sameStream) {
            this._draw(this._frame);
            return;
        }
        this._stop?.();
        const decoder = new TextDecoder("utf-8", {fatal: true});
        this._stop = subscribe(config.target, config.preset, frame => this._draw(frame),
            bytes => decoder.decode(bytes));
    }

    _draw(frame) {
        this._frame = frame;
        const view = presentation(frame, this._config, _);
        if (view.hide && this._item.menu.isOpen)
            this._item.menu.close();
        this._item.visible = !view.hide;
        this._label.text = view.label;
        this._item.accessible_name = [view.header, ...view.lines].join(". ");
        this._logo.update(view.icon, this._config.palette);
        if (this._item.menu.isOpen)
            this._refreshMenu();
        else
            this._section.removeAll();
    }

    _refreshMenu() {
        const view = presentation(this._frame, this._config, _);
        this._section.removeAll();
        [view.header, ...view.lines].forEach((text, index) => {
            const row = new PopupMenu.PopupMenuItem(text, {reactive: false, can_focus: false});
            row.label.add_style_class_name("agentmeter-reading");
            const quota = view.displayed[index - view.firstQuota - 1];
            if (quota)
                row.add_child(quotaBar(quota, this._config.palette));
            this._section.addMenuItem(row);
        });
    }

    disable() {
        this._settings.disconnect(this._settingsSignal);
        this._item.menu.disconnect(this._openSignal);
        this._stop();
        this._logo.destroy();
        this._item.destroy();
        this._settings = this._item = this._label = this._logo = this._section = null;
        this._computers = this._savedTarget = null;
        this._stop = this._frame = this._config = null;
    }
}
