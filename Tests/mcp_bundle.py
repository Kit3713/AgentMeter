"""Verify the published bundle and run the existing isolated stdio / Fleet test."""
import hashlib
import json
from pathlib import Path
import stat
import sys
import tempfile
import zipfile

from agent_plugins import test


def check(bundle, record):
    package, = record["packages"]
    assert package["registryType"] == "mcpb" and package["transport"] == {"type": "stdio"}
    assert not record.get("remotes")
    assert package["identifier"].endswith("/v" + record["version"] + "/" + bundle.name)
    with bundle.open("rb") as src:
        digest = hashlib.sha256()
        for chunk in iter(lambda: src.read(1024 * 1024), b""):
            digest.update(chunk)
    assert package["fileSha256"] == digest.hexdigest()
    with zipfile.ZipFile(bundle) as z, tempfile.TemporaryDirectory(prefix="AgentMeter bundle ") as tmp:
        manifest = json.loads(z.read("manifest.json"))
        assert manifest["version"] == record["version"]
        assert manifest["server"]["type"] == "binary"
        config = manifest["server"]["mcp_config"]
        paths = {"darwin": "darwin-arm64/agentmeter", "linux": "linux-x64/agentmeter",
                 "win32": "win32-x64/agentmeter.exe"}
        assert set(manifest["compatibility"]["platforms"]) == set(paths)
        for platform, path in paths.items():
            effective = config["platform_overrides"].get(platform, config)
            assert effective["command"] == "${__dirname}/server/" + path
            assert effective["args"] == ["mcp"] and not effective.get("env")
            assert z.getinfo("server/" + path).external_attr >> 16 & 0o111
        assert len(set(n.casefold() for n in z.namelist())) == len(z.namelist())
        root = Path(tmp).resolve()
        prefix = "server/" + paths[sys.platform].split("/")[0] + "/"
        for entry in z.infolist():
            if not entry.filename.startswith(prefix):
                continue
            assert stat.S_ISREG(entry.external_attr >> 16)
            assert not set(entry.filename.split("/")) & {"", ".", ".."}
            assert ":" not in entry.filename and "\\" not in entry.filename
            target = Path(z.extract(entry, root))
            target.chmod(0o755 if entry.external_attr >> 16 & 0o111 else 0o644)
        test(root / "server" / paths[sys.platform])


if __name__ == "__main__":
    if not __debug__ or len(sys.argv) != 3:
        raise SystemExit("Run python3 Tests/mcp_bundle.py BUNDLE server.json")
    check(Path(sys.argv[1]), json.loads(Path(sys.argv[2]).read_bytes()))
