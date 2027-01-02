import { execFile } from "node:child_process";
import { lstat, realpath } from "node:fs/promises";
import { userInfo } from "node:os";
import { join } from "node:path";
import { promisify } from "node:util";
import { argumentsFor, decode, maximumBytes, type Result, type Selection } from "./reading.mts";

const execute = promisify(execFile);
const verifier = "/usr/bin/codesign";
// Match the Developer ID and bundle identifier checked by AppUpdatePlatform.swift.
const team = '=anchor apple generic and certificate leaf[subject.OU] = "GLJ8P67KD7" and certificate leaf[field.1.2.840.113635.100.6.1.13] exists';
const bundle = team + ' and identifier "io.github.kit3713.AgentMeter"';
const failure = () => new Error("Unverified AgentMeter installation");
export const now = () => Math.floor(Date.now() / 1000);

type Account = { homedir: string; uid: number };
type Run = (file: string, args: string[], home: string) => Promise<string>;

async function run(file: string, args: string[], home: string): Promise<string> {
  const { stdout } = await execute(file, args, {
    cwd: "/", shell: false, encoding: "utf8", timeout: 3000, killSignal: "SIGKILL",
    maxBuffer: maximumBytes + 1,
    env: { PATH: "/usr/bin:/bin", HOME: home, LANG: "en_US.UTF-8" },
  });
  return stdout;
}

// Return a short-lived identity for entire path checking. A rename or update
// during verification invalidates this attempt. Recheck on every new reading.
async function fingerprint(app: string, uid: number): Promise<string> {
  const contents = join(app, "Contents"), helpers = join(contents, "Helpers");
  const binary = join(helpers, "agentmeter");
  if (await realpath(binary) !== binary) throw failure();
  const identity = [];
  for (const path of [app, contents, helpers, binary]) {
    const item = await lstat(path);
    if ((item.uid !== 0 && item.uid !== uid) || (item.mode & 0o6022) !== 0) throw failure();
    if (path === binary) {
      if (!item.isFile() || (item.mode & 0o111) === 0 || item.size < 1 || item.size > 256 * 1024 * 1024) throw failure();
    } else if (!item.isDirectory()) throw failure();
    identity.push(item.dev, item.ino, item.ctimeMs, item.mtimeMs, item.size);
  }
  return identity.join("/");
}

export async function verifiedHelper(app: string, account: Account, invoke: Run): Promise<string> {
  const file = join(app, "Contents", "Helpers", "agentmeter");
  const before = await fingerprint(app, account.uid);
  await invoke(verifier, ["--verify", "--strict", "-R", bundle, app], account.homedir);
  await invoke(verifier, ["--verify", "--strict", "-R", team, file], account.homedir);
  if (await fingerprint(app, account.uid) !== before) throw failure();
  return file;
}

async function read(selection: Selection): Promise<Result> {
  const args = argumentsFor(selection);
  if (process.platform !== "darwin") return "install";
  const account = userInfo();
  for (const folder of ["/Applications", join(account.homedir, "Applications")]) {
    let file: string;
    try { file = await verifiedHelper(join(folder, "AgentMeter.app"), account, run); }
    catch { continue; }
    // Once we find a verified installation, honor its response. Never retry
    // denied/expired data on a different installation or a different target.
    const output = await run(file, args, account.homedir);
    return decode(output, selection, now());
  }
  return "install";
}

// At most one helper at a time per running Raycast command. Repeated refreshes
// coalesce and a superseded selection never starts a queued read.
export function serialReader(load: (selection: Selection) => Promise<Result>) {
  let active: { key: string; promise: Promise<Result> } | undefined;
  return async (selection: Selection, cancelled: () => boolean): Promise<Result> => {
    const key = [selection.scope, selection.host, selection.preset].join("/");
    while (active && active.key !== key) await active.promise;
    if (cancelled()) return "unavailable";
    if (!active) {
      const promise = load(selection).catch((): Result => "error").finally(() => { active = undefined; });
      active = { key, promise };
    }
    return active.promise;
  };
}

export const readOnce = serialReader(read);
