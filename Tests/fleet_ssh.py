"""Container entry point for fleet_ssh.sh. Never run directly on a host.

All clients are the packaged program, running as separate unprivileged users.
Only sshd supplies the authentication context. Test output contains no keys,
machine IDs, SSH commands, home paths, session contents or private reports.
"""
import datetime
import json
import os
from pathlib import Path
import pwd
import re
import socket
import subprocess
import sys
import time
from contextlib import contextmanager


PACKAGE = Path("/opt/AgentMeter-CLI")
CLI = str(PACKAGE / "agentmeter")
PORT = 23041
LOG = Path("/run/fixture-sshd.log")
CONFIG = Path("/run/fixture-sshd.conf")
PATH = "/usr/bin:/bin"


class Failed(Exception):
    pass


def check(condition, message):
    if not condition:
        raise Failed(message)


def isolated():
    check(sys.platform == "linux" and os.getpid() == 1 and os.getuid() == 0
          and Path("/.dockerenv").is_file()
          and os.getenv("AGENTMETER_CI_FLEET_SSH") == "1"
          and os.getenv("GITHUB_ACTIONS") == "true"
          and os.getenv("RUNNER_ENVIRONMENT") == "github-hosted",
          "Only the dedicated hosted-runner container is supported")
    mounts = {}
    for line in Path("/proc/mounts").read_text().splitlines():
        _, path, fs, options, *_ = line.split()
        mounts[path] = (fs, options.split(","))
    check("ro" in mounts["/"][1] and "ro" in mounts[str(PACKAGE)][1],
          "Expected read-only container and packaged CLI")
    for directory in ("/home", "/tmp", "/run"):
        check(mounts[directory][0] == "tmpfs" and "noexec" in mounts[directory][1],
              "Missing temporary storage isolation")
    check({name for _, name in socket.if_nameindex()} == {"lo"}, "Expected only loopback")
    check(not any(Path("/home").iterdir()), "Expected empty temporary homes")
    check(not any(key in os.environ for key in ("SSH_AUTH_SOCK", "SSH_ORIGINAL_COMMAND",
                                                 "SSH_CONNECTION", "AGENTMETER_TEST_HOME")),
          "Unexpected authentication or test override")
    os.umask(0o077)


def create(path, text, owner=None, mode=0o600):
    with path.open("x", encoding="utf-8") as stream:
        stream.write(text)
        os.fchmod(stream.fileno(), mode)
        if owner:
            os.fchown(stream.fileno(), owner.uid, owner.gid)


class Node:
    def __init__(self, name):
        account = pwd.getpwnam(name)
        self.uid, self.gid = account.pw_uid, account.pw_gid
        self.home = Path(account.pw_dir)
        check(self.uid > 0 and self.gid > 0 and self.home == Path("/home") / name,
              "Unexpected fixture identity")
        self.directory(self.home)
        self.env = dict(HOME=str(self.home), PATH=PATH, USER=name, LOGNAME=name, LANG="C", TZ="UTC")
        self.package = self.call("--version")
        check(self.package["client"] == "qt" and
              self.package["version"] == json.loads((PACKAGE / "release.json").read_text())["version"],
              "Expected the packaged Linux CLI")
        check(self.manage("identity")["machineID"] is None, "Unexpected existing identity")
        self.id = self.manage("identity", "--apply")["machineID"]
        check(re.fullmatch("[0-9a-f]{32}", self.id)
              and (self.home / ".local/share/AgentMeter/fleet-policy.json").is_file(),
              "Identity did not stay in the disposable home")

    def directory(self, path):
        path.mkdir(mode=0o700)
        os.chown(path, self.uid, self.gid)

    def run(self, *args):
        return subprocess.run(args, cwd=self.home, env=self.env, stdin=subprocess.DEVNULL,
                              capture_output=True, user=self.uid, group=self.gid,
                              extra_groups=[], timeout=40, umask=0o077)

    def call(self, *args, denied=None):
        result = self.run(CLI, *args, "--json")
        name = " ".join(args[:2])
        if denied:
            check(result.returncode == 2 and not result.stdout and denied in result.stderr.decode("utf-8", "replace"),
                  "Unexpected denial for " + name)
            return
        check(result.returncode == 0, "Command failed for " + name + " (exit %d)" % result.returncode)
        return json.loads(result.stdout)

    def manage(self, *args, denied=None):
        return self.call("manage", *args, denied=denied)

    def audit(self, request=None):
        flags = ["--request", request] if request else ["--limit", "100"]
        return self.manage("audit", *flags)["rows"]

    def outcomes(self, request):
        return [row["outcome"] for row in self.audit(request)]


def generate(path, owner=None):
    args = ["/usr/bin/ssh-keygen", "-q", "-t", "ed25519", "-N", "", "-C", "ci", "-f", str(path)]
    if owner:
        result = owner.run(*args)
    else:
        result = subprocess.run(args, stdin=subprocess.DEVNULL, capture_output=True, timeout=10)
    check(result.returncode == 0, "Temporary key creation failed")
    public = Path(str(path) + ".pub")
    return public.read_text().strip()


