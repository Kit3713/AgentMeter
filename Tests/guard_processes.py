"""Private-alert process test. Never launch a production watch or connect to a host."""
import base64
import hashlib
import json
import os
import select
import struct
import subprocess
import sys
import tempfile
import time
from pathlib import Path
from GuardSeal import verifier


def run(cli, helper, root, extended=False):
    env = dict(os.environ, AGENTMETER_TEST_HOME=str(root), HOME=str(root), CFFIXED_USER_HOME=str(root),
               XDG_CONFIG_HOME=str(root), XDG_DATA_HOME=str(root))
    for key in ("SSH_CONNECTION", "SSH_ORIGINAL_COMMAND", "CLAUDE_CONFIG_DIR", "CODEX_HOME"):
        env.pop(key, None)
    (root / ".agentmeter-test").touch()
    (root / ".codex").mkdir()
    settings = root / ".codex/config.toml"
    settings.write_text("fixture = 0\n")
    dummy = root / ".env"
    dummy.write_bytes(b"synthetic\n")
    support = root / "data"

    def command(*args):
        result = subprocess.run([cli, *args, "--json"], env=env, capture_output=True,
                                stdin=subprocess.DEVNULL, timeout=10, check=True)
        return json.loads(result.stdout)

    assert command("index", "status")["testProfile"] is True
    viewer = "b" * 32
    target = command("manage", "identity", "--apply")["machineID"]
    grant = command("manage", "grant", viewer, "--role", "administrator", "--allow",
                    "insights,ai-privacy", "--hours", "1", "--apply")
    assert grant["applied"]
    crypto = verifier(None)

    def openssl(*args, payload=b""):
        return subprocess.run([crypto, *args], env=env, input=payload, capture_output=True,
                              timeout=30, check=True).stdout

    private = openssl("genpkey", "-algorithm", "RSA", "-pkeyopt", "rsa_keygen_bits:3072")
    modulus = bytes.fromhex(openssl("rsa", "-modulus", "-noout", payload=private).decode().split("=")[1])
    assert len(modulus) == 384
    pin = hashlib.sha256(modulus).hexdigest()
    public = "am1_" + base64.urlsafe_b64encode(modulus).decode("ascii")
    linux = sys.platform.startswith("linux")
    flags = ["--sensitive-access"] if linux else []
    approve = ["manage", "approve-alerts", viewer, "--recipient", public, *flags]
    draft = command(*approve)
    assert draft["pin"] == pin and draft["launchOptions"] == flags
    assert command(*approve, "--pin", pin, "--expected", draft["revision"], "--apply")["applied"]

    def check(*args, refuse=False):
        call = subprocess.run([helper, "check", pin, *args], stdin=subprocess.DEVNULL, env=env,
                              capture_output=True, timeout=10)
        if refuse:
            assert call.returncode == 2 and call.stdout == b"unavailable\n"
            return None
        assert call.returncode == 0 and not call.stderr
        reply = json.loads(call.stdout)
        assert set(reply) == {"schema", "at", "actor", "target", "id", "alertEnvelope"}
        assert reply["actor"] == viewer and reply["target"] == target
        data = reply["alertEnvelope"]
        assert set(data) == {"actor", "target", "pin", "permit", "id", "observed", "expires", "sealed"}
        assert data["actor"] == viewer and data["target"] == target and data["pin"] == pin
        assert all(not (support / ("private-review." + suffix)).exists() for suffix in ("sealed", "request"))
        return data

    def open_fixture(item):
        sealed = base64.b64decode(item["sealed"], validate=True)
        assert len(sealed) == 384
        scratch = root / "sealed.fixture"
        scratch.write_bytes(sealed)
        try:
            frame = openssl("pkeyutl", "-decrypt", "-inkey", "/dev/stdin", "-in", str(scratch),
                            "-pkeyopt", "rsa_padding_mode:oaep", "-pkeyopt", "rsa_oaep_md:sha256",
                            "-pkeyopt", "rsa_mgf1_md:sha256", payload=private)
        finally:
            scratch.unlink()
        assert len(frame) == (225 if linux else 193)
        assert frame[:4] == (b"AMG2" if linux else b"AMG1")
        assert frame[4:132] == (viewer + target + item["permit"] + item["id"]).encode()
        assert frame[132] == (1 if linux else 3)
        numbers = struct.unpack(">" + "I" * ((len(frame)-133)//4), frame[133:])
        assert numbers[1] == item["observed"] and numbers[2] & 1
        if linux:
            assert numbers[4:6] == (1, 0) and numbers[2] & (1 << 13)
        return numbers[6 if linux else 4:], hashlib.sha256(sealed).hexdigest()

    def profile_metadata():
        return sorted((f.relative_to(support), f.stat().st_size, f.stat().st_mtime_ns)
                      for f in support.rglob("*") if f.is_file())

    start = time.monotonic()
    p = subprocess.Popen([helper, "measure-cost" if extended else "collect", pin], env=env, stdin=subprocess.PIPE,
                         stdout=subprocess.PIPE, stderr=subprocess.PIPE)

    def receive():
        assert select.select([p.stdout], [], [], 10)[0], "collector timed out"
        return p.stdout.readline().strip()

    def sample():
        p.stdin.write(b"measure\n")
        p.stdin.flush()
        row = receive().split()
        assert len(row) == (3 if extended else 1)
        return float(row[0]), *map(int, row[1:])

    def interval(label, seconds):
        before = profile_metadata()
        start_sample = sample()
        started = time.monotonic()
        time.sleep(seconds)
        end_sample = sample()
        duration = time.monotonic() - started
        used = end_sample[0] - start_sample[0]
        assert used >= 0 and duration >= seconds
        assert before == profile_metadata(), "collector changed the isolated profile during idle window"
        if extended:
            memory = "RSS" if linux else "footprint"
            assert end_sample[2] >= start_sample[2] and min(start_sample[1], end_sample[1]) > 0
            print(f"{label} | {duration:.3f} s | CPU {used*1000:.3f} ms | "
                  f"{memory} {start_sample[1]} -> {end_sample[1]} B | "
                  f"process write counter delta {end_sample[2]-start_sample[2]} B | unchanged profile metadata",
                  flush=True)
        return used, duration

    try:
        if extended:
            assert receive() == b"control"
            sample()
            interval("Control", 65.2)
            start = time.monotonic()
            p.stdin.write(b"arm\n")
            p.stdin.flush()
        assert receive() == b"ready"
        startup = time.monotonic() - start
        rival = subprocess.run([helper, "collect", pin], input=b"", env=env, capture_output=True, timeout=8)
        assert rival.returncode == 0 and rival.stdout == b"occupied\n"
        baseline, _ = open_fixture(check())
        assert not any(baseline)
        idle, elapsed = interval("Watch", 65.2 if extended else 5.2)

        marker = int(time.time())
        changed = time.monotonic()
        staged = root / "fixture.tmp"
        staged.write_text("fixture = 1\n")
        staged.replace(settings)
        if linux:
            subprocess.run(["/bin/cat", str(dummy)], stdout=subprocess.DEVNULL, env=env, timeout=3, check=True)
        for _ in range(3):
            packet = check()
            times, digest = open_fixture(packet)
            if times[0] and (not linux or times[13]):
                break
        latency = time.monotonic() - changed
        assert marker <= times[0] <= packet["observed"]
        assert not linux or marker <= times[13] <= packet["observed"]
        assert all(not n for i, n in enumerate(times) if i not in (0, 13))
        # Verify the public surfaces while the watch holds a real notice.
        # No private fields, receipt IDs, pin, key, setting contents, event
        # category, or file path may appear, even in the diagnostics copy.
        ordinary = [command("brief", "--scan"), command("privacy"), command("doctor", "--privacy")]
        meta = {"io.modelcontextprotocol/protocolVersion": "2026-07-28",
                "io.modelcontextprotocol/clientCapabilities": {}}
        rpc = {"jsonrpc": "2.0", "method": "tools/call", "id": 1, "params":
               {"_meta": meta, "name": "developer_checks", "arguments": {}}}
        result = subprocess.run([cli, "mcp"], input=(json.dumps(rpc) + "\n").encode(),
                                env=env, capture_output=True, timeout=12, check=True)
        tools = json.loads(result.stdout)["result"]
        assert not tools["isError"] and "structuredContent" in tools
        ordinary.append(tools)
        raw = json.dumps(ordinary)
        for forbidden in ["alertEnvelope", "followSession", "attentionKey", "Change notice", "Access notice",
                          "fixture = 1", str(root), packet["id"], packet["sealed"], pin, public]:
            assert forbidden not in raw
        assert check(digest) == packet
        check(digest, refuse=True)
        pending, digest = open_fixture(check())
        assert pending[0] == times[0]
        rev = command("manage", "withdraw-alerts", viewer)["revision"]
        assert p.poll() is None
        # Simulate the collector exiting while a viewer still has a valid
        # packet. An in-flight request cannot lock out withdrawal.
        p.stdin.close()
        p.wait(timeout=8)
        waiting = subprocess.Popen([helper, "check", pin, digest], stdin=subprocess.DEVNULL,
                                   stdout=subprocess.PIPE, stderr=subprocess.PIPE, env=env)
        try:
            deadline = time.monotonic()+3
            while not (support / "private-review.request").exists():
                assert waiting.poll() is None and time.monotonic() < deadline
                time.sleep(.01)
            assert command("manage", "withdraw-alerts", viewer, "--expected", rev, "--apply")["applied"]
            out, error = waiting.communicate(timeout=5)
            assert waiting.returncode == 2 and out == b"unavailable\n" and not error
        finally:
            waiting.wait(timeout=6)
        check(digest, refuse=True)
        assert "privateReview" not in command("manage", "grants")
        assert not (support / "private-review.request").exists()
        assert p.stdout and p.stderr
    finally:
        p.stdin.close()
        p.wait(timeout=8)
    assert p.returncode == 0 and not p.stdout.read() and not p.stderr.read()
    phase = "arm to ready" if extended else "startup"
    print(f"PASS {sys.platform} | isolated CLI approval, single owner, independent reader, "
          f"sealed-only reply, one-use and withdrawal | {phase} {startup*1000:.1f} ms | "
          f"collector CPU {idle*1000:.2f} ms in {elapsed:.2f} s idle | "
          f"unchanged idle profile | private data absent in brief, privacy, doctor and MCP | replacement to independent decode {latency*1000:.1f} ms")


if __name__ == "__main__":
    if not __debug__ or os.getuid() == 0 or len(sys.argv) < 3 or sys.argv[3:] not in ([], ["--measure-cost"]):
        raise SystemExit("Requires a non-root synthetic profile and assertions enabled")
    with tempfile.TemporaryDirectory(prefix="am-guard-process-") as temp:
        run(str(Path(sys.argv[1]).resolve()), str(Path(sys.argv[2]).resolve()), Path(temp).resolve(),
            extended=len(sys.argv) == 4)
