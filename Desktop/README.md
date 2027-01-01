# AgentMeter Desktop with Qt

AgentMeter builds the Qt front end and console client against the shared [Swift engine](../Package.swift) through its [versioned C interface](../SharedCore/include/AgentMeterEngine.h). See the [engine guide](../docs/engine.md) for shared commands and [platform coverage](parity.md) for measurement differences.

Use the open-source shared Qt build with Core, Network, Widgets and Concurrent. The charts use QPainter. The Swift engine reads SQLite directly for usage history and Antigravity. AgentMeter code remains under the repository MIT license. Qt and its plugins retain their own licenses. Before distributing binaries, check [Qt’s licensing terms](https://doc.qt.io/qt-6/licensing.html) and [LGPL obligations](https://www.qt.io/development/open-source-lgpl-obligations) for the exact modules, include required notices, license texts and corresponding library source access, and allow users to replace the libraries. No Qt runtime is vendored in the source tree.

## Customize the desktop

**Settings → Appearance** controls the four Agents cards, visible charts, accent, density, panel layout and opacity. **Widget and tray** selects independent readings for the floating panel and tray menu. Use a logo or a live percentage with optional digits. The dial returns when there is no current percentage. Save applies your changes. Reset appearance only touches display options.

Provider and **Usage → History** cards follow the loaded range and any selected bar. Focus the usage timeline and use the arrow keys to inspect intervals. Home and End jump to the first or latest available interval. Escape clears the selection. **Usage → Quotas** cards show all-provider totals, the token total for the previous 60 complete minutes, the per-minute rate over the last 15 complete minutes and the API estimate with record coverage. Scroll across the comparison table for fresh input, cache reads and writes, thinking and pricing coverage. Cache writes and thinking can be subsets of other counts. Hover for coverage. A dash indicates an unavailable reading. An asterisk beside a cache count marks partial or unknown coverage. Model comparisons omit the difference in cache percentage if either side has incomplete coverage.

<details>
<summary>Preview the Appearance settings on Windows</summary>

![Appearance controls with the compact widget and live tray preview using synthetic data](screenshots/windows-appearance.png)

</details>

## Fleet and local models

Open **This computer** in the sidebar to switch machines while keeping the current page. For example, select **Storage → Overview**, then choose a Windows workstation. Its permitted history, date controls and drive readings appear in the same dashboard. **Report options** offers other reports for this page and **Use cached reports only**. A read-only reporter can show the measurements it shares. For more detail, check **Manage access** and the [machine dashboard guide](../docs/fleet-dashboard.md).

**Fleet → Machines** shows all available computers. Choose **Open** to return to your last machine-specific page. Choose **Security** to go directly to that computer’s Security & Privacy page. [Private alerts](../docs/private-alerts.md) require separate review and human verification, including on CLI-only reporters. Under **Connections and details**, select **Reports folder…** to read files published by another machine. For example, run `agentmeter.exe report --name workstation --folder D:\Reports --every 30 --history` with an existing private folder. Choose the same folder on the receiving computer. Query `agentmeter.exe machines --folder D:\Reports --json` for the full report. The AppImage accepts the same options with a Linux path.

**Local AI → Overview** shows recent model activity when a dedicated usage folder supplies records. Prefill and decode rates each include the number of timed observations. A runtime process alone cannot establish that a model is generating tokens.

**Local AI savings** shows three alternative API prices for local inference. Hover over a model for rates and a dollar cell for the input, cache and output components. Scroll for request counts and long-input subsets. Use **Settings → Widget and tray** to show calendar totals. On a headless Qt host, configure the log folder using the same account that runs the reporter.

```sh
agentmeter local --folder "/path/to/dedicated-logs"
agentmeter local --status
agentmeter savings --json
agentmeter savings --fleet --json
```

`agentmeter local --disconnect` removes the folder preference and preserves the files. Allow an open dashboard to refresh after changing the preference. [Check rates and reporting coverage](parity.md).

## Investigate disk activity

In [Storage → Overview](../docs/storage.md), select a spike to see the top writers. A build tool that an agent launches through a shell can contribute more writes than the agent itself. **Measure AI data** checks space allocated to known tool folders. Add a build folder to track project growth separately. **Drive health → Check now** requests available SSD counters. A drive's wear estimate covers all workloads.

Open **Storage → Live I/O** for current AI reads and writes, direct and child activity, and independent host disk counters. Choose a point to inspect that sample. In **Diagnostics → Overview**, select a warning to inspect its source. Adjust the CPU, memory and write thresholds in Settings.

```sh
agentmeter storage --since 7d --json
agentmeter disk --json
agentmeter impact --by provider --sort write --json
agentmeter diagnose --json
```

## Investigate a session

The dashboard opens on **Activity → Agents**. Use **Execution tree** to follow a job and its helpers. Select a provider in the sidebar to see its model, daily, session and live views. Choose **Usage → History** to return to all providers.

Ctrl+1 through Ctrl+8 open [the sidebar sections](../docs/desktop-guide.md#dashboard-and-command-line). Use `Ctrl+Shift+[` and `Ctrl+Shift+]` to cycle through views in a section. Ctrl+Shift+1 through Ctrl+Shift+6 open Analytics, Execution tree, Incidents, Model lab, Costs and Management, respectively. Ctrl+6 opens Fleet, Ctrl+8 opens Security & Privacy and Ctrl+9 opens Analytics. Ctrl+, opens Settings.

**Security & Privacy** shows the selected computer's AI app settings, permissions and snapshot coverage. **Watch changes** compares readings every 30 seconds while this view is visible. A selected peer uses permitted reports already saved here. **Recheck** can request fresh evidence with your approval and existing access. Leaving the view, switching computers or stopping the watch discards its in-memory comparison. Snapshots can miss short-lived activity and cannot establish what data was sent.

Choose **Needs attention** and select a row to inspect it. Use the column menu to compare timing, cost or outcomes. The same review is available with `agentmeter --json --by agents --view attention --compact`. See [how review signals work](../METRICS.md#agent-review).

## Run a packaged build

Download from [GitHub Releases](https://github.com/Kit3713/AgentMeter/releases/latest) and compare SHA256SUMS. No Qt SDK is required.

**Windows 10/11 x64** — Run the unsigned Setup EXE. The per-user installer adds a Start menu shortcut. The CLI is installed alongside the app at `%LOCALAPPDATA%\Programs\AgentMeter\agentmeter.exe` by default. Quit the dashboard before updating.

**Headless Windows or Linux** — Extract the entire standalone CLI archive and keep the launcher alongside its libraries. The `AgentMeter-CLI` folder contains `agentmeter.exe` on Windows and `agentmeter` on Linux. These packages run without Qt GUI libraries or a display server. Check `agentmeter --version` and `agentmeter index preview --json` before the first import.

**Linux x86-64** — Target Ubuntu 24.04 or compatible, with X11 or XWayland, standard desktop graphics libraries and libxcb-cursor0. In the download directory run

~~~sh
chmod +x AgentMeter-0.9.3-Linux-x86_64.AppImage
./AgentMeter-0.9.3-Linux-x86_64.AppImage
~~~

If FUSE is unavailable, use `--appimage-extract-and-run` before any app arguments. The AppImage requires desktop libraries. On a headless server, extract the [Linux CLI archive](https://github.com/Kit3713/AgentMeter/releases/download/v0.9.3/AgentMeter-0.9.3-Linux-x86_64-CLI.tar.gz) and keep its files together. Run `./AgentMeter-CLI/agentmeter power --sample --json` for one local check. See the [Fleet guide](../docs/fleet-dashboard.md) for continuous collection. The AppImage targets glibc systems. For older distributions build locally.

The Qt application is written in [C++](main.cpp) and shares native code in [SharedCore](../SharedCore). See [packaging scripts](../Packaging/Qt) and the [CI workflow](../.github/workflows/check.yml). Packaged builds include shared Qt libraries, notices and licenses. The matching Qt Base source archive is a separate release download for developers.

### Release checks

The [release workflow](../.github/workflows/check.yml) installs the Windows x64 setup executable on Windows Server 2022, runs the Linux AppImage under a virtual X display and compares native and Qt results on macOS. It also exercises the standalone clients without a desktop, checks upgrades from 0.6.1, 0.7.0, 0.8.1 and 0.9.0 and tests approved operations in an isolated SSH environment.

We verified the installed Windows Claude status line with synthetic percentages from PowerShell and Git Bash, and captured native Qt previews at 100%, 125% and 150% scaling. Earlier hardware checks included the v0.4.4 installer and the v0.4.5 dashboard on Windows 11. Hardware counters, desktop tray behavior and live provider accounts still need per-machine validation.

See [Windows regression checks](windows-verification.md) for the original reports, test coverage and steps to verify the fixes on a desktop.

### Model profiles

Use **Compare with** on a model row or pass two exact model group keys to the CLI with `--json --by models --left KEY --right KEY`. See the [comparison guide](../METRICS.md#compare-two-models).

Select a provider, switch to Models and select a row. Compare records and token volume, then hover over a range for its share. Latency ranges include only records with the corresponding field. The [measurement guide](../METRICS.md#model-profiles) explains how to interpret those samples. From the bundled CLI, use `--json --by models --filter NAME --minutes 15` with the dashboard open or add `--scan` to read local logs.

To repeat a headless check in a disposable user profile, run this from the folder with the executable AppImage.

~~~sh
QT_QPA_PLATFORM=offscreen ./AgentMeter-0.9.3-Linux-x86_64.AppImage --appimage-extract-and-run --self-test
./AgentMeter-0.9.3-Linux-x86_64.AppImage --appimage-extract-and-run --ipc-test
~~~

Qt’s offscreen plugin can print `This plugin does not support propagateSizeHints()`. Check for the final PASS messages and a zero exit status. These tests cannot verify physical displays, window placement or desktop-specific tray integration.

## Build and launch

Install Qt 6.8 or newer, the matching C++17 compiler, CMake 3.21+ and [Swift with Swift Package Manager](https://www.swift.org/install/). Both compilers must target the same architecture. Verify that `swift --version` and `cmake --version` work in the build shell.

- **Windows x64** uses the MSVC x64 kit and Windows SDK with [Swift for Windows](https://www.swift.org/install/windows/). The CI installer checks the Swift 6.4.4 x64 digest against the [WinGet manifest](https://github.com/microsoft/winget-pkgs/blob/master/manifests/s/Swift/Toolchain/6.4.4/Swift.Toolchain.installer.yaml). Keep the Swift runtime on PATH for local builds.
- **Linux** requires SQLite headers and the shared library. On Ubuntu install `libsqlite3-dev`. Add `libcurl4-openssl-dev` to build the optional local runtime control adapter. The adapter loads the host’s `libcurl.so.4` on demand. Offline monitoring and history queries work without it. Release packaging also uses `patchelf`.
- **macOS** requires macOS 14 or later and a matching Swift toolchain. The Qt test build uses Qt 6.11.2. The main Mac dashboard remains native SwiftUI.

Use the Qt environment for your compiler or pass the Qt kit directory as `CMAKE_PREFIX_PATH`. Run these commands from the repository root.

~~~sh
cmake -S Desktop -B build-desktop -DCMAKE_BUILD_TYPE=Release
cmake --build build-desktop --config Release --parallel 2
ctest --test-dir build-desktop -C Release --output-on-failure
~~~

| Platform | Launch from build-desktop | CLI |
|---|---|---|
| Windows with Visual Studio | Release/AgentMeterDesktop.exe | Release/agentmeter.exe |
| Linux | ./AgentMeterDesktop | ./agentmeter |
| macOS | AgentMeterDesktop.app | ./agentmeter |

The desktop needs the Qt runtime and matching platform plugin. For single-configuration generators omit Release/ on Windows. CI runs the installed Windows app and Linux AppImage. Physical hardware and desktop configurations may differ. For an additional isolated CLI check on Linux or macOS, run python3 Desktop/check.py followed by the executable path.

For a headless build add `-DAGENTMETER_CLI_ONLY=ON` to the configure command and use a fresh build directory. This builds the console client and C ABI probe using only Qt Core and Network. SwiftPM tracks the engine sources in the build directory’s `swift` subdirectory. The `swift-engine-abi` test calls the actual library through its C header and checks the version, 64-bit scalar handling and missing measurements.

The [distribution scripts](../Packaging/Qt) stage the Swift engine and its runtime dependencies in both desktop and standalone CLI packages. Keep the standalone archive together when deploying it. The build directory and `cmake --install` alone assume the external SDK runtimes are available. The scripts also check the staged library, include license texts and record the compiler release and SHA-256 digests in `licenses/Swift-runtime.txt`.

The hosted Windows check installs into an empty path, exercises the client with the SDKs removed from PATH and repeats setup in place. CI runs the same [synthetic workload](../Tests/engine.py), [Antigravity SQLite import](../Tests/packaged_sqlite.py) and [fleet checks](../Tests/fleet_management.py) against the installed Windows CLI, extracted Linux AppImage, both standalone CLI archives and the Mac installer’s extracted helper. On macOS it checks the package digests, verifies the app signature and compares the unpacked installer and ZIP without replacing any installed app.

The [upgrade test](../Tests/package_upgrade.py) checks each previous download against its pinned checksum before running it. It exercises the Windows installers, extracted Linux CLI and Mac app helper with a synthetic account, linked plan, independent quota windows and offline replay. The Mac test also verifies the migration preview and the backup of an older SQLite event that has no surviving log. Live tray behavior and hardware counters require separate verification. See [how to measure overhead](../Tests/benchmark.md) for isolated indexing, launch and query comparisons.

### Prerelease filenames

The [version helper](../Packaging/Qt/release_version.py) reads `AgentMeterReleaseVersion` from `Info.plist` when present. Otherwise it uses the numeric `CFBundleShortVersionString`. Keep the compiled `AM_VERSION` in step with the selected label. For example, `0.7.0-alpha.1` produces the following filenames for a test build.

- `AgentMeter-0.7.0-alpha.1-Windows-x64-Setup.exe`
- `AgentMeter-0.7.0-alpha.1-Windows-x64-CLI.zip`
- `AgentMeter-0.7.0-alpha.1-Linux-x86_64.AppImage`
- `AgentMeter-0.7.0-alpha.1-Linux-x86_64-CLI.tar.gz`

The leading `v` belongs on a Git tag only. Building a package does not publish it or change the stable downloads.

For a release, collect both Windows files, both Linux files, the matching `qtbase-6.8.3.tar.gz` and the two verified Mac arm64 downloads in a clean directory. Build the plugin ZIP from the same commit. Use the [manifest helper](../Packaging/Qt/release_manifest.py) to create the complete `SHA256SUMS` required by remote installation. It reads the project’s release label, checks the pinned Qt source archive and never replaces an existing manifest.

~~~sh
python3 Packaging/plugins.py path/to/release
python3 Packaging/Qt/release_manifest.py path/to/release --write
python3 Packaging/Qt/release_manifest.py path/to/release
~~~

These commands verify filenames and bytes locally. Follow the [signing and release checks](../CONTRIBUTING.md#maintainer-release-checks) separately.

## First run

1. Start AgentMeter. It reads existing Codex, Claude Code, Grok and Antigravity activity from the standard user directories. Open **Diagnostics → Overview** to check file count, errors, driver availability and field coverage. First readings may be partial until indexing catches up.
2. Open Settings. Set four dashboard/widget readings and four independent tray menu readings. Choose a tray badge, refresh interval, floating behavior and optional local AI log folder. Click **Desktop widget** to show the panel. The system tray or menu bar provides Open, Customize and Quit. If your Linux desktop has no [supported tray](https://doc.qt.io/qt-6/qsystemtrayicon.html), keep the window minimized. Closing quits when no tray host is available.
3. Enable signed-in Codex and Antigravity checks if desired. The app launches independent codex app-server and agy usage processes about every three minutes. Requires actual CLI executables on PATH. It never types into an existing session. No API keys are requested.
4. Open **Usage → Quotas → Connect usage… → Connect Claude quotas**. Approve adding the local helper to your personal Claude Code status line. If a custom command already exists, AgentMeter preserves it. Open a new Claude Code terminal signed into your subscription and use it normally. Check the receipt in Settings after the first response. Claude Desktop logs can show tokens without sending CLI quota windows. Each window updates independently. A missing report stays unknown.
5. For agents, run `agentmeter.exe --claude-connection status` to see the configuration and fresh windows. Use `connect` or `disconnect` in place of `status` to change only AgentMeter’s status line. On Linux use your installed AppImage path instead of agentmeter.exe. Keep the app in a stable location. Windows paths use forward slashes for [Claude Code](https://code.claude.com/docs/en/statusline). No passwords or API keys are involved.

Use `agentmeter quotas --latest --json` to inspect cached quota windows and independent status-line receipts. This command never starts a provider process. Check the source, observation time and reset before relying on a reading.

6. For multiple Claude or Codex profiles, choose **Manage Claude and Codex accounts**. Select a separate log directory for each login. Reopen after changes and connect the status line for each Claude profile. See [CLI setup and Fleet linking](../docs/installation.md#multiple-accounts).
7. To import additional services, choose **Settings → Sources and pricing → Add provider** to create a new feed directory, or open the existing API usage folders. Put JSONL files under ~/.agentmeter/feeds/ProviderName/ using one directory per provider or account. Choose a dedicated, non-overlapping folder for Ollama or other local inference logs. See [formats and field meanings](../METRICS.md).
8. Hover over a provider in the strip for its token mix and quota, then click it to open Models, Sessions, Daily or Live agents in the main window. Grok and custom feeds can appear before their first record. Use **Usage → Quotas** for today's totals and select a reference provider to compare shares and differences. **Explore all usage** opens the all-source charts. Use **Usage → History** for providers, models and sessions. Choose a measure, click a row to chart it, or click a bar to narrow the table. **Load range** reads a snapshot of indexed history while the tray, resource views and widget stay live. If indexing is incomplete, load the range again after the collector catches up. Narrow the dates if the display limit is reached.

## Inspect a resource spike

Open **Performance** or **Storage → Live I/O**. Select a sample to hold its process table while collection continues. Use Left and Right to move between points, then Escape or Clear selection to return to live readings. The dashboard keeps 60 recent samples in memory. Search by process name, provider or PID. Enable Tree to group recognized AI processes under their nearest recognized ancestor. Linked jobs appear when child tracking is enabled and ancestry can be established. Siblings are ranked by the selected resource.

## Agent queries

The [shared engine](../docs/engine.md) supports the same archive queries on all three platforms. An open dashboard handles normal imports. With no dashboard running, inspect the index first and update it to import new records. Ordinary queries read the existing index.

~~~sh
agentmeter index preview --json
agentmeter index update --budget-ms 5000 --json
agentmeter query --since 7d --by account-model --details --limit 10 --json
agentmeter analytics --since 7d --by day --compare --heatmap --json
agentmeter tree --since 1h --limit 20 --json
agentmeter incidents --severity warning --details --json
agentmeter lab --since 24h --json
agentmeter finance --by provider --json
~~~

Check `partial` and `budgetExhausted` after a bounded import. See [history and recovery](../docs/history.md), [analytics and exports](../docs/analytics.md), [execution trees](../docs/execution.md), [diagnostics](../docs/diagnostics.md), [local performance](../docs/laboratory.md) and [finance](../docs/finance.md) for the exact filters, privacy settings and coverage.

The older Qt flags remain available. These examples use the desktop executable on Linux.

~~~sh
./AgentMeterDesktop --help
./AgentMeterDesktop --version --json
./AgentMeterDesktop --json --tree
./AgentMeterDesktop --json --tree --pid 1234
./AgentMeterDesktop --json --by models --compact --filter Claude
./AgentMeterDesktop --json --by models --filter Claude
./AgentMeterDesktop --json --by agents
./AgentMeterDesktop --json --by sessions --minutes 15
./AgentMeterDesktop --json --scan --by providers --from 2026-12-01 --through 2026-12-10
~~~

Use `--compact` to keep the requested group and freshness fields while omitting unrelated process and quota data. With `--machines --folder DIR --compact`, the CLI returns the fleet summary, including the highest positive CPU, memory and write readings and their reporting counts. Stale hosts do not contribute to those rankings.

The legacy live dashboard queries use a same-user local socket. No TCP server or model call is required. If the OS blocks local sockets, the app writes an atomic local summary at most every 30 seconds. This fallback supports unwindowed groups and text filters. A minutes query needs the live connection or explicit --scan. The latter allows reading the logs in a separate process. A single scan cannot calculate CPU or I/O deltas. Dates are local, inclusive and require --scan. Group filters leave the overall total unchanged. A stale or incomplete result exits with status 2. The summary can contain model labels, shortened session identifiers, process names and PIDs. Treat it as private.

## Platform differences

Both Qt and SwiftUI read usage from the Swift engine’s indexed SQLite archive. An initial import or a large historical range can take time. The index preserves previously imported events when the original source is temporarily unavailable. The local inference folder also supplies earlier records for savings estimates. Qt can include descendants of recognized agents. Use Settings to switch to direct processes only. CPU is normalized by logical processors. RAM is working set on Windows, RSS on Linux and footprint on macOS. Windows process transfers can include non-disk I/O. No I/O rate is a physical SSD wear estimate.

The Swift and Qt apps use the same executable roles, quota validation, cache percentage formula, long-input threshold and Apple GPU sampler in SharedCore. On macOS, choose Linked GPU in Performance for application graphics or Worker GPU in Local AI for detected model workers.

See [platform coverage](parity.md) and [private reporter discovery](../docs/discovery.md) for operating system support. Qt retains its existing display and account settings. The shared engine recognizes older Mac history and backs it up before a schema change. Missing data is not evidence of unlimited usage. Hardware-specific behavior and system tray integration should be checked on each OS. Please report issues with the platform, Qt version and a synthetic sample. Keep private logs and account information out of bug reports.

## Fleet and costs

Choose **Fleet → Machines → Connections and details → Add via SSH…** to register a trusted SSH host. Reports refresh every minute while AgentMeter runs. The same user needs SSH access without password prompts and AgentMeter v0.4.7 or later on the remote host. Use OpenSSH in the standard system location. Direct reports include model names unless disabled. Each report includes available process impact, usage, recent agent counters and current quota windows. Select a machine and expand a group to inspect its data.

Under **Connections and details**, choose **More…** for **Remote setup…**, **Aggregator…** and reporter discovery. Review a per-user install or configure an existing host through Remote setup. Use **Fleet → Management** for individually approved operations. The [fleet setup guide](../FLEET.md) covers linked fleets, optional startup, private phone access and uninstallation. On a headless host use the [same CLI commands](../docs/machine-reports.md#one-local-query-for-the-fleet). Start `agentmeter fleet watch` to collect. The first watcher owns automatic polling. Use `agentmeter fleet --by agents --limit 3 --json` for a short cached answer.

For shared folders, open Fleet and select a private directory. Give each host a unique label. `agentmeter report --name HOST --folder DIR --every 30` publishes aggregate resource counters and runtime families. Add `--tokens` for provider totals counted from local JSONL files in memory. Add `--details` for tool activity and cost, `--models` for up to 24 model identifiers, or `--snapshot` for numeric detail on standard output. The last two imply details. Omit `--folder` and `--every` when using `--snapshot`.

`agentmeter machines --folder DIR --json` returns a machine list and a nested `fleet` summary. Use `--name HOST` for an exact match or `--compact` to omit machine rows. The legacy `--machines` form keeps its flat JSON summary. The legacy `--report HOST` form still requests a detailed dashboard report or an indexed scan. See [machine reports](../docs/machine-reports.md).

Set per-model rates in **Settings → Sources and pricing → API prices…**. Use **Restore Defaults** to remove the selected override. Restart the desktop app or reporter after making changes. The CLI displays the effective catalog with --prices. Select API cost in the chart picker or sort by API est. $. Hover for coverage. The JSON includes a component breakdown in USD. See [measurement notes](../METRICS.md). **Activity → Agents** shows estimates from activity and nested commands. Performance identifies the launching tool where supported. Mac Claude terminal job rows have additional hover details.
