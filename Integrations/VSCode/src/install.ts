import { promises as fs } from "node:fs";
import { userInfo } from "node:os";
import { posix, win32 } from "node:path";

export type Platform = { os: string; arch: string; home: string; uid: number };
export type Installation = { executable: string; cwd: string; env: NodeJS.ProcessEnv };

// No executable setting, PATH lookup, shell command or workspace folder.
// The home comes from the OS account, never the terminal's HOME setting.
const linuxBrew = "/home/linuxbrew/.linuxbrew";
export function candidates({ os, arch, home }: Platform): string[] {
  if (os === "darwin" && arch === "arm64") {
    return ["/Applications", posix.join(home, "Applications")]
      .map(base => posix.join(base, "AgentMeter.app/Contents/Helpers/agentmeter"));
  }
  if (os === "linux" && arch === "x64") {
    return [linuxBrew + "/bin/agentmeter", "/usr/local/bin/agentmeter", "/usr/bin/agentmeter",
      posix.join(home, ".local/bin/agentmeter")];
  }
  if (os === "win32" && arch === "x64") {
    return [win32.join(home, "AppData/Local/Programs/AgentMeter/agentmeter.exe"),
      ...["agentmeter", "kit3713-agentmeter"].map(name =>
        win32.join(home, "scoop/apps", name, "current/agentmeter.exe"))];
  }
  return [];
}

export function allowed(platform: Platform, entry: string, real: string): boolean {
  if (!candidates(platform).includes(entry)) return false;
  const { os, home } = platform;
  if (os === "win32") {
    if (!/^[a-z]:\\/i.test(real)) return false;
    if (entry.toLowerCase() === real.toLowerCase()) return true;
    // Scoop's current directory is a junction to a version within the same app.
    if (win32.basename(win32.dirname(entry)) !== "current") return false;
    const parent = win32.dirname(win32.dirname(entry));
    const relative = win32.relative(parent, real);
    return /^\d+\.\d+\.\d+(?:[-._][a-z0-9.]+)?\\agentmeter\.exe$/i.test(relative);
  }
  if (entry === real) return true;
  if (os !== "linux") return false;
  if (entry === linuxBrew + "/bin/agentmeter") {
    const relative = posix.relative(linuxBrew + "/Cellar", real);
    return /^agentmeter-(?:desktop|cli)\/\d+\.\d+\.\d+(?:[-._][a-z0-9.]+)?\/(?:bin|libexec(?:\/bin)?)\/agentmeter$/.test(relative);
  }
  if (entry === posix.join(home, ".local/bin/agentmeter")) {
    return [".local/AgentMeter-CLI", ".local/lib/AgentMeter-CLI"]
      .some(base => real === posix.join(home, base, "agentmeter"));
  }
  return false;
}

export function launchSpec(platform: Platform, executable: string): Installation {
  const { os, home } = platform;
  if (os === "win32") {
    const root = process.env.SystemRoot;
    if (!root || !/^[A-Z]:\\Windows$/i.test(root)) throw new Error("Unsupported Windows installation");
    return {
      executable, cwd: win32.dirname(executable),
      env: { SystemRoot: root, USERPROFILE: home, PATH: win32.join(root, "System32") + ";" + root,
        LOCALAPPDATA: win32.join(home, "AppData/Local"), APPDATA: win32.join(home, "AppData/Roaming") }
    };
  }
  return { executable, cwd: posix.dirname(executable),
    env: { HOME: home, PATH: "/usr/bin:/bin", LANG: os === "darwin" ? "en_US.UTF-8" : "C.UTF-8" } };
}

export async function locate(): Promise<Installation | undefined> {
  const { homedir: home, uid } = userInfo();
  const platform = { os: process.platform, arch: process.arch, home, uid };
  for (const entry of candidates(platform)) {
    try {
      const real = await fs.realpath(entry);
      if (!allowed(platform, entry, real)) continue;
      const file = await fs.stat(real);
      if (!file.isFile()) continue;
      if (platform.os !== "win32") {
        const folder = await fs.stat(posix.dirname(real));
        if ((file.mode & 0o111) === 0 || [file, folder].some(stat =>
          (stat.mode & 0o022) || (stat.uid !== 0 && stat.uid !== uid))) continue;
      }
      return launchSpec(platform, real);
    } catch {
      // Try the next documented location. Do not display personal paths.
    }
  }
  return undefined;
}
