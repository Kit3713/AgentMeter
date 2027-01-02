"""Compile an unsigned widget target, then optionally provision a release staging tree.

Only the explicit Developer ID packaging hook calls stage(). The ordinary
build, extension build and test path never invoke identity or signing tools.
"""

import json
import os
from pathlib import Path
import platform
import plistlib
import re
import shutil
import subprocess
import sys
import tempfile

HERE = Path(__file__).resolve().parent
ROOT = HERE.parents[1]
APP = "io.github.kit3713.AgentMeter"
EXTENSION = APP + ".Widgets"
NAME = "AgentMeterWidgets"
GROUP_KEY = "com.apple.security.application-groups"
SANDBOX = "com.apple.security.app-sandbox"
PREFIX = "$(TeamIdentifierPrefix)"
APPEX = NAME + ".appex"
INTENTS = "Contents/Resources/Metadata.appintents/"
BINARY = "Contents/MacOS/" + NAME
SIGNATURE = "Contents/_CodeSignature/CodeResources"
BASE_FILES = {"Contents/Info.plist", BINARY}
INTENT_FILES = {INTENTS + "extract.actionsdata", INTENTS + "version.json"}


def require(test, message):
    if not test:
        raise ValueError(message)


def claims(team, reviewed):
    """Add the shared group without copying any other profile permissions."""
    require(re.fullmatch("[A-Z0-9]{10}", team), "Invalid team.")
    group = team + "." + APP + ".widgets"
    template = {GROUP_KEY: [PREFIX + APP + ".widgets"]}
    for name, expected in (("Host", template), ("Widget", {**template, SANDBOX: True})):
        require(plistlib.loads((HERE / (name + ".entitlements")).read_bytes()) == expected,
                "Unexpected entitlement in widget templates.")
    private_review = {"com.apple.application-identifier": team + "." + APP,
                      "com.apple.developer.team-identifier": team}
    require(reviewed in ({}, private_review), "Unexpected host entitlements.")
    return {**reviewed, GROUP_KEY: [group]}, {GROUP_KEY: [group], SANDBOX: True}


def files(bundle):
    require(bundle.is_dir() and not bundle.is_symlink(), "Expected a regular app bundle.")
    result = set()
    for entry in bundle.rglob("*"):
        require(not entry.is_symlink() and (entry.is_dir() or entry.is_file()), "Unexpected bundle entry.")
        if entry.is_file():
            result.add(entry.relative_to(bundle).as_posix())
    return result


def versions(info):
    version, build = info.get("CFBundleShortVersionString"), info.get("CFBundleVersion")
    require(isinstance(version, str) and re.fullmatch(r"[0-9]+\.[0-9]+\.[0-9]+", version)
            and isinstance(build, str) and re.fullmatch("[0-9]+", build), "Invalid host versions.")
    return version, build


def tools(*command, env=None, cwd=None, timeout=120):
    run = subprocess.run(command, env=env, cwd=cwd, stdin=subprocess.DEVNULL,
                         stdout=subprocess.PIPE, stderr=subprocess.STDOUT, timeout=timeout)
    if run.returncode:
        # The public CI path needs compiler diagnostics. Never echo signing
        # identities, profiles or release tool arguments.
        if command[0] == "/usr/bin/xcodebuild":
            for line in run.stdout.decode(errors="replace").splitlines():
                if "error: " in line:
                    print(line[:500], file=sys.stderr)
        raise ValueError("Build or bundle verification failed.")
    return run.stdout.decode(errors="replace")


def environment(folder):
    home, temp = folder / "home", folder / "tmp"
    home.mkdir(exist_ok=True)
    temp.mkdir(exist_ok=True)
    env = {"HOME": str(home), "CFFIXED_USER_HOME": str(home), "TMPDIR": str(temp) + "/",
           "LANG": "en_US.UTF-8", "PATH": "/usr/bin:/bin:/usr/sbin:/sbin"}
    if os.environ.get("DEVELOPER_DIR"):
        env["DEVELOPER_DIR"] = os.environ["DEVELOPER_DIR"]
    return env


