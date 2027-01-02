"""Offline Mac CI. Build the actual extension without installing or signing it."""

import argparse
import json
import os
from pathlib import Path
import platform
import plistlib
import shutil
import subprocess
import sys
import tempfile
from types import SimpleNamespace
from unittest.mock import patch

import stage


def invalid(call):
    try:
        call()
    except ValueError:
        return
    raise AssertionError("An invalid widget fixture was accepted.")


def validate_policy():
    team = "AB12CD34EF"
    group = [team + "." + stage.APP + ".widgets"]
    review = {"com.apple.application-identifier": team + "." + stage.APP,
              "com.apple.developer.team-identifier": team}
    for initial in ({}, review):
        host, widget = stage.claims(team, initial)
        assert host == {**initial, stage.GROUP_KEY: group}
        assert widget == {stage.GROUP_KEY: group, stage.SANDBOX: True}
    invalid(lambda: stage.claims("other", {}))
    invalid(lambda: stage.claims(team, {"com.apple.security.network.client": True}))
    invalid(lambda: stage.claims(team, {**review, "com.apple.developer.team-identifier": "ZZ99ZZ99ZZ"}))
    invalid(lambda: stage.versions({"CFBundleShortVersionString": "invalid", "CFBundleVersion": "5"}))


def staging(folder, info, product, controls, live):
    """Test the staging sequence with an in-memory signer and all subprocesses blocked."""
    team = "AB12CD34EF"
    for reviewed in (False, True):
        scratch = folder / ("review-enabled" if reviewed else "plain")
        app = scratch / "root/Applications/AgentMeter.app"
        contents = app / "Contents"
        helper = contents / "Helpers/agentmeter"
        plugin = contents / "PlugIns" / stage.APPEX
        profile = contents / "embedded.provisionprofile"
        for item in [helper, contents / "MacOS/AgentMeter", app / stage.SIGNATURE]:
            item.parent.mkdir(parents=True)
            item.write_bytes(b"fixture")
        (contents / "Info.plist").write_bytes(plistlib.dumps(info))
        env = {"AGENTMETER_APPLE_WIDGETS": "1", "APP_IDENTITY": "fictional",
               "INSTALLER_IDENTITY": "fictional", "NOTARY_PROFILE": "fictional"}
        original = {}
        if reviewed:
            env["AGENTMETER_REVIEW_PROFILE"] = "fixture"
            profile.write_bytes(b"private review fixture")
            original = {"com.apple.application-identifier": team + "." + stage.APP,
                        "com.apple.developer.team-identifier": team}
        (scratch / "expected").write_text("\n".join("./" + path for path in stage.files(app)))
        required = stage.claims(team, original)
        permissions = {app: original}
        order = []

        def record(*args):
            assert args[0] == "/usr/bin/codesign"
            item = Path(args[-1])
            assert item in (plugin, app)
            if "--sign" in args:
                order.append(item)
                data = Path(args[args.index("--entitlements") + 1]).read_bytes()
                permissions[item] = plistlib.loads(data)
                (item / stage.SIGNATURE).parent.mkdir(exist_ok=True)
                (item / stage.SIGNATURE).write_bytes(b"simulated")
            else:
                assert "--verify" in args

        review = SimpleNamespace(command=record, claims=lambda path: permissions.get(path, {}),
                                 signer=lambda *args: (team, b"fixture"))
        with patch.dict(os.environ, env, clear=True), patch.object(sys, "path", sys.path.copy()), \
                patch.dict(sys.modules, {"mac_review_profile": review}), \
                patch.object(stage, "compile_widget", return_value=(product, controls, live)), \
                patch.object(stage, "linked_live", return_value=live), \
                patch.object(subprocess, "run", side_effect=AssertionError("Unexpected external operation")):
            with patch.dict(os.environ, {"AGENTMETER_APPLE_WIDGETS": "0"}):
                invalid(lambda: stage.stage(scratch))
            permissions[helper] = {"unexpected": True}
            invalid(lambda: stage.stage(scratch))
            del permissions[helper]
            assert not order
            with patch("builtins.print"):
                stage.stage(scratch)
            assert order == [plugin, app] and (permissions[app], permissions[plugin]) == required
            assert helper.read_bytes() == b"fixture" and not review.claims(helper)
            assert not reviewed or profile.read_bytes() == b"private review fixture"
            assert bool(plistlib.loads((contents / "Info.plist").read_bytes()).get("NSSupportsLiveActivities")) == live
    print("PASS • simulated nested staging with and without private review, external processes blocked")