def configure(client):
    directory = client.home / ".ssh"
    client.directory(directory)
    host = generate(Path("/run/fixture-host"))
    create(directory / "known_hosts", f"[127.0.0.1]:{PORT} {host}\n", client)
    # Bind each disposable key directly to its operation. SSH_ORIGINAL_COMMAND
    # is never evaluated by a shell or set by the harness.
    bindings = {
        "station": "report --name station --details --snapshot",
        "mirror": "report --name mirror --details --snapshot",
        "control": f"manage serve {client.id} --json",
        "other": f"manage serve {'0'*32} --json",
        "fixture-payload": None,
    }
    aliases, authorized, fingerprints = [], [], {}
    for alias, operation in bindings.items():
        key = directory / alias
        public = generate(key, client)
        fingerprint = client.run("/usr/bin/ssh-keygen", "-lf", str(key) + ".pub")
        check(fingerprint.returncode == 0, "Missing fixture public key")
        fingerprints[alias] = fingerprint.stdout.decode().split()[1]
        aliases.append(f"Host {alias}\n  IdentityFile {key}\n")
        command = (f"{CLI} {operation}" if operation else
                   "/usr/bin/python3 -I -S -u /opt/fleet_transport_benchmark.py --ssh-payload")
        authorized.append(f'from="127.0.0.1",restrict,command="{command}" {public}\n')
    create(Path("/run/fixture-authorized"), "".join(authorized), mode=0o644)
    create(directory / "config", "".join(aliases) + f"""Host station mirror control other fixture-payload
  HostName 127.0.0.1
  AddressFamily inet
  User reporter
  Port {PORT}
  UserKnownHostsFile {directory}/known_hosts
  GlobalKnownHostsFile /dev/null
  StrictHostKeyChecking yes
  UpdateHostKeys no
  HostKeyAlgorithms ssh-ed25519
  IdentitiesOnly yes
  IdentityAgent none
  AddKeysToAgent no
  PreferredAuthentications publickey
  PasswordAuthentication no
  KbdInteractiveAuthentication no
  GSSAPIAuthentication no
  BatchMode yes
""", client)
    Path("/run/sshd").mkdir()
    Path("/run/sshd").chmod(0o755)
    create(CONFIG, f"""AddressFamily inet
ListenAddress 127.0.0.1
Port {PORT}
HostKey /run/fixture-host
PidFile /run/fixture-sshd.pid
AuthorizedKeysFile /run/fixture-authorized
StrictModes yes
AllowUsers reporter
PermitRootLogin no
PubkeyAuthentication yes
AuthenticationMethods publickey
PasswordAuthentication no
KbdInteractiveAuthentication no
PermitEmptyPasswords no
UsePAM no
UseDNS no
PermitUserEnvironment no
PermitUserRC no
PermitTTY no
DisableForwarding yes
PrintMotd no
LoginGraceTime 10
LogLevel INFO
""")
    return fingerprints


@contextmanager
def listener():
    env = dict(PATH=PATH, LANG="C")
    command = ["/usr/sbin/sshd", "-f", str(CONFIG), "-e"]
    subprocess.run(command + ["-t"], env=env, stdin=subprocess.DEVNULL, check=True, timeout=10)
    with LOG.open("xb") as output:
        server = subprocess.Popen(command + ["-D"], env=env, stdin=subprocess.DEVNULL,
                                  stdout=subprocess.DEVNULL, stderr=output)
        try:
            for _ in range(100):
                check(server.poll() is None, "Loopback sshd stopped before readiness")
                if f"Server listening on 127.0.0.1 port {PORT}" in LOG.read_text():
                    break
                time.sleep(0.05)
            else:
                raise Failed("No loopback sshd readiness message")
            yield
        finally:
            if server.poll() is None:
                server.terminate()
                try:
                    server.wait(timeout=5)
                except subprocess.TimeoutExpired:
                    server.kill()
                    server.wait(timeout=5)


def writer_sample(minute):
    """One synthetic minute outside the window used by the history sync test."""
    at = minute - 121
    writers, work = [], []
    for chain, run, amount, anchor in (
        (["codex"], "aa00112233445566", 100, 0),
        (["codex", "private-test-build", "cargo", "rustc"], "bb00112233445566", 900, 2),
    ):
        identity = dict(p="Codex", c=chain, r=run, a=anchor)
        work.append(dict(k=identity, f=at, l=at, w=amount, r=0, n=1, p=amount/60, t=at))
        writers.append(dict(p="Codex", n=chain[-1], c=len(chain) > 1, w=amount, r=0, s=1))
    detail = dict(basis="storage", host=60, observed=60, matched=60, matchedHost=2000,
                  matchedProcess=1000, linuxTaskIO=True, sampled=2, missing=0,
                  directOnly=False, truncated=False, writers=writers, work=work)
    return dict(t=at, seconds=60, cores=4, physical=1_000_000, thermal="Unknown",
                written=1000, direct=100, children=900, diskWrite=2000, diskRead=0,
                visible=2, sampled=2, linked=2, storage=detail)


