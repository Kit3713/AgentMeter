// Synthetic reports only. No user installation is discovered or launched.
const test = require("node:test");
const assert = require("node:assert/strict");
const { EventEmitter } = require("node:events");
const { configuration, current, decode, short, percent, watchArgs } = require("../out/report");
const { candidates, allowed, launchSpec } = require("../out/install");
const { Feed, Lines } = require("../out/stream");

const config = (overrides = {}) => configuration(key => ({ enabled: true, ...overrides })[key]);
const now = Math.floor(Date.now() / 1000);
const saved = (values = {}) => ({
  host: "@local", source: "cached", schema: 1, scope: "local", state: "fresh", preset: "attention",
  observedAt: now - 5, validUntil: now + 75, title: "1 waiting", detail: "2 active · 0 expired",
  compact: "1 waiting · 2 active", waiting: 1, waitingComplete: true, busy: 2, expired: 0,
  metrics: [{ id: "agents.waiting", label: "Waiting", text: "1" }],
  quotas: [{ label: "Codex", minutes: 300, leftPct: 0.7, reset: now + 200 }],
  ...values
});

test("disabled by default and no untrusted CLI arguments", () => {
  assert.throws(() => watchArgs(configuration(() => undefined)));
  assert.deepEqual(watchArgs(config()), ["glance", "--json", "--watch", "--interval", "15", "--preset", "attention"]);
  assert.deepEqual(watchArgs(config({ target: "@fleet" })).slice(-1), ["--fleet"]);
  for (const target of ["builder", "id:" + "a".repeat(32)]) {
    assert.deepEqual(watchArgs(config({ target })).slice(-2), ["--machine", target]);
  }
  for (const target of ["--inspect", "invalid host", "../test", "abc\n", "", "id:1234", "@remote", null]) {
    assert.throws(() => watchArgs(config({ target })));
  }
  assert.equal(config({ interval: 0 }).interval, 15);
  assert.equal(config({ preset: "--version" }).preset, "attention");
});

test("only standard installations or their pinned package-manager layouts can resolve", () => {
  const mac = { os: "darwin", arch: "arm64", home: "/Users/demo", uid: 501 };
  const windows = { os: "win32", arch: "x64", home: "C:\\Users\\demo", uid: -1 };
  const linux = { os: "linux", arch: "x64", home: "/home/demo", uid: 1000 };
  assert.deepEqual(candidates({ ...linux, arch: "unsupported" }), []);
  for (const platform of [mac, linux, windows]) {
    for (const entry of candidates(platform)) {
      assert.equal(allowed(platform, entry, entry), true);
      assert.equal(allowed(platform, entry, "/project/bin/agentmeter"), false);
      assert.equal(allowed(platform, entry, "C:\\project\\agentmeter.exe"), false);
    }
    assert.equal(allowed(platform, "agentmeter", "agentmeter"), false);
  }
  const [brew, , , local] = candidates(linux);
  assert.ok(allowed(linux, brew, "/home/linuxbrew/.linuxbrew/Cellar/agentmeter-desktop/0.9.7/bin/agentmeter"));
  assert.ok(allowed(linux, brew, "/home/linuxbrew/.linuxbrew/Cellar/agentmeter-cli/0.9.7/libexec/agentmeter"));
  assert.ok(allowed(linux, local, "/home/demo/.local/lib/AgentMeter-CLI/agentmeter"));
  const [, scoop] = candidates(windows);
  assert.ok(allowed(windows, scoop, scoop.replace("current", "0.9.7")));
  assert.ok(!allowed(windows, scoop, scoop.replace("current", "other")));
  assert.deepEqual(Object.keys(launchSpec(linux, local).env).sort(), ["HOME", "LANG", "PATH"]);
  assert.equal(launchSpec(linux, local).cwd, "/home/demo/.local/bin");
});

