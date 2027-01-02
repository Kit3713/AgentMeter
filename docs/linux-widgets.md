# Linux panels and search

Install the panel on the Linux desktop where you want to see readings. A headless reporter can keep its existing collector. The panels need the [AgentMeter 0.9.7 CLI](https://github.com/Kit3713/AgentMeter/blob/v0.9.7/docs/installation.md) on the **desktop session's PATH** and a current local or authorized Fleet report. The packaged Linux CLI targets x86-64.

## Download and choose a panel

1. Check that `agentmeter glance --preset attention` works as your desktop user. If the command is available only in a terminal, add its folder to the desktop session's PATH and sign in again.
2. Download [AgentMeter-0.9.7-Linux-Panels.zip](https://github.com/Kit3713/AgentMeter/releases/download/v0.9.7/AgentMeter-0.9.7-Linux-Panels.zip). [Verify the outer ZIP](https://github.com/Kit3713/AgentMeter/blob/main/docs/widgets.md#verify-a-download) against the Linux Panels line in `Companion-SHA256SUMS`.
3. Extract it into a new directory. Pick **one inner package** from the table and follow the linked section. The commands below assume you are in that directory.

```sh
unzip AgentMeter-0.9.7-Linux-Panels.zip -d AgentMeter-Panels-0.9.7
cd AgentMeter-Panels-0.9.7
```

| Where | Choose this for | Package |
| --- | --- | --- |
| [KDE Plasma 6](#kde-plasma-6) | Multiple desktop or panel widgets with individual settings | `agentmeter-plasma6.plasmoid` |
| [GNOME Shell](#gnome-shell) | A top bar menu and separate preferences | `agentmeter@kit3713.github.io.shell-extension.zip` |
| [Cinnamon](#cinnamon) | Up to eight horizontal panel applets | `agentmeter-cinnamon.zip` |
| [Quickshell](#quickshell) | A standalone panel or a component for your bar | `agentmeter-quickshell.zip` |
| [Waybar, Polybar, i3, Sway and Xfce](#bar-configurations) | Small text modules using the CLI directly | `agentmeter-bars.zip` |
| [KRunner and COSMIC](#krunner-and-cosmic) | On-demand KDE search or an embedded Wayland panel applet | `agentmeter-native-linux.zip` **source**, build locally |

These are optional local add-ons. The [checks](#verification) cover shared behavior and packaging. Desktop shell versions can differ in layout, discovery and keyboard support.

## Build the packages from source instead

From the repository root, with Python 3.9+, a C11 compiler named `cc` and a new output directory, run

```sh
python3 -IB Integrations/Linux/package.py --output build/linux-panels
cd build/linux-panels
sha256sum -c SHA256SUMS
```

The offline builder uses the project's [quota renderer](../SharedCore/QuotaMark.c) and [licensed artwork](../Logos/LICENSE). It produces six archives with fixed entry order, permissions and timestamps. Checksums verify the files against that build's manifest. They do not authenticate a download by themselves. Use a trusted checkout. No package above bundles the AgentMeter CLI.

## Read a panel

Use the same saved Fleet nickname as in the desktop app. To compare a panel with the CLI, replace `builder` with that nickname or choose the full Fleet.

```sh
agentmeter glance --machine builder --preset build
agentmeter glance --fleet --preset quota
```

- **Computer** selects `@local` for this computer, `@fleet` for all reporting computers including this one, or a saved nickname. Use 1–32 ASCII letters, digits, underscores or hyphens starting with a letter or digit. Panels reject installation IDs, including bare 32-character hexadecimal IDs. A nickname can be visible on the panel, in its settings and in the local process list.
- **View** selects attention, quota, build, local AI or Fleet summary. It changes the focus of the readings. For an aggregate choose **Fleet** as the computer too. On Plasma, GNOME, Cinnamon and Quickshell the quick selector switches among this computer, Fleet and the configured nickname for the current session. Configure the instance to change its default.
- **Plan limits** uses the tightest eligible window first. Select a plan and a five-hour or seven-day window to narrow the panel logo. The color remaining in the logo shows the allowance left. The depleted sector grows clockwise from noon. Antigravity and Claude share a split mark for the combined plan. Expanded views can show a forecast supplied by the CLI, subject to its expiry. A forecast estimates usage, while a reset is a provider timestamp displayed in the viewer's local time.
- **Visibility** defaults to a visible panel with percentages. Select text only, a logo, reset times, or a different palette where supported. Optional idle hiding requires a fresh reading, complete wait reporting and zero waiting, busy and expired counts. Partial, stale and unknown readings stay visible. COSMIC can hide idle text while keeping its menu button.
- **Coverage** is shown with the scope and age in the detail view. A half-filled circle indicates partial results. Unknown values stay absent. A denied or expired reading clears its measurements. Windows process transfers and AI writes have separate labels. AI power remains an estimate. The CLI defines the [measurement semantics](../METRICS.md).

The integrations read saved reports. They do not refresh a provider, open SSH, start a collector, change grants, acknowledge timers or expose private alerts. The Swift engine applies Fleet permissions at each read. Changes become visible on the next response or expiry. Panel subscriptions request a snapshot every 30 seconds and expire live values locally, with a 65-second maximum without another response. Plasma uses a bounded one-shot read instead. Text bars rely on the bar's refresh and may retain the last line if the command stops. Search results are point-in-time snapshots.

## KDE Plasma 6

Requires Plasma 6, the Plasma5Support executable data engine, Qt Quick Controls, Kirigami and GNU `timeout`. Run from the package directory.

```sh
kpackagetool6 --type Plasma/Applet --install agentmeter-plasma6.plasmoid
```

Open **Add Widgets**, search for AgentMeter and add it to a panel or desktop. Each copy can follow a different computer and plan. Use Space or Enter on the panel button. In the details use Tab to reach the computer selector and settings, and arrows, Page Up, Page Down, Home or End to scroll.

Upgrade with `kpackagetool6 --type Plasma/Applet --upgrade agentmeter-plasma6.plasmoid`. Remove the instances and run `kpackagetool6 --type Plasma/Applet --remove io.github.kit3713.agentmeter` to uninstall.

The [Plasma widget](https://develop.kde.org/docs/plasma/widget/setup/) uses KDE's [executable engine](https://github.com/KDE/plasma5support/blob/master/src/dataengines/executable/executable.cpp). Its command is built only from fixed options and a checked nickname. The engine accepts a command string and uses [KProcess](https://github.com/KDE/kcoreaddons/blob/master/src/lib/io/kprocess.cpp). A 10-second timeout with a two-second termination grace period bounds each run. There is no configurable shell command.

## GNOME Shell

The local extension targets GNOME Shell 46–51. Use the [GNOME extension installer](https://gjs.guide/extensions/development/preferences.html#compiling-a-schema) so it compiles the preferences schema.

```sh
gnome-extensions install agentmeter@kit3713.github.io.shell-extension.zip
```

Log out and back in if needed, then run

```sh
gnome-extensions enable agentmeter@kit3713.github.io
gnome-extensions prefs agentmeter@kit3713.github.io
```

In preferences press Apply after editing the computer. The panel menu shows up to five plan windows with the selected window first. You can always reopen preferences with the command above if idle hiding is on.

```sh
gnome-extensions disable agentmeter@kit3713.github.io
gnome-extensions uninstall agentmeter@kit3713.github.io
```

This is a local ZIP. A future store submission would need a maintainer review against the [GNOME extension guidelines](https://gjs.guide/extensions/review-guidelines/review-guidelines.html), including the rules for generated code.

## Cinnamon

For Cinnamon 6, extract the [applet](https://github.com/linuxmint/cinnamon/blob/master/js/ui/applet.js) under your user account.

```sh
mkdir -p "$HOME/.local/share/cinnamon/applets"
unzip -n agentmeter-cinnamon.zip -d "$HOME/.local/share/cinnamon/applets"
```

Open **Applets → Manage**, add AgentMeter to a horizontal panel and choose **Configure**. The menu shows up to five windows. To remove, first remove its panel instances, then delete only the extracted `agentmeter@kit3713.github.io` directory in the Cinnamon applets folder. For an upgrade move the old directory aside before extracting to avoid mixing versions.

## Quickshell

For Quickshell 0.3.x, extract to a new configuration and start the example. Stop it with Ctrl+C in the launching terminal.

```sh
mkdir -p "$HOME/.config/quickshell"
unzip -n agentmeter-quickshell.zip -d "$HOME/.config/quickshell"
qs -c agentmeter
```

For an existing bar copy the extracted `AgentMeter` component folder beside your QML file. Add the import at the top and place the component in your panel layout.

```qml
import "AgentMeter" as Meter

Meter.AgentMeter {
    target: "builder"
    preset: "quota"
    provider: 3
    minutes: 300
    showPercentage: true
    showReset: true
    hideIdle: false
}
```

Use `provider` -1 for the first eligible plan, 0 for Codex, 1 for Claude, 2 for Antigravity or 3 for Antigravity with Claude. A logo appears only for reported plan windows. Use `minutes` 0, 300 or 10080. `paletteIndex` values 0–5 select black and white depletion, grayscale, mint, sky, amber and high contrast. `summaryOnly`, `vertical`, `foreground` and `backgroundColor` control the layout and theme. Each visible instance uses a [Quickshell process](https://quickshell.org/docs/v0.3.1/types/Quickshell.Io/Process/). Remove the import and component or the standalone configuration to uninstall.

## Bar configurations

Extract `agentmeter-bars.zip`. Back up your bar configuration and merge only the relevant snippet. Choose a fixed, trusted command. Use `--machine builder` or `--fleet` to change scope, with no user-supplied command substitutions. To uninstall, restore your previous configuration and reload your bar.

| Bar | Setup |
| --- | --- |
| [Waybar](https://github.com/Alexays/Waybar/wiki/Module:-Custom) | Merge `waybar.jsonc`, add `custom/agentmeter` to a modules list and optionally include `waybar.css`. |
| [Polybar](https://github.com/polybar/polybar/wiki/Module:-script) | Merge `polybar.ini` and add `agentmeter` to a modules list. |
| [i3bar or Sway](https://i3wm.org/docs/i3bar-protocol.html) | Use the `i3bar.conf` status command inside a bar block. It supplies an entire status stream, replacing any existing status command. |
| [Xfce](https://docs.xfce.org/panel-plugins/xfce4-genmon-plugin/start) | Add Generic Monitor, use the command from `xfce-genmon.txt` and set a 30-second refresh. |

The three streaming examples request a line every 15 seconds. Waybar and Xfce include detail in their tooltips. Polybar and i3bar show a compact line. Use `agentmeter glance --catalog` to inspect available presets and units or `agentmeter glance --format text` for the age and status.

## KRunner and COSMIC

Use the checkout or extract `agentmeter-native-linux.zip` and enter `agentmeter-native-linux`. These two optional components require CMake 3.22+, C11, C++17 and Qt 6.4+ with D-Bus and Widgets. On Ubuntu the packages include `build-essential cmake qt6-base-dev qt6-qpa-plugins qt6-wayland`. Choose the installation prefix at configure time because launchers use absolute paths.

```sh
cmake -S Integrations/Linux -B build/native -DCMAKE_INSTALL_PREFIX="$HOME/.local" -DCMAKE_BUILD_TYPE=Release
cmake --build build/native --parallel 2
ctest --test-dir build/native --output-on-failure
cmake --install build/native
```

To build one integration, change the source path to `Integrations/Linux/krunner` or `Integrations/Linux/cosmic`. Log out and in to refresh launcher discovery and the session bus environment.

**KRunner** uses KDE's [D-Bus runner interface](https://github.com/KDE/krunner/blob/master/src/data/org.kde.krunner1.xml) and [desktop metadata loader](https://github.com/KDE/krunner/blob/master/src/runnermanager.cpp). Enable AgentMeter in the search settings if needed. Open KRunner and type one query.

```text
agentmeter
agentmeter quota @fleet
agentmeter build builder
agentmeter local @local
agentmeter fleet
```

The optional second word is a preset. The optional third word selects a computer. The `fleet` preset defaults to all machines in KRunner. A match reads a single saved snapshot after a 180 ms typing pause. Enter rechecks that result in Konsole when available. The service exits after 30 seconds of inactivity. This path needs the CLI on the D-Bus activation PATH.

**COSMIC** uses the [panel's private Wayland connection](https://github.com/pop-os/cosmic-panel/blob/master/cosmic-panel-bin/src/space/applets.rs). Add AgentMeter from the desktop panel's applet settings. Launching the helper as a normal application exits without opening a window. Select Computer to switch to this computer, Fleet, or a saved nickname and press Enter. Select a view, a plan, a window or a palette. A vertical panel uses the icon. The menu contains the details.

**Removal** starts with removing the COSMIC applet and disabling the search provider. Review `build/native/install_manifest.txt` before deleting only the listed AgentMeter files. The usual destinations are `libexec/agentmeter-krunner`, `libexec/agentmeter-cosmic`, `share/krunner/dbusplugins/agentmeter.desktop`, `share/dbus-1/services/io.github.kit3713.AgentMeter.Runner.service` and `share/applications/io.github.kit3713.AgentMeter.Panel.desktop` under the chosen prefix. Removing an add-on leaves collector settings and Fleet grants untouched.

## Verification

From the repository root, run `python3 -IB Tests/glance_linux.py` with Python, Node 20+, a C compiler and GLib schema tools. Add `--qt-bin /path/to/Qt/bin` for offscreen QML tests. These tests use synthetic data. They check reproducible archive bytes on one toolchain, configuration keys, invalid input, expiration, managed and local selection, partial reports, access revocation, cancellation, keyboard controls and clockwise depletion.

For an isolated Ubuntu 24.04 run use `bash Integrations/Linux/check-ubuntu.sh` as an ordinary user. In addition to the native dependencies and Node, install `python3 libglib2.0-bin dbus-daemon gjs weston`. The Qt checks require `qt6-declarative-dev qt6-declarative-dev-tools qml6-module-qttest qml6-module-qtquick qml6-module-qtquick-window qml6-module-qtquick-layouts qml6-module-qtquick-controls qml6-module-qtquick-templates qml6-module-qtqml qml6-module-qtqml-models qml6-module-qtqml-workerscript`. Ubuntu ships [the JavaScript type definitions](https://packages.ubuntu.com/noble/amd64/qt6-declarative-dev/filelist) separately from [the lint, compiler and test tools](https://packages.ubuntu.com/noble/amd64/qt6-declarative-dev-tools/filelist).

The script creates a temporary profile, uses a private session bus, exercises the asynchronous reader and Cairo in GJS, and passes the panel client a private headless Weston socket. It substitutes a synthetic CLI.

The shared presentation and native self-tests have run offscreen on Qt 6.11.2 on macOS. These checks do not establish compatibility with each live desktop. Before claiming a desktop version is verified, check its actual package loader, keyboard navigation, panel resize, local and Fleet selectors, removal, idle recovery and a revoked or disconnected reporter. Headless Weston cannot verify COSMIC menu placement or panel overflow. The GJS harness cannot verify GNOME Shell or Cinnamon layout.