def seed(reporter):
    # Use an actual headless resource sample. Keep the token event in the
    # preceding complete minute, including when the job crosses midnight.
    observation = reporter.call("fleet", "watch", "--history", "--once")["localHistory"]
    check(observation["recorded"], "Headless watcher did not record a resource sample")
    minute = observation["timestamp"] // 60 * 60
    stamp = datetime.datetime.fromtimestamp(minute-30, datetime.timezone.utc).isoformat()
    event = dict(type="token_usage_record", timestamp=stamp, payload=dict(
        response_id="private-test-id", turn_id="private-test-turn", model="private-test-model",
        usage=dict(input_tokens=30, cached_input_tokens=10, output_tokens=5)))
    source = reporter.home / ".codex"
    reporter.directory(source)
    reporter.directory(source / "sessions")
    create(source / "sessions/usage.jsonl", (json.dumps(event) + "\n") * 2, reporter)
    imported = reporter.call("index", "update", "--budget-ms", "10000")
    check(imported["events"] == 1 and not imported["partial"], "Fixture ingestion failed")
    # Insert a synthetic archive record as its unprivileged owner. Opening
    # with mode=rw fails if the packaged CLI did not create this archive.
    sample = writer_sample(minute)
    insert = reporter.run(sys.executable, "-I", "-S", "-c", """
import sqlite3, sys
with sqlite3.connect("file:.local/share/AgentMeter/activity.sqlite?mode=rw", uri=True) as db:
    db.execute("INSERT INTO machine(t,data) VALUES (?,?)", (int(sys.argv[1]), sys.argv[2]))
""", str(sample["t"]), json.dumps(sample))
    check(insert.returncode == 0, "Could not prepare the isolated writer minute")
    # The rising pair brackets the synthetic minute exactly. The later
    # cleanup hides the rise in the overall change.
    footprint = dict(schema=1, at=minute-61, rows=[], used=3000, allocated=50, partial=False,
                     durationMs=1, history=[dict(at=minute-181, used=4000, allocated=10),
                                             dict(at=minute-121, used=5000, allocated=35)])
    create(reporter.home / ".local/share/AgentMeter/storage-footprint.json", json.dumps(footprint), reporter)
    return minute