test("local, selected headless, partial Fleet and older reports never borrow another host", () => {
  const local = decode(saved(), config(), now);
  assert.ok(current(local, now));
  assert.equal(short(local, "quota", now), "Codex <1% left");
  assert.equal(short(local, "expired", now), "0 expired");
  assert.equal(short(local, "headline", now + 75), "Stale");
  assert.deepEqual([null, 0, 0.3, 99.9, 100].map(percent), ["—", "0%", "<1%", ">99%", "100%"]);
  const selected = config({ target: "builder" });
  assert.equal(decode(saved(), selected, now), undefined);
  assert.equal(decode(saved({ host: "other", scope: "machine" }), selected, now), undefined);
  const server = decode(saved({ host: "builder", scope: "machine", busy: null, quotas: [], waitingComplete: false }), selected, now);
  assert.equal(short(server, "busy", now), "— busy");
  assert.equal(short(server, "quota", now), "Quota —");
  const mixed = decode(saved({ host: "@fleet", scope: "fleet", state: "partial", waitingComplete: false }),
                       config({ target: "@fleet" }), now);
  assert.equal(short(mixed, "waiting", now), "1 verified wait");
  for (const changes of [{ state: "denied" }, { state: "stale" }, { state: "unavailable" },
                         { validUntil: null }, { observedAt: now + 11 }, { validUntil: now }]) {
    const gap = decode(saved(changes), config(), now);
    assert.ok(!current(gap, now));
    assert.equal(gap.title, "");
    assert.equal(gap.waiting, null);
    assert.deepEqual(gap.metrics, []);
    assert.deepEqual(gap.quotas, []);
  }
  assert.equal(decode(saved({ schema: 2 }), config(), now), undefined);
  const bad = decode(saved({ title: "$(icon)", busy: true, private: "private text",
    quotas: [{ minutes: 300, label: "Plan", leftPct: 12, reset: now }] }), config(), now);
  assert.equal(bad.title, "");
  assert.equal(bad.quotas[0].left, null);
  assert.equal(bad.busy, null);
  assert.ok(!JSON.stringify(bad).includes("private text"));
});

test("a forecast must match a current allowance and have its own live deadline", () => {
  const outlook = { ...saved().quotas[0], forecast: "Likely to reset first", forecastUntil: now + 20 };
  function forecast(changes) {
    return decode(saved({ quotas: [{ ...outlook, ...changes }] }), config(), now).quotas[0].forecast;
  }
  assert.equal(forecast({}).text, outlook.forecast);
  for (const row of [{ leftPct: null }, { forecastUntil: now }, { forecastUntil: now + 201 },
                     { forecastUntil: null }, { forecast: "$(bell)" }]) {
    assert.equal(forecast(row), undefined);
  }
});

test("bounded stream supports CRLF and split UTF-8, rejects unbounded or malformed input", () => {
  const lines = new Lines(), read = [];
  const bytes = Buffer.from('{"value":"·"}\r\n{}\n');
  for (const byte of bytes) lines.push(Buffer.from([byte]), item => read.push(item));
  assert.deepEqual(read, [{ value: "·" }, {}]);
  assert.throws(() => lines.push(Buffer.alloc(16386), () => {}));
  assert.throws(() => new Lines().push(Buffer.from("not JSON\n"), () => {}));
});

const nextTurn = () => new Promise(resolve => setImmediate(resolve));
test("switching hosts stops exactly one reader, discards late output and clears denied or older reports", async () => {
  const updates = [], processes = [];
  const feed = new Feed(value => updates.push(value), async () => ({}), (install, args) => {
    const proc = Object.assign(new EventEmitter(), { stdout: new EventEmitter(), args, stops: 0,
      kill() { this.stops++; return true; },
      write(row) { this.stdout.emit("data", Buffer.from(JSON.stringify(row) + "\n")); }
    });
    processes.push(proc);
    return proc;
  });
  feed.change(config());
  await nextTurn();
  const first = processes[0];
  first.write(saved());
  assert.equal(updates.at(-1).waiting, 1);
  feed.change(config({ target: "builder" }));
  feed.change(config({ target: "@fleet" }));
  first.write(saved({ waiting: 75 }));
  assert.equal(updates.at(-1), "Opening");
  assert.equal(first.stops, 1);
  assert.equal(processes.length, 1);
  first.emit("close");
  await nextTurn();
  const second = processes[1];
  assert.equal(second.args.at(-1), "--fleet");
  second.write(saved({ scope: "fleet", host: "@fleet", state: "denied" }));
  assert.equal(updates.at(-1).state, "denied");
  assert.equal(updates.at(-1).waiting, null);
  second.write({ schema: 0 });
  assert.equal(updates.at(-1), "Incompatible");
  assert.equal(second.stops, 1);
  feed.dispose();
  second.emit("close");
  await nextTurn();
  assert.equal(processes.length, 2);
});

test("switching off during discovery never launches the CLI", async () => {
  let finish, calls = 0;
  const feed = new Feed(() => {}, () => new Promise(resolve => { finish = resolve; }), () => { calls++; });
  feed.change(config());
  feed.dispose();
  finish({});
  await nextTurn();
  assert.equal(calls, 0);
});
