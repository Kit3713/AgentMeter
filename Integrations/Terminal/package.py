"""Create the offline source kit from an explicit allowlist."""
import argparse
import hashlib
from pathlib import Path
import zipfile

SRC = Path(__file__).resolve().parent
ROOT = SRC.parents[1]


def build(dest):
    files = {
        "README.md": ROOT / "docs/terminal-widgets.md",
        "LICENSE": ROOT / "LICENSE"
    }
    for file in ["main.go", "relay.go", "go.mod", "main_test.go", "install.sh",
                 "config/tmux.conf", "config/AgentMeter.py", "config/wezterm.lua",
                 "config/starship.toml", "config/sketchybar-item.sh", "config/sketchybar-refresh.sh"]:
        files[file] = SRC / file
    dest.mkdir(parents=True)
    path = dest / "agentmeter-terminal.zip"
    with zipfile.ZipFile(path, "x") as package:
        for name, file in sorted(files.items()):
            entry = zipfile.ZipInfo("agentmeter-terminal/" + name)
            entry.create_system = 3
            entry.external_attr = (0o100755 if name.endswith(".sh") else 0o100644) << 16
            package.writestr(entry, file.read_bytes(), compress_type=zipfile.ZIP_DEFLATED, compresslevel=9)
    digest = hashlib.sha256(path.read_bytes()).hexdigest()
    (dest / "SHA256SUMS").write_text(digest + "  " + path.name + "\n", encoding="ascii")


if __name__ == "__main__":
    parser = argparse.ArgumentParser(description=__doc__)
    parser.add_argument("--output", type=Path, required=True, help="New output directory")
    build(parser.parse_args().output)
