import type * as API from "vscode";
import { Config, Report, configuration, current, hostTitle, percent, presets, short, validTarget } from "./report";
import { Feed, Status } from "./stream";

const title = "AgentMeter";
const command = "agentmeter.show";
const epoch = () => Math.floor(Date.now() / 1000);
const statusText: Record<Status, string> = {
  "Opening": "Reading saved data…",
  "No CLI": "Install AgentMeter 0.9.7 or newer in a supported location.",
  "Timed out": "No recent reply. Check the local CLI and refresh.",
  "Unavailable": "The local CLI stopped. Check the installation and refresh.",
  "Incompatible": "Unexpected response. Check the CLI version and refresh."
};
const palette = {
  mint: ["#085345", "#75E8CA"], sky: ["#173C95", "#87CCFF"],
  amber: ["#693600", "#FFCA7E"], violet: ["#42168F", "#D2ADFF"]
};
function accent(vscode: typeof API, color: Config["color"]) {
  const theme = vscode.window.activeColorTheme.kind;
  if (color === "theme" || theme === vscode.ColorThemeKind.HighContrast ||
      theme === vscode.ColorThemeKind.HighContrastLight) return undefined;
  return palette[color][theme === vscode.ColorThemeKind.Light ? 0 : 1];
}

type Action = "toggle" | "refresh" | "preset" | "target" | "settings";
interface Row extends API.QuickPickItem { action?: Action }
const cap = (value: string) => value.length <= 62 ? value : value.slice(0, 61) + "…";
const date = (stamp: number) => new Date(stamp * 1000).toLocaleString();

