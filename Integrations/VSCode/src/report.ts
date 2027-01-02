// AgentMeter owns the calculations. The extension selects presentation fields
// from glance v1 and expires them, without parsing the user's agent logs.
export const presets = ["attention", "quota", "build", "local", "fleet"] as const;
const formats = ["headline", "summary", "quota", "waiting", "busy", "expired"] as const;
const colors = ["theme", "mint", "sky", "amber", "violet"] as const;
export type Config = {
  enabled: boolean; target: string; preset: typeof presets[number];
  text: typeof formats[number]; color: typeof colors[number]; interval: number;
};

export function validTarget(target: unknown): target is string {
  return typeof target === "string" && /^(?:@local|@fleet|id:[0-9a-f]{32}|[A-Za-z0-9][A-Za-z0-9_-]{0,31})$/.test(target);
}

export function configuration(userValue: (key: string) => unknown): Config {
  function choice<T extends string>(key: string, allowed: readonly T[], fallback: T): T {
    const value = userValue(key);
    return allowed.includes(value as T) ? value as T : fallback;
  }
  const target = userValue("target");
  const interval = userValue("interval");
  return {
    enabled: userValue("enabled") === true,
    // An invalid selection must not silently report this computer instead.
    target: target === undefined ? "@local" : validTarget(target) ? target : "",
    interval: typeof interval === "number" && Number.isInteger(interval) &&
              interval >= 5 && interval <= 120 ? interval : 15,
    preset: choice("preset", presets, "attention"),
    text: choice("text", formats, "headline"),
    color: choice("color", colors, "theme"),
  };
}

export function watchArgs(config: Config): string[] {
  const { target, preset, interval } = config;
  if (!config.enabled || !validTarget(target) || !presets.includes(preset) ||
      !Number.isInteger(interval) || interval < 5 || interval > 120) throw new Error("Invalid settings");
  const args = ["glance", "--json", "--watch", "--interval", String(interval), "--preset", preset];
  if (target === "@fleet") args.push("--fleet");
  else if (target !== "@local") args.push("--machine", target);
  return args;
}

type Plain = Record<string, unknown>;
type Metric = { label: string; text: string; deadline?: number };
type Quota = {
  label: string; minutes: number; left: number | null; reset: number | null;
  forecast?: { text: string; until: number };
};
export type Report = {
  host: string; state: "stale" | "denied" | "unavailable" | "fresh" | "partial";
  observed: number | null; until: number | null; title: string; detail: string; compact: string;
  waiting: number | null; complete: boolean; busy: number | null; expired: number | null;
  metrics: Metric[]; quotas: Quota[];
};

const object = (v: unknown): v is Plain => !!v && typeof v === "object" && !Array.isArray(v);
const count = (v: unknown) => typeof v === "number" && Number.isSafeInteger(v) && v >= 0 ? v : null;
// No markdown, codicon substitutions, bidi controls, escape codes or line breaks.
const line = (v: unknown, max = 128): string =>
  typeof v === "string" && v.length <= max && !/[$\p{Cc}\p{Cf}\p{Zl}\p{Zp}]/u.test(v) ? v : "";

export function hostTitle(target: string): string {
  if (target === "@local") return "This computer";
  if (target === "@fleet") return "Fleet";
  return !validTarget(target) || target.startsWith("id:") || /^[0-9a-f]{32}$/i.test(target)
    ? "Managed computer" : target;
}

export function decode(input: unknown, config: Config, now: number): Report | undefined {
  const target = config.target;
  const scope = target === "@local" ? "local" : target === "@fleet" ? "fleet" : "machine";
  if (!validTarget(target) || !object(input) || input.schema !== 1 || input.source !== "cached" ||
      input.preset !== config.preset || input.scope !== scope || typeof input.host !== "string") return;
  if (scope === "machine") {
    if (!/^[A-Za-z0-9][A-Za-z0-9_-]{0,31}$/.test(input.host)) return;
    if (!target.startsWith("id:") && hostTitle(target) !== "Managed computer" &&
        input.host.toLowerCase() !== target.toLowerCase()) return;
  } else if (input.host !== target) return;
  const state = input.state;
  if (state !== "stale" && state !== "denied" && state !== "unavailable" &&
      state !== "fresh" && state !== "partial") return;
  const observed = count(input.observedAt), until = count(input.validUntil);
  const report: Report = {
    host: hostTitle(input.host), state, observed, until: null, title: "", detail: "", compact: "",
    waiting: null, complete: false, busy: null, expired: null, metrics: [], quotas: []
  };
  if (state !== "fresh" && state !== "partial") return report;
  if (!observed || observed > now + 10 || !until || until <= now) {
    report.state = "stale";
    return report;
  }
  report.until = until;
  report.title = line(input.title);
  report.detail = line(input.detail, 320);
  report.compact = line(input.compact);
  report.waiting = count(input.waiting);
  report.complete = input.waitingComplete === true;
  report.busy = count(input.busy);
  report.expired = count(input.expired);
  if (Array.isArray(input.metrics)) {
    for (const metric of input.metrics.slice(0, 8)) {
      if (!object(metric)) continue;
      const label = line(metric.label), text = line(metric.text);
      const deadline = metric.unit === "unix" && (metric.id === "timers.next" || metric.id === "quota.reset")
        ? count(metric.value) ?? undefined : undefined;
      if (label && text) report.metrics.push({ label, text, deadline });
    }
  }
  if (Array.isArray(input.quotas)) {
    for (const item of input.quotas.slice(0, 32)) {
      if (!object(item) || (item.minutes !== 300 && item.minutes !== 10080)) continue;
      const label = line(item.label), reset = count(item.reset);
      if (!label) continue;
      const pct = item.leftPct;
      const left = reset !== null && reset > now && typeof pct === "number" && pct >= 0 && pct <= 100 ? pct : null;
      const outlook = line(item.forecast);
      const end = count(item.forecastUntil);
      const forecast = left !== null && reset && outlook && end && now < end && end <= reset
        ? { text: outlook, until: end } : undefined;
      report.quotas.push({ label, minutes: item.minutes, reset, left, forecast });
      if (left !== null && reset !== null) report.until = Math.min(report.until, reset);
    }
  }
  return report;
}

export function current(report: Report, now: number): boolean {
  return report.until !== null && now < report.until && !!report.observed && report.observed <= now + 10;
}

export function percent(left: number | null): string {
  if (left === null) return "—";
  if (left > 0 && left < 1) return "<1%";
  if (left > 99 && left < 100) return ">99%";
  return Math.round(left) + "%";
}

export function short(report: Report, text: Config["text"], now: number): string {
  if (!current(report, now)) {
    return report.state === "denied" ? "Access denied" :
      report.state === "unavailable" ? "Unavailable" : "Stale";
  }
  switch (text) {
    case "quota": {
      // The CLI orders reported windows by remaining allowance.
      const tight = report.quotas.find(q => q.left !== null);
      return tight ? tight.label + " " + percent(tight.left) + " left" : "Quota —";
    }
    case "waiting": return (report.waiting ?? "—") +
      (report.complete ? " waiting" : report.waiting === 1 ? " verified wait" : " verified waits");
    case "busy": return (report.busy ?? "—") + " busy";
    case "expired": return (report.expired ?? "—") + " expired";
    case "summary": return report.compact || report.title || "No summary";
    default: return report.title || "No summary";
  }
}
