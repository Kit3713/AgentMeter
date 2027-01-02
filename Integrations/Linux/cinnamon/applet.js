const Applet = imports.ui.applet;
const PopupMenu = imports.ui.popupMenu;
const Settings = imports.ui.settings;
const St = imports.gi.St;
const Gio = imports.gi.Gio;
const GLib = imports.gi.GLib;
const Cairo = imports.cairo;
const ByteArray = imports.byteArray;
const translateMeter = imports.gettext.gettext;

// The offline packager includes the shared Glance and Stream functions here.

class AgentMeter extends Applet.TextApplet {
    constructor(metadata, orientation, panelHeight, instanceId) {
        super(orientation, panelHeight, instanceId);
        this._manager = new PopupMenu.PopupMenuManager(this);
        this.menu = new Applet.AppletPopupMenu(this, orientation);
        this._manager.addMenu(this.menu);
        const area = new St.DrawingArea({width: 20, height: 20});
        this.actor.insert_child_at_index(area, 0);
        this._logo = logoRenderer(area, metadata.path);
        this.settings = new Settings.AppletSettings(this, metadata.uuid, instanceId);
        for (const key of ["target", "preset", "provider", "windowIndex", "paletteIndex", "percentage",
            "summaryOnly", "hideIdle", "showReset"])
            this.settings.bind(key, key, () => this._change(key));
        this._load();
    }

    _change(key) {
        if (this._defer)
            GLib.Source.remove(this._defer);
        if (key === "target")
            this._choice = null;
        this._defer = GLib.timeout_add(GLib.PRIORITY_DEFAULT, 350, () => {
            this._defer = 0;
            this._load(this._choice);
            return GLib.SOURCE_REMOVE;
        });
    }

    _load(choice) {
        const previous = this._config;
        this._choice = scopeChoices(this.target).includes(choice) ? choice : null;
        this._config = {
            target: this._choice || this.target,
            preset: presets()[this.preset],
            provider: Number(this.provider) - 1,
            minutes: [0, 300, 10080][this.windowIndex],
            palette: Number(this.paletteIndex),
            summaryOnly: this.summaryOnly,
            showReset: this.showReset,
            hideIdle: this.hideIdle,
            showPercentage: this.percentage
        };
        if (previous && previous.target === this._config.target && previous.preset === this._config.preset) {
            this._draw(this._frame);
            return;
        }
        if (this._stop)
            this._stop();
        this._stop = subscribe(this._config.target, this._config.preset, frame => this._draw(frame),
            bytes => ByteArray.toString(bytes));
    }

    _draw(frame) {
        this._frame = frame;
        const view = presentation(frame, this._config, translateMeter);
        if (view.hide && this.menu.isOpen)
            this.menu.close();
        this.set_applet_enabled(!view.hide);
        this._logo.update(view.icon, this._config.palette);
        this.set_applet_label(view.label);
        this.set_applet_tooltip([view.header, ...view.lines].join("\n"));
        this.actor.accessible_name = [view.header, ...view.lines].join(". ");
        if (this.menu.isOpen)
            this._refreshMenu();
        else
            this.menu.removeAll();
    }

    _refreshMenu() {
        const view = presentation(this._frame, this._config, translateMeter);
        this.menu.removeAll();
        [view.header, ...view.lines].forEach((text, index) => {
            const row = new PopupMenu.PopupMenuItem(text, {reactive: false});
            const quota = view.displayed[index - view.firstQuota - 1];
            if (quota)
                row.addActor(quotaBar(quota, this._config.palette));
            this.menu.addMenuItem(row);
        });
        this.menu.addMenuItem(new PopupMenu.PopupSeparatorMenuItem());
        for (const name of scopeChoices(this.target)) {
            const action = new PopupMenu.PopupMenuItem(scopeName(name, translateMeter));
            action.connect("activate", () => this._load(name));
            this.menu.addMenuItem(action);
        }
    }

    on_applet_clicked() {
        if (!this.menu.isOpen)
            this._refreshMenu();
        this.menu.toggle();
    }

    on_applet_removed_from_panel() {
        if (this._defer)
            GLib.Source.remove(this._defer);
        this._stop();
        this._logo.destroy();
        this.settings.finalize();
        this._manager.removeMenu(this.menu);
        this.menu.destroy();
        this._frame = null;
    }
}

function main(metadata, orientation, panelHeight, instanceId) {
    return new AgentMeter(metadata, orientation, panelHeight, instanceId);
}
