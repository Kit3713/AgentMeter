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
            check(result.returncode == 2 and denied in result.stderr.decode("utf-8", "replace"),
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
    }
    aliases, authorized, fingerprints = [], [], {}
    for alias, operation in bindings.items():
        key = directory / alias
        public = generate(key, client)
        fingerprint = client.run("/usr/bin/ssh-keygen", "-lf", str(key) + ".pub")
        check(fingerprint.returncode == 0, "Missing fixture public key")
        fingerprints[alias] = fingerprint.stdout.decode().split()[1]
        aliases.append(f"Host {alias}\n  IdentityFile {key}\n")
        authorized.append(f'from="127.0.0.1",restrict,command="{CLI} {operation}" {public}\n')
    create(Path("/run/fixture-authorized"), "".join(authorized), mode=0o644)
    create(directory / "config", "".join(aliases) + f"""Host station mirror control other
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
    return minute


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
                opaqueHistoricalDetails=True)


def main():
    isolated()
    client = Node("controller")
    target = Node("reporter")
    check(client.uid != target.uid and client.id != target.id, "Expected distinct user profiles")
    minute = seed(target)
    fingerprints = configure(client)
    with listener():
        result = exercise(client, target, minute, fingerprints)
    print(json.dumps(dict(result, passed=True, transport="loopback OpenSSH forced commands")))


if __name__ == "__main__":
    try:
        main()
    except Failed as error:
        sys.exit(str(error))
    except Exception as error:
        # Do not echo commands, authentication details or environment text.
        import traceback
        line = traceback.extract_tb(error.__traceback__)[-1].lineno
        sys.exit(f"Fleet SSH fixture failed at line {line} ({type(error).__name__})")
