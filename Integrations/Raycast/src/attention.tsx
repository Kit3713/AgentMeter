import { Action, ActionPanel, Color, getPreferenceValues, Icon, Keyboard, List, openExtensionPreferences,
  type LaunchProps } from "@raycast/api";
import { useState } from "react";
import { age, date, messages, symbol, useGlance } from "./presentation.ts";
import { hostName, presets, remaining, select, type Settings } from "./reading.mts";

export default function Attention({ launchContext }: LaunchProps) {
  const settings = getPreferenceValues<Settings>();
  const [view, setView] = useState<{ scope: unknown; preset: unknown }>(() => ({
    scope: launchContext?.scope ?? settings.target, preset: launchContext?.preset ?? "attention",
  }));
  const choice = select(view.scope, view.preset, settings.machine);
  const { result, time, refresh } = useGlance(choice);
  const host = choice ? hostName(choice) : "AgentMeter";
  const actions = (
    <ActionPanel>
      {choice && <Action title="Refresh Saved Reading" icon={Icon.ArrowClockwise}
        shortcut={Keyboard.Shortcut.Common.Refresh} onAction={refresh} />}
      <Action title="Open Extension Preferences" icon={Icon.Gear} onAction={openExtensionPreferences} />
    </ActionPanel>
  );
  const selector = (
    <List.Dropdown tooltip="Choose computer and view"
      value={choice ? choice.scope + "/" + choice.preset : ""}
      onChange={key => {
        const [scope, preset] = key.split("/");
        setView({ scope, preset });
      }}>
      {(["local", "machine", "fleet"] as const).map(scope => {
        const example = select(scope, "attention", settings.machine);
        if (!example) return null;
        return (
          <List.Dropdown.Section key={scope} title={hostName(example)}>
            {Object.entries(presets).map(([key, title]) =>
              <List.Dropdown.Item key={key} value={scope + "/" + key} title={title} />)}
          </List.Dropdown.Section>
        );
      })}
    </List.Dropdown>
  );

  const reading = typeof result === "string" ? undefined : result;
  const quotaFirst = choice?.preset === "quota" || !reading?.metrics.length;
  const quotaRows = reading && (quotaFirst || reading.quotas.length > 0) && (
    <List.Section title="Remaining allowance" subtitle={quotaFirst ? age(reading, time) : "Tightest first"}>
      {reading.quotas.length === 0 &&
        <List.Item title="No current allowance" icon={Icon.Gauge} actions={actions} />}
      {reading.quotas.map((q, i) => {
        const low = q.left !== null && q.left <= 10;
        return (
          <List.Item key={i} title={q.label + " · " + q.window} subtitle={q.forecast}
            icon={{ source: Icon.Gauge, tintColor: low ? Color.Orange : Color.Blue }}
            accessories={[
              { text: "Reset " + date(q.reset) },
              { tag: { value: remaining(q.left), color: low ? Color.Orange : Color.PrimaryText },
                tooltip: "Remaining allowance" },
            ]} actions={actions} />
        );
      })}
    </List.Section>
  );

  return (
    <List navigationTitle={"AgentMeter · " + host} searchBarPlaceholder="Filter readings"
      searchBarAccessory={selector} isLoading={result === "loading"} actions={actions}>
      {typeof result === "string" && <List.EmptyView icon="agentmeter.png"
        title={messages[result][0]} description={messages[result][1]} actions={actions} />}
      {quotaFirst && quotaRows}
      {reading && (
        <List.Section title={reading.noAI ? "No AI detected" : host}
          subtitle={quotaFirst ? "Other readings" : age(reading, time)}>
          {reading.metrics.filter(m => !quotaFirst || !m.id.startsWith("quota.")).map(m =>
            <List.Item key={m.id} icon={symbol(m)} title={m.label}
              subtitle={m.deadline ? date(m.deadline) : undefined}
              accessories={[m.urgent ? { tag: { value: m.text, color: Color.Orange } } : { text: m.text }]}
              actions={actions} />)}
        </List.Section>
      )}
      {!quotaFirst && quotaRows}
    </List>
  );
}
