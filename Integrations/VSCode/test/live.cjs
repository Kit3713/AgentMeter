// Launched by live.py with a marked temporary home. Never use the editor's
// installation discovery in this probe. The shipped extension excludes tests.
const assert = require("node:assert/strict");
const { lstatSync } = require("node:fs");
const { isAbsolute } = require("node:path");
const { Feed } = require("../out/stream");
const { configuration } = require("../out/report");
const [executable, id, mode] = process.argv.slice(2);
const cwd = process.cwd();
assert.ok(isAbsolute(executable));
assert.equal(cwd, process.env.AGENTMETER_TEST_HOME);
assert.equal(cwd, process.env.HOME);
assert.ok(lstatSync(".agentmeter-test").isFile());

async function read(target, preset) {
  const config = configuration(key => ({ target, preset, enabled: true })[key]);
  return new Promise((resolve, reject) => {
    const feed = new Feed(report => {
      if (report === "Opening") return;
      feed.dispose();
      if (typeof report === "string") reject(new Error("Reader failed: " + report));
      else resolve(report);
    }, async () => ({ executable, cwd, env: process.env }));
    feed.change(config);
  });
}

(async () => {
  const local = await read("@local", "local");
  const managed = await read("id:" + id, "build");
  const fleet = await read("@fleet", "fleet");
  const denied = await read("id:" + "0".repeat(32), "quota");
  assert.equal(denied.state, "denied");
  assert.equal(denied.waiting, null);
  assert.equal(denied.quotas.length, 0);
  const missing = await read("missing", "attention");
  assert.equal(missing.state, "unavailable");
  assert.equal(missing.busy, null);
  if (mode === "fresh") {
    assert.equal(local.busy, 1);
    assert.equal(local.quotas.length, 2);
    assert.equal(managed.host, "builder");
    assert.equal(managed.waiting, 1);
    assert.equal(managed.expired, 1);
    assert.ok(managed.metrics.some(row => row.label === "Windows child transfers"));
    assert.equal(fleet.busy, 3);
    assert.equal(fleet.complete, true);
  } else {
    for (const report of [local, managed, fleet]) {
      assert.equal(report.busy, null);
      assert.equal(report.metrics.length, 0);
      assert.equal(report.quotas.length, 0);
    }
  }
  console.log("VS Code reader passed on local, selected machine, Fleet, denied and missing targets: " + mode);
})().catch(error => { console.error(error); process.exitCode = 1; });
