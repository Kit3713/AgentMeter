import { test } from "node:test";
import assert from "node:assert/strict";
import { readFile } from "node:fs/promises";
import { argumentsFor, current, decode, hostName, presets, remaining, select } from "../src/reading.mts";

const now = 1_800_000_000;
const local = select("local", "attention");
const fixture = (choice = local) => ({
  schema: 1, source: "cached", ...choice, state: "fresh", observedAt: now - 20, ageSeconds: 20,
  validUntil: now + 24, waiting: 1, waitingComplete: true, busy: null, expired: 2,
  metrics: [
    { id: "agents.waiting", text: "1", value: 1 },
    { id: "timers.expired", text: "2", value: 2 },
  ],
  quotas: [{
    provider: 0, label: choice.scope === "fleet" ? "Builder · Codex" : "Codex",
    minutes: 300, leftPct: 38.2, reset: now + 90, forecast: "≈1m left", forecastUntil: now + 24,
  }],
});
const parse = (changes, choice = local) => decode(JSON.stringify({ ...fixture(choice), ...changes }), choice, now);

test("all fifteen choices are fixed one-shot commands, never a fallback", () => {
  let cases = 0;
  for (const scope of ["local", "machine", "fleet"]) {
    for (const preset of Object.keys(presets)) {
      const choice = select(scope, preset, "Builder");
      const args = scope === "local" ? [] : scope === "fleet" ? ["--fleet"] : ["--machine", "Builder"];
      assert.deepEqual(argumentsFor(choice), ["glance", "--preset", preset, ...args, "--json"]);
      assert.equal(hostName(choice), scope === "local" ? "This Mac" : scope === "fleet" ? "Fleet" : "Builder");
      assert.equal(parse({}, choice).state, "fresh");
      assert.equal(parse({ host: "other" }, choice), "error");
      assert.equal(parse({ scope: scope === "local" ? "machine" : "local" }, choice), "error");
      assert.equal(parse({ source: "live" }, choice), "error");
      assert.equal(parse({ preset: "other" }, choice), "error");
      cases++;
    }
  }
  assert.equal(cases, 15);
  for (const host of ["", "-o", "--fleet", "@local", "../../app", "A\n", "id:abcd", "a".repeat(32), "z".repeat(33)]) {
    assert.equal(select("machine", "attention", host), undefined);
    assert.throws(() => argumentsFor({ scope: "machine", preset: "attention", host }));
  }
  assert.throws(() => argumentsFor({ scope: "local", preset: "attention", host: "Builder" }));
  assert.equal(select("invalid", "quota"), undefined);
  for (const preset of ["toString", "__proto__", "--watch", "attention --machine"]) {
    assert.equal(select("local", preset), undefined);
  }
});

test("denial, revoked access, old reporters and missing evidence do not carry old values", () => {
  const machine = select("machine", "attention", "Builder");
  for (const state of ["denied", "stale", "unavailable"]) assert.equal(parse({ state }, machine), state);
  const report = parse({ waiting: null, metrics: [{ id: "ai.cpu", text: "3.4%", value: 3.4 }] }, machine);
  assert.deepEqual(report.metrics.map(m => m.id), ["ai.cpu"]);
  assert.equal(parse({ state: "partial", quotas: [], metrics: [] }, machine), "unavailable");
  assert.equal(parse({ schema: 0 }, machine), "error");
  const old = parse({ validUntil: undefined, waitingComplete: undefined }, machine);
  assert.equal(old.until, now + 15);
  assert.equal(old.metrics[0].label, "Verified waits");
  assert.equal(parse({ validUntil: undefined, ageSeconds: 62, observedAt: now - 62 }), "stale");
});

test("clear at the earliest source, timer or provider deadline and on clock rollback", () => {
  const report = parse({});
  assert.equal(current(report, now + 23), report);
  assert.equal(current(report, now + 24), "stale");
  assert.equal(current(report, now - 1), "stale");
  assert.equal(parse({ validUntil: now }), "stale");
  assert.equal(parse({ observedAt: now + 11 }), "error");
  assert.equal(parse({ ageSeconds: -2 }), "error");
  assert.equal(parse({ metrics: [{ id: "timers.next", text: "in 4s", value: now + 4 }] }).until, now + 4);
  assert.equal(parse({ quotas: [{ ...fixture().quotas[0], reset: now + 3 }] }).until, now + 3);
  assert.equal(parse({ quotas: [{ ...fixture().quotas[0], reset: now }] }), "stale");
  assert.equal(parse({ quotas: [], validUntil: now + 2000 }).until, now + 300);
});

