// Run the installed JS entry points without a desktop. Minimal fake actors
// exercise our own lifecycle, menus and subscriptions, not native shell APIs.
"use strict";
const assert = require("node:assert/strict");
const fs = require("node:fs");
const vm = require("node:vm");

class Actor {
    constructor(text) {
        this.text = text;
        this.label = this;
        this.items = [];
        this.events = new Map();
    }
    add_child(item) { this.items.push(item); }
    insert_child_at_index(item, index) { this.items.splice(index, 0, item); }
    add_style_class_name() {}
    addActor(item) { this.add_child(item); }
    connect(key, f) { this.events.set(key, f); return key; }
    disconnect(key) { this.events.delete(key); }
    emit(key, ...args) { this.events.get(key)?.(this, ...args); }
    destroy() { this.destroyed = true; }
}

class Menu extends Actor {
    addMenuItem(item) { this.items.push(item); }
    addAction(text, f) {
        const action = new Actor(text);
        action.connect("activate", f);
        this.addMenuItem(action);
    }
    removeAll() { this.items.length = 0; }
    toggle() { this.isOpen = !this.isOpen; this.emit("open-state-changed", this.isOpen); }
    close() { if (this.isOpen) this.toggle(); }
}

class Button extends Actor {
    constructor(text) { super(text); this.menu = new Menu(); }
}

function exercise(entryPoint, cinnamon) {
    let current, stopped = 0;
    const timers = new Map();
    const values = {
        target: "builder", preset: 1, provider: 4, window: 0, windowIndex: 0, palette: 0,
        paletteIndex: 0, percentage: true, hideIdle: true, "hide-idle": true,
        summaryOnly: false, "summary-only": false, reset: true, showReset: true
    };
    class Settings extends Actor {
        constructor(owner) { super(); this.owner = owner; }
        get_string(key) { assert.ok(key in values); return values[key]; }
        get_uint(key) { return this.get_string(key); }
        get_boolean(key) { return this.get_string(key); }
        bind(key, dest, f) { this.owner[dest] = this.get_string(key); this.connect(key, f); }
        finalize() { this.events.clear(); }
    }
    class TextApplet {
        constructor() { this.actor = new Actor(); }
        set_applet_enabled(value) { this.actor.visible = value; }
        set_applet_label(text) { this.actor.text = text; }
        set_applet_tooltip(tooltip) { this.actor.tooltip = tooltip; }
    }
    const St = {DrawingArea: Actor, BoxLayout: Actor, Label: Actor};
    const PopupMenu = {
        PopupMenuSection: Menu, PopupMenuItem: Actor, PopupSeparatorMenuItem: Actor,
        PopupSubMenuMenuItem: Button, PopupMenuManager: class { addMenu() {} removeMenu() {} }
    };
    const GLib = {
        PRIORITY_DEFAULT: 0, SOURCE_REMOVE: false,
        timeout_add(_priority, _ms, f) { timers.set(1, f); return 1; },
        Source: {remove(id) { timers.delete(id); }}
    };
    const mock = {
        Date, TextDecoder, St, PopupMenu, _: s => s,
        Extension: class { getSettings() { return new Settings(); } },
        Main: {panel: {addToStatusArea() {}}}, PanelMenu: {Button}, Clutter: {ActorAlign: {CENTER: 0}},
        imports: {
            ui: {applet: {TextApplet, AppletPopupMenu: Menu}, popupMenu: PopupMenu,
                settings: {AppletSettings: Settings}},
            gi: {St, GLib}, gettext: {gettext: s => s}
        }
    };
    const script = fs.readFileSync(entryPoint, "utf8").replace(/^import .*;$/gm, "")
        .replace("export default class", "class");
    vm.createContext(mock);
    vm.runInContext(script + "\nthis.Meter = AgentMeter;", mock);
    mock.subscribe = (host, preset, publish) => {
        assert.equal(current, undefined, "At most one active stream per applet");
        current = {host, preset, publish};
        publish(mock.empty("loading"));
        return () => { current = undefined; ++stopped; };
    };
    mock.logoRenderer = () => ({update() {}, destroy() {}});
    mock.quotaBar = () => new Actor();
    const applet = new mock.Meter({path: ".", uuid: "test"});
    if (!cinnamon) applet.enable();
    const item = cinnamon ? applet.actor : applet._item;
    const menu = cinnamon ? applet.menu : item.menu;
    const section = cinnamon ? menu : applet._section;
    const choices = cinnamon ? menu : applet._computers.menu;
    const label = cinnamon ? item : applet._label;
    const now = Math.floor(Date.now() / 1000);
    function send(state, patch = {}) {
        const data = JSON.stringify({
            schema: 1, host: current.host, scope: mock.scopeFor(current.host),
            preset: current.preset, source: "cached", state, observedAt: now - 5,
            validUntil: now + 30, waiting: 1, waitingComplete: true, busy: 0, expired: 0,
            title: "AG Claude/GPT 5h 28% left", compact: "AG Claude/GPT 5h 28% left",
            metrics: [{id: "quota.left", label: "Allowance left", text: "28%"}],
            quotas: [{provider: 3, leftPct: 28, label: "AG Claude/GPT", minutes: 300,
                reset: now + 300, forecast: "Early ≈2m left", forecastUntil: now + 20}],
            ...patch
        });
        current.publish(mock.parseReading(data, current.host, current.preset, now));
    }
    assert.equal(current.host, "builder");
    send("fresh");
    assert.match(label.text, /^builder · 28% · /);
    const initial = current;
    applet._load("builder");
    assert.equal(current, initial, "Do not restart a stream for display changes");
    if (cinnamon) applet.on_applet_clicked();
    else menu.toggle();
    const text = section.items.map(row => row.text).join(" ");
    assert.equal(text.match(/28%/g)?.length, 1);
    assert.match(text, /Early ≈2m left/);
    const select = choices.items.find(row => row.text === "Fleet");
    select.emit("activate");
    assert.equal(current.host, "@fleet");
    assert.doesNotMatch(label.text, /28%/);
    send("partial", {waiting: 0});
    assert.ok(item.visible);
    send("fresh", {waiting: 0});
    assert.ok(!item.visible && !menu.isOpen);
    send("denied");
    assert.ok(item.visible);
    assert.doesNotMatch(item.accessible_name, /28%|Early/);
    assert.match(label.text, /Access denied/);
    if (cinnamon) {
        applet.settings.emit("target");
        applet.settings.emit("target");
        assert.equal(timers.size, 1);
        applet.on_applet_removed_from_panel();
    } else {
        applet.disable();
        assert.ok(item.destroyed);
    }
    assert.equal(stopped, 2);
    assert.ok(!current && !timers.size);
}
exercise(process.argv[2], false);
exercise(process.argv[3], true);
console.log("PASS packaged GNOME and Cinnamon controller lifecycles with synthetic actors");
