#!/usr/bin/env bash
set -euo pipefail
version=$(python3 -c "import plistlib;print(plistlib.load(open('Info.plist','rb'))['CFBundleShortVersionString'])")
qt=$(qtpaths6 --query QT_INSTALL_PREFIX || qtpaths --query QT_INSTALL_PREFIX)
root="$PWD/AgentMeter.AppDir"
mkdir -p "$root/usr/"{bin,lib,plugins/{platforms,sqldrivers}} dist
cp build-desktop/AgentMeterDesktop "$root/usr/bin/"
cp "$qt/plugins/platforms/"{libqxcb,libqoffscreen}.so "$root/usr/plugins/platforms/"
cp "$qt/plugins/sqldrivers/libqsqlite.so" "$root/usr/plugins/sqldrivers/"
# Copy the exact linked Qt and ICU libraries. Use the host's graphics drivers and glibc.
for file in "$root"/usr/bin/* "$root"/usr/plugins/*/*.so; do
    deps=$(LD_LIBRARY_PATH="$qt/lib" ldd "$file")
    if grep -F 'not found' <<<"$deps"; then exit 1; fi
    awk '/libQt6|libicu/ && $2 == "=>" {print $1, $3}' <<<"$deps" |
      while read -r soname library; do cp -L "$library" "$root/usr/lib/$soname"; done
done
cat > "$root/usr/bin/qt.conf" <<'CONF'
[Paths]
Prefix=..
Plugins=plugins
Libraries=lib
CONF
cat > "$root/AppRun" <<'RUN'
#!/bin/sh
set -eu
base=$(CDPATH='' cd -- "$(dirname -- "$0")" && pwd)
export LD_LIBRARY_PATH="$base/usr/lib${LD_LIBRARY_PATH:+:$LD_LIBRARY_PATH}"
export QT_PLUGIN_PATH="$base/usr/plugins"
export QT_QPA_PLATFORM="${QT_QPA_PLATFORM:-xcb}"
exec "$base/usr/bin/AgentMeterDesktop" "$@"
RUN
chmod +x "$root/AppRun"
cp Packaging/AgentMeter.png "$root/agentmeter.png"
cat > "$root/agentmeter.desktop" <<'DESKTOP'
[Desktop Entry]
Type=Application
Name=AgentMeter
Comment=Task Manager for AI
Exec=AgentMeterDesktop
Icon=agentmeter
Categories=Utility;Monitor;
Terminal=false
DESKTOP
python3 Packaging/Qt/notices.py "$root"
curl -fsSL --retry 3 https://github.com/AppImage/appimagetool/releases/download/continuous/appimagetool-x86_64.AppImage -o appimagetool
curl -fsSL --retry 3 https://github.com/AppImage/type2-runtime/releases/download/continuous/runtime-x86_64 -o runtime
sha256sum -c <<'SUMS'
e8c1169c4af66c3184d7ee110713d4be04befe671fa358e2c1591ee840553b03  appimagetool
617aa77314d57c8b8e4fae9c3f0b35af7b30d5529cb69e98f64f92510ed98a46  runtime
SUMS
chmod +x appimagetool
image="$PWD/dist/AgentMeter-$version-Linux-x86_64.AppImage"
ARCH=x86_64 ./appimagetool --appimage-extract-and-run --runtime-file "$PWD/runtime" "$root" "$image"
chmod +x "$image"
unset LD_LIBRARY_PATH QT_PLUGIN_PATH QT_QPA_PLATFORM_PLUGIN_PATH
export PATH=/usr/bin:/bin
export APPIMAGE_EXTRACT_AND_RUN=1
xvfb-run -a "$image" --self-test
"$image" --ipc-test
python3 Desktop/check.py "$image"
mv qtbase-6.8.3.tar.gz dist/

# A separate headless distribution. No Qt GUI, Widgets, window plugins or FUSE.
server="$PWD/AgentMeter-CLI"
mkdir -p "$server"/{lib,sqldrivers}
cp build-desktop/agentmeter "$server/lib/agentmeter"
cp "$root/usr/plugins/sqldrivers/libqsqlite.so" "$server/sqldrivers/"
for file in "$server/lib/agentmeter" "$server/sqldrivers/libqsqlite.so"; do
    deps=$(LD_LIBRARY_PATH="$qt/lib" ldd "$file")
    if grep -E 'not found|libQt6(Gui|Widgets)' <<<"$deps"; then exit 1; fi
    awk '/libQt6|libicu/ && $2 == "=>" {print $1, $3}' <<<"$deps" |
      while read -r soname library; do cp -L "$library" "$server/lib/$soname"; done
done
cp -R "$root"/{LICENSE,NOTICE.txt,licenses} "$server/"
cat > "$server/agentmeter" <<'SH'
#!/bin/sh
set -eu
base=$(dirname "$(readlink -f "$0")")
export LD_LIBRARY_PATH="$base/lib"
export QT_PLUGIN_PATH="$base"
exec "$base/lib/agentmeter" "$@"
SH
chmod +x "$server/agentmeter"
unset DISPLAY WAYLAND_DISPLAY
"$server/agentmeter" report --name lab --details | python3 -c 'import json,sys; d=json.load(sys.stdin); assert d["platform"]=="Linux" and d["id"]=="lab" and "models" not in d'
python3 Desktop/check.py "$server/agentmeter"
tar -czf "dist/AgentMeter-$version-Linux-x86_64-CLI.tar.gz" AgentMeter-CLI
