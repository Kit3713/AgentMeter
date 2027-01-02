"""Offline inspection of the provider definition, picker art and optional unpacked MSIX."""
from pathlib import Path
import re
import struct
import sys
from xml.etree import ElementTree as ET


SOURCE = Path(__file__).resolve().parents[1]
F = "{http://schemas.microsoft.com/appx/manifest/foundation/windows10}"
COM = "{http://schemas.microsoft.com/appx/manifest/com/windows10}"
APP = "{http://schemas.microsoft.com/appx/manifest/uap/windows10/3}"


def require(value, what):
    if not value:
        raise ValueError("Widget packaging check failed for " + what)


def inspect(base, staged=False):
    manifest = ET.parse(base / "AppxManifest.xml").getroot()
    code = (SOURCE / "Program.cs").read_text(encoding="utf-8")
    settings = (SOURCE / "Core/Settings.cs").read_text(encoding="utf-8")
    identity = manifest.find(F + "Identity")
    require(identity.get("ProcessorArchitecture") == "x64" and
            f'Identity = "{identity.get("Name")}"' in code, "package identity")
    app = manifest.find(F + "Applications/" + F + "Application")
    exe = manifest.find(".//" + COM + "ExeServer")
    extension = manifest.find(".//" + APP + "AppExtension")
    provider = extension.find(APP + "Properties/" + F + "WidgetProvider")
    clsid = exe.find(COM + "Class").get("Id")
    require(exe.get("Executable") == app.get("Executable") == "AgentMeter.Widgets.exe", "executable")
    require(exe.get("Arguments") == "-RegisterProcessAsComServer", "arguments")
    require(app.get("EntryPoint") == "Windows.FullTrustApplication", "desktop entry point")
    require(extension.get("Name") == "com.microsoft.windows.widgets" and
            extension.get("PublicFolder") == "Public", "Widgets Board extension")
    require(provider.find(F + "Activation/" + F + "CreateInstance").get("ClassId") == clsid and
            f'ClassId = new("{clsid}")' in code, "COM class binding")
    definitions = provider.findall(F + "Definitions/" + F + "Definition")
    require(len(definitions) == 2 and {d.get("Id") for d in definitions} ==
            {"AgentMeterOverview", "AgentMeterPlans"}, "two widget definitions")
    for d in definitions:
        require(f'= "{d.get("Id")}"' in settings and d.get("IsCustomizable") == "true" and
                d.get("AllowMultiple") == "true", "independent customization")
        require({s.get("Name") for s in d.findall(".//" + F + "Size")} == {"medium", "large"}, "supported sizes")
        preview = d.find(".//" + F + "Screenshot")
        require(preview.get("DisplayAltText") and preview.get("Path") ==
                "Assets\\" + d.get("Id").removeprefix("AgentMeter") + ".png", "picker description")
    for name, size in {"Overview": (300, 304), "Plans": (300, 304), "Square44x44Logo": (44, 44),
                       "Square150x150Logo": (150, 150), "StoreLogo": (50, 50)}.items():
        art = (base / "Assets" / (name + ".png")).read_bytes()
        require(art.startswith(b"\x89PNG\r\n\x1a\n") and struct.unpack_from(">II", art, 16) == size and
                art[25] == 6, "RGBA picker or package asset " + name)
    if staged:
        require((base / "Public/LICENSE").is_file(), "public folder")
        for filename in ("AgentMeter.Widgets.exe", "AgentMeter.Widgets.dll", "AgentMeterQuotaMark.dll",
                         "Microsoft.Windows.Widgets.dll", "Microsoft.Windows.Widgets.Projection.dll",
                         "WinRT.Runtime.dll", "AgentMeter-CLI/agentmeter.exe", "AgentMeter-CLI/AgentMeterEngine.dll",
                         "AgentMeter-CLI/Qt6Core.dll", "AgentMeter-CLI/licenses/LobeHub-icons.txt"):
            file = base / filename
            require(file.is_file() and file.stat().st_size > 0 and not file.is_symlink(), filename)
        for filename in ("AgentMeter.Widgets.exe", "AgentMeterQuotaMark.dll", "Microsoft.Windows.Widgets.dll",
                         "AgentMeter-CLI/agentmeter.exe"):
            with (base / filename).open("rb") as file:
                header = file.read(4096)
            offset = int.from_bytes(header[60:64], "little")
            require(header.startswith(b"MZ") and header[offset:offset+6] == b"PE\0\0\x64\x86", "x64 " + filename)
        require(not any(base.glob("*Activation*")) and not any(base.glob("*Tests*")), "no test executables")
        require(re.fullmatch(r"\d+\.\d+\.\d+\.0", identity.get("Version")), "package version")
    print("PASS Windows widget package identity, activation, definitions and picker assets" +
          (" with x64 payload" if staged else ""))


if __name__ == "__main__":
    inspect(Path(sys.argv[1]) if len(sys.argv) == 2 else SOURCE, len(sys.argv) == 2)
