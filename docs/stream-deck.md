# AgentMeter on Stream Deck

Put **AI memory** for your build server, **Estimated time left** on a plan and **Waiting** across your Fleet on three adjacent keys. Each key has its own settings. No Elgato Marketplace listing is required.

## Add a key

Use **Stream Deck 7.1 or later** and the [AgentMeter desktop app](installation.md) on the computer connected to the device. The plugin needs a verified desktop installation even if every key points to a server.

| Computer running Stream Deck | AgentMeter installation |
| --- | --- |
| Apple silicon Mac, macOS 14+ | The signed AgentMeter.app in Applications or your own Applications folder |
| Windows 10 or 11 x64 | The matching 0.9.7 desktop app in the default per-user Setup location or the full Scoop `agentmeter` package. The CLI-only `kit3713-agentmeter` package lacks the required desktop libraries. |

1. Open AgentMeter and let it save a reading. For a managed computer, [set up Fleet](../FLEET.md) first. A remote Linux server can keep its headless collector.
2. Download [io.github.kit3713.agentmeter.streamDeckPlugin](https://github.com/Kit3713/AgentMeter/releases/download/v0.9.7/io.github.kit3713.agentmeter.streamDeckPlugin) and [verify the file](widgets.md#verify-a-download) against `Companion-SHA256SUMS`. Open the file and confirm installation in Stream Deck.
3. Drag **AgentMeter → AgentMeter reading** onto a key. In the property inspector choose **This computer**, **Managed computer** or **Fleet**. For one machine, enter its saved nickname. It can contain up to 32 ASCII letters, numbers, underscores or hyphens and starts with a letter or number.
4. Choose a preset, reading and press action. Select **Apply to key**. Use the inspector's text readout for the full machine and plan labels, source, coverage, age and value. The device can truncate long labels.

The SDK checks use a simulated host. Confirm the key layout and presses on your device. If a Windows upgrade leaves the key showing **Check app**, install the matching plugin for that desktop release.

| Preset | Useful choices |
| --- | --- |
| Needs attention | Verified waits, busy agents, active or expired timers, next timer |
| Plan limits | Remaining allowance, estimated time left, reset of the lowest remaining allowance |
| Build activity | AI CPU, memory, process I/O, child I/O, system power or estimated AI power |
| Local AI | Runtimes, CPU, memory, estimated power or tokens |
| Fleet coverage | Computers reporting, total computers, waits, busy agents, expired timers or estimated AI power |

**Fleet coverage** is a preset. The separate computer selector determines the scope. To see how many machines report for the entire Fleet, choose **Fleet** as the computer. For one headless reporter, choose **Managed computer**. Missing data stays unavailable. Older or restricted reporters can supply fewer fields. Windows process transfers can include file, network and device I/O. See [measurement limits](measurement-audit.md).

**Press actions** can reread the saved cache, cycle the presets on the same computer or do nothing. Cycling selects the automatic reading of the next preset and preserves the plan filters. A press never contacts a provider or remote machine, acknowledges a timer, runs a build or modifies a grant.

## Read the key

- **C** means a cached view. **P** flags partial coverage. The header shows the scope and age at the last update in seconds or minutes. **Seen waits** counts only the verified waits when complete wait coverage is missing.
- For allowance and forecast keys, select a provider or time window to filter the engine's list. The key takes the lowest remaining match. The inspector identifies the plan and, for Fleet, its reporting computer. The reset reading follows the lowest allowance across the selected scope.
- Each logo loses color clockwise from twelve o'clock. The colored fraction and bar show remaining allowance. The artwork uses whole percentage points, reserving the endpoints for exactly empty and full. The split Antigravity and Claude logo represents one balance. **!** marks 10% or less. Select **High contrast** or keep the numeric percentage visible when color is hard to distinguish.
- **No ETA** means there is no current forecast. **Reset likely** means the plan is likely to reset before exhaustion. A time prefixed by **≈** is the engine's estimate. The inspector includes the full forecast and reset time. Local inference can legitimately have no plan.
- **Expired**, **Denied** and **No data** replace old readings. Check the collector, cache age and existing Fleet permissions in AgentMeter. **Settings** means the selection is invalid. **Check app** means the installed reader could not be verified.

## What it runs

Visible keys sharing a computer and preset share one local `agentmeter glance --json --watch` stream, refreshed every 15 seconds. The limit is eight concurrent selections. Hide an unused key and reapply a selection if you hit the limit. An expired window is cleared even if the reader stalls. Closing the last key for a selection stops its reader. Stream Deck controls key visibility, device text layout and when the plugin runs.

The plugin uses only saved reports in the standard profile. It accepts no executable path or shell command. It connects to Stream Deck over its local WebSocket, without a separate listener, telemetry or runtime downloads. The host retains key preferences, including a chosen nickname. People can see readings on the device or in the editor, so check profiles before sharing them.

- **Mac** uses the CLI inside AgentMeter.app in your Applications folder or the system Applications folder. It checks the app identifier, app signature and helper signature against AgentMeter's Developer ID team. Compatible signed upgrades can continue to work.
- **Windows** uses the normal per-user Setup location or a version directory behind the standard per-user Scoop `current` link. The CLI and top-level DLLs must match the release hashes built into the plugin. Use the plugin built with your Windows installer, including after an upgrade. Custom locations, standalone command shims and modified libraries are unsupported. These checks depend on a trusted plugin and user account.

To remove it, delete the keys and uninstall **AgentMeter** from Stream Deck's plugin settings. The main app and its Fleet permissions stay in place.

## Build and check

Use Node.js 24, npm and Clang with the platform C toolchain. From the repository root, install the locked build tools and run isolated tests. These exercise the Elgato SDK against a simulated host and test the inspector, artwork, installation checks, Fleet scope, expiry, revocation and reader sharing. They require no Stream Deck client or installed AgentMeter.

~~~sh
npm ci --prefix Integrations/StreamDeck --ignore-scripts --no-fund --no-audit
npm test --prefix Integrations/StreamDeck
~~~

For a Mac-only package, run the following with a fresh output directory.

~~~sh
npm run build --prefix Integrations/StreamDeck -- --output ./dist
~~~

For the combined Mac and Windows package, run after [Windows packaging](../Packaging/Qt/windows.ps1) on the same trusted worker. Keep `AgentMeter-CLI` and `qt-stage` side by side in the checkout. The build hashes both directories' relevant release files. No AgentMeter executable is embedded in the plugin.

~~~powershell
npm run build --prefix Integrations/StreamDeck -- --windows-stage "$env:GITHUB_WORKSPACE/AgentMeter-CLI" --output "$env:RUNNER_TEMP/streamdeck"
~~~

The script builds a temporary C renderer, checks the logo data, bundles the SDK and inspector, runs Elgato's validator and [pack command](https://docs.elgato.com/streamdeck/cli/commands/pack/), then emits the plugin and a checksum. It does not install, sign or submit the plugin. Before distribution, verify real key layout and activation in Stream Deck, profile changes, sleep, app upgrades, managed access expiry and removal on each supported OS. The simulated host cannot establish device behavior.

[Source](../Integrations/StreamDeck) · [Elgato key reference](https://docs.elgato.com/streamdeck/sdk/guides/keys/) · [Property inspector protocol](https://docs.elgato.com/streamdeck/sdk/references/websocket/ui/)
