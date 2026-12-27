"""Carry settings from the official pre-engine build into an isolated new client.

The Windows installers may run only on a disposable GitHub-hosted runner.
macOS uses the ZIP's embedded helper. Linux uses the extracted CLI launcher.
"""
import argparse
from contextlib import closing, contextmanager
from datetime import datetime, timezone
import hashlib
import json
import os
from pathlib import Path
import sqlite3
import subprocess
import sys
import tempfile
import time


# Cross-checked against both the official v0.6.1 SHA256SUMS and asset digests.
ASSETS = {
    "darwin": ("macOS-arm64.zip", "76a2d48a84032b90f9628f0ff529b35d00435e6f15ddb6fde09405360bdee15f"),
    "linux": ("Linux-x86_64-CLI.tar.gz", "8aacede2a436df0c0e0ccc72726bb591795a3f24c1d63b44db70f7932c751d4a"),
    "win32": ("Windows-x64-Setup.exe", "d4299dc3889ccbeada9f7923fecc98784336c4123145bcb5c0da6a369235b0fb"),
}


def approved_host():
    return os.environ.get("RUNNER_ENVIRONMENT") == "github-hosted" and os.environ.get("GITHUB_ACTIONS") == "true"


def setup(installer, directory):
    if sys.platform != "win32" or not approved_host():
        raise RuntimeError("Windows installation fixture requires a hosted CI runner")
    subprocess.run([installer, "/VERYSILENT", "/SUPPRESSMSGBOXES", "/NORESTART",
                    f"/DIR={directory}"], timeout=180, check=True)
    return directory / "agentmeter.exe"


def prior_binary(directory):
    asset, expected = ASSETS[sys.platform]
    source = "https://github.com/Kit3713/AgentMeter/releases/download/v0.6.1/AgentMeter-0.6.1-" + asset
    package = directory / asset
    subprocess.run(["curl", "-fsSL", "--proto", "=https", "--retry", "3", source, "-o", package],
                   timeout=180, check=True)
    if hashlib.sha256(package.read_bytes()).hexdigest() != expected:
        raise RuntimeError("Unexpected AgentMeter v0.6.1 download digest")
    if sys.platform == "win32":
        return setup(package, directory / "Install target")
    if sys.platform == "darwin":
        subprocess.run(["ditto", "-x", "-k", package, directory], check=True)
        app = directory / "AgentMeter.app"
        subprocess.run(["codesign", "--verify", "--deep", "--strict", app], check=True)
        return app / "Contents/Helpers/agentmeter"
    subprocess.run(["tar", "-xzf", package, "-C", directory], check=True)
    return directory / "AgentMeter-CLI/agentmeter"


@contextmanager
def previous_archive(home, account):
    """A v0.6.1 Mac usage row with no remaining source log and a live snapshot."""
    root = home / "Library/Application Support/AgentMeter"
    sources = json.loads((root / "sources.json").read_bytes())
    profile = next(row for row in sources if row["key"] == account)
    db = root / "activity.sqlite"
    if db.exists():
        raise RuntimeError("Expected an empty synthetic archive directory")
    now = int(time.time())
    counts = [{"fresh": 0, "cached": 0, "output": 0}] * len(sources)
    snapshot = dict(updated=now, today=counts, week=counts, recent=[], perMinute=0,
                    projectedHour=0, limits=[], exhaust={}, days={}, models={}, problems=[],
                    profileKeys=[row["key"] for row in sources])
    (root / "snapshot.json").write_text(json.dumps(snapshot), encoding="utf-8")
    with closing(sqlite3.connect(db)) as conn:
        conn.executescript("""
            PRAGMA journal_mode=WAL;
            CREATE TABLE profiles(id INTEGER PRIMARY KEY,identity TEXT UNIQUE);
            CREATE TABLE events(src INTEGER,eid TEXT,t INTEGER,model TEXT,session TEXT,
                                fresh INTEGER,cached INTEGER,output INTEGER,w INTEGER,r INTEGER,UNIQUE(src,eid));
            CREATE INDEX eventTime ON events(t);
            CREATE TABLE cursors(key TEXT PRIMARY KEY,pos INTEGER);
            CREATE TABLE names(src INTEGER,session TEXT,title TEXT,UNIQUE(src,session));
            CREATE TABLE telemetry(src INTEGER,eid TEXT,data TEXT,PRIMARY KEY(src,eid)) WITHOUT ROWID;
            CREATE TABLE helper_links(src INTEGER,eid TEXT,parent TEXT,helper TEXT,PRIMARY KEY(src,eid)) WITHOUT ROWID;
            CREATE TABLE tool_calls(src INTEGER,eid TEXT,call INTEGER,PRIMARY KEY(src,eid,call)) WITHOUT ROWID;
            CREATE TABLE machine(t INTEGER PRIMARY KEY,data BLOB);
        """)
        conn.execute("INSERT INTO profiles VALUES(27, ?)", ("1|" + profile["path"],))
        conn.execute("INSERT INTO events VALUES(27,'prior',?,'claude-opus-5-6','old',3,1,2,NULL,NULL)",
                     (now - 86400,))
        conn.commit()
        # v0.6.1 expects its collector to keep the WAL companions open. Quit
        # that writer before the candidate inspects the checkpointed archive.
        yield


