// Only formatted, named Glance values may reach a Raycast component.
// The CLI owns measurement, rounding, permission checks and Fleet aggregation.
export const presets = {
  attention: "Attention",
  quota: "Allowances",
  build: "Build Load",
  local: "Local AI",
  fleet: "Fleet Coverage",
} as const;
export type Preset = keyof typeof presets;
export type Scope = "local" | "machine" | "fleet";
export type Selection = { scope: Scope; host: string; preset: Preset };
export type Settings = { target: Scope; machine?: string; menuPreset: Preset };
export const maximumBytes = 16_384;

function nickname(value: unknown): value is string {
  return typeof value === "string" && /^[a-zA-Z0-9][a-zA-Z0-9_-]{0,31}$/.test(value) &&
    !/^[a-fA-F0-9]{32}$/.test(value);
}

export function select(scope: unknown, preset: unknown, machine?: unknown): Selection | undefined {
  if (typeof preset !== "string" || !Object.hasOwn(presets, preset)) return;
  if (scope !== "local" && scope !== "machine" && scope !== "fleet") return;
  const host = scope === "local" ? "@local" : scope === "fleet" ? "@fleet" : nickname(machine) ? machine : undefined;
  if (host) return { scope, host, preset: preset as Preset };
}

export function hostName(s: Selection): string {
  return s.scope === "local" ? "This Mac" : s.scope === "fleet" ? "Fleet" : s.host;
}

export function argumentsFor(s: Selection): string[] {
  const choice = select(s.scope, s.preset, s.host);
  if (!choice || choice.host !== s.host) throw new Error("Invalid selection");
  const target = s.scope === "machine" ? ["--machine", s.host] : s.scope === "fleet" ? ["--fleet"] : [];
  return ["glance", "--preset", s.preset, ...target, "--json"];
}

const labels = {
  "agents.waiting": "Waiting", "agents.busy": "Busy",
  "timers.expired": "Expired timers", "timers.active": "Active timers", "timers.next": "Next timer",
  "quota.left": "Allowance left", "quota.reset": "Plan reset",
  "ai.cpu": "AI CPU", "ai.memory": "AI memory", "ai.writes": "AI writes",
  "ai.transfers": "Windows process transfers", "children.writes": "Child writes",
  "children.transfers": "Windows child transfers",
  "system.power": "System power", "ai.power": "Estimated AI power", "local.power": "Estimated local AI power",
  "local.cpu": "Local AI CPU", "local.memory": "Local AI memory", "local.runtimes": "Local runtimes",
  "local.tokens": "Local tokens", "fleet.reporting": "Reporting", "fleet.total": "Computers",
} as const;

export type Metric = { id: keyof typeof labels; label: string; text: string; urgent: boolean; deadline?: number };
export type Quota = { label: string; window: string; left: number | null; reset: number; forecast?: string };
export type Reading = {
  state: "fresh" | "partial";
  observed: number;
  readAt: number;
  until: number;
  noAI: boolean;
  metrics: Metric[];
  quotas: Quota[];
};
export type Missing = "loading" | "settings" | "install" | "error" | "unavailable" | "denied" | "stale";
export type Result = Reading | Missing;
type Row = Record<string, unknown>;

const row = (v: unknown): v is Row => !!v && typeof v === "object" && !Array.isArray(v);
const count = (v: unknown): v is number => typeof v === "number" && Number.isSafeInteger(v) && v >= 0;
const epoch = (v: unknown): v is number => count(v) && v > 0 && v <= 4_102_444_800;
const numberText = /^(?:<?[0-9]+(?:[.,][0-9]+)?(?:%|[KMB]| W| [kMGT]?B(?:\/s)?)?|in [0-9]+[dhms](?: [0-9]+[hm])?)$/;
const forecastText = /^(?:(?:Early )?≈[0-9]{1,5}[dhms](?: [0-9]{1,2}[hm])? left|Likely lasts to reset|Limit reached|Resets in [0-9]{1,5}[dhms](?: [0-9]{1,2}[hm])?|No recent use|Early · Reset first|Budget (?:<0\.01|[0-9][0-9., \u202F\u00A0]{0,14}) pp\/h)$/;

