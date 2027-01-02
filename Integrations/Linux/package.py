"""Assemble Linux add-ons offline. No shells, settings or network requests."""
import argparse
import binascii
import hashlib
import json
from pathlib import Path
import struct
import subprocess
import tempfile
import zipfile
import zlib

HERE = Path(__file__).resolve().parent
ROOT = HERE.parents[1]
UUID = "agentmeter@kit3713.github.io"
SIDE = 80
PROVIDERS = 5
PALETTES = 6
HEADER = b"\x89PNG\r\n\x1a\n"
SHARED_MARKER = "// The offline packager includes the shared Glance and Stream functions here."


def chunk(name, data):
    return struct.pack(">I", len(data)) + name + data + struct.pack(">I", binascii.crc32(name + data))


def atlases():
    """Two rows (depleted and full) per surface and palette. No quota values."""
    with tempfile.TemporaryDirectory(prefix="agentmeter-marks-") as directory:
        binary = Path(directory) / "marks"
        subprocess.run(["cc", "-std=c11", "-O2", "-Wall", "-Wextra", "-Werror",
                        "-I", ROOT / "SharedCore/include", HERE / "common/Marks.c",
                        ROOT / "SharedCore/QuotaMark.c", "-lm", "-o", binary], check=True)
        pixels = subprocess.check_output([binary], timeout=20)
    stride = SIDE * 4
    frame = stride * SIDE
    if len(pixels) != PALETTES * 2 * 2 * PROVIDERS * frame:
        raise ValueError("Unexpected quota artwork dimensions")
    ihdr = struct.pack(">IIBBBBB", PROVIDERS * SIDE, 2 * SIDE, 8, 6, 0, 0, 0)
    output = {}
    cursor = 0
    for palette in range(PALETTES):
        for theme in ("light", "dark"):
            image = bytearray()
            for _ in range(2):
                for row in range(SIDE):
                    image.append(0)  # PNG filter
                    for provider in range(PROVIDERS):
                        start = cursor + provider * frame + row * stride
                        image.extend(pixels[start:start + stride])
                cursor += frame * PROVIDERS
            png = HEADER + chunk(b"IHDR", ihdr) + chunk(b"IDAT", zlib.compress(image, 9)) + chunk(b"IEND", b"")
            output[f"marks/{palette}-{theme}.png"] = png
    return output


def read_sources(folder):
    """Ignore generated files, bytecode, link targets and local state."""
    files = {}
    for p in folder.rglob("*"):
        if p.is_symlink():
            raise ValueError("An add-on source must not be a symlink")
        if not p.is_file() or p.suffix not in (".in", ".js", ".qml", ".xml", ".css", ".ini", ".jsonc", ".txt", ".conf"):
            continue
        key = p.relative_to(folder).as_posix()
        if p.name.endswith(".json.in"):
            json.loads(p.read_text(encoding="utf-8"))
            key = key[:-3]
        files[key] = p.read_bytes()
    return files


def archive(output, file, sources, prefix=""):
    path = output / file
    with zipfile.ZipFile(path, mode="x", compression=zipfile.ZIP_DEFLATED) as bundle:
        for name, data in sorted(sources.items()):
            entry = zipfile.ZipInfo(prefix + name, date_time=(1980, 1, 1, 0, 0, 0))
            entry.create_system = 3
            entry.external_attr = 0o100644 << 16
            bundle.writestr(entry, data, compress_type=zipfile.ZIP_DEFLATED, compresslevel=9)
    return file, hashlib.sha256(path.read_bytes()).hexdigest()


def native_sources():
    # Include only the fixed source dependencies, preserving the same CMake
    # layout on all architectures. Never bundle local binaries or caches.
    paths = [
        "LICENSE", "Logos/LICENSE", "docs/linux-widgets.md", "SharedCore/QuotaMark.c",
        "SharedCore/QuotaLogoData.inc", "SharedCore/include/QuotaMark.h",
        "Integrations/Linux/CMakeLists.txt", "Integrations/Linux/native/Reading.h",
        "Integrations/Linux/krunner/CMakeLists.txt", "Integrations/Linux/krunner/runner.cpp",
        "Integrations/Linux/krunner/runner.service.in", "Integrations/Linux/krunner/agentmeter.desktop",
        "Integrations/Linux/cosmic/CMakeLists.txt", "Integrations/Linux/cosmic/applet.cpp",
        "Integrations/Linux/cosmic/applet.desktop.in"
    ]
    return {key: (ROOT / key).read_bytes() for key in paths}


def package(output):
    if output.exists():
        raise FileExistsError("Choose a new directory for the Linux packages")
    art = atlases()
    license_files = {"LICENSE": (ROOT / "LICENSE").read_bytes(),
                     "LICENSE-LobeHub": (ROOT / "Logos/LICENSE").read_bytes()}
    visuals = {**license_files, **art}
    qml = {**art, **{file.name: file.read_bytes() for file in (HERE / "common").glob("*.qml")},
           "Glance.js": (HERE / "common/Glance.js").read_bytes()}
    shared = "\n".join((HERE / "common" / name).read_text(encoding="utf-8") for name in ("Glance.js", "Stream.js"))
    output.mkdir(parents=True)
    checksums = {}
    for folder, entry, name, prefix in [
        ("gnome", "extension.js", UUID + ".shell-extension.zip", ""),
        ("cinnamon", "applet.js", "agentmeter-cinnamon.zip", UUID + "/")
    ]:
        sources = {**visuals, **read_sources(HERE / folder)}
        body = sources[entry].decode("utf-8")
        if body.count(SHARED_MARKER) != 1:
            raise ValueError("Missing common implementation marker")
        sources[entry] = body.replace(SHARED_MARKER, shared).encode("utf-8")
        checksums.update([archive(output, name, sources, prefix)])

    for folder, dest, name, prefix in [
        ("plasma", "contents/ui/", "agentmeter-plasma6.plasmoid", ""),
        ("quickshell", "AgentMeter/", "agentmeter-quickshell.zip", "agentmeter/")
    ]:
        sources = {**license_files, **read_sources(HERE / folder),
                   **{dest + key: data for key, data in qml.items()}}
        checksums.update([archive(output, name, sources, prefix)])

    bars = {"LICENSE": license_files["LICENSE"], **read_sources(HERE / "bars")}
    checksums.update([archive(output, "agentmeter-bars.zip", bars, "agentmeter-bars/")])
    checksums.update([archive(output, "agentmeter-native-linux.zip", native_sources(), "agentmeter-native-linux/")])
    (output / "SHA256SUMS").write_text("".join(
        f"{digest}  {name}\n" for name, digest in sorted(checksums.items())), encoding="ascii")
    return checksums


if __name__ == "__main__":
    args = argparse.ArgumentParser(description=__doc__)
    args.add_argument("--output", type=Path, required=True, help="New directory for the six archives")
    for file in package(args.parse_args().output):
        print("Built", file)
