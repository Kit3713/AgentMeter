const test = require("node:test");
const assert = require("node:assert/strict");
const { attach } = require("../out/ui");
const { decode } = require("../out/report");
const manifest = require("../package.json");

function fakeWindow({ untrusted = false, host = "ui", web = false } = {}) {
  const noop = () => {};
  const context = { extension: { extensionKind: host }, extensionUri: { scheme: "file" }, subscriptions: [] };
  const output = { commands: [], configs: [], item: { show: noop, dispose: noop }, user: {}, calls: [], context };
  const event = name => callback => { output[name] = callback; return { dispose: noop }; };
  const state = { focused: true };
  const workspace = {
    isTrusted: !untrusted, onDidChangeConfiguration: event("configure"),
    getConfiguration: () => ({
      inspect: key => ({ globalValue: output.user[key], workspaceValue: key === "enabled" ? true : "untrusted" }),
      update: async (key, value, scope) => {
        assert.equal(scope, "global");
        output.user[key] = value;
        output.configure({ affectsConfiguration: () => true });
      }
    })
  };
  const window = {
    createStatusBarItem: () => output.item,
    activeColorTheme: { kind: 2 }, state,
    onDidChangeWindowState: event("focus"), onDidChangeActiveColorTheme: event("theme"),
    createQuickPick() {
      return output.picker = { activeItems: [], selectedItems: [], items: [], show: noop, dispose: noop,
        onDidHide: event("hide"), onDidAccept: event("accept"), hide: () => output.hide() };
    }
  };
  const api = {
    ExtensionKind: { UI: "ui" }, UIKind: { Desktop: 1 }, ConfigurationTarget: { Global: "global" },
    env: { remoteName: "synthetic-remote-workspace", uiKind: web ? 2 : 1 },
    workspace, window, ColorThemeKind: { Light: 1, Dark: 2, HighContrast: 3, HighContrastLight: 4 },
    StatusBarAlignment: { Left: 1 }, QuickPickItemKind: { Separator: 1 },
    commands: {
      registerCommand(name, fn) { output.commands.push(name); output.show = fn; return { dispose: noop }; }
    }
  };
  attach(api, context, emit => {
    output.emit = emit;
    return { change: config => output.configs.push(config), dispose: noop };
  });
  output.focused = value => { state.focused = value; output.focus(state); };
  output.choose = action => {
    output.picker.selectedItems = output.picker.items.filter(row => row.action === action);
    output.accept();
  };
  output.dispose = () => context.subscriptions.forEach(s => s.dispose());
  return output;
}

test("UI extension only, no automatic workspace authorization or launch settings", () => {
  assert.deepEqual(manifest.extensionKind, ["ui"]);
  assert.equal(manifest.capabilities.untrustedWorkspaces.supported, false);
  assert.ok(!manifest.dependencies);
  assert.equal(manifest.contributes.configuration.properties["agentmeter.enabled"].default, false);
  for (const property of Object.values(manifest.contributes.configuration.properties)) {
    assert.equal(property.scope, "application");
  }
  for (const settings of [{ untrusted: true }, { host: "workspace" }, { web: true }]) {
    assert.deepEqual(fakeWindow(settings).configs, []);
  }
});

test("focused local viewer is independent of the remote workspace and picker invalidates on change", () => {
  const ui = fakeWindow();
  assert.deepEqual(ui.commands, ["agentmeter.show"]);
  assert.deepEqual(ui.configs, [undefined]);
  assert.match(ui.item.text, /off/);
  ui.show("--machine", "untrusted");
  assert.deepEqual(ui.configs, [undefined]);
  ui.choose("toggle");
  assert.equal(ui.configs.at(-1).target, "@local");
  ui.user.target = "builder";
  ui.user.color = "sky";
  ui.configure({ affectsConfiguration: () => true });
  const config = ui.configs.at(-1);
  const t = Math.floor(Date.now()/1000);
  const row = { schema: 1, host: "builder", scope: "machine", preset: "attention", source: "cached",
    state: "fresh", observedAt: t - 8, validUntil: t + 50, title: "1 waiting", waiting: 1,
    metrics: [{ label: "Waiting", text: "1" }], quotas: [{ label: "Codex", minutes: 10080, leftPct: 60, reset: t + 100 }] };
  ui.emit(decode(row, config, t));
  assert.match(ui.item.text, /builder · 1 waiting/);
  assert.match(ui.item.tooltip, /Local viewer · remote workspace/);
  assert.match(ui.item.tooltip, /Saved report · fresh/);
  assert.ok(ui.item.color);
  ui.show();
  assert.ok(ui.picker.items.find(r => r.label === "Codex · 7d"));
  ui.emit(decode({ ...row, state: "denied" }, config, t));
  assert.match(ui.item.text, /Access denied/);
  assert.equal(ui.item.color, undefined);
  assert.ok(!ui.picker.items.find(r => r.label === "Codex · 7d"));
  ui.focused(false);
  assert.equal(ui.configs.at(-1), undefined);
  assert.match(ui.item.text, /Paused/);
  ui.focused(true);
  assert.equal(ui.configs.at(-1).target, "builder");
  ui.user.target = "bad/target";
  ui.configure({ affectsConfiguration: () => true });
  assert.equal(ui.configs.at(-1), undefined);
  assert.match(ui.item.text, /Invalid target/);
  ui.dispose();
});