type Display = (value: Status | Report) => void;
type MakeFeed = (display: Display) => Pick<Feed, "change" | "dispose">;
export function attach(vscode: typeof API, context: API.ExtensionContext,
                       makeFeed: MakeFeed = display => new Feed(display)) {
  const settings = () => vscode.workspace.getConfiguration("agentmeter");
  const readConfig = () => configuration(key => settings().inspect(key)?.globalValue);
  const section = (label: string): Row => ({ label, kind: vscode.QuickPickItemKind.Separator });
  const scope = () => vscode.env.remoteName ? "Local viewer · remote workspace" : "Local viewer";

  // A remote VS Code workspace is fine. A remote extension host is not.
  if (context.extension.extensionKind !== vscode.ExtensionKind.UI || context.extensionUri.scheme !== "file" ||
      vscode.env.uiKind !== vscode.UIKind.Desktop || !vscode.workspace.isTrusted) return;
  const item = vscode.window.createStatusBarItem("agentmeter.reading", vscode.StatusBarAlignment.Left, 10);
  item.name = title;
  item.command = command;
  let config = readConfig();
  let value: Status | Report | undefined;
  let picker: API.QuickPick<Row> | undefined;
  let expiration: NodeJS.Timeout | undefined;
  let tick: NodeJS.Timeout | undefined;
  let disposed = false;
  const feed = makeFeed(next => { value = next; render(); });

  function render() {
    if (disposed) return;
    clearTimeout(expiration);
    const now = epoch();
    const report = typeof value === "object" ? value : undefined;
    const host = report?.host ?? hostTitle(config.target);
    const visible = report && current(report, now);
    const rows: Row[] = [];
    const tips = [host + " · " + scope(), "Preset · " + config.preset];
    let headline: string;
    if (report) {
      const age = report.observed && report.observed <= now + 10
        ? " · " + Math.max(0, now - report.observed) + "s ago" : "";
      const state = !visible && report.until !== null ? "stale" : report.state;
      const evidence = "Saved report · " + state + age;
      tips.push(evidence);
      rows.push({ label: host, description: evidence, detail: scope() });
      headline = short(report, config.text, now);
      if (visible) {
        if (report.state === "partial") headline = "Partial · " + headline;
        tips.push(report.title, report.detail);
        rows.push(section("Readings · " + config.preset));
        for (const metric of report.metrics) {
          rows.push({ label: metric.label, description: metric.deadline ? date(metric.deadline) : metric.text });
        }
        if (report.quotas.length) rows.push(section("Plan allowance left"));
        let end = report.until;
        for (const row of report.quotas) {
          const window = row.minutes === 300 ? "5h" : "7d";
          const reset = row.reset && row.reset > now ? " · resets " + date(row.reset) : "";
          const outlook = row.forecast && now < row.forecast.until ? row.forecast : undefined;
          if (outlook && end !== null) end = Math.min(end, outlook.until);
          rows.push({ label: row.label + " · " + window, description: percent(row.left) + reset,
                      detail: outlook?.text });
        }
        if (end !== null) {
          expiration = setTimeout(render, Math.min(3600000, Math.max(1, end * 1000 - Date.now())));
          expiration.unref();
        }
      }
    } else {
      headline = !config.enabled ? "Off" : !config.target ? "Invalid target" :
        !vscode.window.state.focused ? "Paused" : typeof value === "string" ? value : "Unavailable";
      const explanation = !config.enabled ? "Enable to read saved reports from the local AgentMeter CLI." :
        !config.target ? "Choose this computer, Fleet, or a valid managed computer." :
        !vscode.window.state.focused ? "Readings resume when this window is active." :
        typeof value === "string" ? statusText[value] : "Choose Refresh to retry.";
      tips.push(explanation);
      rows.push({ label: host, description: headline, detail: explanation });
    }
    item.text = "$(pulse) " + (config.enabled ? cap(host + " · " + headline) : title + " off");
    item.tooltip = tips.filter(Boolean).join("\n");
    item.color = visible ? accent(vscode, config.color) : undefined;
    item.accessibilityInformation = { label: title + ", " + host + ", " + headline, role: "button" };
    if (picker) {
      rows.push(section("Controls"));
      if (config.enabled && config.target) rows.push({ label: "$(refresh) Refresh saved readings", action: "refresh" });
      rows.push({ label: "$(desktop-download) Change computer", description: host, action: "target" },
        { label: "$(list-filter) Change preset", description: config.preset, action: "preset" },
        { label: config.enabled ? "$(debug-pause) Turn off readings" : "$(play) Enable saved readings", action: "toggle" },
        { label: "$(settings-gear) Customize status bar", action: "settings" });
      const active = picker.activeItems[0];
      picker.items = rows;
      if (active) {
        const selected = rows.find(row => active.action ? row.action === active.action : row.label === active.label);
        if (selected) picker.activeItems = [selected];
      }
    }
  }

  let focused = vscode.window.state.focused;
  function reload() {
    clearInterval(tick);
    config = readConfig();
    value = undefined;
    const active = config.enabled && !!config.target && vscode.window.state.focused && vscode.workspace.isTrusted;
    feed.change(active ? config : undefined);
    if (active) {
      tick = setInterval(render, 5000);
      tick.unref();
    }
    render();
  }

  async function perform(action: Action) {
    if (disposed || !vscode.workspace.isTrusted || !vscode.window.state.focused) return;
    const update = async (key: string, value: string | boolean) => {
      if (!disposed) await settings().update(key, value, vscode.ConfigurationTarget.Global);
    };
    if (action === "refresh") reload();
    if (action === "toggle") await update("enabled", !config.enabled);
    if (action === "settings") await vscode.commands.executeCommand("workbench.action.openSettings", "@ext:kit3713.agentmeter-status");
    if (action === "preset") {
      const next = await vscode.window.showQuickPick(presets, { title: "AgentMeter · Select readings" });
      if (next) await update("preset", next);
    }
    if (action === "target") {
      const selection = await vscode.window.showQuickPick([
        { label: "This computer", detail: "Where the VS Code desktop app is running", value: "@local" },
        { label: "All computers", detail: "Current Fleet readings, including this computer", value: "@fleet" },
        { label: "Managed computer…", detail: "Use an existing AgentMeter Fleet nickname or installation ID", value: "" }
      ], { title: "AgentMeter · Change computer" });
      if (!selection) return;
      const target = selection.value || await vscode.window.showInputBox({
        title: "AgentMeter · Managed computer", placeHolder: "builder or id: followed by the 32-character installation ID",
        validateInput: input => validTarget(input) && !input.startsWith("@") ? undefined : "Enter a Fleet nickname or id: followed by 32 lowercase hexadecimal digits."
      });
      if (target && validTarget(target)) await update("target", target);
    }
  }

  function show() {
    if (picker) { picker.show(); return; }
    const quick = vscode.window.createQuickPick<Row>();
    picker = quick;
    quick.title = "AgentMeter · " + scope();
    quick.placeholder = "Saved summaries only. Filter readings or choose a control.";
    quick.matchOnDescription = true;
    quick.onDidAccept(() => {
      const action = quick.selectedItems[0]?.action;
      if (!action) return;
      quick.hide();
      void perform(action).catch(() => {
        if (!disposed) void vscode.window.showWarningMessage("AgentMeter could not update your user settings.");
      });
    });
    quick.onDidHide(() => {
      picker = undefined;
      quick.dispose();
    });
    render();
    quick.show();
  }

  context.subscriptions.push(item, feed, vscode.commands.registerCommand(command, show),
    vscode.workspace.onDidChangeConfiguration(event => {
      if (event.affectsConfiguration("agentmeter") && JSON.stringify(readConfig()) !== JSON.stringify(config)) reload();
    }),
    vscode.window.onDidChangeWindowState(state => {
      if (state.focused !== focused) { focused = state.focused; reload(); }
    }), vscode.window.onDidChangeActiveColorTheme(render),
    { dispose: () => {
      disposed = true;
      clearTimeout(expiration);
      clearInterval(tick);
      picker?.dispose();
    } });
  reload();
  item.show();
}
