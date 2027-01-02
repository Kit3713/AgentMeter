# Use the dashboard and command line

[AgentMeter](../README.md) · [Guides](../README.md#guides) · [How we measure](measurement-audit.md)

Start with a task below, then jump to the [eight sections](#dashboard-and-command-line) or read the [CLI reference for agents](agent-cli.md).

## What to check before the next build

- **Will my plan last?** Choose a plan to compare [recent pace and your usual week](plan-forecasts.md). See which window could interrupt the build first. Open **History & changes** to see which models and sessions were active between two readings.
- **What needs attention?** Look for verified Claude waits or create [watchdog timers](watchdog-timers.md) in the app, CLI or [Claude Code and Codex plugins](agent-plugins.md).
- **Where did the work happen?** Choose a machine in the sidebar. [Day history](day-history.md) compares dates and weekdays on that computer or across Fleet. [Headless reporters](fleet-dashboard.md) can show host load and supported AI services even when the reporting user has no active agent.
- **What did the build leave behind?** Compare [retained files](storage-folders.md) with writes by compilers and other children. Check [estimated power](power.md), covered energy and a [monthly energy budget](finance.md).
- **How do I review a CLI-only server?** Use the shield or **Security** button beside that computer in **Fleet → Machines**, then choose [Private alerts](private-alerts.md). The Fleet overview never displays notice categories. Opening the page does not start a watch or grant access.
- **What did an AI app do?** Open [Security & Privacy](security-0.9.5.md). Compare recorded requests and child processes with saved settings and OS permissions. Read [what the evidence can tell you](ai-privacy-research.md).
- **Is this environment current?** Check [System & drivers](developer-system.md), compare installed versions in [Update Center](verified-updates.md) and review the matching package.

Read the [community research behind 0.9.0](usage-research-0.9.md), the [0.9.1 power checks on three platforms](verification-0.9.1.md) and the [Fleet connection evaluation](fleet-transport-research.md).

## While the dashboard is closed

In the 0.9.7 preview, keep the app running and select a [pinned view](widgets.md). Choose **Build** to follow a compiler, **Plan limits** for allowance and time estimates or **Attention** for waiting agents. Your panel can display a different computer from the open dashboard.

Check an allowance with `agentmeter glance --preset quota`. Use `--machine builder` to read the latest permitted report for that machine or `--fleet` for the aggregate. A [remaining-allowance rule](watchdog-timers.md#let-me-know-when-quota-comes-back) waits for an observed balance. [Private warnings](private-alerts.md) have a separate opt-in and never send evidence to the menu or a CLI reader.

## Trace a build

In the [synthetic build test](../Tests/storage.py), a coding agent writes 24 GB and its compiler writes 1,176 GB across eight builds. The child accounts for 98% of the observed 1,200 GB. Only 24 minutes were observed that day. This cannot tell you how many files survived, how many bytes reached flash, or what happened during the missing hours.

To investigate a change in space, use **Storage → AI tool folders → Details → Explore writers**. This selects complete samples between the two inventory scans.

In **Storage → Overview**, select a spike, open **Explore** and group by **Process chain**. Choose **Show runs** to distinguish a single large build from repeated builds. Use **Build folders** to measure space before and after a build. Files that get overwritten can cause heavy writes with little change in disk usage.

```sh
agentmeter storage --since 7d --compact --json
agentmeter storage writers --since 7d --by chain --labels --json
agentmeter manage inspect studio storage writers --since 7d --by chain --source cached --json
```

Use `--labels` to see tool names privately on this computer. Omit it before sharing output. Replace `studio` with an enrolled alias. The last command reads a previously authorized report. [Request a live report](storage.md#inspect-a-managed-machine) when you need current data. Check the report's coverage before comparing it with [disk activity](storage-audit.md) or [drive health](storage-health.md).

<details>
<summary>View a sample Storage report</summary>

![Sample report comparing host writes, tool folder growth, compiler activity and drive health](../Desktop/screenshots/windows-storage.png)

*The same synthetic workload runs across clients. Windows process transfers can include network traffic. A short disk check can separately measure completed disk requests.*

</details>

## Explore a model

Select **Compare with** to see two models over the same interval. Check reporting counts for each measurement. [Compare models in the dashboard or CLI](../METRICS.md#compare-two-models).

Open a provider in the sidebar and select **Models**. Choose a model to compare request sizes, cache reads, output and latency. Switch between record counts and token volume to spot costly long inputs. The [measurement guide](../METRICS.md#model-profiles) explains how to interpret output per second, reporting coverage and local inference speed.

## Dashboard and command line

Use the same commands on all three platforms. With the dashboard closed, check `agentmeter index preview --json` and run `agentmeter index update --json` to import new records. See [archive migration, backups and recovery](history.md) before changing retention.

Press ⌘1 through ⌘8 on Mac or Ctrl+1 through Ctrl+8 on Windows and Linux. Each shortcut opens the first view in that section. Move between views with `⌘⇧[` and `⌘⇧]` on Mac or `Ctrl+Shift+[` and `Ctrl+Shift+]` in Qt.

| Key | Section | Views | Terminal example |
|---|---|---|---|
| 1 | Activity | Agents, [Execution tree](execution.md), [Day history](day-history.md), [Timers](watchdog-timers.md) | `agentmeter days --days 28 --json` |
| 2 | Usage | History, [Analytics](analytics.md), [Quotas](quotas.md), [Costs](finance.md) | `agentmeter analytics --since 7d --by day --compare --heatmap --json` |
| 3 | Performance | Performance, [Power](power.md) | `agentmeter power --since 1h --json` |
| 4 | [Storage](storage.md) | Overview, Live I/O | `agentmeter storage --since 7d --json` |
| 5 | Local AI | Overview, [Model lab](laboratory.md) | `agentmeter lab --since 24h --details --json` |
| 6 | Fleet | [All machines](fleet-dashboard.md), [Connections](../FLEET.md), [Management](fleet-management.md) | `agentmeter manage list --dashboard --json` |
| 7 | Diagnostics | [Overview and incidents](diagnostics.md), [Update Center](verified-updates.md), [System & drivers](developer-system.md) | `agentmeter doctor` |
| 8 | [Security & Privacy](security-0.9.5.md) | [App access](ai-privacy.md), changes and [monitoring coverage](behavior-monitoring.md) | `agentmeter privacy --watch` |

The examples below use the native macOS app. For Qt, see [Windows and Linux CLI examples](../Desktop/README.md#agent-queries) and [platform differences](../Desktop/README.md#platform-differences).

| What are you trying to find? | Dashboard | Terminal |
|---|---|---|
| Which tool is slowing down my Mac? | Performance → Tools → Freeze | `agentmeter brief` |
| Which jobs are running beneath an AI client? | Performance → Tree → select a row | `agentmeter impact --tree --limit 30 --json` |
| What was happening at a CPU peak? | Performance → click a sample | `agentmeter impact --since 1h --json` then `agentmeter impact --at UNIX --json` |
| Which host has the highest AI write rate? | Fleet → Machines → Connections → Highest AI write rate | `agentmeter machines --compact` |
| Which session used the most new tokens? | Activity → Agents → 15m uncached | `agentmeter query --since 15m --by session --metric uncached --limit 3` |
| What is a local model server using? | Local AI → Overview | `agentmeter impact --scope local --by provider` |
| What would local tokens cost at API rates? | Local AI → Overview | `agentmeter savings` |
| What would paid usage cost at API rates? | Usage → History → Cost | `agentmeter query --by provider-model --details --json` |
| What is happening on my other machines? | Fleet → Machines | `agentmeter machines --json` |
| How much is billed or estimated? | Usage → Costs | `agentmeter finance --by provider --json` |

On macOS, click a point in **Performance** or **Storage → Live I/O** to inspect its measurements and the three models with the most recorded tokens during that interval. The latest 60 process snapshots received by the dashboard stay in memory. Older samples have aggregate data only. A matching time does not prove that a model caused a CPU or disk spike. [Read about attribution and CLI filters](../METRICS.md#investigating-a-spike).

**Usage sources** include Codex, Claude Code, Antigravity, Grok and compatible JSONL records. **Runtime detection** is independent of provider quotas and token logs.

Open **Settings → Appearance** on any desktop. Pick four Agents metrics, choose which charts to show, change accent and spacing, and preview the widget in Grid, List or Compact layouts. Reset appearance leaves saved connections, prices and usage alone. On Windows and Linux, **Widget and tray** configures four readings per surface and a dial or live percentage icon. The available tray depends on the desktop.

**Activity → Agents** distinguishes busy sessions, terminal jobs and recent subagents. An estimate can include overlapping signals and is not a process count. **Usage → Quotas** combines usage, pace, forecast and API-equivalent cost. Choose a provider for its own numbers. Missing quota reports stay unknown. Both dashboards can include linked child processes in CPU, memory and I/O. A platform that cannot measure a counter can show a dash. Qt live traffic uses today’s index, so a full prior hour may be unavailable near midnight. The native Mac chart spans 24 hours.

On macOS, customize **Settings → Menu bar & widgets**. Choose providers, the maximum number to show, percentages, a quota palette, two menu readings and four desktop readings. Right-click the menu bar for quick actions and saved layouts. Hiding a logo or switching to Presentation mode leaves the collector running.

**Settings → API prices** lists offline text token rates. Choose a model to edit its input, cached input, output, cache-write rates and long-input thresholds. Add a custom model ID or restore its default. Reopen AgentMeter and any long-running reporters to recalculate. New CLI queries read changes immediately. Run `agentmeter prices --json` to inspect the catalog. Qt uses **Settings → Sources and pricing → API prices…** and `--prices`.

In **Usage → History**, choose the scope and model. Choose a measure in **Chart & rank**, hover for exact values and select a bar to inspect just that time interval. **Full range** returns to the original dates. Switch between Providers, Accounts, Models, Sessions and Days. Expand a row to see field coverage. **Pace** compares occupied clock minutes, busiest minutes and gaps. **Mix** compares input, output, reasoning and cache creation. The [measurement notes](../METRICS.md) describe units and missing fields.

In **Activity → Agents**, select a session to see the evidence for its state, elapsed busy time if known, a 30-minute chart and model mix over the latest 15 minutes. A context capacity describes the model limit, not a measure of current occupancy. Process IDs are shown only when a matching Claude status supplied a live PID.

## Read the dashboard

Switch to AgentMeter with the Dock or ⌘Tab. Click the Dock icon to restore the dashboard. Press ⌘1 to open Activity or ⌘F to find a session. The menu bar rings also toggle the window. ⌘, opens Settings. Closing the window (⌘W) keeps monitoring active. Quit with ⌘Q or the sidebar power button.

- **Activity → Agents** compares each session’s last 15 minutes with the previous 15 minutes. Search by model, source or abbreviated session ID. Click a row to see the breakdown. Recent means activity in the last two minutes. Busy requires a provider signal.
- **Performance** ranks AI processes by CPU, physical footprint, read rate, write rate or GPU time. Select a client to inspect its processes. Freeze the display to inspect a changing list while collection continues. Click a process to see the observed parent chain and measured data. The headline, chart and rows all use total CPU capacity. Seven cores busy for a full sample on an 18-core machine is 38.9%. This measures CPU time, with each logical core weighted equally. The CPU bar splits direct clients, tools and an estimated remainder of system load. Filter by name or PID, or choose Direct or Tools to narrow the table. The selection summary covers matches. The charts cover the entire monitored set.
- **Storage → Overview** tracks [writes, folder growth and drive health](storage.md). Select a spike to see which tools wrote during that interval. Check **Storage → Live I/O** for the current process tree. An agent can launch a shell that starts a compiler. Its writes count once under child processes. **Measure AI data** shows how much space known AI tool folders occupy. A project's growth and an SSD's wear cannot be assigned to a process from timing alone.
- **Diagnostics → Overview** flags resource thresholds, sustained busy signals without usage, large changes in token consumption, stale data and quota risks. The monitor reports its own load separately.
- **Usage → History** supports today, seven days, current calendar month, trailing 30 days, all indexed history and custom inclusive dates. Hover over a chart or switch the table between providers, accounts, models, sessions and days. Short ranges support minute-level detail.
- **Usage → Quotas** shows available five-hour and weekly windows. Gray means unknown. The menu uses the lowest fresh balance. Next-hour projections use the last 60 completed minutes. [Run-out estimates](plan-forecasts.md) use changes in each window's own balance and adapt to observed resets.
- **Desktop panel** is an optional small view of limits, tokens, active agents, estimated API cost of local usage and machines. Turn it on in **Settings → Dashboard** or with **Window → Show or Hide Desktop Panel**. It sits under ordinary windows on every Space. Drag it to move it. It returns to that display after a restart and waits on the main display while that one is disconnected. Double-click it to open the dashboard and right-click it to choose sections or float it above windows. **Save PNG snapshot**, in the same menu and in the Window menu, writes the panel to `Pictures/AgentMeter`. The panel and its snapshots show session titles, which you can switch off there. To see live tokens per second, the model and the graphics temperature of local machines, enter the address of an [AI speed monitor](https://github.com/abc3-Mac/ai-speed-monitor) you run in **Settings → Dashboard**. AgentMeter then reads that address every few seconds while the panel is in view. It sends no usage data, and without an address it makes no such requests. The panel updates while AgentMeter runs.
- **Settings** lets you choose the startup page, live window (5–60 minutes), CPU chart and cores column. It adjusts sampling from 3 to 30 seconds, thresholds, source folders, menu rings, child attribution, additional executable names and Antigravity polling. Automatic monitoring is read-only. It never terminates your agents.

### What can be attributed

A local process and a model session are different identities. Multiple sessions can share one desktop app. AgentMeter matches same-user client executable names and follows live parent PIDs to the closest recognized client. This includes interface overhead and can include manually started terminals and builds. Turn off child attribution to isolate direct client counters. Short-lived jobs, detached processes, remote work, processes hidden by macOS and generic runtimes may be missed. Other user processes are reported as an aggregate only. The app does not read command arguments. No process is assigned to a session based on timing alone.

The first import reads available logs in background batches. Reports marked partial may change during indexing. The index saves event counters and file positions together, so restarts can resume. Machine history begins with monitoring and stores approximately one-minute summaries. Live charts cover up to an hour in the current run. Long gaps break live chart lines. In history the cards give peaks of observed samples, and charts show interval-average CPU and end-of-interval memory. Totals are observed values only.
