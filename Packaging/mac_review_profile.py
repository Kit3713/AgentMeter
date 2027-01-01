"""Opt-in identity for private review in a staged Developer ID app only.

The plist is a consistency check, not a trust decision. Apple's code signing,
provisioning, notarization and launch checks remain authoritative. Never take
an entitlement list from the profile or provision the command-line helper.
"""
import datetime
import os
from pathlib import Path
import plistlib
import re
import subprocess
import sys
import tempfile


BUNDLE = "io.github.kit3713.AgentMeter"
APP = "com.apple.application-identifier"
TEAM = "com.apple.developer.team-identifier"
LIMIT = 2 * 1024 * 1024


def require(condition, reason):
    if not condition:
        raise ValueError(reason)


def entitlements(profile, team, leaf, now):
    """Accept only an explicit Mac distribution profile for this signer."""
    require(re.fullmatch("[A-Z0-9]{10}", team), "Invalid Developer ID team.")
    expected = {APP: team + "." + BUNDLE, TEAM: team}
    require(isinstance(profile, dict) and profile.get("ProvisionsAllDevices") is True
            and "ProvisionedDevices" not in profile, "Use a Developer ID distribution profile.")
    require(profile.get("TeamIdentifier") == [team] and profile.get("ApplicationIdentifierPrefix") == [team],
            "The profile must match the signing team and app ID prefix.")
    require(set(profile.get("Platform", [])) & {"OSX", "macOS"}, "Expected a Mac profile.")
    issued, ends = profile.get("CreationDate"), profile.get("ExpirationDate")
    require(isinstance(issued, datetime.datetime) and isinstance(ends, datetime.datetime)
            and issued <= now < ends, "The profile is not currently valid.")
    allowed = profile.get("Entitlements")
    require(isinstance(allowed, dict) and all(allowed.get(k) == v for k, v in expected.items()),
            "The profile must authorize the exact AgentMeter app ID and team.")
    require(not allowed.get("com.apple.security.get-task-allow") and not allowed.get("get-task-allow"),
            "Do not use a development profile.")
    certs = profile.get("DeveloperCertificates")
    require(isinstance(certs, list) and leaf and leaf in certs, "The profile must authorize the signing certificate.")
    # The app ID is its private Data Protection Keychain group. Do not
    # request a shared group or copy unrelated capabilities into the app.
    return expected


def command(*args, payload=b""):
    return subprocess.run(args, input=payload, capture_output=True, check=True, timeout=60)


def signer(item, prefix):
    metadata = command("/usr/bin/codesign", "--display", "--verbose=4",
                       "--extract-certificates=" + str(prefix), str(item)).stderr
    match = re.search(rb"^TeamIdentifier=([A-Z0-9]{10})$", metadata, re.M)
    require(match and b"\nAuthority=Developer ID Application:" in metadata,
            "A Developer ID Application signature is required.")
    return match[1].decode("ascii"), Path(str(prefix)+"0").read_bytes()


def claims(item):
    data = command("/usr/bin/codesign", "--display", "--entitlements", "-", "--xml", str(item)).stdout
    return plistlib.loads(data) if data else {}


def stage(scratch, source):
    require(sys.platform == "darwin" and os.getenv("APP_IDENTITY"), "Requires the Mac Developer ID release flow.")
    app = scratch / "root/Applications/AgentMeter.app"
    helper = app / "Contents/Helpers/agentmeter"
    embedded = app / "Contents/embedded.provisionprofile"
    require(scratch.is_absolute() and app.is_dir() and not app.is_symlink()
            and not embedded.exists() and not embedded.is_symlink(), "Expected a clean staging tree.")
    require(source.is_absolute() and source.is_file() and not source.is_symlink()
            and 0 < source.stat().st_size <= LIMIT, "Use an absolute path to a regular provisioning profile.")
    require(plistlib.loads((app / "Contents/Info.plist").read_bytes()).get("CFBundleIdentifier") == BUNDLE,
            "Unexpected application bundle.")
    blob = source.read_bytes()
    require(0 < len(blob) <= LIMIT, "Invalid profile size.")
    profile = plistlib.loads(command("/usr/bin/security", "cms", "-D", payload=blob).stdout)
    command("/usr/bin/codesign", "--verify", "--deep", "--strict", str(app))
    with tempfile.TemporaryDirectory(dir=scratch) as path:
        folder = Path(path)
        identity = signer(helper, folder / "helper")
        require(not claims(helper) and identity == signer(app, folder / "application")
                and not claims(app), "Expected matching, unprovisioned application and helper signatures.")
        team, leaf = identity
        now = datetime.datetime.now(datetime.timezone.utc).replace(tzinfo=None)
        expected = entitlements(profile, team, leaf, now)
        entitlement_file = folder / "review.plist"
        entitlement_file.write_bytes(plistlib.dumps(expected))
        with embedded.open("xb") as output:
            output.write(blob)
        command("/usr/bin/codesign", "--force", "--options", "runtime", "--timestamp",
                "--entitlements", str(entitlement_file), "--sign", os.environ["APP_IDENTITY"], str(app))
        command("/usr/bin/codesign", "--verify", "--deep", "--strict", str(app))
        require(signer(app, folder / "staged") == identity and claims(app) == expected
                and not claims(helper) and embedded.read_bytes() == blob,
                "Private review identity or CLI isolation did not verify.")


if __name__ == "__main__":
    try:
        require(len(sys.argv) == 2 and os.getenv("AGENTMETER_REVIEW_PROFILE"),
                "Use the opted-in Developer ID packaging flow.")
        stage(Path(sys.argv[1]), Path(os.environ["AGENTMETER_REVIEW_PROFILE"]))
    except Exception:
        # No certificate, identity, build path or embedded profile in logs.
        sys.exit("Private review configuration failed. Check the Developer ID profile, team, app ID, expiration and signature. Nothing was submitted.")
    print("Verified the staged desktop review identity and the separate unprovisioned CLI.")
