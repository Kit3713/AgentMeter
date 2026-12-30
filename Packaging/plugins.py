"""Build the two matching local marketplace entries as a portable ZIP."""
import json
import plistlib
from pathlib import Path
import sys
from zipfile import ZipFile, ZipInfo, ZIP_DEFLATED

root = Path(__file__).resolve().parent.parent
plugin = Path("plugins/agentmeter")
source = [
    Path(".agents/plugins/marketplace.json"), Path(".claude-plugin/marketplace.json"),
    plugin / ".codex-plugin/plugin.json", plugin / ".claude-plugin/plugin.json", plugin / ".mcp.json",
    plugin / "skills/agentmeter/SKILL.md", plugin / "skills/agentmeter/agents/openai.yaml",
    plugin / "assets/AgentMeter.png", plugin / "README.md", Path("LICENSE"),
]


def package(destination):
    manifests = [json.loads((root / file).read_text()) for file in source[:5]]
    info = plistlib.loads((root / "Info.plist").read_bytes())
    version = info.get("AgentMeterReleaseVersion", info["CFBundleShortVersionString"])
    if any(m["name"] != "agentmeter" or m["version"] != version for m in manifests[2:4]):
        raise ValueError("Inconsistent plugin versions")
    if (manifests[0]["plugins"][0]["source"]["path"] != "./plugins/agentmeter"
            or manifests[1]["plugins"][0]["source"] != "./plugins/agentmeter"
            or manifests[4] != {"mcpServers": {"agentmeter": {"command": "agentmeter", "args": ["mcp"]}}}):
        raise ValueError("Check the approved local plugins and stdio command")
    for file in source:
        if not (root / file).is_file() or (root / file).resolve() != root / file:
            raise ValueError(f"Missing plugin file {file}")
    destination.mkdir(exist_ok=True, parents=True)
    output = destination / f"AgentMeter-{version}-Agent-Plugins.zip"
    with ZipFile(output, "x", compression=ZIP_DEFLATED) as bundle:
        for file in source:
            info = ZipInfo("AgentMeter-Plugins/" + file.as_posix())
            info.external_attr = 0o100644 << 16
            bundle.writestr(info, (root / file).read_bytes(), compress_type=ZIP_DEFLATED)
    with ZipFile(output, "r") as bundle:
        for file in source:
            if bundle.read("AgentMeter-Plugins/" + file.as_posix()) != (root / file).read_bytes():
                raise ValueError(f"Plugin archive mismatch in {file}")
    return output


if __name__ == "__main__":
    if len(sys.argv) != 2:
        raise SystemExit("python3 Packaging/plugins.py OUTPUT_FOLDER")
    print(package(Path(sys.argv[1])))
