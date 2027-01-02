# AgentMeter in VS Code

[AgentMeter](../README.md) · [Desktop widgets](widgets.md) · [Installation](installation.md) · [Fleet reports](machine-reports.md)

Keep a reading in the status bar while you code. Click the pulse or open **AgentMeter: Show Saved Readings** in the Command Palette. The keyboard-accessible picker shows the computer, report age, coverage, readings and each available plan window. Use the arrow keys and Enter to change a setting. Press Escape to return to the editor.

## Start

The VSIX targets **desktop VS Code 1.96 or later** on Apple silicon macOS, Windows x64 and Linux x86-64. A browser window or remote extension host cannot run the reader.

1. [Install AgentMeter](installation.md) 0.9.7 or newer on the computer running the editor. Keep your normal collector running. Check `agentmeter glance --json` in a local terminal. A standalone Linux AppImage needs a separate [supported CLI location](#local-access-and-limits).
2. Download [agentmeter-status-0.9.7.vsix](https://github.com/Kit3713/AgentMeter/releases/download/v0.9.7/agentmeter-status-0.9.7.vsix) and [verify the file](widgets.md#verify-a-download) against `Companion-SHA256SUMS`, or [build the VSIX](#build-the-vsix).
3. In **Extensions** choose **… → Install from VSIX…** and select the downloaded file. Install locally if VS Code also offers a remote destination. Keep the file intact. You do not need a Marketplace listing.
4. In a trusted desktop window, click **AgentMeter off** and choose **Enable saved readings**. Reading starts only after this choice or after you enable the user setting. The extension does not install the CLI or start a collector.

## Pick a computer

**This computer** means the machine running the VS Code desktop interface. Opening a folder in Remote SSH, WSL or a container keeps that choice. The picker and hover identify a remote workspace separately. For example, to monitor a headless Linux server from a Mac, first verify the server in AgentMeter Fleet on the Mac. In the picker choose **Change computer → Managed computer…** and enter its existing Fleet nickname. The extension reads the report already saved on the Mac.

**All computers** selects Fleet. Only current contributors count toward live totals. A partial report can omit windows or computers. A verified wait count on a partial report can be a lower bound. A missing count appears as a dash. An expired or denied report clears the last live values from both the status bar and the open picker. A selected computer never falls back to local data.

A nickname follows AgentMeter's current resolution of that name. For a stable installation pin, enter `id:` followed by the existing 32 lowercase hexadecimal digits. The local CLI must recognize the installation from enrollment or a verified direct report. The status bar uses the computer's display name. Unknown, revoked or unsupported targets require review in the AgentMeter dashboard.

## Customize

Choose **Customize status bar** to edit the user settings. Each setting begins with `agentmeter.`.

| Setting | Choices |
|---|---|
| `enabled` | Off by default. Turn off to stop reading. |
| `target` | `@local` by default, `@fleet`, a managed nickname or an installation pin. |
| `preset` | `attention`, `quota`, `build`, `local` for local AI, or `fleet` for reporting totals. Presets change the readings while keeping the target. |
| `text` | `headline`, `summary`, `quota`, `waiting`, `busy` or `expired`. The quota option uses the tightest current window returned by the CLI. |
| `color` | `theme`, `mint`, `sky`, `amber` or `violet`. High contrast uses the theme foreground. |
| `interval` | 5–120 seconds, default 15. The expiry time still applies between updates. |

For example, to keep the server's current build headline visible, use these entries in your VS Code **User** settings.

```json
{
  "agentmeter.enabled": true,
  "agentmeter.target": "builder",
  "agentmeter.preset": "build",
  "agentmeter.text": "headline"
}
```

The shared AgentMeter engine selects the metrics and computes the totals. Process transfers on Windows and disk write rates on other systems retain separate labels. AI power is estimated. A percentage below 1% or above 99% keeps a boundary label in the compact quota view. The picker shows reset times in the viewer's time zone. A plan can include a short [runout forecast](plan-forecasts.md) while the matching allowance and estimate are both current.

## Local access and limits

The extension uses the [UI extension host](https://code.visualstudio.com/api/advanced-topics/extension-host) and [application settings](https://code.visualstudio.com/api/references/contribution-points#contributes.configuration). It ignores workspace settings. It does not run in Restricted Mode, a remote extension host, virtual workspaces or a browser. In a trusted, focused editor window it runs one local `agentmeter glance --json --watch` stream with the selected interval, preset and scope. Focus loss, a change of target or turning off readings stops that stream. **Refresh saved readings** restarts it. A missing or unresponsive CLI requires a manual refresh or a return to the window.

There is no PATH search, shell command string or workspace-specified executable. The extension uses these standard locations in order.

| Desktop | Supported installation locations |
|---|---|
| Apple silicon macOS | The helper inside `/Applications/AgentMeter.app`, then the same app in `~/Applications`. |
| Linux x86-64 | The default Homebrew prefix `/home/linuxbrew/.linuxbrew/bin/agentmeter`, then `/usr/local/bin/agentmeter`, `/usr/bin/agentmeter`, or `~/.local/bin/agentmeter`. The desktop and CLI formulas are supported candidates. A standalone AppImage is not a CLI location. |
| Windows x64 | Setup under `AppData\Local\Programs\AgentMeter`, then the standard Scoop `agentmeter` and `kit3713-agentmeter` package locations under the current user's profile. |

Keep one trusted installation. The reader checks the resolved path, including expected Homebrew and Scoop version folders. On macOS and Linux the executable and its immediate folder must belong to the user or root and disallow group and public writes. A custom package prefix, a redirected profile or a link outside the supported layouts may be skipped. Selecting a path does not verify a publisher's signature. Verify the original AgentMeter package before enabling access.

The extension sends no telemetry, starts no network connections, reads no workspace files and requests no private alerts. It cannot grant Fleet access, change a timer or acknowledge an agent. The selected target is a local user preference. Like any status bar, the visible names and totals can appear in screenshots or screen sharing. Choose **Turn off readings** before sharing if needed. Remove the extension in Extensions and clear its user settings to remove a saved pin.

## Build the VSIX

From a trusted checkout with Node.js 22 or newer, use the pinned development dependencies and [VS Code packaging tool](https://code.visualstudio.com/api/working-with-extensions/publishing-extension#packaging-extensions).

```sh
cd Integrations/VSCode
npm ci --ignore-scripts --no-audit --no-fund
npm run package
```

The package task type-checks the TypeScript source, tests synthetic reports and a simulated editor host, checks the package input list and writes the VSIX in that folder. The extension has no third-party runtime dependencies. No command publishes it or installs it in an editor.

For an additional check against a built test CLI, run the following from the repository root after building the extension.

```sh
python3 -B Integrations/VSCode/test/live.py /path/to/test/agentmeter
```

This probe uses an isolated temporary profile with synthetic local, selected-machine and Fleet reports. It checks the live command stream and stale results. It leaves the editor closed. Before distributing, check the status item and picker in a real editor on each target desktop, including Remote SSH, theme changes, disabled reading and focus loss.
