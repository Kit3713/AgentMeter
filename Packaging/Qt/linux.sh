#!/usr/bin/env bash
set -euo pipefail
version=$(python3 Packaging/Qt/release_version.py)
qt=$(qtpaths6 --query QT_INSTALL_PREFIX || qtpaths --query QT_INSTALL_PREFIX)
engine="$(swift build --scratch-path build-desktop/swift -c release --show-bin-path)/libAgentMeterEngine.so"
runtime=$(swiftc -print-target-info | python3 -c 'import json,sys; print(":".join(json.load(sys.stdin)["paths"]["runtimeLibraryPaths"]))')
test -s "$engine"
test -n "$runtime"

# Resolve dependencies before removing build-host RPATHs from our own ELF
# files. Keep Qt and Swift runtime libraries byte-identical to the SDKs.
stage_libraries() {
    local target=$1 program=$2 deps file soname library
    shift 2
    cp "$engine" "$target/"
    for file in "$program" "$target/libAgentMeterEngine.so" "$@"; do
        deps=$(LD_LIBRARY_PATH="$target:$qt/lib:$runtime" ldd "$file")
        if grep -F 'not found' <<<"$deps"; then exit 1; fi
        # Optional, approved runtime operations load the local HTTP adapter
        # on demand. A curl ABI mismatch must never prevent offline startup.
        if grep -E '^[[:space:]]*lib(FoundationNetworking|curl[^.[:space:]]*)\.so([.[:space:]]|$)' <<<"$deps"; then
            echo "Unexpected startup dependency on an optional HTTP library in $file" >&2
            exit 1
        fi
        while read -r soname library; do
            [[ -f "$target/$soname" ]] || cp -L "$library" "$target/$soname"
        done < <(awk '$1 ~ /^lib(Qt6|icu|swift|Foundation|_Foundation|dispatch|BlocksRuntime)/ && $2 == "=>" {print $1, $3}' <<<"$deps")
    done
    patchelf --remove-rpath "$program"
    patchelf --remove-rpath "$target/libAgentMeterEngine.so"
    # A hosted runner already has Swift. Catch a missed SDK dependency even
    # when the loader would happen to find it in the host installation.
    for file in "$program" "$target/libAgentMeterEngine.so" "$@"; do
        deps=$(LD_LIBRARY_PATH="$target" ldd "$file")
        if grep -F 'not found' <<<"$deps"; then exit 1; fi
        awk -v root="$target/" '$1 ~ /^lib(AgentMeterEngine|Qt6|icu|swift|Foundation|_Foundation|dispatch|BlocksRuntime)/ && ($2 != "=>" || index($3,root) != 1) {print "Unbundled library:", $1; exit 1}' <<<"$deps"
        if [[ "$file" == "$program" ]]; then
            grep -q 'libAgentMeterEngine.so =>' <<<"$deps"
        fi
    done
}

root="$PWD/AgentMeter.AppDir"
mkdir -p "$root/usr/"{bin,lib,plugins/platforms} dist
cp build-desktop/AgentMeterDesktop "$root/usr/bin/"
# A local administrator can install the reviewed action explicitly. An
# AppImage cannot provision authentication policy for the operating system.
mkdir -p "$root/usr/share/polkit-1/actions"
cp Packaging/Linux/io.github.kit3713.AgentMeter.review.policy "$root/usr/share/polkit-1/actions/"
cp "$qt/plugins/platforms/"{libqxcb,libqoffscreen}.so "$root/usr/plugins/platforms/"
stage_libraries "$root/usr/lib" "$root/usr/bin/AgentMeterDesktop" "$root"/usr/plugins/*/*.so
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
LD_LIBRARY_PATH="$root/usr/lib" python3 Packaging/Qt/check-engine.py "$root/usr/lib"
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
mkdir -p "$server/lib"
cp build-desktop/agentmeter "$server/lib/agentmeter"
stage_libraries "$server/lib" "$server/lib/agentmeter"
if compgen -G "$server/lib/libQt6Gui*" || compgen -G "$server/lib/libQt6Widgets*"; then
    echo 'Unexpected GUI dependency in the headless distribution' >&2
    exit 1
fi
cp -R "$root"/{LICENSE,NOTICE.txt,licenses} "$server/"
LD_LIBRARY_PATH="$server/lib" python3 Packaging/Qt/check-engine.py "$server/lib"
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
# Identify a compatible staged package. This receipt grants no permission
# to activate it and does not replace verification of a downloaded archive.
"$server/agentmeter" --version --json | python3 -c 'import json,sys; assert json.load(sys.stdin)["version"] == sys.argv[1]' "$version"
"$server/agentmeter" manage --help > /dev/null
printf '{"schema":1,"product":"AgentMeter","version":"%s","platform":"linux-x86_64","control":1}\n' "$version" > "$server/release.json"
"$server/agentmeter" report --name lab --details | python3 -c 'import json,sys; d=json.load(sys.stdin); assert d["platform"]=="Linux" and d["id"]=="lab" and "models" not in d'
python3 Desktop/check.py "$server/agentmeter"
tar -czf "dist/AgentMeter-$version-Linux-x86_64-CLI.tar.gz" AgentMeter-CLI
