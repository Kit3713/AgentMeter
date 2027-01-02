#!/usr/bin/env bash
# Isolated integration checks for a stock Ubuntu 24.04 runner. No installation
# or account access. Dependencies are listed in docs/linux-widgets.md.
set -euo pipefail
if [[ "$(uname -s)" != Linux || "$(id -u)" == 0 ]]; then
    echo 'Run on Linux as an ordinary user.' >&2
    exit 2
fi
for program in cmake cc c++ node python3 gjs weston dbus-run-session gdbus glib-compile-schemas; do
    command -v "$program" >/dev/null || { echo "Missing $program" >&2; exit 2; }
done
repo="$(cd "$(dirname "$0")/../.." && pwd -P)"
stage="$(mktemp -d "${RUNNER_TEMP:-/tmp}/agentmeter-panel.XXXXXXXX")"
trap 'rm -rf -- "$stage"' EXIT
# Avoid picking up a separate Qt SDK, existing session bus or real compositor.
unset CMAKE_PREFIX_PATH Qt6_DIR QT_PLUGIN_PATH QML2_IMPORT_PATH QML_IMPORT_PATH
unset QT_QPA_PLATFORM QT_QPA_PLATFORM_PLUGIN_PATH QTDIR QT_ROOT_DIR LD_LIBRARY_PATH
unset DISPLAY WAYLAND_DISPLAY WAYLAND_SOCKET X_PRIVILEGED_WAYLAND_SOCKET
unset DBUS_SESSION_BUS_ADDRESS DBUS_STARTER_ADDRESS AGENTMETER_TEST_HOME
export HOME="$stage/home" XDG_RUNTIME_DIR="$stage/run" TMPDIR="$stage/temp"
export XDG_CONFIG_HOME="$stage/config" XDG_CACHE_HOME="$stage/cache" XDG_DATA_HOME="$stage/data"
export XDG_DATA_DIRS="$stage/install/share:/usr/local/share:/usr/share"
mkdir -m 700 "$HOME" "$XDG_RUNTIME_DIR" "$TMPDIR" "$XDG_CONFIG_HOME" "$XDG_CACHE_HOME" "$XDG_DATA_HOME"
cd "$repo"
extra=()
if [[ -x /usr/lib/qt6/bin/qmltestrunner && -x /usr/lib/qt6/bin/qmllint ]]; then
    extra=(--qt-bin /usr/lib/qt6/bin)
fi
python3 -IB Tests/glance_linux.py "${extra[@]}"
/usr/bin/cmake -S Integrations/Linux -B "$stage/build" \
    -DCMAKE_INSTALL_PREFIX="$stage/install" -DCMAKE_BUILD_TYPE=Release \
    -DQt6_DIR="/usr/lib/$(/usr/bin/cc -print-multiarch)/cmake/Qt6"
/usr/bin/cmake --build "$stage/build" --parallel 2
ctest --test-dir "$stage/build" --output-on-failure
/usr/bin/cmake --install "$stage/build"
python3 -IB Integrations/Linux/package.py --output "$stage/packages"
env PATH="$stage/bin:/usr/bin:/bin" dbus-run-session -- /usr/bin/python3 -IB \
    "$repo/Tests/glance_linux_native.py" "$stage"
