"""Verify storage health in native and Qt CLIs using disposable synthetic reports.

The isolated marker must be recognized before any write or attempted refresh.
No device queries, command-line SMART utilities or external hosts are used.
"""
import json
import os
from pathlib import Path
import subprocess
import sys
import tempfile
import time


def check(program):
    with tempfile.TemporaryDirectory(prefix="AgentMeter device health ") as folder:
        home = Path(folder).resolve()
        (home / ".agentmeter-test").touch()
        env = dict(os.environ, AGENTMETER_TEST_HOME=str(home), HOME=str(home),
                   CFFIXED_USER_HOME=str(home), XDG_CONFIG_HOME=str(home), XDG_DATA_HOME=str(home))
        for name in ("CODEX_HOME", "CLAUDE_CONFIG_DIR"):
            env.pop(name, None)

        def invoke(*args, error=False):
            result = subprocess.run([program, *args, "--json"], env=env, capture_output=True,
                                    cwd=home, stdin=subprocess.DEVNULL, timeout=25)
            assert (result.returncode != 0) == error, (args[:2], result.returncode, result.stderr[:180])
            for marker in (b"synthetic-", b"private-", b"localTag", b"serial_number", b"correlation.key"):
                assert marker not in result.stdout and marker not in result.stderr
            if error:
                assert not result.stdout
                return None
            return json.loads(result.stdout)

        def fixture(name, units, used, stamp, identify=True):
            path = home / name
            report = dict(json_format_version=[1, 0], smartctl=dict(version=[7, 4], exit_status=0),
                          device=dict(protocol="NVMe", name="private-name"), local_time=dict(time_t=stamp),
                          nvme_smart_health_information_log=dict(critical_warning=0, percentage_used=used,
                                                                 data_units_written=units, media_errors=0))
            if identify:
                report.update(serial_number="synthetic-" + name, model_name="private-model")
            path.write_text(json.dumps(report), encoding="utf-8")
            return path

        if invoke("index", "status").get("testProfile") is not True:
            raise RuntimeError("Refusing to run outside an isolated profile")
        assert not invoke("storage", "health")["devices"]
        invoke("storage", "health", "--refresh", error=True)
        instant = int(time.time()) - 500
        a = fixture("first drive.json", 1_500_030, 3, instant)
        b = fixture("second drive.json", 7_000_000, 41, instant+1)
        reply = invoke("storage", "health", "--import", a, "--import", b)
        assert [row["percentUsed"] for row in reply["devices"]] == [3, 41]
        assert all("enduranceWindow" not in row for row in reply["devices"])
        assert all(row["origin"] == "imported" for row in reply["devices"])
        assert reply["native"]["state"] == "not-checked"
        summary = invoke("storage")["devices"]
        assert [row["sampledAt"] for row in summary["devices"]] == [instant, instant+1]
        fixture(a.name, 1_500_100, 3, instant+61)
        fixture(b.name, 7_000_123, 41, instant+60)
        reordered = invoke("storage", "health", "--import", b, "--import", a)["devices"]
        changes = [row["change"] for row in reordered]
        if sys.platform.startswith("linux") and all(row["state"] == "unverified" for row in changes):
            # An unsupported OpenSSL provider cannot establish device identities.
            assert all(not row["history"] for row in reordered)
            correlation = "unavailable"
        else:
            assert [row["hostBytesWritten"] for row in changes] == [123 * 512_000, 70 * 512_000]
            assert [row["seconds"] for row in changes] == [59, 61]
            assert changes[0]["hostBytesWrittenLower"] == 123 * 512_000 - 511_488
            assert changes[0]["hostBytesWrittenUpper"] == 123 * 512_000 + 511_488
            assert [row["enduranceWindow"]["changePoints"] for row in reordered] == [0, 0]
            assert [row["enduranceWindow"]["firstPercentUsed"] for row in reordered] == [41, 3]
            correlation = "verified"
        invoke("storage", "health", "--import", b, "--import", home / "missing", error=True)
        assert invoke("storage", "health")["devices"][0]["percentUsed"] == 41
        anonymous = fixture("attributes only.json", 0, 0, instant, identify=False)
        sample = invoke("storage", "health", "--import", anonymous)["devices"][0]
        assert sample["change"]["state"] == "unverified"
        assert sample["percentUsed"] == 0 and sample["hostBytesWritten"] is None
        assert not invoke("storage", "health", "--clear")["devices"]
        assert a.is_file() and b.is_file() and anonymous.is_file()
        print(f"{program.name}: isolated storage health passed, correlation {correlation}")


if __name__ == "__main__":
    if len(sys.argv) < 2:
        raise SystemExit("usage: python Tests/storage_devices.py CLI [CLI ...]")
    for cli in sys.argv[1:]:
        check(Path(cli).resolve())