def installer(folder, env, info, extension):
    """Exercise both executable lists with real unsigned packages, never installing them."""
    release = stage.ROOT / "Packaging/release.sh"

    def rule(*args, data="", valid=True):
        outcome = subprocess.run(["/bin/bash", "-euc", 'source "$1"; shift; "$@"',
                                  "widget-test", release, *args], input=data,
                                 cwd=folder, env=env, timeout=30, text=True, capture_output=True)
        assert outcome.returncode == (0 if valid else 1), (args[0], outcome.stderr)

    for mode, flag, allowed in (("local", "0", True), ("local", "1", False),
                                ("--notarize", "0", True), ("--notarize", "1", True),
                                ("--notarize", "yes", False)):
        rule("agentmeter_widget_mode", mode, flag, valid=allowed)

    for flag in ("0", "1"):
        output = folder / ("package-" + flag)
        root = output / "root"
        contents = root / "Applications/AgentMeter.app/Contents"
        (contents / "MacOS").mkdir(parents=True)
        (contents / "Helpers").mkdir()
        (contents / "Info.plist").write_bytes(plistlib.dumps(info))
        (contents / "MacOS/AgentMeter").write_bytes(b"synthetic host")
        (contents / "Helpers/agentmeter").write_bytes(b"synthetic helper")
        if flag == "1":
            shutil.copytree(extension, contents / "PlugIns" / stage.APPEX)
        rule("agentmeter_install_modes", root, flag)

        def build(*args):
            return stage.tools(*args, env=env, cwd=output)

        build("/usr/bin/pkgbuild", "--analyze", "--root", "root", "components.plist")
        components = plistlib.loads((output / "components.plist").read_bytes())
        assert len(components) == 1 and components[0]["RootRelativeBundlePath"] == "Applications/AgentMeter.app"
        components[0]["BundleIsRelocatable"] = False
        (output / "components.plist").write_bytes(plistlib.dumps(components))
        build("/usr/bin/pkgbuild", "--root", "root", "--component-plist", "components.plist",
              "--install-location", "/", "--identifier", stage.APP, "--version", stage.versions(info)[0],
              "fixture.pkg")
        build("/usr/sbin/pkgutil", "--expand-full", "fixture.pkg", "unpacked")
        bom = build("/usr/bin/lsbom", "unpacked/Bom")
        rule("agentmeter_check_bom", flag, data=bom)
        rule("agentmeter_check_bom", "1" if flag == "0" else "0", data=bom, valid=False)
        programs = ["MacOS/AgentMeter", "Helpers/agentmeter"]
        if flag == "1":
            programs.append("PlugIns/" + stage.APPEX + "/" + stage.BINARY)
        for path in programs:
            prefix = "/Contents/" + path + "\t"
            broken = bom.replace(prefix + "100755", prefix + "100600")
            assert broken != bom
            rule("agentmeter_check_bom", flag, data=broken, valid=False)
        rule("agentmeter_check_bom", flag, data=bom + bom, valid=False)
        build("/usr/bin/diff", "-qr", "root/Applications/AgentMeter.app",
              "unpacked/Payload/Applications/AgentMeter.app")
    print("PASS • two unsigned installer fixtures, opt-in gate, nested payload, CLI and executable modes")