def inspect_reports(client, reporter, minute, accepted):
    """Only the already enrolled station, using its existing restricted route."""
    ctl, target = client.manage, reporter.manage
    writer_args = ("storage", "writers", "--since", str(minute-180), "--until", str(minute-120))
    writers = (*writer_args, "--by", "chain")
    usage = ("query", "--by", "model", "--metric", "total",
             "--since", str(minute-60), "--until", str(minute+60))
    budget = ("storage", "budget")
    preview = ("preview", "station", "write-budget", "1.25")
    denied, missing = "no current grant", "No authorized snapshot"
    unavailable = "unavailable, paused, unenrolled"

    def read(args, source="live", error=None, stale=False):
        count = accepted("control")
        flags = ("--source", source) if source else ()
        page = ctl("inspect", "station", *args, "--expected-id", reporter.id, *flags, denied=error)
        if source != "live":
            check(accepted("control") == count, "Local cache read opened the control channel")
        if error:
            check(page is None, "A denied request returned report data")
            return
        meta = page["fleet"]
        scope = "storage" if args[0] == "storage" else "insights"
        check(meta["machineID"] == reporter.id and meta["host"] == "station" and
              meta["source"] == (source or "cached") and meta["permission"] == scope and
              meta["version"] == reporter.package["version"] and meta["platform"] == "Linux" and
              meta["stale"] is stale and meta["expiresAt"] > time.time() and
              isinstance(page["display"]["rows"], list), "Wrong report owner, source or freshness")
        text = json.dumps(page)
        check(not any(value in text for value in ("private-test", "aa00112233445566", "bb00112233445566",
                                                  "/home/", ".codex", "estimatedUSD")),
              "An inspected report included a private label or ungranted cost")
        if source == "live":
            receipt = reporter.audit()[0]
            check(accepted("control") == count+1 and receipt["operation"] == scope and
                  receipt["outcome"] == "exported" and receipt["actor"] == client.id and
                  receipt["target"] == reporter.id and client.outcomes(receipt["request"]) == ["received", "requested"],
                  "Missing paired report audit")
        return page

    print("Checking report grants, masked compiler chains and cache-only reads", flush=True)
    catalog = ctl("tools", "station")
    tools = {item["name"]: item["permission"] for item in catalog["tools"]}
    check(catalog["controlRoute"] and catalog["machineID"] == reporter.id and
          tools.get("storage writers") == "storage" and tools.get("query") == "insights",
          "Selected reporter or available tool scopes changed")
    read(writers, source=None, error=missing)
    read(writers, error=denied)
    check(reporter.audit()[0]["outcome"] == "rejected", "History grant authorized a writer report")
    target("grant", client.id, "--role", "observer", "--allow", "storage,insights", "--hours", "1", "--apply")
    ctl(*preview, denied="restricted SSH channel")
    check(reporter.call("storage", "budget")["weeklyBytes"] is None, "Report-only grant changed the budget")
    count = accepted("control")
    ctl("inspect", "station", *writers, "--source", "live", "--expected-id", client.id, denied=unavailable)
    check(accepted("control") == count, "Mismatched owner reached a reporter")
    # Choosing a machine uses the local roster. Its detailed page must come
    # from the matched reporter, including the exact archived time bounds.
    row = next(item for item in ctl("list", "--dashboard", "--selected", "station")["dashboard"]
               if item["host"] == "station")
    check(row["machineID"] == reporter.id and row["mode"] == "managed" and len(row["pages"]) == 15
          and row["pages"]["Storage/Overview"]["tool"] == "storage" and accepted("control") == count,
          "Dashboard selected the wrong installation or read a report before selection")
    period = ("--since", str(minute-180), "--until", str(minute-120))
    local = reporter.call("storage", *period)
    page = read(("storage", *period))
    fields = ("hostWriteBytes", "aiWriteBytes", "directWriteBytes", "childWriteBytes",
              "coveragePct", "observerCoveragePct", "missingProcessSamples", "lostChildEndpoints")
    check(page["summary"]["childWriteBytes"] == 900 and
          all(page["summary"].get(k) == local["summary"].get(k) for k in fields),
          "Selected Storage did not preserve reporter counters and coverage")
    cached_page = read(("storage", *period), source="cached")
    check(page["summary"] == cached_page["summary"], "Cached overview diverged from the reporter")
    gap = read(("storage", "--since", str(minute-181), "--until", str(minute-60)))["footprint"]["balance"]
    activity = gap["peak"]["observed"]
    check(gap["gapBytes"] < 0 and gap["peak"]["gapBytes"] == 975 and
          activity["wholeSamples"] and activity["from"] == minute-180 and activity["until"] == minute-120,
          "Cleanup changed the selected rise or writer interval")
    replay = read((*writers, "--whole-samples"))
    check(replay["wholeSamples"] and replay["rows"][0]["writeBytes"] == 900 and
          all(activity.get(k) == replay["summary"].get(k) for k in fields) and
          read((*writers, "--whole-samples"), source="cached")["rows"] == replay["rows"],
          "Whole-sample writer replay did not match the reporter or cache")
    read(writers, source="cached", error=missing)
    first = read(writers)
    summary = first["summary"]
    check(first["tool"] == "storage writers" and first["by"] == "chain" and
          summary["hostWriteBytes"] == 2000 and summary["aiWriteBytes"] == 1000 and
          summary["directWriteBytes"] == 100 and summary["childWriteBytes"] == 900 and
          summary["unlinkedWriteBytes"] == 0, "Observed and linked write counters diverged")
    child, direct = first["rows"]
    check(child["chain"] == ["codex", "Tool 1", "cargo", "rustc"] and child["role"] == "child"
          and child["writeBytes"] == 900 and direct["role"] == "direct" and direct["writeBytes"] == 100,
          "Expected a masked compiler chain and one direct writer")
    focused = read((*writer_args, "--by", "run", "--filter-by", "chain", "--filter", child["key"]))
    check(focused["summary"]["selectedWriteBytes"] == 900 and len(focused["rows"]) == 1,
          "Writer drill-down lost its selection")
    cached = read(writers, source=None)
    check(cached["rows"] == first["rows"] and cached["fleet"]["sampledAt"] == first["fleet"]["sampledAt"],
          "Cache did not preserve the selected report")
    read((*writers, "--limit", "1"), source="cached", error=missing)
    check(client.call("fleet", "pause", "station")["paused"], "Could not pause the fixture route")
    count = accepted("control")
    read(writers, source="cached", stale=True)
    read(writers, error=unavailable)
    check(accepted("control") == count, "A paused machine was contacted")
    client.call("fleet", "resume", "station")
    check(client.call("fleet", "refresh", "station")["results"]["station"] == "ok",
          "Reporter failed to refresh after resume")

    print("Checking target-only weekly write warning, readback and recovery", flush=True)
    target("grant", client.id, "--role", "operator", "--allow", "storage,storage-control,insights",
           "--hours", "1", "--apply")
    first_ticket = None
    for before, after, amount in (("off", "1.25", 1_250_000_000_000), ("1.25", "off", None)):
        original = reporter.call("storage", "budget")["weeklyBytes"]
        plan = ctl(*preview) if first_ticket is None else ctl("recover", "station", first_ticket)
        ticket = plan["request"]
        check(plan["required"] == "storage-control" and plan["operation"] == "write-budget" and
              plan["target"] == reporter.id and plan["phase"] == "prepared" and ticket != first_ticket and
              plan["before"] == before and plan["after"] == after and
              reporter.call("storage", "budget")["weeklyBytes"] == original, "Budget preview changed the target")
        check(ctl("apply", "station", ticket, "--apply")["phase"] == "verified" and
              reporter.call("storage", "budget")["weeklyBytes"] == amount and
              client.call("storage", "budget")["weeklyBytes"] is None and
              read(budget)["weeklyBytes"] == amount and read(budget, source="cached")["weeklyBytes"] == amount,
              "Weekly write threshold failed to transfer or recover")
        for node in (client, reporter):
            check(node.outcomes(ticket) == ["verified", "executing", "prepared"], "Budget audit mismatch")
        first_ticket = ticket

    print("Checking inspection cache replacement and verified withdrawal", flush=True)
    # The replacement grant cannot carry snapshots across the grant revision.
    read(writers, source="cached", error=missing)
    current = read(writers)
    check(current["rows"][0]["key"] != child["key"], "A selection key survived a new grant")
    insight = read(usage)
    check(insight["overall"]["total"] == 35 and insight["overall"]["records"] == 1 and
          len(insight["rows"]) == 1 and re.fullmatch("[0-9a-f]{32}", insight["rows"][0]["key"]) and
          read(usage, source="cached")["rows"] == insight["rows"], "Masked usage report mismatch")
    target("deny", client.id, "--apply")
    read(writers, error=denied)
    for args in (writers, usage, budget):
        read(args, source="cached", error=missing)
    states = {item["name"]: item["access"] for item in ctl("tools", "station")["tools"]}
    check(states["storage writers"] == "denied", "Withdrawn report scope remained available")
    target("grant", client.id, "--role", "operator", "--allow", "history,usage,configuration",
           "--hours", "1", "--apply")


