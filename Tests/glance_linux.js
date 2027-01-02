// Synthetic parser and stream tests only. No shell or real CLI is executed.
"use strict";
const assert = require("node:assert/strict");
const fs = require("node:fs");
const path = require("node:path");
const vm = require("node:vm");

const spawn = [];
const clocks = new Map();
let now = 1800000000;
const api = {
    Date: class extends Date { static now() { return now * 1000; } },
    Gio: {
        Cancellable: class {
            cancel() { this.canceled = true; }
        },
        SubprocessFlags: {STDOUT_PIPE: 1, STDERR_SILENCE: 2},
        Subprocess: {
            new(argv, flags) {
                assert.equal(flags, 3);
                const process = {
                    argv,
                    get_stdout_pipe() { return this; },
                    read_bytes_async(limit, priority, cancel, callback) {
                        this.cancel = cancel;
                        this.callback = callback;
                        assert.equal(limit, 4096);
                    },
                    read_bytes_finish(result) { return {get_data: () => result}; },
                    send_signal(signal) { assert.equal(signal, 15); this.stopped = true; },
                    send(bytes) { this.callback(this, bytes); }
                };
                spawn.push(process);
                return process;
            }
        }
    },
    GLib: {
        PRIORITY_DEFAULT: 0, SOURCE_CONTINUE: true,
        timeout_add_seconds(priority, interval, callback) {
            assert.equal(interval, 1);
            const key = clocks.size + 1;
            clocks.set(key, callback);
            return key;
        },
        Source: {remove(key) { assert.equal(clocks.delete(key), true); }}
    }
};
vm.createContext(api);
for (const name of ["Glance", "Stream"])
    vm.runInContext(fs.readFileSync(path.resolve(__dirname, "../Integrations/Linux/common", name + ".js"), "utf8"), api);

function fixture(extra = {}) {
    return JSON.stringify({
        schema: 1, scope: "machine", host: "builder", source: "cached", state: "fresh",
        title: "1 waiting", detail: "2 busy · 18 MB/s AI writes", compact: "1 waiting · 2 busy",
        preset: "attention", observedAt: now - 12, ageSeconds: 12, validUntil: now + 50,
        metrics: [{id: "ai.power", label: "Estimated AI power", text: "<0.1 W"}],
        quotas: [{provider: 3, label: "AG Claude/GPT", minutes: 10080, leftPct: 32, reset: now + 200},
            {provider: 0, label: "Codex", minutes: 300, leftPct: 80, reset: now + 120}],
        ...extra
    });
}
function parse(extra, target = "builder") {
    return api.parseReading(fixture(extra), target, "attention", now);
}

for (const target of ["", "a;b", "a\nb", "a\n", "a b", "é", "-h", "id:abc", "../../other", "@x",
    "a$HOME", "a|test", "a>test", "A".repeat(32), "b".repeat(33), "agentmeter$(id)", null, 42]) {
    assert.equal(api.command(target, "build", true).length, 0);
    assert.equal(api.snapshotCommand(target, "build"), "");
}
for (const preset of ["--machine", "quota;echo", "Build", null])
    assert.equal(api.snapshotCommand("work", preset), "");
assert.equal(api.snapshotCommand("Builder-2_s", "quota"),
    "timeout -k 2s 10s agentmeter glance --json --preset quota --machine builder-2_s");
assert.equal(api.command("@local", "attention", true).join(" "),
    "agentmeter glance --json --preset attention --watch --interval 30");
assert.equal(api.command("@fleet", "fleet", false).join(" "),
    "agentmeter glance --json --preset fleet --fleet");
for (const extra of [{schema: 2}, {host: "other"}, {scope: "local"}, {preset: "local"},
    {source: "ssh"}, {title: "/private/path"}, {title: "D:\\temp"}, {compact: "<b>login</b>"},
    {observedAt: now + 100}, {title: "id:" + "a".repeat(32)}, {title: "a@b.org"},
    {quotas: Array(33).fill({})}, {metrics: Array(9).fill({})}, {title: "\u202eabc"}])
    assert.equal(parse(extra).state, "unavailable");