def linked_live(program, env):
    load = tools("/usr/bin/otool", "-l", str(program), env=env)
    activity = [part for part in load.split("Load command ") if "/ActivityKit.framework/" in part]
    require(all("LC_LOAD_WEAK_DYLIB" in part for part in activity), "ActivityKit must be weak linked.")
    return bool(activity)


def validate_bundle(bundle, info, *, signed, controls):
    expected = BASE_FILES | INTENT_FILES | ({SIGNATURE} if signed else set())
    require(files(bundle) == expected, "Unexpected widget product contents.")
    meta = plistlib.loads((bundle / "Contents/Info.plist").read_bytes())
    require(meta.get("CFBundleIdentifier") == EXTENSION and meta.get("CFBundleExecutable") == NAME
            and meta.get("CFBundlePackageType") == "XPC!" and versions(meta) == versions(info)
            and meta.get("LSMinimumSystemVersion") == "14.0"
            and meta.get("NSExtension") == {"NSExtensionPointIdentifier": "com.apple.widgetkit-extension"},
            "Wrong extension identity, versions or platform.")
    metadata = json.loads((bundle / INTENTS / "extract.actionsdata").read_bytes())
    actions = metadata.get("actions", {})
    config = actions.get("MeterWidgetOptions", {})
    require(set(actions) == ({"MeterWidgetOptions", "PauseMeterReading"} if controls else {"MeterWidgetOptions"})
            and config.get("openAppWhenRun") is not True and config.get("isDiscoverable") is not True
            and [param.get("name") for param in config.get("parameters", [])] == ["percentages", "ink", "surface"],
            "Widget configuration metadata is missing or unexpected.")
    if controls:
        action = actions["PauseMeterReading"]
        require(action.get("openAppWhenRun") is False and action.get("isAuthPolExplicit") is True
                and "com.apple.link.systemProtocol.SetValue" in action.get("systemProtocols", []),
                "Control Center intent metadata is missing or incomplete.")
    return expected


def compile_widget(folder, info):
    """Use a clean, private project copy and SDK-generated App Intents metadata."""
    require(sys.platform == "darwin", "The native extension requires macOS and Xcode.")
    marketing, build = versions(info)
    arch = platform.machine()
    require(arch in ("arm64", "x86_64"), "Unsupported Mac architecture.")
    env = environment(folder)
    project = folder / "source/Integrations/Apple"
    project.mkdir(parents=True)
    for path in ("WidgetInfo.plist", "Widget.entitlements", "WidgetState.swift", "Widgets.swift", "WidgetOptions.swift",
                 "ReadingView.swift", NAME + ".xcodeproj/project.pbxproj"):
        dest = project / path
        dest.parent.mkdir(exist_ok=True)
        shutil.copyfile(HERE / path, dest)
    core = folder / "source/SharedCore"
    (core / "include").mkdir(parents=True)
    for path in ("QuotaMark.c", "QuotaLogoData.inc", "include/QuotaMark.h"):
        shutil.copyfile(ROOT / "SharedCore" / path, core / path)
    product = folder / "product"
    tools("/usr/bin/xcodebuild", "-project", str(project / (NAME + ".xcodeproj")),
          "-scheme", NAME, "-derivedDataPath", str(folder / "derived"),
          "-destination", "generic/platform=macOS", "-configuration", "Release", "-sdk", "macosx",
          "-disableAutomaticPackageResolution", "-skipPackageUpdates", "-jobs", "2", "ARCHS=" + arch,
          "ONLY_ACTIVE_ARCH=YES", "CONFIGURATION_BUILD_DIR=" + str(product),
          "CODE_SIGNING_ALLOWED=NO", "CODE_SIGNING_REQUIRED=NO",
          "MARKETING_VERSION=" + marketing, "CURRENT_PROJECT_VERSION=" + build,
          "build", env=env, cwd=project, timeout=300)
    bundle = product / APPEX
    program = bundle / BINARY
    target = tools("/usr/bin/xcrun", "vtool", "-show-build", str(program), env=env)
    require(re.search(r"\bminos\s+14\.0\b", target), "Extension deployment target must remain 14.0.")
    sdk = re.search(r"\bsdk\s+(\d+)\.(\d+)", target)
    require(sdk, "Unknown Mac SDK.")
    level = tuple(map(int, sdk.groups()))
    controls = level >= (26, 0)
    live = linked_live(program, env)
    require(live == (level >= (27, 3)), "ActivityKit build settings do not match this SDK.")
    validate_bundle(bundle, info, signed=False, controls=controls)
    return bundle, controls, live