function metric(input: unknown, data: Row): Metric | undefined {
  if (!row(input) || typeof input.id !== "string" || !Object.hasOwn(labels, input.id) ||
      typeof input.text !== "string" || input.text.length > 80 || !numberText.test(input.text)) return;
  const id = input.id as Metric["id"];
  const { value, text } = input;
  if (value !== undefined && (typeof value !== "number" || !Number.isFinite(value) || value < 0)) return;
  const countKey = id === "agents.waiting" ? "waiting" : id === "agents.busy" ? "busy" :
    id === "timers.expired" ? "expired" : undefined;
  if (countKey && (!count(data[countKey]) || String(data[countKey]) !== text ||
      (value !== undefined && data[countKey] !== value))) return;
  const timed = id === "quota.reset" || id === "timers.next";
  if (timed && !epoch(value)) return;
  const label = id === "agents.waiting" && data.waitingComplete !== true ? "Verified waits" :
    id === "system.power" && input.label !== "System power" ? "Estimated system power" : labels[id];
  return { id, label, text, urgent: (countKey === "waiting" || countKey === "expired") && Number(text) > 0,
    deadline: timed && epoch(value) ? value : undefined };
}

const providers = ["Codex", "Claude", "AG Gemini", "AG Claude/GPT", "Grok"];
function quota(input: unknown, fleet: boolean, now: number): Quota | undefined {
  if (!row(input) || (input.minutes !== 300 && input.minutes !== 10080) || !epoch(input.reset)) return;
  const { provider, leftPct: left, reset, minutes } = input;
  if (left !== null && (typeof left !== "number" || !Number.isFinite(left) || left < 0 || left > 100)) return;
  let label = "Allowance";
  if (provider !== null) {
    if (!count(provider) || !providers[provider] || typeof input.label !== "string" || input.label.length > 80) return;
    const pieces = input.label.split(" · ");
    if (fleet ? pieces.length !== 2 || !nickname(pieces[0]) : pieces.length !== 1) return;
    const family = pieces.at(-1)?.replace(/ [0-9]{1,5}$/, "");
    if (family !== providers[provider]) return;
    label = input.label;
  }
  const forecast = provider !== null && left !== null &&
    epoch(input.forecastUntil) && now < input.forecastUntil && input.forecastUntil <= reset &&
    typeof input.forecast === "string" && input.forecast.length <= 48 && forecastText.test(input.forecast)
    ? input.forecast : undefined;
  return { label, window: minutes === 300 ? "5h" : "7d", left, reset, forecast };
}

export function decode(raw: string, selection: Selection, now: number): Result {
  if (!epoch(now) || Buffer.byteLength(raw) > maximumBytes + 1) return "error";
  let data: unknown;
  try { data = JSON.parse(raw); } catch { return "error"; }
  if (!row(data) || data.schema !== 1 || data.source !== "cached" || data.preset !== selection.preset ||
      data.scope !== selection.scope || data.host !== selection.host) return "error";
  const { state, observedAt, ageSeconds } = data;
  if (state === "denied" || state === "stale" || state === "unavailable") return state;
  if ((state !== "fresh" && state !== "partial") || !epoch(observedAt) || observedAt > now + 10 ||
      !count(ageSeconds) || ageSeconds >= now || !Array.isArray(data.metrics) || data.metrics.length > 8 ||
      !Array.isArray(data.quotas) || data.quotas.length > 32) return "error";
  const observed = Math.min(observedAt, now - ageSeconds);
  const expiry = data.validUntil ?? Math.min(now + 15, observed + 60);
  if (!epoch(expiry)) return "error";
  let until = Math.min(expiry, now + 300);
  const metrics: Metric[] = [], quotas: Quota[] = [];
  for (const entry of data.metrics) {
    const field = metric(entry, data);
    if (!field || metrics.some(m => m.id === field.id)) return "error";
    until = Math.min(until, field.deadline ?? until);
    metrics.push(field);
  }
  for (const entry of data.quotas) {
    const field = quota(entry, selection.scope === "fleet", now);
    if (!field) return "error";
    until = Math.min(until, field.reset, field.forecast ? entry.forecastUntil : until);
    quotas.push(field);
  }
  if (until <= now) return "stale";
  if (!metrics.length && !quotas.length) return "unavailable";
  if (selection.preset === "attention") metrics.sort((a, b) => Number(b.urgent) - Number(a.urgent));
  return { state, observed, readAt: now, until, noAI: data.title === "No AI detected", metrics, quotas };
}

export function current(result: Result, now: number): Result {
  return typeof result === "string" || (now >= result.readAt && now < result.until) ? result : "stale";
}

export function remaining(left: number | null): string {
  if (left === null) return "Unknown";
  if (left > 0 && left < 1) return "<1%";
  if (left > 99 && left < 100) return ">99%";
  return Math.round(left) + "%";
}