const frame = parse();
assert.equal(frame.metrics[0].text, "<0.1 W");
assert.equal(api.choose(frame, 3, 10080).left, 32);
assert.equal(api.choose(frame, 3, 300), null);
assert.equal(api.choose(frame, -1, 300).provider, 0);
assert.equal(api.percentage(0.1), "<1%");
assert.equal(api.percentage(99.9), ">99%");
assert.equal(api.percentage(0), "0%");
assert.equal(api.atlas(3, true), "marks/3-dark.png");
assert.equal(api.atlas("..", true), "marks/0-dark.png");
assert.equal(api.atTime(frame, now + 49), frame);
assert.equal(api.atTime(frame, now + 50).state, "stale");
assert.equal(api.atTime(frame, now - 1).state, "stale");
assert.equal(parse({validUntil: 0}).state, "stale");
assert.equal(parse({observedAt: now - 200, validUntil: null}).state, "stale");
assert.equal(parse({observedAt: null, ageSeconds: null, validUntil: null}).state, "unavailable");
assert.equal(parse({quotas: [{provider: 1, label: "Claude", minutes: 300, leftPct: 90, reset: now}]}).state, "stale");
const next = {provider: 1, label: "Claude", minutes: 300, leftPct: 90, reset: now + 300,
    forecast: "≈2m left", forecastUntil: now + 5};
assert.equal(parse({quotas: [next]}).quotas[0].forecast, next.forecast);
assert.equal(parse({quotas: [next]}).expires, now + 5);
assert.equal(parse({quotas: [{...next, forecastUntil: now}]}).quotas[0].forecast, "");
assert.equal(parse({quotas: [{...next, forecast: "/private/path"}]}).quotas[0].forecast, "");
assert.equal(parse({scope: "fleet", host: "@fleet"}, "@fleet").state, "fresh");
assert.equal(parse({scope: "local", host: "@local", quotas: [], state: "partial"}, "@local").state, "partial");
for (const state of ["denied", "unavailable", "stale", "unknown"]) {
    const hidden = parse({state});
    assert.equal(hidden.quotas.length + hidden.metrics.length, 0);
    assert.equal(hidden.title + hidden.detail + hidden.compact, "");
}
const config = {target: "builder", preset: "attention", provider: 3, minutes: 0, showPercentage: true};
assert.equal(api.presentation(frame, config, s => s).label, "builder · 32%");
assert.equal(api.presentation(frame, {...config, summaryOnly: true}, s => s).label, "builder · 1 waiting · 2 busy");
assert.equal(api.presentation(parse({state: "denied"}), config, s => s).label, "builder · Access denied");
assert.equal(api.scopeChoices("builder").join(), "@local,@fleet,builder");
assert.equal(api.scopeChoices("bad;alias").join(), "@local,@fleet");
const plans = api.presentation(frame, {...config, showReset: true}, s => s);
assert.ok(plans.label.startsWith("builder · 32% · "));
assert.ok(plans.lines[plans.firstQuota].includes("Resets "));
const idle = {waitingComplete: true, waiting: 0, busy: 0, expired: 0};
assert.ok(api.presentation(parse(idle), {...config, hideIdle: true}, s => s).hide);
assert.ok(!api.presentation(parse(idle), config, s => s).hide);
for (const changed of [{waitingComplete: false}, {waitingComplete: undefined},
    {state: "partial"}, {state: "stale"}, {state: "denied"}, {busy: null}, {expired: 1}, {waiting: 1}])
    assert.ok(!api.presentation(parse({...idle, ...changed}), {...config, hideIdle: true}, s => s).hide);

const updates = [];
const stop = api.subscribe("builder", "attention", row => updates.push(row),
    bytes => new TextDecoder("utf-8", {fatal: true}).decode(bytes));
assert.equal(spawn.length, 1);
const line = Buffer.from(fixture() + "\n");
const split = line.indexOf(194) + 1;
spawn[0].send(line.subarray(0, split));
assert.equal(updates.length, 1);
spawn[0].send(line.subarray(split));
assert.equal(updates.at(-1).detail, "2 busy · 18 MB/s AI writes");
now += 51;
clocks.get(1)();
assert.equal(updates.at(-1).state, "stale");
spawn[0].send(Buffer.from(fixture() + "\n" + fixture({state: "denied"}) + "\n"));
assert.equal(updates.at(-1).state, "denied");
assert.equal(updates.at(-1).quotas.length, 0);
for (let i = 0; i < 5; ++i)
    spawn[0].send(Buffer.alloc(4096, 32));
assert.ok(spawn[0].stopped && spawn[0].cancel.canceled);
now += 30;
clocks.get(1)();
assert.equal(spawn.length, 2);
stop();
assert.ok(spawn[1].stopped && spawn[1].cancel.canceled && !clocks.size);
const count = updates.length;
spawn[1].send(Buffer.from(fixture() + "\n"));
assert.equal(updates.length, count);
api.subscribe("bad;hostname", "attention", row => assert.equal(row.state, "invalid"))();
assert.equal(spawn.length, 2);
console.log("PASS Linux scopes, input bounds, age, denied state, split quota, stream framing, retry and cancellation");
