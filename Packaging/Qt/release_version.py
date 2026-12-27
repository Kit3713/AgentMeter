"""Select a release label without using a prerelease suffix in Apple's numeric fields."""
from pathlib import Path
import plistlib
import re


def release_version(info):
    number = r"(?:0|[1-9][0-9]*)"
    numeric = rf"{number}\.{number}\.{number}"
    # Dotted prerelease identifiers must be nonempty and safe for a file
    # name, installer argument and the URL used by remote setup.
    identifier = rf"(?:{number}|[0-9A-Za-z-]*[A-Za-z-][0-9A-Za-z-]*)"
    pattern = rf"{numeric}(?:-{identifier}(?:\.{identifier})*)?"
    short = info.get("CFBundleShortVersionString")
    if not isinstance(short, str) or not re.fullmatch(numeric, short):
        raise ValueError("Expected a numeric CFBundleShortVersionString")
    value = info.get("AgentMeterReleaseVersion", short)
    if not isinstance(value, str) or len(value) > 64 or not re.fullmatch(pattern, value):
        raise ValueError("Expected a release label such as 0.7.0-alpha.1")
    return value


def project_version():
    info = Path(__file__).resolve().parents[2] / "Info.plist"
    return release_version(plistlib.loads(info.read_bytes()))


if __name__ == "__main__":
    print(project_version())
