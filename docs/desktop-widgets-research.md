# Making AgentMeter useful with the dashboard closed

Research and engineering notes for the 0.9.7 development build · [Using the widgets](widgets.md) · [Forecast evaluation](plan-forecasts.md) · [Warning behavior](security-0.9.7.md)

**The most useful small display answers one question at a time.** When a terminal needs a decision, a waiting count matters. While a compiler is running, the child-write rate is more useful. When a plan is nearly spent, the deadline and sustainable pace matter more than another copy of the balance. The source, preset and saved layout are separate choices for this reason.

![Example local plan panel, colored provider logos, balances and forecasts on synthetic data](../website/static/widgets/panel-four.png)

## How we chose the changes

This is a qualitative review. We compared existing tools, user reports and platform documentation. We checked assumptions against AgentMeter’s actual menu and panel renderers, cached CLI calls and synthetic multi-computer histories. An issue describes a specific experience. It does not establish prevalence. A competing project may have addressed an issue since the report. The measurements here establish behavior on fixtures, not a claim about every computer.

### An interruption should have a reason

| Evidence | Design decision | What remains uncertain |
| --- | --- | --- |
| Users describe missing approval requests while switching between terminals in [Claude Code](https://www.reddit.com/r/ClaudeCode/comments/1ulesez) and [Codex](https://www.reddit.com/r/codex/comments/1rsvdxc). An [accessibility report](https://github.com/anthropics/claude-code/issues/51941) asks for visible and audible cues. | Put waiting before throughput in Attention. Offer opt-in waiting alerts, an open action where supported, a recognizable shape and text. Keep names and prompt contents out of banners. | A process alone cannot tell us what the agent wants. Waiting coverage must be current. There is no guaranteed cross-app jump into an exact terminal. |
| A [request for separate notification settings](https://github.com/anthropics/claude-code/issues/62538) describes repeated interruption after a user has already reviewed a turn. | Waiting and sustained activity falling quiet are independent choices. Suppress routine banners while AgentMeter is active, snooze briefly, or use Presentation mode. | AgentMeter cannot infer which other editor the user is watching. An empty busy count cannot establish successful execution. |
| [Codex users asked for a Dock cue](https://github.com/openai/codex/issues/13629). A [quota monitor request](https://github.com/steipete/CodexBar/issues/263) asks when they can work again. | Offer a persistent badge and configurable remaining-allowance watch. Keep the scheduled reset visible, including when the window is empty. | A predicted timestamp does not prove that the service granted more capacity. Require a new balance for a quota alert. |
| [Apple](https://developer.apple.com/design/human-interface-guidelines/notifications), [Microsoft](https://learn.microsoft.com/windows/apps/develop/notifications/app-notifications/app-notifications-ux-guidance) and [GNOME](https://developer.gnome.org/hig/patterns/feedback/notifications.html) describe notification design. The [desktop protocol](https://specifications.freedesktop.org/notification/latest/ar01s09.html) leaves support for actions to the recipient. | Treat system banners as an optional delivery method. The dashboard keeps pending warnings. A click is an explicit navigation request. Opening protected evidence still requires local verification. | Focus, OS settings, remote sessions and the desktop shell can suppress or defer a banner. |

Research on [interrupted work](https://ics.uci.edu/~gmark/chi08-mark.pdf?os=a#page=1) found costs to the people doing the switching. A [phone notification experiment](https://www.sciencedirect.com/science/article/pii/S0747563219302596) found that batching could help and that the schedule mattered. Neither study establishes an optimal timer for AI development. The current one-minute activity threshold, second clear observation 15 seconds later and optional snooze choices are engineering decisions. They can be evaluated independently from security warnings.

### Give every square millimeter a job

[Stats](https://github.com/exelban/stats) and [iStat Menus](https://bjango.com/help/istatmenus7/combined/) offer helpful precedents for configurable meters and combining related readings. [CodexBar](https://github.com/steipete/CodexBar/blob/main/docs/ui.md) shows the value of provider-specific menu views. [KDE AI Usage](https://github.com/burakgon/ai-usage-kde-widget) and [KVitals](https://github.com/yassine20011/kvitals) illustrate what a native Plasma presentation can do. [llmtop](https://github.com/juliantsu/llmtop) makes a case for keeping local inference visible near the terminal. AgentMeter’s opportunity is to carry the same account, child-process and Fleet evidence through these surfaces.

- **Crowded displays.** A [spacing request in Stats](https://github.com/exelban/stats/issues/3148) and a [report about inactive displays](https://github.com/steipete/CodexBar/issues/2190) point to different needs. Offer a compact, tightest-plan mark on the laptop, a fuller desktop panel and optional copies of the Qt preset on other displays. [PowerToys users also asked for auto-hide](https://github.com/microsoft/PowerToys/issues/46478). The host shell owns its Dock and hiding behavior.
- **Information lost to color.** [Visualization work on smartwatches](https://pubmed.ncbi.nlm.nih.gov/30138911/) compared rapid judgments using bar, donut and radial charts. A provider silhouette is a different stimulus. We use it as a rough cue, offer optional percentages and keep linear bars for side-by-side comparisons. Text, state icons, contrast options and accessible descriptions follow [WCAG’s use-of-color principle](https://www.w3.org/TR/WCAG22/). A complete accessibility conformance audit is outside this test.
- **Trustworthy freshness.** Reports of a [menu disagreeing with its dropdown](https://github.com/steipete/CodexBar/issues/2283), [stale widget totals](https://github.com/steipete/CodexBar/issues/1964) and [missing reset context](https://github.com/steipete/CodexBar/issues/2028) guided the shared cutoff rules. The source time remains the original observation. Opening a view must never make an old number current. When a balance expires, consumers need to clear it even if the collector is no longer reachable.
- **Personalization without changing authority.** Save up to eight display arrangements per viewer. Use metric names internally so different native slot orders do not remap a selection. A layout cannot enable privileges, turn off a warning, publish an Apple snapshot without permission or grant a new machine access. Presentation mode is an independent switch.

## The platform determines the right surface

| Environment | Reasoning | Implementation and checks |
| --- | --- | --- |
| Mac desktop | Apple describes a typical frequently viewed widget budget of [40–70 refreshes per day](https://developer.apple.com/documentation/widgetkit/keeping-a-widget-up-to-date/). That rate cannot promise second-by-second state. [WidgetKit](https://developer.apple.com/documentation/widgetkit/developing-a-widgetkit-strategy/) separates passive snapshots from active sessions. | Frequent readings use the menu, popover, panel and Dock. The [optional Apple extension](apple-widgets.md) shares a bounded snapshot and supports per-widget styling, a pause control and a short Live Activity where available. Device registration and runtime approval remain separate. |
| Windows | The [Command Palette Dock](https://learn.microsoft.com/en-us/windows/powertoys/command-palette/adding-dock-support) hosts live extension items. The [Widgets Board](https://learn.microsoft.com/en-us/windows/apps/develop/widgets/widget-service-providers) hosts cards through a separate provider. | The Qt tray and panel ship in the desktop source. [PowerToys](powertoys.md), [Widgets](windows-widgets.md) and [Rainmeter](../Integrations/Windows/Rainmeter/README.md) have distinct build and distribution paths. Do not install untrusted signing certificates. |
| Linux | Plasma supports [compact and full widgets](https://develop.kde.org/docs/plasma/widget/properties/), [settings](https://develop.kde.org/docs/plasma/widget/configuration/) and [testing outside a desktop](https://develop.kde.org/docs/plasma/widget/testing/). GNOME has its own [extension rules](https://gjs.guide/extensions/review-guidelines/review-guidelines.html). [Qt](https://doc.qt.io/qt-6/application-windows.html) documents Wayland positioning limits. | [Local add-ons](linux-widgets.md) target Plasma, KRunner, GNOME Shell, Cinnamon, COSMIC, Quickshell and four bar formats. Syntax, offscreen rendering and private-bus tests have different scopes. We do not claim a GNOME store listing or host-controlled window placement. |
| Editors and terminals | [VS Code](https://code.visualstudio.com/api/ux-guidelines/status-bar) recommends compact status items. [tmux](https://github.com/tmux/tmux/blob/master/tmux.1), [WezTerm](https://wezterm.org/config/lua/window-events/update-status.html) and [iTerm2](https://iterm2.com/python-api/examples/statusbar.html) can host small readings. [Stream Deck](https://docs.elgato.com/streamdeck/sdk/guides/keys/) has key displays. | Offer [VS Code](vscode.md), [Raycast](../Integrations/Raycast/README.md), [terminal integrations](terminal-widgets.md) and [Stream Deck](stream-deck.md) as separate choices. A pin is read-only. Each surface can lose access independently. |

### Keep interruptions and private review separate

The app can observe configured categories in the background. Brief matching activity can produce a generic warning even if the dashboard is closed. A desktop can retain a reminder for a disconnected reporter. The supported watch stores bounded categories and times in memory, not a recording of a whole session. A reboot, expired grant or stopped collector can end coverage. [Security notes](security-0.9.7.md) explain which signals exist, how long they last, what can be missed and the separate permission for remote notices.

The [interface access policy](agent-access.md) lets users restrict automated readers and record category-level activity without collecting questions, labels or tool output. User-level filesystem permissions help separate OS accounts. Windows account protection does not isolate programs running under the same user. The design avoids a new password prompt for every dashboard refresh.


## What we measured

### Quota art

For a reported remaining percentage `p`, the depleted sector is `2π × (100 − p) / 100` radians clockwise from 12 o’clock. This leaves the other sector colored. A split icon uses a single angle and a single scale. Zero, full, missing and stale are separate inputs. At a menu size it is physically impossible to resolve every fractional percentage point. A bar or number is available for fine comparisons.

The [pixel tests](../Tests/Portable/WidgetPresentationTests.swift) assemble a separate quadrant oracle at 12, 18, 24 and 48 pixels. At 25%, 50% and 75% used, each quadrant must match the corresponding pixels in a separately rendered empty or full icon. The tests check five artwork choices in both background modes, monochrome channels, unchanged transparency, and the exact left and right halves of paired artwork in six palettes. These are raster geometry tests. They cannot establish color recognition or ease of use. The artwork and its license are [in the repository](../Logos/LICENSE).

### Repeated reads

The [benchmark](../Tests/glance_benchmark.py) creates one temporary local profile and one synthetic Windows report. It warms the executable once, reads a Fleet summary 20 times through separate processes, then reads 20 summaries through one one-second subscription. It verifies the busy and waiting totals on every call, then checks the bytes and modification times of the saved data files. It never polls a real reporter.

| Observation on an Apple silicon development Mac | Measurement |
| --- | ---: |
| Median elapsed time of one new process | 12.36 ms |
| Sum of child user and system CPU time, 20 launches | 184.07 ms |
| Child CPU time for one 20-reading subscription | 52.05 ms |
| Wall time of that subscription, including 19 waits | 19.19 seconds |
| Changed files in the saved-data directory | 0 |

For this run, `100 × (1 − 52.048 / 184.072) = 71.72%` less CLI CPU time. This compares repeated launches with a shared reader under the synthetic load. It excludes GUI rendering, the collector, remote network traffic, shell overhead, file metadata outside the fixture and other processes. The launches run back to back while the subscription waits. The result is neither a battery-saving estimate nor a physical disk-write measurement. Scheduling, CPU speed, installation, cache warmth and report size can change the result.

The same benchmark on the Qt CLI in a CPU-limited x86-64 Ubuntu test container used 413.70 ms for separate launches and 69.86 ms for one stream, a reduction of 83.11% within that run. The 20 reads spanned 19.07 seconds with the stream. Do not compare the absolute timings between the Mac and the container. The environments and executable hosts differ.

In a separate [terminal test](../Integrations/Terminal/check.py) in an isolated x86-64 Ubuntu 24.04 environment, 33 requests shared one simulated CLI process. On 20 warm client starts the median was 1.80 ms and the 95th percentile was 2.05 ms. This measures the terminal helper with an invented report. It cannot be directly compared with the Mac CLI experiment.

```sh
swift build -c release --product agentmeter
python3 -IB Tests/glance_benchmark.py .build/release/agentmeter
python3 -IB Tests/glance.py .build/release/agentmeter
swift test --filter 'WidgetPresentationTests|GlanceTests|GuardBackgroundTests'
```

### What would change our choices?

Measure false arrivals separately from missed waits, and record how often a second alert repeats a known state. Compare time to identify the correct host with and without a pinned label. Test color-only, monochrome and high-contrast marks at the actual pixel size, in inactive menu bars and with a screen reader. Compare a quota forecast to the scheduled reset and the actual observation bracket, including early provider changes. Use consented sessions or synthetic profiles. AgentMeter has no automatic telemetry experiment.