test("partial Fleet totals label only verified waits, distinguish Windows transfers and estimated power", () => {
  const fleet = select("fleet", "attention");
  const report = parse({
    state: "partial", waiting: 0, waitingComplete: false,
    metrics: [
      { id: "agents.waiting", text: "0", value: 0 },
      { id: "system.power", label: "Estimated system power", text: "46 W", value: 46 },
      { id: "ai.transfers", text: "3 MB/s" },
      { id: "children.transfers", text: "<0.1 B/s" },
      { id: "ai.power", text: "3.2 W" },
      { id: "local.power", text: "2.8 W" },
      { id: "timers.expired", text: "2", value: 2 },
    ],
  }, fleet);
  assert.equal(report.state, "partial");
  assert.equal(report.metrics[0].urgent, true);
  assert.deepEqual(report.metrics.map(m => m.label), [
    "Expired timers", "Verified waits", "Estimated system power", "Windows process transfers",
    "Windows child transfers", "Estimated AI power", "Estimated local AI power",
  ]);
  assert.equal(report.quotas[0].label, "Builder · Codex");
});

test("allowances stay separate and preserve exact window, bounds and optional forecasts", () => {
  const families = ["Codex", "Claude", "AG Gemini", "AG Claude/GPT", "Grok"];
  const texts = ["≈2h 10m left", "Likely lasts to reset", "Limit reached", "Resets in 2d 3h", "No recent use"];
  const quotas = families.map((label, provider) => ({
    label: label + " 2", provider, minutes: provider % 2 ? 10080 : 300, leftPct: [0, 1, 50, 99.8, 100][provider],
    reset: now + 4 * 86400, forecast: texts[provider], forecastUntil: now + 10,
  }));
  const report = parse({ quotas });
  assert.equal(report.until, now + 10);
  assert.deepEqual(report.quotas.map(q => q.forecast), texts);
  assert.deepEqual(report.quotas.map(q => q.window), ["5h", "7d", "5h", "7d", "5h"]);
  assert.deepEqual(report.quotas.map(q => remaining(q.left)), ["0%", "1%", "50%", ">99%", "100%"]);
  assert.equal(remaining(0.03), "<1%");
  assert.equal(remaining(null), "Unknown");
  const noEstimate = parse({ quotas: [{ ...quotas[0], forecastUntil: now }] });
  assert.equal(noEstimate.quotas[0].forecast, undefined);
  for (const forecast of ["Early ≈3d 2h left", "Early · Reset first", "Budget 2.8 pp/h", "Budget <0.01 pp/h"]) {
    assert.equal(parse({ quotas: [{ ...quotas[0], forecast }] }).quotas[0].forecast, forecast);
  }
  const unknown = parse({ quotas: [{ ...quotas[0], provider: null, leftPct: null, label: "forbidden" }] });
  assert.equal(unknown.quotas[0].label, "Allowance");
});

test("no free-form private strings, extra output, duplicates or out-of-range values survive", () => {
  const marker = "forbidden";
  const report = parse({
    title: marker, compact: marker, detail: marker, owner: marker, installationID: marker,
    metrics: [{ id: "ai.cpu", label: marker, text: "0.1%" }],
    quotas: [{ ...fixture().quotas[0], forecast: marker }],
  });
  assert.equal(report.state, "fresh");
  assert.ok(!JSON.stringify(report).includes(marker));
  for (const metric of [{ id: "ai.cpu", text: "1%\n/bad" }, { id: marker, text: "1" },
    { id: "timers.next", text: "in 30m" }, { id: "agents.waiting", text: "0", value: 0 }]) {
    assert.equal(parse({ metrics: [metric] }), "error");
  }
  for (const fields of [{ provider: 42 }, { label: marker }, { label: "Claude" }, { leftPct: 101 }, { leftPct: -1 },
    { leftPct: true }, { minutes: 60 }]) {
    assert.equal(parse({ quotas: [{ ...fixture().quotas[0], ...fields }] }), "error");
  }
  assert.equal(parse({ metrics: [fixture().metrics[0], fixture().metrics[0]] }), "error");
  assert.equal(parse({ quotas: Array(33).fill(fixture().quotas[0]) }), "error");
  assert.equal(parse({ title: "×".repeat(9000) }), "error");
  assert.equal(decode(JSON.stringify(fixture()) + "\n{}", local, now), "error");
});

test("only the opt-in menu and a single interactive command are declared", async () => {
  const manifest = JSON.parse(await readFile(new URL("../package.json", import.meta.url)));
  assert.deepEqual(manifest.platforms, ["macOS"]);
  assert.deepEqual(manifest.commands.map(c => c.mode), ["view", "menu-bar"]);
  assert.equal(manifest.commands[1].disabledByDefault, true);
  assert.ok(manifest.commands.every(c => !c.interval && !c.arguments));
  assert.equal(manifest.preferences.find(p => p.name === "target").default, "local");
  assert.deepEqual(manifest.preferences.find(p => p.name === "menuPreset").data.map(d => d.value), Object.keys(presets));
});
