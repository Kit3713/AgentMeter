import { test } from "node:test";
import assert from "node:assert/strict";
import { chmod, mkdir, mkdtemp, realpath, rename, rm, stat, symlink, writeFile } from "node:fs/promises";
import { tmpdir } from "node:os";
import { join } from "node:path";
import { select } from "../src/reading.mts";
import { serialReader, verifiedHelper } from "../src/reader.mts";

// A synthetic app containing plain data. No program or verifier is executed.
async function fixture(t) {
  const root = await mkdtemp(join(await realpath(tmpdir()), "agentmeter-raycast-"));
  t.after(async () => rm(root, { recursive: true, force: true }));
  const app = join(root, "AgentMeter.app"), helpers = join(app, "Contents", "Helpers"), file = join(helpers, "agentmeter");
  await mkdir(helpers, { recursive: true, mode: 0o755 });
  await writeFile(file, "fixture", { mode: 0o755 });
  return { app, helpers, file, account: { homedir: root, uid: (await stat(file)).uid } };
}

test("the app and helper must both pass their own verification", async t => {
  const { app, account, file } = await fixture(t);
  const checks = [];
  const verified = await verifiedHelper(app, account, async (program, args, home) => {
    assert.equal(program, "/usr/bin/codesign");
    assert.equal(home, account.homedir);
    assert.deepEqual(args.slice(0, 3), ["--verify", "--strict", "-R"]);
    assert.match(args[3], /^=anchor apple generic and certificate leaf\[subject.OU\] = "GLJ8P67KD7"/);
    checks.push(args);
  });
  assert.equal(verified, file);
  assert.deepEqual(checks.map(a => a.at(-1)), [app, file]);
  assert.match(checks[0][3], /identifier "io.github.kit3713.AgentMeter"/);
  for (const failed of [app, file]) {
    await assert.rejects(verifiedHelper(app, account, async (_, args) => {
      if (args.at(-1) === failed) throw Error("verification failed");
    }));
  }
});

test("reject links, writable or non-executable helpers and replacements during verification", async t => {
  const { app, account, helpers, file } = await fixture(t);
  let calls = 0;
  const verify = () => verifiedHelper(app, account, async () => { calls++; });
  for (const [path, mode] of [[helpers, 0o777], [app, 0o775], [file, 0o666], [file, 0o644]]) {
    await chmod(path, mode);
    await assert.rejects(verify());
    await chmod(path, 0o755);
  }
  assert.equal(calls, 0);
  await assert.rejects(verifiedHelper(app, account, async (_, args) => {
    if (args.at(-1) === file) await writeFile(file, "different file");
  }));
  await rename(file, file + "-other");
  await symlink(file + "-other", file);
  await assert.rejects(verify());
  assert.equal(calls, 0);
});

test("refreshes share a read, superseded choices do not start, error text stays private", async () => {
  const local = select("local", "attention"), remote = select("machine", "build", "Builder"), fleet = select("fleet", "quota");
  const work = Promise.withResolvers(), calls = [];
  const reader = serialReader(async selection => {
    calls.push(selection);
    if (selection === local) return work.promise;
    throw Error("private fixture detail");
  });
  const first = reader(local, () => false), second = reader(local, () => false);
  let abandoned = false;
  const queued = reader(remote, () => abandoned);
  const last = reader(fleet, () => false);
  abandoned = true;
  assert.deepEqual(calls, [local]);
  work.resolve("denied");
  assert.deepEqual(await Promise.all([first, second, queued, last]), ["denied", "denied", "unavailable", "error"]);
  assert.deepEqual(calls, [local, fleet]);
});
