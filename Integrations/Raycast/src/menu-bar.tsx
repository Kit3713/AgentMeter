import { getPreferenceValues, Icon, launchCommand, LaunchType, MenuBarExtra, openExtensionPreferences } from "@raycast/api";
import { age, clock, date, messages, symbol, useGlance } from "./presentation.ts";
import { hostName, presets, remaining, select, type Preset, type Scope, type Settings } from "./reading.mts";

export default function MenuBar() {
  const settings = getPreferenceValues<Settings>();
  const choice = select(settings.target, settings.menuPreset, settings.machine);
  const { result, time } = useGlance(choice);
  const host = choice ? hostName(choice) : "AgentMeter";
  const title = choice ? host + " · " + presets[choice.preset] : host;
  function view(scope: Scope, preset: Preset) {
    return () => launchCommand({ name: "attention", type: LaunchType.UserInitiated, context: { scope, preset } });
  }
  // Raycast controls when the menu bar reloads. Keep its persistent icon free
  // of figures that might outlive the report after the command is unloaded.
  return (
    <MenuBarExtra icon={Icon.Gauge} tooltip={title} isLoading={result === "loading"}>
      <MenuBarExtra.Section title={title}>
        {typeof result === "string" ?
          <MenuBarExtra.Item title={messages[result][0]} tooltip={messages[result][1]} /> :
          <>
            <MenuBarExtra.Item title={age(result, time)} subtitle={"Until " + clock(result.until)} />
            {result.noAI && <MenuBarExtra.Item title="No AI detected" />}
            {choice?.preset === "quota" && !result.quotas.length &&
              <MenuBarExtra.Item title="No current allowance" />}
            {choice?.preset === "quota" && result.quotas.slice(0, 4).map((q, i) =>
              <MenuBarExtra.Item key={i} title={q.label + " · " + q.window} icon={Icon.Gauge}
                subtitle={remaining(q.left)} tooltip={q.forecast ?? "Reset " + date(q.reset)}
                onAction={view(choice.scope, "quota")} />)}
            {result.metrics.filter(m => choice?.preset !== "quota" || !m.id.startsWith("quota.")).map(m =>
              <MenuBarExtra.Item key={m.id} icon={symbol(m)} title={m.label} subtitle={m.text}
                onAction={choice && view(choice.scope, choice.preset)} />)}
          </>}
      </MenuBarExtra.Section>
      <MenuBarExtra.Section title="Open in Raycast">
        {choice && (["attention", "quota", "build", "local"] as const).map(key =>
          <MenuBarExtra.Item key={key} title={presets[key]} onAction={view(choice.scope, key)} />)}
        <MenuBarExtra.Item title="Fleet Coverage" icon={Icon.Desktop} onAction={view("fleet", "fleet")} />
        <MenuBarExtra.Item title="Extension Preferences…" icon={Icon.Gear} onAction={openExtensionPreferences} />
      </MenuBarExtra.Section>
    </MenuBarExtra>
  );
}
