"""Create or check the cross-platform SHA256SUMS in a local release directory."""
import argparse
import hashlib
from pathlib import Path

from release_version import project_version


# Identical to the Qt Base v6.8.3 source tag and AgentMeter v0.6.1 asset.
QT_SOURCE = "qtbase-6.8.3.tar.gz"
QT_SHA256 = "cea5c8f2c20d9cbd684f8a402721e63b87a2886e906f6ec7e0f7e1ff69c83206"
SUFFIXES = ("Agent-Plugins.zip", "Linux-x86_64-CLI.tar.gz", "Linux-x86_64.AppImage",
            "Windows-x64-CLI.zip", "Windows-x64-Setup.exe",
            "macOS-arm64.pkg", "macOS-arm64.zip")


def digest(file):
    if file.is_symlink() or not file.is_file() or file.stat().st_size == 0:
        raise ValueError(f"Expected a nonempty regular file named {file.name}")
    result = hashlib.sha256()
    with file.open("rb") as stream:
        for block in iter(lambda: stream.read(1024 * 1024), b""):
            result.update(block)
    if file.name == QT_SOURCE and result.hexdigest() != QT_SHA256:
        raise ValueError("Review the Qt Base source archive before packaging")
    return result.hexdigest()


def filenames(version):
    return [f"AgentMeter-{version}-{suffix}" for suffix in SUFFIXES] + [QT_SOURCE]


def manifest(directory, version):
    # Both remote installers expect an unprefixed filename. Preserve LF
    # endings on Windows for the Linux and macOS installers' awk checks.
    return b"".join(f"{digest(directory / name)}  {name}\n".encode("ascii") for name in filenames(version))


def run(directory, version, write):
    path = directory / "SHA256SUMS"
    expected = set(filenames(version)) | {path.name}
    if any(entry.name not in expected for entry in directory.iterdir()):
        raise ValueError("Unexpected file in the release directory. Check the label and staged assets.")
    content = manifest(directory, version)
    if write:
        with path.open("xb") as stream:
            stream.write(content)
    if path.is_symlink() or not path.is_file() or path.stat().st_size != len(content):
        raise ValueError("Missing or incomplete SHA256SUMS")
    if sorted(path.read_bytes().split(b"\n")) != sorted(content.split(b"\n")):
        raise ValueError("SHA256SUMS does not match the release assets")


if __name__ == "__main__":
    parser = argparse.ArgumentParser(description=__doc__)
    parser.add_argument("directory", type=Path, help="folder containing the plugins, six desktop downloads and Qt source")
    parser.add_argument("--write", action="store_true", help="create a new SHA256SUMS before checking it")
    args = parser.parse_args()
    try:
        label = project_version()
        run(args.directory, label, args.write)
        print(f"Verified {len(filenames(label))} SHA-256 digests for AgentMeter {label}")
    except (OSError, ValueError) as error:
        parser.exit(1, f"Release check failed. {error}\n")