def private_fixture_home(name):
    home = Path("/home") / name
    check(__file__ == "/opt/fleet_ssh.py" and os.getppid() == 1 and Path("/.dockerenv").is_file()
          and os.getuid() == pwd.getpwnam(name).pw_uid and os.getuid() > 0
          and os.getenv("AGENTMETER_CI_FLEET_SSH") == "1" and os.getenv("RUNNER_ENVIRONMENT") == "github-hosted"
          and Path.cwd() == home and {n for _, n in socket.if_nameindex()} == {"lo"},
          "Expected an isolated private review fixture")
    return home


def private_collector_fixture():
    """Keep process ownership inside the disposable reporter account.
    The container's PID 1 deliberately cannot signal other users' processes."""
    private_fixture_home("reporter")
    pin = input()
    check(re.fullmatch("[0-9a-f]{64}", pin), "Invalid test pin")
    watch = subprocess.Popen([CLI, "fleet", "watch", "--history", "--private-alerts", pin,
                              "--sensitive-access", "--json"], stdin=subprocess.DEVNULL,
                             stdout=subprocess.PIPE, stderr=subprocess.DEVNULL)
    try:
        record = json.loads(watch.stdout.readline(8192))
        check("error" not in record and "alertEnvelope" not in record and watch.poll() is None,
              "Private watch interrupted ordinary monitoring")
        print("ready", flush=True)
        for request in sys.stdin:
            check(request == "alive\n" and watch.poll() is None, "Unexpected collector exit")
            print("running", flush=True)
    finally:
        if watch.poll() is None:
            watch.terminate()
        watch.wait(timeout=5)


def private_view_fixture():
    """Only for the disposable controller below. A test recipient takes
    the place of an OS prompt. No key or event is read from a real profile."""
    import base64
    import ctypes
    import hashlib
    import tempfile

    home = private_fixture_home("controller")
    call = ctypes.CDLL(str(PACKAGE / "lib/libAgentMeterEngine.so")).am_guard_desktop_v1
    call.argtypes = [ctypes.c_void_p, ctypes.c_size_t, ctypes.c_void_p, ctypes.c_size_t]
    call.restype = ctypes.c_int32

    def crypto(*args, data=b""):
        return subprocess.run(["/usr/bin/openssl", *args], input=data, capture_output=True,
                              check=True, timeout=16).stdout

    private = crypto("genpkey", "-algorithm", "RSA", "-pkeyopt", "rsa_keygen_bits:3072")
    public_bytes = bytes.fromhex(crypto("rsa", "-modulus", "-noout", data=private).decode().split("=")[1])
    pin = hashlib.sha256(public_bytes).hexdigest()
    recipient = base64.b64encode(public_bytes).decode("ascii")

    def step(action, **fields):
        spec = dict(home=str(home), accounts=[])
        raw = json.dumps(dict(context=spec, operation=action, recipient=recipient, **fields)).encode()
        answer = ctypes.create_string_buffer(32768)
        length = call(raw, len(raw), answer, len(answer))
        check(0 < length <= len(answer), "Private test interface unavailable")
        return json.loads(answer.raw[:length])

    def open_report(result):
        check(result["fresh"] and result["pending"] and "rows" not in result,
              "Events disclosed before simulated human verification")
        cipher = base64.b64decode(result["sealed"], validate=True)
        check(len(cipher) == 384, "Expected sealed report")
        # The private key is in this process only. The temporary file
        # carries the encrypted synthetic packet for the independent decoder.
        with tempfile.NamedTemporaryFile(dir=home) as f:
            f.write(cipher)
            f.flush()
            frame = crypto("pkeyutl", "-decrypt", "-inkey", "/dev/stdin", "-in", f.name,
                           "-pkeyopt", "rsa_padding_mode:oaep", "-pkeyopt", "rsa_oaep_md:sha256",
                           "-pkeyopt", "rsa_mgf1_md:sha256", data=private)
        return step("open", **peer, session=result["session"], bytes=base64.b64encode(frame).decode())

    peer = dict(host="station", identity=input())
    registration = step("recipient", **peer)
    check(registration["pin"] == pin and len(registration["key"]) == 516, "Public pin mismatch")
    check(registration["reporter"] == peer["identity"], "Reporter mismatch")
    print(json.dumps(dict(key=registration["key"], pin=pin, preview=registration["preview"])), flush=True)
    check(input() == "ready", "Expected collector confirmation")
    received = open_report(step("fetch-follow", **peer))
    check(received["host"] == "station" and len(received["rows"]) == 15 and
          any(row["title"] == "Home environment file" and row["state"] == "review"
              for row in received["rows"]), "Missing independent file notice")
    follow = received["followSession"]
    check(step("follow", **peer, session=follow)["pending"] is False, "Unchanged report triggered an alert")
    print("verified", flush=True)
    check(input() == "again", "Expected second synthetic access")
    check(step("follow", **peer, session=follow)["pending"] is True, "Missing next notice")
    pending = step("fetch", **peer)
    check(pending.get("sealed") and "rows" not in pending, "Expected a pending encrypted report")
    print("pending", flush=True)
    check(input() == "withdrawn", "Missing withdrawal")
    check("error" in open_report(pending), "Withdrawn viewer opened a pending report")
    print("denied", flush=True)


