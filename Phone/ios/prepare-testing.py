#!/usr/bin/env python3
"""Generate an independent Xcode project without changing the original team or uploading anything."""
from pathlib import Path
import argparse
import re
import shutil
import subprocess
import tempfile

src = Path(__file__).resolve().parent
parser = argparse.ArgumentParser(description=__doc__)
parser.add_argument("--team", required=True)
parser.add_argument("--bundle", required=True)
parser.add_argument("--build", type=int, required=True)
args = parser.parse_args()
if not re.fullmatch(r"[A-Z0-9]{10}", args.team):
    parser.error("Provide a 10-character development team ID")
if not re.fullmatch(r"[a-zA-Z][a-zA-Z0-9-]*(\.[a-zA-Z][a-zA-Z0-9-]*){2,}", args.bundle):
    parser.error("Provide a unique reverse-DNS bundle identifier")
if args.build < 1:
    parser.error("Use a positive build number")
xcodegen = shutil.which("xcodegen")
if not xcodegen:
    parser.error("Install XcodeGen or add its bin directory to PATH")
out = src.parent / "build"
out.mkdir(exist_ok=True)
root = Path(tempfile.mkdtemp(prefix="testing-", dir=out))
ios = root / "ios"
ios.mkdir()
for folder in ["App","Widget","Shared","Tests"]:
    shutil.copytree(src / folder, ios / folder)
shutil.copy2(src.parent / "sample.json",root / "sample.json")
spec = (src / "project.yml").read_text()
for setting, value in [("DEVELOPMENT_TEAM", args.team),("CURRENT_PROJECT_VERSION",str(args.build))]:
    spec, count = re.subn(r"(?m)^    " + setting + r": .+$", f'    {setting}: "{value}"', spec)
    if count != 1:
        raise SystemExit(f"Unexpected Xcode project setting {setting}")
spec = spec.replace("biz.collver.aipocket",args.bundle).replace("bundleIdPrefix: biz.collver","bundleIdPrefix: "+args.bundle.rsplit(".",1)[0])
spec = spec.replace("CFBundleDisplayName: AI Monitor", "CFBundleDisplayName: AgentMeter")
if spec.count(args.bundle+".shared") != 2 or args.bundle+".widget" not in spec:
    raise SystemExit("Check the app and widget group identifiers before proceeding")
(ios/"project.yml").write_text(spec)
store = ios / "Shared/Store.swift"
store.write_text(store.read_text().replace("biz.collver.aipocket",args.bundle))
subprocess.run([xcodegen,"generate","-q"], cwd=ios, check=True)
print(ios / "AIPocket.xcodeproj")
