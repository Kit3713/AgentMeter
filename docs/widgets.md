# AgentMeter outside the dashboard

**0.9.7 development build.** The desktop panel, menu bar and tray work with the desktop app. Other integrations require setup in their host apps. The [widget gallery](../website/widgets.html) and images below use synthetic readings.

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

## Optional integrations

| Surface | What to expect |
| --- | --- |
| [Apple widgets, Control Center and Live Activities](apple-widgets.md) | Opt in to a shared snapshot on a widget-enabled Mac. Customize each copy. Availability depends on macOS and release signing. |
| [Plasma 6, KRunner, GNOME, Cinnamon, COSMIC and Quickshell](linux-widgets.md) | Native shell or panel views, plus examples for Waybar, i3bar, Polybar and Xfce. These are separate local add-ons. |
| [PowerToys Command Palette and Dock](powertoys.md) | Two Dock views and search. The MSIX is a developer build pending trusted distribution. |
| [Windows Widgets](windows-widgets.md) | Saved summary and quota cards. Packaging and activation require Windows support and a trusted publisher. |
| [Rainmeter](../Integrations/Windows/Rainmeter/README.md) | A Windows skin with local, selected-computer and Fleet modes. |
| [VS Code](vscode.md) and [Raycast](../Integrations/Raycast/README.md) | A status item and detailed picker or a searchable menu. Local development packages only. |
| [tmux, iTerm2, WezTerm, Starship and SketchyBar](terminal-widgets.md) | An optional helper shares a stream among compatible macOS and Linux clients. |
| [Stream Deck](stream-deck.md) | One key can show an attention state, allowance or build reading. Device operation needs a separate check. |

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
