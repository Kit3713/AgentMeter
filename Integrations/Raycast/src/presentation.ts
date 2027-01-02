import { Color, Icon } from "@raycast/api";
import { useEffect, useState } from "react";
import { now, readOnce } from "./reader.mts";
import { current, type Metric, type Missing, type Reading, type Result, type Selection } from "./reading.mts";

export const messages: Record<Missing, [string, string]> = {
  loading: ["Reading AgentMeter", "Checking saved reports…"],
  settings: ["Choose a saved computer", "Enter its AgentMeter nickname in extension preferences."],
  install: ["AgentMeter app required", "Use the signed Mac release in Applications or your home Applications folder."],
  error: ["Couldn’t read AgentMeter", "Check that your app supports Glance and try again."],
  unavailable: ["No current reading", "Check the collector and any saved Fleet nickname in AgentMeter."],
  denied: ["Access denied", "Review Fleet access in AgentMeter on this Mac."],
  stale: ["Reading expired", "Refresh after the next collector or Fleet report."],
};

export function useGlance(selection?: Selection) {
  const [revision, setRevision] = useState(0);
  const [state, setState] = useState<{ key: string; result: Result }>();
  const key = [selection?.scope, selection?.host, selection?.preset, revision].join("/");
  const [time, setTime] = useState(now);
  useEffect(() => {
    if (!selection) return;
    let cancelled = false;
    readOnce(selection, () => cancelled).then(result => {
      if (cancelled) return;
      setTime(now());
      setState({ key, result });
    });
    return () => { cancelled = true; };
  }, [key]);

  // Discard the last selection before rendering. This clock only updates age
  // and removes expired values. Refreshing the CLI always takes a separate action.
  const report: Result = !selection ? "settings" : state?.key === key ? state.result : "loading";
  const result = current(report, now());
  useEffect(() => {
    if (typeof result === "string") return;
    const timer = setTimeout(() => setTime(now()), Math.min(5000, Math.max(50, result.until * 1000 - Date.now())));
    return () => clearTimeout(timer);
  }, [time, result]);
  return { result, time, refresh: () => setRevision(n => n + 1) };
}

export function age(report: Reading, time: number): string {
  const coverage = report.state === "partial" ? "Partial coverage · " : "";
  const seconds = Math.max(0, time - report.observed);
  const duration = seconds < 60 ? seconds + "s" : Math.floor(seconds / 60) + "m";
  return coverage + "Cached · " + duration + " old";
}

export const clock = (stamp: number) => new Date(stamp * 1000).toLocaleTimeString(undefined,
  { hour: "2-digit", minute: "2-digit", second: "2-digit" });
export const date = (stamp: number) => new Date(stamp * 1000).toLocaleString(undefined,
  { weekday: "short", day: "numeric", month: "short", hour: "2-digit", minute: "2-digit" });

export function symbol(field: Metric) {
  if (field.urgent) return { source: Icon.ExclamationMark, tintColor: Color.Orange };
  if (field.id === "agents.waiting") return Icon.Hourglass;
  if (field.id === "agents.busy") return Icon.TwoPeople;
  if (field.id.startsWith("timers.")) return Icon.Clock;
  if (field.id.startsWith("quota.")) return Icon.Gauge;
  if (field.id.endsWith(".power")) return Icon.Bolt;
  if (field.id.endsWith(".writes") || field.id.endsWith(".transfers")) return Icon.HardDrive;
  if (field.id.startsWith("fleet.")) return Icon.Desktop;
  return Icon.ComputerChip;
}