def run(folder, previews):
    validate_policy()
    env = stage.environment(folder)
    env["CLANG_MODULE_CACHE_PATH"] = str(folder / "module-cache")
    target = platform.machine() + "-apple-macosx14.0"
    entry = stage.HERE / "WidgetState.swift"
    bridge = stage.ROOT / "src/AppleWidgetBridge.swift"
    ui = [entry, stage.HERE / "Widgets.swift", stage.HERE / "WidgetOptions.swift", stage.HERE / "ReadingView.swift"]
    header = stage.ROOT / "SharedCore/include/QuotaMark.h"
    renderer = folder / "QuotaMark.o"
    executable = folder / "WidgetTests"
    common = ["/usr/bin/swiftc", "-target", target, "-swift-version", "5", "-strict-concurrency=complete",
              "-warnings-as-errors", "-import-objc-header", header]

    def fixture(*cmd):
        subprocess.run(cmd, check=True, env=env, cwd=folder, timeout=180)

    fixture("/usr/bin/clang", "-target", target, "-O2", "-c", stage.ROOT / "SharedCore/QuotaMark.c",
            "-o", renderer)
    # Also exercise the deployment-only fallback with both newer APIs absent.
    fixture(*common, "-application-extension", "-parse-as-library", "-typecheck",
            "-D", "AM_WIDGET_NO_ACTIVITY", "-D", "AM_WIDGET_NO_CONTROLS", *ui)
    fixture(*common, "-typecheck", "-D", "AM_WIDGET_NO_ACTIVITY", bridge, entry)
    fixture(*common, "-D", "AM_WIDGET_TESTS", *ui, bridge, stage.HERE / "Tests.swift",
            renderer, "-o", executable)
    if previews:
        previews.mkdir(parents=True, exist_ok=True)
        fixture(executable, previews)
    else:
        fixture(executable)

    # Match the containing app's current version instead of hard-coding one.
    info = plistlib.loads((stage.ROOT / "Info.plist").read_bytes())
    bundle, controls, live = stage.compile_widget(folder, info)
    assert stage.linked_live(executable, env) == live
    assert not (bundle / stage.SIGNATURE).exists()
    previous = os.umask(0o077)
    try:
        staging(folder, info, bundle, controls, live)
        installer(folder, env, info, bundle)
    finally:
        os.umask(previous)
    extra = bundle / "Contents/Resources/Unexpected"
    extra.parent.mkdir(parents=True, exist_ok=True)
    extra.write_bytes(b"synthetic")
    invalid(lambda: stage.validate_bundle(bundle, info, signed=False, controls=controls))
    extra.unlink()
    invalid(lambda: stage.validate_bundle(bundle, {**info, "CFBundleVersion": "987654321"},
                                           signed=False, controls=controls))
    path = bundle / stage.INTENTS / "extract.actionsdata"
    metadata = json.loads(path.read_bytes())
    metadata["actions"].pop("PauseMeterReading", None)
    path.write_text(json.dumps(metadata))
    stage.validate_bundle(bundle, info, signed=False, controls=False)
    metadata["actions"]["MeterWidgetOptions"]["parameters"].append({"name": "machine"})
    path.write_text(json.dumps(metadata))
    invalid(lambda: stage.validate_bundle(bundle, info, signed=False, controls=False))
    print(f"PASS • unsigned WidgetKit product, deployment 14.0, controls {controls}, Live Activity {live}")
    print("PASS • opt-in distribution policy and entitlement templates. Signing and installation were not exercised.")


if __name__ == "__main__":
    parser = argparse.ArgumentParser(description=__doc__)
    parser.add_argument("--previews", help="Write synthetic SwiftUI PNGs to this new folder under work/.")
    options = parser.parse_args()
    work = stage.ROOT / "work"
    work.mkdir(exist_ok=True)
    output = Path(options.previews).resolve() if options.previews else None
    if output and (work.resolve() not in output.parents or output.exists()):
        parser.error("Choose a new preview directory inside work/.")
    with tempfile.TemporaryDirectory(prefix="apple-widgets-check.", dir=work) as root:
        run(Path(root), output)