def private_fleet(client, reporter, enroll, accepted):
    """Exercise packaged CLI and the same shared desktop boundary as Qt.
    Only the synthetic controller owns a private review key. No one prints
    a report, passphrase, SSH command, packet, path, key or profile name."""
    import select

    print("Checking single-collector private review over restricted loopback SSH", flush=True)
    check(client.call("fleet", "refresh", "station")["results"]["station"] == "ok", "Stale fixture")
    enroll("control", "administrator")
    reporter.manage("grant", client.id, "--role", "administrator", "--allow", "insights,ai-privacy",
                    "--hours", "1", "--apply")
    probe = reporter.home / ".env"
    create(probe, "harmless\n", reporter)
    start = accepted("control")

    def launch(node, args, extra=None):
        return subprocess.Popen(args, cwd=node.home, env=dict(node.env, **(extra or {})),
                                stdin=subprocess.PIPE, stdout=subprocess.PIPE, stderr=subprocess.PIPE,
                                user=node.uid, group=node.gid, extra_groups=[], umask=0o077)

    def reply(child, label):
        check(select.select([child.stdout], [], [], 32)[0], label + " timed out")
        line = child.stdout.readline(8192)
        if not line:
            # Never print stderr, command lines, paths, keys, IDs or replies.
            child.wait(timeout=5)
            error = child.stderr.read(4096)
            trace = re.search(rb"Fleet SSH fixture failed at line ([0-9]+) \(([a-zA-Z]+)\)", error)
            if trace:
                raise Failed(label + " failed at fixture line " + trace[1].decode() + " (" + trace[2].decode() + ")")
        check(line and line.endswith(b"\n"), label + " returned no valid reply")
        return line.strip()

    def tell(child, text):
        child.stdin.write(text.encode() + b"\n")
        child.stdin.flush()

    def stop(child):
        if not child:
            return True
        try:
            child.stdin.close()
        except BrokenPipeError:
            pass
        try:
            return child.wait(timeout=8) == 0
        except subprocess.TimeoutExpired:
            return False

    viewer = launch(client, [sys.executable, "-I", "-S", "-u", "/opt/fleet_ssh.py", "--private-view-fixture"],
                    dict(AGENTMETER_CI_FLEET_SSH="1", RUNNER_ENVIRONMENT="github-hosted",
                         LD_LIBRARY_PATH=str(PACKAGE / "lib")))
    worker = None
    try:
        tell(viewer, reporter.id)
        public = json.loads(reply(viewer, "Synthetic viewer setup"))
        proposal = ("approve-alerts", client.id, "--expected-id", reporter.id, "--recipient", public["key"],
                    "--hours", "1")
        # A new desktop offers generic warnings in its copyable preview. The
        # reporter still needs an exact, separately confirmed permission.
        offered = proposal + ("--notifications",)
        check(public["preview"] == "agentmeter manage " + " ".join(offered), "Unexpected approval preview")
        notice = reporter.manage(*offered, "--sensitive-access")
        check(not notice["applied"] and notice["pin"] == public["pin"] and
              notice["notifications"] is True and notice["launchOptions"] == ["--sensitive-access"],
              "Generic warning preview changed collector options")
        # Exercise the manual-review-only path. A preview alone must not
        # grant the reporter permission to share background warnings.
        proposal += ("--sensitive-access",)
        preview = reporter.manage(*proposal)
        check(not preview["applied"] and preview["pin"] == public["pin"] and
              preview["notifications"] is False and preview["revision"] != notice["revision"] and
              preview["launchOptions"] == notice["launchOptions"], "Manual approval mismatch")
        check(reporter.manage(*proposal, "--pin", public["pin"], "--expected",
                              preview["revision"], "--apply")["applied"], "Private approval failed")
        print("Verified separate viewer approval", flush=True)
        worker = launch(reporter, [sys.executable, "-I", "-S", "-u", "/opt/fleet_ssh.py", "--private-collector-fixture"],
                        dict(AGENTMETER_CI_FLEET_SSH="1", RUNNER_ENVIRONMENT="github-hosted"))
        tell(worker, public["pin"])
        check(reply(worker, "Headless startup") == b"ready", "Headless startup failed")
        attempts = reporter.run(CLI, "fleet", "watch", "--once", "--json")
        check(attempts.returncode == 2, "Duplicate collector was accepted")
        print("Verified single collector ownership", flush=True)
        check(reporter.run("/bin/cat", str(probe)).returncode == 0, "Independent test read failed")
        tell(viewer, "ready")
        check(reply(viewer, "Initial private check") == b"verified", "Verification failed")
        print("Verified first notice and quiet follow-up", flush=True)
        check(reporter.run("/bin/cat", str(probe)).returncode == 0, "Repeat test read failed")
        tell(viewer, "again")
        check(reply(viewer, "Private attention check") == b"pending", "Attention check failed")
        print("Verified second notice without automatic disclosure", flush=True)
        draft = reporter.manage("withdraw-alerts", client.id)
        reporter.manage("withdraw-alerts", client.id, "--expected", draft["revision"], "--apply")
        tell(viewer, "withdrawn")
        check(reply(viewer, "Last permission check") == b"denied", "Missing private denial")
        tell(worker, "alive")
        check(viewer.wait(timeout=6) == 0 and reply(worker, "Collector continuity") == b"running",
              "Unexpected client exit")
        check(accepted("control") >= start + 6, "Private review did not traverse authenticated SSH")
        check(len(reporter.manage("grants")["rows"]) == 1, "Ordinary grant was removed")
        reporter.manage("deny", client.id, "--apply")
    finally:
        viewer_done = stop(viewer)
        worker_done = stop(worker)
    check(viewer_done and worker_done, "Disposable review processes did not exit cleanly")
    print("PASS packaged private review, repeat notice and withdrawal before opening", flush=True)



