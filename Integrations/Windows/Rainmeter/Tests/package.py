"""Verify the portable skin ZIP. It is deliberately not a Rainmeter installer."""
from hashlib import sha256
from pathlib import Path
import re
import struct
import sys
from zipfile import ZIP_DEFLATED, ZipFile


def require(condition, message):
    if not condition:
        raise ValueError(message)


def payload(root):
    require(root.name == "AgentMeter" and root.is_dir() and not root.is_symlink(), "Unexpected skin root")
    resources = root / "@Resources"
    reader = resources / "Reader"
    cli = reader / "AgentMeter-CLI"
    required = [root / "AgentMeter.ini", *(resources / file for file in
                ("Fields.inc", "Colors.inc", "Rows.inc", "Machine.txt", "AgentMeter.png",
                 "Notices/LICENSE", "Notices/LICENSE.TXT", "Notices/THIRD-PARTY-NOTICES.TXT", "README.md")),
                reader / "AgentMeter.Rainmeter.exe", reader / "AgentMeter.Rainmeter.dll",
                reader / "coreclr.dll", cli / "agentmeter.exe", cli / "AgentMeterEngine.dll",
                cli / "licenses/LobeHub-icons.txt", cli / "LICENSE", cli / "NOTICE.txt"]
    require(all(item.is_file() and item.stat().st_size for item in required), "Incomplete portable skin")
    require((resources / "Machine.txt").read_text().strip() == "Replace this line with one approved Fleet nickname",
            "The skin must not be preconfigured for a user")
    for executable in (reader / "AgentMeter.Rainmeter.exe", cli / "agentmeter.exe"):
        with executable.open("rb") as handle:
            head = handle.read(64)
            require(len(head) == 64 and head[:2] == b"MZ", "Invalid Windows executable")
            handle.seek(struct.unpack_from("<I", head, 60)[0])
            require(handle.read(6) == b"PE\x00\x00\x64\x86", "Expected Windows x64")
    files = {}
    for path in sorted(root.rglob("*")):
        require(not path.is_symlink() and not getattr(path, "is_junction", lambda: False)(), "Unexpected link")
        if path.is_dir():
            continue
        key = path.relative_to(root.parent).as_posix()
        require(key.casefold() not in files and max(map(len, path.parts)) <= 128 and
                all(part not in ("..", ".") and not re.search(r'[:\\\x00-\x1f]', part) for part in key.split("/")),
                "Invalid skin path")
        if path.parent == reader:
            require(path.suffix.lower() == ".dll" or path.name in (
                "AgentMeter.Rainmeter.exe", "AgentMeter.Rainmeter.runtimeconfig.json",
                "AgentMeter.Rainmeter.deps.json", "createdump.exe"), "Unexpected reader component")
        elif path.parent == cli:
            require(path.suffix.lower() == ".dll" or path.name in ("agentmeter.exe", "LICENSE", "NOTICE.txt"),
                    "Unexpected CLI component")
        elif path.parent == cli / "licenses":
            require(path.suffix.lower() in ("", ".txt", ".md", ".chromium"), "Unexpected CLI notice")
        elif path.parent == resources / "Marks":
            require(re.fullmatch("(Bar-)?[0-5]-[0-4][.]png", path.name), "Unexpected logo")
        else:
            require(path in required, "Unknown skin component")
        require(path.is_file(), "Unexpected filesystem object")
        files[key.casefold()] = (key, path)
    return dict(files.values())


def package(root, archive):
    files = payload(root)
    with ZipFile(archive, mode="x", compression=ZIP_DEFLATED, compresslevel=6) as output:
        for key, item in files.items():
            output.write(item, key)
    with ZipFile(archive) as packed:
        require(packed.namelist() == list(files), "Skin ZIP layout changed")
        for key, item in files.items():
            require(sha256(packed.read(key)).digest() == sha256(item.read_bytes()).digest(),
                    "Modified skin component " + key)
    print("Verified", len(files), "files in the portable Rainmeter ZIP.")


def synthetic(root):
    # A 70-byte architecture marker has no executable code. Only the isolated
    # synthetic build calls this path. It never yields a user-facing archive.
    cli = root / "@Resources/Reader/AgentMeter-CLI"
    cli.mkdir()
    (cli / "licenses").mkdir()
    for item in ("licenses/LobeHub-icons.txt", "AgentMeterEngine.dll", "LICENSE", "NOTICE.txt"):
        (cli / item).write_bytes(b"synthetic")
    pe = b"MZ" + bytes(58) + struct.pack("<I", 64) + b"PE\x00\x00"
    binary = cli / "agentmeter.exe"
    binary.write_bytes(pe + b"\x4c\x01")
    try:
        payload(root)
    except ValueError as issue:
        require("x64" in str(issue), "Incorrect architecture diagnosis")
    else:
        raise ValueError("Accepted the wrong architecture")
    binary.write_bytes(pe + b"\x64\x86")
    package(root, root.parent / "synthetic-roundtrip.zip")
    (cli / "unexpected.dat").write_bytes(b"synthetic")
    try:
        payload(root)
    except ValueError as issue:
        require("CLI component" in str(issue), "Incorrect extra-file diagnosis")
    else:
        raise ValueError("Unexpected file was packaged")


if __name__ == "__main__":
    if sys.argv[2] == "--synthetic":
        synthetic(Path(sys.argv[1]))
    else:
        package(Path(sys.argv[1]), Path(sys.argv[2]))
