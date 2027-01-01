"""Build one cross-platform MCPB from the three verified CLI release payloads."""
import argparse
import hashlib
import json
from pathlib import Path, PurePosixPath
import plistlib
import stat
import tarfile
import zipfile

from Qt.release_version import release_version

ROOT = Path(__file__).resolve().parents[1]
REPO = "https://github.com/Kit3713/AgentMeter"
SITE = "https://kit3713.github.io/AgentMeter/"
DESCRIPTION = "Check AI plan limits, CPU, memory, disk writes and power, and manage local watchdog alerts."


def encoded(obj):
    return (json.dumps(obj, indent=2, ensure_ascii=False) + "\n").encode()


def sha(path):
    digest = hashlib.sha256()
    with path.open("rb") as stream:
        for chunk in iter(lambda: stream.read(1024 * 1024), b""):
            digest.update(chunk)
    return digest.hexdigest()


def manifest(version):
    mac = "server/darwin-arm64/agentmeter"
    return {
        "manifest_version": "0.3", "name": "agentmeter", "display_name": "AgentMeter",
        "version": version, "description": DESCRIPTION,
        "long_description": (
            "Runs the AgentMeter CLI locally over stdio on Apple silicon macOS, x64 Windows "
            "and x86-64 Linux. Uses local data and existing Fleet grants. The watchdog tools "
            "can change local timers. AI power attribution is estimated."
        ),
        "author": {"name": "AgentMeter contributors", "url": REPO},
        "repository": {"type": "git", "url": REPO}, "homepage": SITE,
        "license": "MIT", "icon": "icon.png",
        "compatibility": {"platforms": ["darwin", "win32", "linux"]},
        "server": {
            "type": "binary", "entry_point": mac,
            "mcp_config": {
                "command": "${__dirname}/" + mac, "args": ["mcp"],
                "platform_overrides": {
                    "linux": {"command": "${__dirname}/server/linux-x64/agentmeter", "args": ["mcp"]},
                    "win32": {"command": "${__dirname}/server/win32-x64/agentmeter.exe", "args": ["mcp"]},
                },
            },
        },
    }


def metadata(version, bundle):
    return {
        "$schema": "https://static.modelcontextprotocol.io/schemas/2025-12-11/server.schema.json",
        "name": "io.github.Kit3713/agentmeter", "title": "AgentMeter",
        "description": DESCRIPTION, "version": version, "websiteUrl": SITE,
        "repository": {"url": REPO, "source": "github"},
        "packages": [{
            "registryType": "mcpb",
            "identifier": f"{REPO}/releases/download/v{version}/{bundle.name}",
            "fileSha256": sha(bundle), "transport": {"type": "stdio"},
        }],
    }


def relative(name):
    path = PurePosixPath(name)
    if (path.is_absolute() or not path.parts or path.parts[0] != "AgentMeter-CLI"
            or ".." in path.parts or "\\" in name or ":" in name or len(path.parts) < 2):
        raise ValueError(f"Unexpected CLI archive path {name!r}")
    return path.relative_to("AgentMeter-CLI").as_posix()


def package(source, dest):
    version = release_version(plistlib.loads((ROOT / "Info.plist").read_bytes()))
    prefix = "AgentMeter-" + version
    sums = dict(line.split("  ", 1)[::-1] for line in (source / "SHA256SUMS").read_text().splitlines())
    mac, linux, windows = [source / (prefix + suffix) for suffix in (
        "-macOS-arm64.zip", "-Linux-x86_64-CLI.tar.gz", "-Windows-x64-CLI.zip")]
    for path in (mac, linux, windows):
        if sha(path) != sums[path.name]:
            raise ValueError(f"Release checksum mismatch for {path.name}")
    dest.mkdir(parents=True, exist_ok=True)
    bundle = dest / (prefix + ".mcpb")
    names = set()
    with zipfile.ZipFile(bundle, "x") as archive:
        def add(name, content, executable=False):
            if name.casefold() in names:
                raise ValueError(f"Duplicate {name}")
            names.add(name.casefold())
            item = zipfile.ZipInfo(name)
            item.create_system = 3
            item.external_attr = (stat.S_IFREG | (0o755 if executable else 0o644)) << 16
            archive.writestr(item, content, compress_type=zipfile.ZIP_DEFLATED, compresslevel=6)

        add("manifest.json", encoded(manifest(version)))
        add("icon.png", (ROOT / "Packaging/AgentMeter.png").read_bytes())
        add("LICENSE", (ROOT / "LICENSE").read_bytes())
        with zipfile.ZipFile(mac) as z:
            add("server/darwin-arm64/agentmeter", z.read("AgentMeter.app/Contents/Helpers/agentmeter"), True)
        with zipfile.ZipFile(windows) as z:
            for f in sorted(z.infolist(), key=lambda f: f.filename):
                if not f.is_dir():
                    add("server/win32-x64/" + relative(f.filename), z.read(f), f.filename.endswith(".exe"))
        with tarfile.open(linux, "r:gz") as tar:
            for f in sorted(tar, key=lambda f: f.name):
                if f.isdir():
                    continue
                if not f.isfile():
                    raise ValueError("Only regular files may be bundled")
                add("server/linux-x64/" + relative(f.name), tar.extractfile(f).read(), bool(f.mode & 0o111))
    for path in ("linux-x64/agentmeter", "linux-x64/lib/agentmeter", "win32-x64/agentmeter.exe"):
        if "server/" + path not in names:
            raise ValueError("Missing CLI payload")
    record = metadata(version, bundle)
    (dest / "server.json").write_bytes(encoded(record))
    (dest / (bundle.name + ".sha256")).write_text(f"{sha(bundle)}  {bundle.name}\n")
    print(bundle.name, len(names), "entries", sha(bundle))


if __name__ == "__main__":
    parser = argparse.ArgumentParser(description=__doc__)
    parser.add_argument("source", type=Path, help="Verified release directory with SHA256SUMS")
    parser.add_argument("dest", type=Path, help="Fresh output directory")
    args = parser.parse_args()
    package(args.source, args.dest)
