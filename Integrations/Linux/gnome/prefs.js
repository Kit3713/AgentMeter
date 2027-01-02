import Adw from "gi://Adw";
import Gio from "gi://Gio";
import Gtk from "gi://Gtk";
import {ExtensionPreferences, gettext as _} from "resource:///org/gnome/Shell/Extensions/js/extensions/prefs.js";

export default class Preferences extends ExtensionPreferences {
    fillPreferencesWindow(window) {
        const settings = this.getSettings();
        const page = new Adw.PreferencesPage({title: "AgentMeter"});
        window.add(page);
        const readings = new Adw.PreferencesGroup({
            title: _("Saved readings"),
            description: _("Enter @local, @fleet or a saved machine nickname. Apply to switch sources."),
        });
        page.add(readings);
        const target = new Adw.EntryRow({title: _("Computer"), show_apply_button: true});
        settings.bind("target", target, "text", Gio.SettingsBindFlags.GET);
        target.connect("apply", () => settings.set_string("target", target.text));
        readings.add(target);

        const icon = new Adw.PreferencesGroup({title: _("Panel")});
        page.add(icon);
        function select(group, title, choices, key) {
            const row = new Adw.ComboRow({title, model: Gtk.StringList.new(choices)});
            settings.bind(key, row, "selected", Gio.SettingsBindFlags.DEFAULT);
            group.add(row);
        }
        select(readings, _("View"), [_("Needs attention"), _("Plan limits"),
            _("Build activity"), _("Local AI"), _("Fleet summary")], "preset");
        select(icon, _("Plan"), [_("First available"), "Codex", "Claude", "Antigravity",
            "Antigravity + Claude"], "provider");
        select(icon, _("Window"), [_("First available"), _("5 hours"), _("7 days")], "window");
        select(icon, _("Colors"), [_("Color to black and white"), _("Color to gray"),
            _("Mint"), _("Sky"), _("Amber"), _("High contrast")], "palette");
        for (const [key, title] of [
            ["percentage", _("Show remaining percentage beside the plan logo")],
            ["reset", _("Show plan reset times")],
            ["hide-idle", _("Hide indicator when all sources report idle")],
            ["summary-only", _("Show only the summary in the panel")]
        ]) {
            const row = new Adw.SwitchRow({title});
            settings.bind(key, row, "active", Gio.SettingsBindFlags.DEFAULT);
            icon.add(row);
        }
    }
}
