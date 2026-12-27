"""Collect the license texts and digests for app-local Swift runtimes."""
import hashlib
from pathlib import Path
import re
import subprocess
import sys


REVIEWED_KITS = {"6.4.3", "6.4.4"}
TEXTS = Path(__file__).resolve().with_name("swift-licenses")


def notice_text(version: str, label: str, url: str, expected: str) -> bytes:
    # Keep license distribution independent of upstream service availability
    # for the reviewed release kits. Other versions must check the actual tag.
    if version in REVIEWED_KITS and label != "Swift-libxml2":
        copy = TEXTS / f"{label}.txt"
        if copy.is_symlink() or not copy.is_file():
            raise RuntimeError(f"Missing the reviewed {label} notice")
        data = copy.read_bytes()
    else:
        data = subprocess.check_output(["curl", "-fsSL", "--proto", "=https", "--retry", "3", url],
                                       timeout=120)
    if hashlib.sha256(data).hexdigest() != expected:
        raise RuntimeError(f"Review the updated {label} license text at {url}")
    return data


def swift_notices(root: Path):
    compiler = subprocess.check_output(["swiftc", "--version"], text=True)
    release = re.search(r"Swift version (\d+\.\d+(?:\.\d+)?)", compiler)
    if not release:
        raise RuntimeError("Cannot identify the Swift release for runtime notices")
    version = release[1]
    tag = f"swift-{version}-RELEASE"
    # The source packages use three different versions of the Swift license.
    # libdispatch uses the Corelibs text and Foundation ICU the Foundation text.
    notices = {
        "Swift": (f"swiftlang/swift/{tag}/LICENSE.txt",
                  "770af8291f708538d8ff885a0bbc4e045cd700531741c4f99528d435c14d7f55"),
        "Foundation-and-FoundationICU": (f"swiftlang/swift-foundation/{tag}/LICENSE.md",
                                         "2245a990b635558be210fb3eb4f8a6f7a49aebc0fefbf5859146a65ddc7ddcf3"),
        "Corelibs-Foundation-and-Dispatch": (f"swiftlang/swift-corelibs-foundation/{tag}/LICENSE",
                                              "0ca84095d1de77cad1a866ebbad28f8db98a0826c6055d92b0608c5baa1643e2"),
        "LLVM-runtime": (f"swiftlang/llvm-project/{tag}/compiler-rt/LICENSE.TXT",
                         "1a8f1058753f1ba890de984e48f0242a3a5c29a6a8f2ed9fd813f36985387e8d"),
    }
    # Verify the upstream ICU version in swift-foundation-icu's uvernum.h
    # before adding a new compiler series to this release packaging script.
    if version.startswith(("6.3.", "6.4.")) or version in {"6.3", "6.4"}:
        notices["Unicode-ICU"] = ("unicode-org/icu/release-76-1/LICENSE",
                                  "01edac20612b1e590c1c1cfb02b7218c6adc7b0a944eda7a1e03aeee10725aed")
    elif version.startswith("6.2.") or version == "6.2":
        notices["Unicode-ICU"] = ("unicode-org/icu/release-74-1/LICENSE",
                                  "17510cf7a58b4879b887ec05a45d72cf1b73544dd9ec7e72f20110ed104229ee")
    else:
        raise RuntimeError(f"Review Swift {version} runtime notices before packaging")

    # Swift's Windows build links compression and HTTP libraries statically.
    # Versions follow swiftlang/swift utils/update_checkout/update-checkout-config.json.
    if sys.platform == "win32" and (root / "FoundationNetworking.dll").is_file():
        brotli = "v1.2.0" if version.startswith("6.4") else "v1.1.0"
        notices.update({
            "Swift-curl": ("curl/curl/curl-8_9_1/COPYING",
                           "adb1fc06547fd136244179809f7b7c2d2ae6c4534f160aa513af9b6a12866a32"),
            "Swift-zlib": ("madler/zlib/v1.3.1/LICENSE",
                           "845efc77857d485d91fb3e0b884aaa929368c717ae8186b66fe1ed2495753243"),
            "Swift-Brotli": (f"google/brotli/{brotli}/LICENSE",
                             "3d180008e36922a4e8daec11c34c7af264fed5962d07924aea928c38e8663c94"),
        })
    if sys.platform == "win32" and (root / "FoundationXML.dll").is_file():
        notices["Swift-libxml2"] = ("GNOME/libxml2/v2.11.5/Copyright",
                                    "c5c63674f8a83c4d2e385d96d1c670a03cb871ba2927755467017317878574bd")

    folder = root / "licenses"
    manifest = [f"Swift {version}", "SHA-256 of license texts and source locations"]
    for label, (source, expected) in notices.items():
        url = f"https://raw.githubusercontent.com/{source}"
        data = notice_text(version, label, url, expected)
        (folder / f"{label}.txt").write_bytes(data)
        manifest.append(f"{expected}  {url}")
    manifest.append("\nSHA-256 of the engine and Swift runtime libraries")
    libraries = root if sys.platform == "win32" else root / "usr" / "lib"
    for file in sorted(libraries.iterdir()):
        if file.is_file() and file.name.lower().startswith(
                ("agentmeterengine", "libagentmeterengine", "libswift", "swift", "libfoundation",
                 "lib_foundation", "foundation", "_foundation", "libdispatch", "dispatch",
                 "blocksruntime", "libblocksruntime")):
            manifest.append(f"{hashlib.sha256(file.read_bytes()).hexdigest()}  {file.name}")
    (folder / "Swift-runtime.txt").write_text("\n".join(manifest) + "\n", encoding="utf-8")
