"""Upgrade standalone profiles from the pinned published clients through 0.9.2.

The Windows installers may run only on a disposable GitHub-hosted runner.
macOS uses the ZIP's embedded helper. Linux uses the extracted CLI launcher.
An optional release directory lets local checks reuse verified downloads.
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


# Pinned release assets. Verify before running an installer or extracting an archive.
ASSETS = {
    "0.6.1": {
        "darwin": ("macOS-arm64.zip", "76a2d48a84032b90f9628f0ff529b35d00435e6f15ddb6fde09405360bdee15f"),
        "linux": ("Linux-x86_64-CLI.tar.gz", "8aacede2a436df0c0e0ccc72726bb591795a3f24c1d63b44db70f7932c751d4a"),
        "win32": ("Windows-x64-Setup.exe", "d4299dc3889ccbeada9f7923fecc98784336c4123145bcb5c0da6a369235b0fb"),
    },
    "0.7.0": {
        "darwin": ("macOS-arm64.zip", "b70ccc2cf57f34d9496db9c470dfbf4aa377801d6573db405e9539fd423f77d5"),
        "linux": ("Linux-x86_64-CLI.tar.gz", "97d0caff0e9a87fd8eee5120aa2535aad14d4e28304ba083a1b09593ba4090a6"),
        "win32": ("Windows-x64-Setup.exe", "86106ef82563334f7c51bffb42232001f0b2935629284bb14b8968e1c471dc35"),
    },
    "0.8.1": {
        "darwin": ("macOS-arm64.zip", "22f70a5400de4ad37e709a3f02e4ed5606f98d937eea8dc04849a160ea49f523"),
        "linux": ("Linux-x86_64-CLI.tar.gz", "8e79daed66aa761fe52c8f05afb2c5d114ff0ea0b9c86c70d0b6823fce481359"),
        "win32": ("Windows-x64-Setup.exe", "2cb152ab966ab367213b1053bce1701b0988d519f813f2c8534415859540710f"),
    },
    "0.9.0": {
        "darwin": ("macOS-arm64.zip", "89fd10dd084bf4268ea28f13d8d6c942ed1b7885bccadcb03bccaaed356ce973"),
        "linux": ("Linux-x86_64-CLI.tar.gz", "4c1410ffb4524404c3f26842c010897ffe8249ec2fb8f63aa023c010d9781c35"),
        "win32": ("Windows-x64-Setup.exe", "e70fcff6fdc0995147b30f94f87150b7e2a3d33ffb2c95a288b0e2ab59ca003c"),
    },
    "0.9.1": {
        "darwin": ("macOS-arm64.zip", "fcfd2938966c43ff4d672b76249de3bdd24abe8712a1abcda78664d8dad48529"),
        "linux": ("Linux-x86_64-CLI.tar.gz", "e4e1d24ea5395c5770271d17e625d937ce15d33f140d50c90fff7f4f12d47ed2"),
        "win32": ("Windows-x64-Setup.exe", "651294b4b5ff9decaf702ac4da25420a89e266a16535e7f6e813e52e32d66049"),
    },
    "0.9.2": {
        "darwin": ("macOS-arm64.zip", "4fa9f7b541d531b9578a460e9e871d52493692dd94c049873c640cf1cd626f28"),
        "linux": ("Linux-x86_64-CLI.tar.gz", "b98f08503c1118cc63c56c803a436e560462ee736ad37392bccd776f4bd03eea"),
        "win32": ("Windows-x64-Setup.exe", "1cc5c93a7ca6e595d5925403ea72c3ed0492a231e4ccd38cea5e54f3ee72d425"),
    },
}


def approved_host():
    return os.environ.get("RUNNER_ENVIRONMENT") == "github-hosted" and os.environ.get("GITHUB_ACTIONS") == "true"


def setup(installer, directory):
    if sys.platform != "win32" or not approved_host():
        raise RuntimeError("Windows installation fixture requires a hosted CI runner")
    subprocess.run([installer, "/VERYSILENT", "/SUPPRESSMSGBOXES", "/NORESTART",
                    f"/DIR={directory}"], timeout=180, check=True)
    return directory / "agentmeter.exe"


def digest(file):
    result = hashlib.sha256()
    with file.open("rb") as stream:
        for chunk in iter(lambda: stream.read(1024 * 1024), b""):
            result.update(chunk)
    return result.hexdigest()


def archive_digest(db):
    # A read may create an empty WAL and a transient shared-memory index.
    # A nonempty WAL can hold committed changes invisible in the main file.
    wal = db.with_name(db.name + "-wal")
    return digest(db), digest(wal) if wal.is_file() and wal.stat().st_size else None


def prior_binary(directory, version, releases):
    asset, expected = ASSETS[version][sys.platform]
    name = f"AgentMeter-{version}-{asset}"
    if releases is not None:
        package = releases / f"v{version}" / name
    else:
        source = f"https://github.com/Kit3713/AgentMeter/releases/download/v{version}/{name}"
        package = directory / name
        subprocess.run(["curl", "-fsSL", "--proto", "=https", "--retry", "3", source, "-o", package],
                       timeout=180, check=True)
    if digest(package) != expected:
        raise RuntimeError(f"Unexpected AgentMeter v{version} download digest")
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


def caller(home, *, marked):
    home.mkdir(mode=0o700)
    env = {k: v for k, v in os.environ.items() if not k.startswith("AGENTMETER_")}
    env.update(HOME=str(home), CFFIXED_USER_HOME=str(home), XDG_CONFIG_HOME=str(home),
               XDG_DATA_HOME=str(home))
    if marked:
        (home / ".agentmeter-test").touch()
        env["AGENTMETER_TEST_HOME"] = str(home)
        for key in ("CODEX_HOME", "CLAUDE_CONFIG_DIR", "DISPLAY", "WAYLAND_DISPLAY"):
            env.pop(key, None)
    else:
        # 0.6.1 predates marked profiles. Known Folders on Windows requires
        # a disposable account even with HOME set.
        env.update(CODEX_HOME=str(home / ".codex"), CLAUDE_CONFIG_DIR=str(home / ".claude"))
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

    return call


def upgrade(call, old, current, version):
    if sys.platform == "win32":
        current = setup(current, old.parent)
    if call(current, "--version", "--json")["version"] != version:
        raise RuntimeError("Unexpected version after upgrade")
    return current


def check_legacy(home, call, old, prior, current, version):
    profile = home / "Additional profile/projects"
    profile.mkdir(parents=True)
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
    current = upgrade(call, old, current, version)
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


def check_engine(home, call, old, current, version, previous):
    """Read an existing v2 archive offline before allowing the first new write."""
    initial = call(old, "index", "status", "--json")
    if initial.get("testProfile") is not True or initial["exists"]:
        raise RuntimeError("Expected an empty marked upgrade profile")
    now = int(time.time())
    source = home / ".claude/projects/fixture.jsonl"
    source.parent.mkdir(parents=True)
    event = {"type": "assistant", "timestamp": datetime.fromtimestamp(now - 120, timezone.utc).isoformat(),
             "message": {"id": "retained", "model": "claude-opus-5-6", "usage": {
                 "input_tokens": 16, "cache_read_input_tokens": 8, "output_tokens": 5}}}
    source.write_text((json.dumps(event) + "\n") * 2, encoding="utf-8")
    call(old, "statusline", "--account", "CC", payload={
        "rate_limits": {"five_hour": {"used_percentage": 0, "resets_at": now + 3600}}})
    imported = call(old, "index", "update", "--json")
    if imported["events"] != 1 or imported["partial"]:
        raise RuntimeError(f"{previous} did not index the duplicate fixture exactly once")
    call(old, "index", "retention", "--days", "14", "--apply", "--json")
    call(old, "analytics", "save", "upgrade", "--by", "model", "--since", "all",
         "--account", "CC", "--metric", "cached", "--json")
    source.unlink()
    db = home / "data/activity.sqlite"
    # Supply only the old collector's machine fields. One short poll, a gap,
    # and a host-only sample must never become 120 seconds of AI observations.
    common = dict(cores=4, physical=1_000_000, thermal="Unknown", visible=3, sampled=2)
    loads = [dict(common, t=now - 120, seconds=5, diskWrite=2048, written=512, direct=0, children=512),
             dict(common, t=now - 60, seconds=60, diskWrite=300)]
    original = [(load["t"], json.dumps(load)) for load in loads]
    if not db.is_file():
        raise RuntimeError("The prior package did not create a disposable archive")
    with closing(sqlite3.connect(db)) as conn, conn:
        conn.executemany("INSERT INTO machine(t,data) VALUES (?,?)", original)

    def check_reads(binary):
        status = call(binary, "index", "verify", "--json")
        if (status.get("testProfile") is not True or status["integrity"] != "ok" or
                status["currentVersion"] != 2 or status["migrationRequired"] or status["backups"] or
                status["coverage"]["retentionDays"] != 14):
            raise RuntimeError("The existing schema, retention or archive integrity changed")
        account = call(binary, "accounts", "--account", "CC", "--json")["accounts"][0]
        windows = {entry["minutes"]: entry.get("usedPct") for entry in account["windows"]}
        if windows.get(300) != 0 or 10080 not in windows or windows[10080] is not None:
            raise RuntimeError("A saved zero quota or missing weekly quota changed")
        saved = call(binary, "analytics", "open", "upgrade", "--json")["overall"]
        if (saved["total"], saved["value"], saved["records"]) != (29, 8, 1):
            raise RuntimeError("The saved analytics query lost its selection or offline history")
        disk = call(binary, "disk", "--since", "all", "--json")
        if (disk["samples"], disk["observedSeconds"], disk["diskWrite"], disk["written"],
                disk["direct"], disk["children"]) != (2, 65, 2348, 512, 0, 512):
            raise RuntimeError("The 0.7.0 resource archive did not reconcile")

    check_reads(old)
    before = archive_digest(db)
    current = upgrade(call, old, current, version)
    check_reads(current)
    report = call(current, "storage", "--since", str(now - 180), "--until", str(now), "--json")
    summary = report["summary"]
    expected = {"legacySamples": 2, "measuredSeconds": 65, "observerSeconds": 5,
                "gapSeconds": 115, "partial": True, "hostWriteBytes": 2348, "aiWriteBytes": 512,
                "directWriteBytes": 0, "childWriteBytes": 512, "spaceChangeBytes": None}
    if (any(summary[k] != value for k, value in expected.items()) or report["writers"] or
            (sys.platform == "win32" and summary["aiSharePct"] is not None)):
        raise RuntimeError("Storage misreported old samples, missing coverage or unknown writer details")
    if archive_digest(db) != before:
        raise RuntimeError("Read-only upgrade queries rewrote the existing archive")
    replay = call(current, "index", "update", "--json")
    if replay["events"] != 0 or replay["bytes"] != 0:
        raise RuntimeError("An offline upgrade replayed the missing source")
    check_reads(current)
    with closing(sqlite3.connect(db.as_uri() + "?mode=ro", uri=True)) as conn:
        samples = conn.execute("SELECT t,data FROM machine ORDER BY t").fetchall()
        tokens = conn.execute("SELECT t,fresh,cached,output FROM events").fetchall()
    if samples != original or tokens != [(now - 120, 16, 8, 5)]:
        raise RuntimeError("The first update changed historical samples or token counts")
    event["message"]["id"] = "new"
    event["timestamp"] = datetime.fromtimestamp(now - 1, timezone.utc).isoformat()
    source.with_name("new.jsonl").write_text(json.dumps(event) + "\n", encoding="utf-8")
    added = call(current, "index", "update", "--json")
    saved = call(current, "analytics", "open", "upgrade", "--json")["overall"]
    if added["events"] != 1 or (saved["total"], saved["value"], saved["records"]) != (58, 16, 2):
        raise RuntimeError("The upgraded archive could not add new usage alongside the retained event")
    print(f"PASS v{previous} to {version} with preserved settings, offline usage and legacy machine history")


def check(directory, current, version, previous, releases=None):
    old = prior_binary(directory, previous, releases)
    home = directory / "Isolated user"
    call = caller(home, marked=previous != "0.6.1")
    prior = call(old, "--version", "--json")
    if prior["version"] != previous:
        raise RuntimeError(f"Expected AgentMeter v{previous}")
    if previous == "0.6.1":
        check_legacy(home, call, old, prior, current, version)
    else:
        check_engine(home, call, old, current, version, previous)


if __name__ == "__main__":
    parser = argparse.ArgumentParser(description=__doc__)
    parser.add_argument("candidate", type=Path, help="current CLI, or Setup EXE on Windows CI")
    parser.add_argument("--releases", type=Path, help="offline directory containing each pinned release under vVERSION/")
    args = parser.parse_args()
    if sys.platform == "win32" and not approved_host():
        parser.error("Windows setup tests are only supported on disposable GitHub-hosted runners")
    helper = Path(__file__).resolve().parent.parent / "Packaging/Qt/release_version.py"
    version = subprocess.check_output([sys.executable, helper], text=True).strip()
    candidate = args.candidate.resolve(strict=True)
    for previous in ASSETS:
        with tempfile.TemporaryDirectory(prefix="AgentMeter upgrade ") as tmp:
            check(Path(tmp).resolve(), candidate, version, previous, args.releases)