def stage(scratch):
    require(os.getenv("AGENTMETER_APPLE_WIDGETS") == "1" and os.getenv("APP_IDENTITY")
            and os.getenv("INSTALLER_IDENTITY") and os.getenv("NOTARY_PROFILE"),
            "Requires the opted-in Developer ID release flow.")
    require(scratch.is_absolute() and scratch.is_dir() and not scratch.is_symlink(),
            "Use an isolated release staging folder.")
    sys.path.insert(0, str(ROOT / "Packaging"))
    import mac_review_profile as review

    app = scratch / "root/Applications/AgentMeter.app"
    contents = app / "Contents"
    helper = contents / "Helpers/agentmeter"
    host = contents / "MacOS/AgentMeter"
    profile = contents / "embedded.provisionprofile"
    info_file = contents / "Info.plist"
    baseline = files(app)
    expected = {p.removeprefix("./") for p in (scratch / "expected").read_text().splitlines()}
    require(baseline == expected and not (contents / "PlugIns").exists(), "Unexpected staging contents.")
    info = plistlib.loads(info_file.read_bytes())
    require(info.get("CFBundleIdentifier") == APP and info.get("LSMinimumSystemVersion") == "14.0",
            "Expected the AgentMeter Mac application.")
    review.command("/usr/bin/codesign", "--verify", "--deep", "--strict", str(app))
    with tempfile.TemporaryDirectory(dir=scratch) as temp:
        work = Path(temp)
        identity = review.signer(app, work / "host")
        original = review.claims(app)
        require(identity == review.signer(helper, work / "helper") and not review.claims(helper),
                "The app and CLI must have matching Developer ID signatures and an isolated CLI.")
        require(profile.is_file() == bool(original) == bool(os.getenv("AGENTMETER_REVIEW_PROFILE")),
                "Unexpected review provisioning.")
        old_profile = profile.read_bytes() if original else None
        app_claims, extension_claims = claims(identity[0], original)
        product, controls, live = compile_widget(work, info)
        require(live == linked_live(host, environment(work)), "App and extension capabilities differ.")
        if live:
            info["NSSupportsLiveActivities"] = True
            info_file.write_bytes(plistlib.dumps(info, sort_keys=False))
        extension = contents / "PlugIns" / APPEX
        shutil.copytree(product, extension)
        for item, permissions in ((extension, extension_claims), (app, app_claims)):
            entitlement_file = work / (item.name + ".plist")
            entitlement_file.write_bytes(plistlib.dumps(permissions))
            review.command("/usr/bin/codesign", "--force", "--options", "runtime", "--timestamp",
                           "--entitlements", str(entitlement_file), "--sign", os.environ["APP_IDENTITY"], str(item))
            review.command("/usr/bin/codesign", "--verify", "--deep", "--strict", str(item))
            require(review.signer(item, work / ("signed-" + item.name)) == identity
                    and review.claims(item) == permissions, "Widget signing identity or permission mismatch.")
        entries = validate_bundle(extension, info, signed=True, controls=controls)
        added = {f"Contents/PlugIns/{APPEX}/{name}" for name in entries}
        require(files(app) == baseline | added and not review.claims(helper)
                and review.signer(helper, work / "checked-helper") == identity
                and (not original or profile.read_bytes() == old_profile),
                "Staging changed the CLI, review profile or expected bundle files.")
    print("Verified the staged AgentMeter widget extension and matching App Group.")


if __name__ == "__main__":
    try:
        require(len(sys.argv) == 2, "Expected a release staging directory.")
        stage(Path(sys.argv[1]))
    except Exception:
        sys.exit("Widget staging failed. Check the Developer ID, signing team, extension metadata and release settings.")