def exercise(client, reporter, minute, fingerprints):
    ctl, target = client.manage, reporter.manage
    transport_error = "restricted SSH channel"
    change = ("preview", "station", "interval", "120")

    def enroll(channel, role="operator", mode="off"):
        args = ("enroll", "station", "--id", reporter.id, "--channel", channel,
                "--role", role, "--sync", mode, "--group", "lab")
        check(not ctl(*args)["applied"] and ctl(*args, "--apply")["applied"],
              "Enrollment or preview failed")

    def accepted(alias):
        return sum(fingerprints[alias] in line and "Accepted publickey for reporter from 127.0.0.1" in line
                   for line in LOG.read_text().splitlines())

    print("Checking authenticated direct reports and identity deduplication", flush=True)
    for host in ("mirror", "station"):
        client.call("fleet", "add", host, "--no-models")
        check(client.call("fleet", "refresh", host)["results"][host] == "ok"
              and accepted(host) == 1, "Missing authenticated report")
    inventory = client.call("machines")
    check(len(inventory["machines"]) == 1 and inventory["ignored"] == 1
          and inventory["fleet"]["hosts"] == 1 and inventory["fleet"]["partialHosts"] == 0,
          "Duplicate registration contributed more than once")
    machine = inventory["machines"][0]
    check(machine["machineID"] == reporter.id and machine["fresh"] and machine["connection"] == "ssh"
          and "private-test" not in json.dumps(machine), "Reporter identity or disclosure mismatch")
    client.call("fleet", "remove", "mirror")

    print("Checking restricted SSH actor, role ceiling and target permission", flush=True)
    enroll("control")
    ctl(*change, denied=transport_error)
    refusal = reporter.audit()[0]
    check(refusal["actor"] == client.id and refusal["operation"] == "preview"
          and refusal["outcome"] == "rejected", "Ungranted request was not rejected by target")
    target("grant", client.id, "--role", "observer", "--allow", "history", "--hours", "1", "--apply")
    ctl("sync", "station", "--sync", "usage", denied=transport_error)
    check(reporter.audit()[0]["outcome"] == "rejected", "Observer could export usage")
    target("grant", client.id, "--role", "operator", "--allow", "history,usage,configuration",
           "--hours", "1", "--apply")
    enroll("other")
    ctl(*change, denied=transport_error)
    check(accepted("other") == 1 and target("identity")["intervalSeconds"] == 60,
          "Expected authenticated key with a different fixed actor to fail")
    enroll("control", "observer")
    count = accepted("control")
    ctl(*change, denied="no current grant")
    check(accepted("control") == count, "Controller role did not block the outgoing request")
    enroll("control")
    ctl("preview", "station", "suspend", denied=transport_error)
    check(not target("identity")["suspended"], "Unapproved operation changed target")

    print("Checking explicit change, single use and verified recovery", flush=True)
    first = None
    for old, new in ((60, 120), (120, 60)):
        plan = ctl(*change) if first is None else ctl("recover", "station", first)
        ticket = plan["request"]
        check(plan["phase"] == "prepared" and plan["target"] == reporter.id
              and plan["required"] == "configuration" and plan["before"] == str(old)
              and plan["after"] == str(new) and ticket != first
              and target("identity")["intervalSeconds"] == old, "Wrong target or interval preview")
        check(ctl("apply", "station", ticket, "--apply")["phase"] == "verified"
              and ctl("status", "station", ticket)["phase"] == "verified"
              and target("identity")["intervalSeconds"] == new, "Remote change or readback failed")
        count = accepted("control")
        ctl("apply", "station", ticket, "--apply", denied="expired or the target changed")
        check(accepted("control") == count, "Duplicate delivery reached target")
        for node in (client, reporter):
            events = node.audit(ticket)
            check([r["outcome"] for r in events] == ["verified", "executing", "prepared"]
                  and all(r["actor"] == client.id and r["target"] == reporter.id for r in events),
                  "Missing paired approval audit")
        first = ticket

    print("Waiting for one complete resource minute and checking history replay", flush=True)
    # Sync deliberately excludes the current wall-clock minute.
    time.sleep(max(0, minute + 61 - time.time()))
    client.call("fleet", "refresh", "station")
    window = ("--since", str(minute-60), "--until", str(minute+60))
    for _ in range(2):
        page = ctl("sync", "station", "--sync", "usage", *window)
        check(page["points"] == 1 and page["missingMinutes"] == 1 and page["usageRows"] == 1
              and not page["usagePartial"] and not page["hasMore"], "Incomplete synchronization")
        check(client.outcomes(page["request"]) == ["received"]
              and reporter.outcomes(page["request"]) == ["exported"], "Missing sync receipts")
    totals = client.call("analytics", "--fleet", "--machine", reporter.id, "--by", "provider",
                         "--metric", "total", *window)["overall"]
    check(totals["total"] == 35 and totals["records"] == 1, "Usage replay duplicated a record")
    inspect_reports(client, reporter, minute, accepted)

    print("Checking separate consent for opaque historical breakdowns", flush=True)
    enroll("control", mode="manual-details")
    details = ("sync", "station", "--sync", "details", *window)
    ctl(*details, denied="no current grant")
    refusal = reporter.audit()[0]
    check(refusal["operation"] == "details" and refusal["outcome"] == "rejected",
          "A usage grant authorized more than aggregate usage")
    target("grant", client.id, "--role", "operator", "--allow", "history,usage,configuration,details",
           "--hours", "1", "--apply")
    for _ in range(2):
        page = ctl(*details)
        check(page["detailCoverage"] == "complete" and page["usageRows"] == page["detailRows"] == 1
              and page["omittedDetailMinutes"] == 0 and page["detailsUntil"] > time.time(),
              "Detail replay or coverage failed")
        check(client.outcomes(page["request"]) == ["received"]
              and reporter.outcomes(page["request"]) == ["exported"], "Missing detail receipts")

    def model_coverage():
        report = client.call("analytics", "--fleet", "--machine", reporter.id, "--by", "model",
                             "--metric", "total", *window)
        check(report["overall"]["total"] == 35 and report["overall"]["records"] == 1
              and "private-test" not in json.dumps(report), "Unexpected disclosure or duplicated usage")
        return report["coverage"]["usage"]

    coverage = model_coverage()
    check(coverage["detailRecords"] == 1 and coverage["aggregateOnlyRecords"] == 0,
          "Authorized detail was unavailable")

    print("Checking revoked grant, uncertain delivery and local device revocation", flush=True)
    pending = ctl(*change)["request"]
    target("deny", client.id, "--apply")
    ctl("apply", "station", pending, "--apply", denied="Outcome uncertain")
    check(target("identity")["intervalSeconds"] == 60 and not target("grants")["rows"]
          and reporter.outcomes(pending)[0] == "rejected" and client.outcomes(pending)[0] == "uncertain",
          "Revocation or interrupted delivery was not accounted for")
    ctl(*details, denied="no current grant")
    coverage = model_coverage()
    check(coverage["detailRecords"] == 0 and coverage["aggregateOnlyRecords"] == 1,
          "An authenticated withdrawal retained private detail or lost aggregate history")
    private_fleet(client, reporter, enroll, accepted)
    ctl("revoke", "station", "--apply")
    count = accepted("control")
    ctl(*change, denied="unavailable, paused, unenrolled")
    ctl("sync", "station", denied="unavailable, paused, unenrolled")
    check(accepted("control") == count and ctl("list", "--host", "station")["rows"][0]["state"] == "revoked",
          "Revoked destination contacted its control channel")
    return dict(client=client.package["client"], version=client.package["version"],
                authenticatedControlSessions=count, interval=[60, 120, 60],
                synchronizedUsageRecords=1, synchronizedTokens=35, historyReplay=True,
                identityDeduplication=True, rejectedMismatchedActor=True, revokedGrantAndDevice=True,
                opaqueHistoricalDetails=True, maskedWriterDrilldown=True, inspectionWithdrawal=True,
                writeBudgetRecovered=True, privateAlertsVerified=True)


