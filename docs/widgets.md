# AgentMeter outside the dashboard

[Install AgentMeter 0.9.7](installation.md) and let it save a reading. The desktop panel and Mac menu bar or Windows and Linux tray come with the app. For an editor, terminal, hardware key or desktop add-on, [choose an optional download](#optional-downloads). The [widget gallery](../website/widgets.html) and images below use synthetic readings.

[![A desktop panel showing the active pin, waiting work, a build and the remaining plan windows](../website/static/widgets/share.png)](../website/static/widgets/panel-four.png)

## Make it yours

| When you want to… | Start here |
| --- | --- |
| Notice a request for input | Pin **Attention**, enable waiting notifications and pick a Dock badge or tray reading. Select a current waiting item to investigate. |
| Check whether a build fits | Pin **Plan limits** and keep the forecast beside the logo. Open the plan to compare the recent rate with the weekly pattern. |
| Find out why the fan is running | Pin **Build**. Look at AI CPU, memory and the child-process rate. Open Storage for longer-term write attribution. |
| Follow inference | Pin **Local AI** for runtimes, local resource use and estimated local watts. An idle runtime alone is insufficient evidence of inference. |
| Keep an eye on a server | Choose its installation and a preset. Select **Fleet** for aggregate coverage. Check the report age before acting. |
| Give a demo | Use **Presentation mode** to hide the app’s small displays. Check any visible dashboard, terminal, capture overlay or third-party widget separately. |

A **source** chooses whose report to use. A **preset** chooses which readings to emphasize. Selecting the Fleet preset on one machine does not enroll or contact any other computer. The CLI and companion surfaces read cached evidence. Adding another display does not launch another collector.

## On a Mac

- For the [Mac desktop widget](apple-widgets.md), open AgentMeter and choose **Settings → Menu bar & widgets → Pinned view**. Enable **Share pinned readings with Apple widgets**. Control-click the desktop, choose **Edit Widgets** and search for **AgentMeter**. WidgetKit support travels inside the widget-enabled Mac app. There is no separate download. Keep the app open for fresh snapshots.
- Click the menu bar item for Quick view. Right-click for layouts, the desktop panel, Presentation mode and customization. Set the regular click to toggle the dashboard if you prefer.
- In Settings, choose your **Pinned computer** and **Preset**. The pin can be independent of the open dashboard. Use the View menu to pin the computer or Fleet selection you’re already inspecting.
- Use **Only the tightest plan** to reclaim space beside the notch. Limit the number of providers, hide selected local providers or switch between the lowest balance, five-hour and seven-day windows.
- Set the panel to a grid, list or compact view, choose a light or dark appearance and decide whether it floats over other windows. The local panel supports custom tiles. Select **Use the pinned preset on this computer** for the same preset presentation you get on managed computers.
- Press **⌘⌥P** with AgentMeter active to toggle Presentation mode. It hides app-managed menu readings, panel and Dock information. WidgetKit receives a request to clear the shared reading, subject to system scheduling. A widget on another display might still show an earlier snapshot until macOS refreshes it.

![The compact Mac menu with four plan logos](../website/static/widgets/menu-four.png)

## On Windows or Linux

Open the tray menu and choose **Widget and tray**. Use **Follow dashboard** for a view that switches when you select another computer, or choose a fixed source. In the display options, adjust the logo palette, percentages, background and preset. **Mirror presets on every display** adds copies of the same report. Shell and compositor rules affect tray availability and window positioning. The panel works independently of tray support.

![A desktop plan view with an optional forecast beside the provider and one balance on each bar](../website/static/widgets/qt-plans.png)

### Save a layout

Save up to eight named layouts per desktop. For example, use a compact view of your laptop’s plan limits for writing, a build view of your workstation for compiling and a Fleet attention view when several agents are running. Switching layouts does not grant access, change a reporter or undo Presentation mode. A missing or replaced pinned machine must be selected again. Layouts stay on the viewer. They are not synchronized between operating systems.

### Read a logo

- Full color means the full allowance remains. The depleted slice starts at twelve o’clock and grows clockwise. Half used removes color from the right half. Zero remaining uses the full monochrome mark.
- **Color to black and white** is the default. Choose grayscale, Mint, Sky, Amber or High contrast. Codex uses cloudy blues, Claude uses coral and Antigravity uses its multicolor palette. The paired Antigravity and Claude mark represents a single shared allowance.
- The fraction is an angle. Logos have irregular silhouettes and transparent areas, so their colored **pixel area** need not equal the allowance. Very small changes can look identical at menu size. Turn on a percentage for exact comparisons.
- A question mark, slash, dash or stale message represents unavailable evidence. It carries no claim about the balance. A partial view can still include individually current readings.
- Logo percentages, values by bars and forecasts can be hidden separately where offered. Screen readers can still announce numerical values. A hidden percentage is a visual preference.

### Ask for an interruption

All routine alerts are optional. Start with waiting alerts. A newly selected pin, an old report, a lost route or incomplete wait coverage should never generate a false arrival.

| Event | What it means |
| --- | --- |
| Waiting | A covered view goes from no confirmed waits to at least one. Waiting banners are at least 15 minutes apart. Choose a reminder every 30 minutes for a continuing wait. Open Activity to investigate. |
| Activity went quiet | Two or more observations span at least a minute of busy work. Then two clear readings at least 15 seconds apart report no busy or waiting agents. A job may have finished, failed or stopped. |
| Watchdog | A named deadline elapsed or sufficient evidence met your condition. Review its state before acknowledging it. |
| Security warning | An independently enabled background watch observed a supported combination of events. The warning is generic. Choose Review for protected details. |

Snooze routine notifications for 15 minutes or one hour. You can also suppress routine alerts while AgentMeter is in front. Mac snooze covers timer banners as well. Qt leaves watchdog alerts independent. A snooze never acknowledges a timer or silences the security monitor. The OS can limit delivery. A widget, browser, terminal or editor does not grant permission to view protected reports.

[Get an alert when quota returns](watchdog-timers.md#let-me-know-when-quota-comes-back) · [Background warnings and review](private-alerts.md) · [CLI and MCP access](agent-access.md) · [Forecast details](plan-forecasts.md)

## Optional downloads

Choose an add-on for the computer where you want to **see** the readings. A headless server can keep its existing collector. To view that server, select its saved Fleet nickname. A panel can only show the reports your viewer already has permission to read.

| Download for 0.9.7 | Setup and requirements |
| --- | --- |
| [Linux panels ZIP](https://github.com/Kit3713/AgentMeter/releases/download/v0.9.7/AgentMeter-0.9.7-Linux-Panels.zip) | [Choose a Linux shell or bar](linux-widgets.md). Extract the outer ZIP first. KRunner and COSMIC require a local build. |
| [Terminal source kit](https://github.com/Kit3713/AgentMeter/releases/download/v0.9.7/agentmeter-terminal.zip) | [Set up tmux, iTerm2, WezTerm, Starship or SketchyBar](terminal-widgets.md) on macOS or Linux. Building the helper requires Go 1.21+. |
| [VS Code extension](https://github.com/Kit3713/AgentMeter/releases/download/v0.9.7/agentmeter-status-0.9.7.vsix) | [Install from VSIX](vscode.md) in desktop VS Code 1.96+ on Apple silicon or x64 Windows or Linux. Enable saved readings in a trusted window. |
| [Rainmeter skin ZIP](https://github.com/Kit3713/AgentMeter/releases/download/v0.9.7/AgentMeter-Rainmeter-0.9.7-x64.zip) | [Load the skin](../Integrations/Windows/Rainmeter/README.md) in Rainmeter 4.5+ on Windows x64. The ZIP includes an executable reader and CLI. |
| [Stream Deck plugin](https://github.com/Kit3713/AgentMeter/releases/download/v0.9.7/io.github.kit3713.agentmeter.streamDeckPlugin) | [Add a key](stream-deck.md) in Stream Deck 7.1+. Requires the signed Mac desktop app or the matching Windows x64 desktop installation. |

### Verify a download

Save [Companion-SHA256SUMS](https://github.com/Kit3713/AgentMeter/releases/download/v0.9.7/Companion-SHA256SUMS) from the [0.9.7 release](https://github.com/Kit3713/AgentMeter/releases/tag/v0.9.7). Before opening or extracting an add-on, find its exact filename in that file. In the download folder, run the command for your system, replacing the sample filename with the one you downloaded.

| System | Example |
| --- | --- |
| macOS | `shasum -a 256 agentmeter-terminal.zip` |
| Linux | `sha256sum AgentMeter-0.9.7-Linux-Panels.zip` |
| Windows PowerShell | `(Get-FileHash -Algorithm SHA256 .\AgentMeter-Rainmeter-0.9.7-x64.zip).Hash` |

Compare all 64 characters, ignoring letter case. If the name is missing or the hashes differ, stop. A match confirms the file agrees with the published checksum. It does not authenticate the publisher.

### Developer integrations

The 0.9.7 downloads exclude the unsigned [PowerToys Dock extension](powertoys.md) and [Windows 11 Widgets Board provider](windows-widgets.md). Both need a trusted Windows publisher for normal installation. For a Windows desktop display today, use the [built-in panel](#on-windows-or-linux) or Rainmeter.

The [Raycast developer extension](../Integrations/Raycast/README.md) runs from a local source checkout on a Mac with Node.js 24, Raycast and the signed AgentMeter app. The development ZIP is for build checks only.

## Use a saved report from the CLI

```sh
agentmeter glance
agentmeter glance --preset quota
agentmeter glance --machine builder --preset build
agentmeter glance --fleet --preset attention --json
agentmeter glance --catalog --json
agentmeter glance --watch --interval 15 --samples 4 --json
```

Replace `builder` with your reporter’s name. For a stable pin use `--machine id:INSTALLATION_ID`. A denied or missing installation cannot silently turn into the viewer’s own readings. These commands never start SSH, index logs or ask providers for a new balance. Refresh through the collector or the authorized Fleet connection if needed.

JSON is schema 1. Check `scope`, `host`, `source`, `state`, `observedAt` and `validUntil` before interpreting values. The deadline is exclusive. Clear a forecast at `forecastUntil` even if another reading remains valid. Keep absent values unknown. An old host can keep historical evidence without contributing to live totals. Windows process transfers and storage writes have separate units and labels. Fleet does not assume that two profiles represent the same allowance.

For a custom bar, choose `--format waybar`, `i3bar`, `polybar` or `genmon`. Use a single `--watch` process for frequent reads. External tools rely on the CLI, so blocking CLI access may also stop these integrations.

[Design research and measurements](desktop-widgets-research.md) · [Fleet permissions](fleet-management.md) · [Measurement audit](measurement-audit.md)