def check(directory, current, version):
    old = prior_binary(directory)
    home = directory / "Isolated user"
    profile = home / "Additional profile/projects"
    profile.mkdir(parents=True)
    # This check intentionally uses the previous app's profile layout. The
    # Windows Known Folders API requires a disposable account even with HOME set.
    env = {k: v for k, v in os.environ.items() if not k.startswith("AGENTMETER_")}
    env.update(HOME=str(home), CFFIXED_USER_HOME=str(home), XDG_CONFIG_HOME=str(home),
               XDG_DATA_HOME=str(home), CODEX_HOME=str(home / ".codex"),
               CLAUDE_CONFIG_DIR=str(home / ".claude"))
    if sys.platform == "win32":
        system_root = os.environ["SYSTEMROOT"]
        env["PATH"] = os.pathsep.join([str(Path(system_root) / "System32"), system_root])
        for key in ("QT_PLUGIN_PATH", "QT_QPA_PLATFORM_PLUGIN_PATH"):
            env.pop(key, None)

    def call(binary, *args, payload=None):
        result = subprocess.run([binary, *args], input=json.dumps(payload).encode() if payload else b"",
                                capture_output=True, env=env, cwd=home, timeout=60)
        if result.returncode:
            raise RuntimeError(f"{args[0]} exited {result.returncode}")
        if payload is None:
            return json.loads(result.stdout)

    prior = call(old, "--version", "--json")
    if prior["version"] != "0.6.1":
        raise RuntimeError("Unexpected prior version")
    account = call(old, "accounts", "add", "claude", "Upgrade", profile)["account"]
    call(old, "accounts", "link", account)
    call(old, "statusline", "--account", account, payload={
        "rate_limits": {"five_hour": {"used_percentage": 0, "resets_at": int(time.time()) + 3600}}})
    row = {"type": "assistant", "timestamp": datetime.now(timezone.utc).isoformat(),
           "message": {"id": "synthetic", "model": "claude-opus-5-6", "usage": {
               "input_tokens": 16, "cache_read_input_tokens": 8, "output_tokens": 5}}}
    path = profile / "fixture.jsonl"
    path.write_text((json.dumps(row) + "\n") * 2, encoding="utf-8")

    def check_settings(binary):
        rows = call(binary, "accounts", "--account", account, "--json")["accounts"]
        if len(rows) != 1 or not rows[0]["linked"] or not rows[0]["detected"]:
            raise RuntimeError("Missing prior account, folder or linked plan")
        windows = {entry["minutes"]: entry for entry in rows[0]["windows"]}
        if windows[300].get("usedPct") != 0 or windows[10080].get("usedPct") is not None:
            raise RuntimeError("A missing weekly quota or explicit five-hour zero changed")

    def totals(binary):
        usage = call(binary, "query", "--account", account, "--since", "all", "--details", "--json")["overall"]
        return usage["records"], usage["total"], usage["cached"]

    check_settings(old)
    native_archive = sys.platform == "darwin" and prior["client"] == "native"
    if native_archive:
        with previous_archive(home, account):
            if totals(old) != (1, 6, 1):
                raise RuntimeError("The signed previous helper did not recognize the archive fixture")
    if sys.platform == "win32":
        current = setup(current, old.parent)
    if call(current, "--version", "--json")["version"] != version:
        raise RuntimeError("Unexpected version after upgrade")
    check_settings(current)
    if native_archive:
        preview = call(current, "index", "preview", "--json")
        if preview["currentVersion"] != 0 or not preview["backupBeforeMigration"] or preview["backups"]:
            raise RuntimeError("The old archive was changed before an explicit import")
    call(current, "index", "update", "--json")
    if native_archive:
        status = call(current, "index", "verify", "--json")
        if status["integrity"] != "ok" or status["migrationRequired"] or len(status["backups"]) != 1:
            raise RuntimeError("Missing automatic backup after migration")
        name = status["backups"][0]
        backup = call(current, "index", "restore", "--backup", name, "--json")
        if not name.startswith("migration-") or backup["events"] != 1 or backup["applied"]:
            raise RuntimeError("Migration backup did not preserve the original archive")
    for _ in range(2):
        if totals(current) != ((2, 35, 9) if native_archive else (1, 29, 8)):
            raise RuntimeError("Imported usage failed to reconcile")
        if path.exists():
            path.rename(path.with_suffix(".offline"))
            call(current, "index", "update", "--json")
    if native_archive:
        print("PASS v0.6.1 archive, migration preview, automatic backup and preserved history")
    print(f"PASS v0.6.1 to {version} with account, plan, quota windows, duplicate usage and offline restart")


if __name__ == "__main__":
    parser = argparse.ArgumentParser(description=__doc__)
    parser.add_argument("candidate", type=Path, help="current CLI, or Setup EXE on Windows CI")
    args = parser.parse_args()
    if sys.platform == "win32" and not approved_host():
        parser.error("Windows setup tests are only supported on disposable GitHub-hosted runners")
    helper = Path(__file__).resolve().parent.parent / "Packaging/Qt/release_version.py"
    version = subprocess.check_output([sys.executable, helper], text=True).strip()
    with tempfile.TemporaryDirectory(prefix="AgentMeter upgrade ") as tmp:
        check(Path(tmp).resolve(), args.candidate.resolve(strict=True), version)