def main():
    isolated()
    client = Node("controller")
    target = Node("reporter")
    check(client.uid != target.uid and client.id != target.id, "Expected distinct user profiles")
    minute = seed(target)
    fingerprints = configure(client)
    with listener():
        result = exercise(client, target, minute, fingerprints)
        client.env["AGENTMETER_CI_TRANSPORT"] = "1"
        comparison = client.run(sys.executable, "-I", "-S", "/opt/fleet_transport_benchmark.py", "--compare")
        check(comparison.returncode == 0, "Isolated synthetic connection comparison failed")
        result["fixedPayload"] = json.loads(comparison.stdout)
    print(json.dumps(dict(result, passed=True, transport="loopback OpenSSH forced commands")))


if __name__ == "__main__":
    try:
        if sys.argv[1:] == ["--private-view-fixture"]:
            private_view_fixture()
        elif sys.argv[1:] == ["--private-collector-fixture"]:
            private_collector_fixture()
        else:
            main()
    except Failed as error:
        if sys.argv[1:] in (["--private-view-fixture"], ["--private-collector-fixture"]):
            import traceback
            line = traceback.extract_tb(error.__traceback__)[-2].lineno
            sys.exit(f"Fleet SSH fixture failed at line {line} (Failed)")
        sys.exit(str(error))
    except Exception as error:
        # Do not echo commands, authentication details or environment text.
        import traceback
        line = next(frame.lineno for frame in reversed(traceback.extract_tb(error.__traceback__))
                    if frame.filename == __file__)
        sys.exit(f"Fleet SSH fixture failed at line {line} ({type(error).__name__})")
