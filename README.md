# AgentMeter · Task Manager for AI

Find the AI sessions consuming tokens and the clients and child tools using your Mac. AgentMeter is a native macOS menu bar app with a local, read-only reporting CLI for agents. No AI inference is required.

[Download the latest release](https://github.com/Kit3713/AgentMeter/releases/latest) · [Release notes](CHANGELOG.md) · [Contributing](CONTRIBUTING.md) · [MIT](LICENSE)

| <img src="Logos/codex.svg" width="24" alt=""> Codex | <img src="Logos/claude.svg" width="24" alt=""> Claude Code | <img src="Logos/antigravity.svg" width="24" alt=""> <img src="Logos/gemini.svg" width="24" alt=""> Antigravity Gemini | <img src="Logos/antigravity.svg" width="24" alt=""> <img src="Logos/claude.svg" width="24" alt=""> Antigravity Claude/GPT |
|---|---|---|---|
| CX | CC | AGG | AGC |

## Get started

Download the Apple silicon ZIP and SHA256SUMS from Releases. From the download directory, run `shasum -a 256 -c SHA256SUMS`. Expand the ZIP and move AgentMeter.app to `~/Applications` before opening it. The app targets macOS 14 or newer. The binary is ad hoc signed and has no Apple notarization. If macOS blocks it, build locally from the reviewed source.

```sh
git clone --branch v0.2.0 --depth 1 https://github.com/Kit3713/AgentMeter.git
cd AgentMeter
bash test.sh
bash build.sh
mkdir -p ~/Applications
ditto AgentMeter.app ~/Applications/AgentMeter.app
open ~/Applications/AgentMeter.app
```

Use a recent Xcode or Swift command-line toolchain with the macOS SDK. No third-party packages. Quit AgentMeter before replacing an existing build. On startup it links its helper at `~/.local/bin/agentmeter` if the name is free. Put that folder on PATH or call the helper directly with `"$HOME/.local/bin/agentmeter" -q`. Diagnostics checks the link.

## Set up your sources

Review detected folders on first launch, choose whether to poll Antigravity for quotas, then choose **Done** or **Save and reopen**. The first import waits for this choice. Missing folders can mean the provider has never run. Run a task and reopen AgentMeter. For separate accounts, add a unique label and a separate log directory per account, then save and reopen. Accounts sharing logs cannot be separated. Extra profiles track tokens only. Setup allows up to 32 sources including default entries. The menu shows up to five active sources. The sidebar shows all active sources. Use Settings to edit them.

To add another service, choose **Other • AgentMeter JSONL** and point to a dedicated folder containing newline-terminated `.jsonl` records like this one. Supply current ISO 8601 timestamps, a unique ID per event, a model name and integer token counts. Input excludes cache reads. Session is optional and shortened for display.

```json
{"timestamp":"2026-12-23T12:00:00Z","id":"r1","session":"example","model":"custom","input":22,"cached":100,"output":14}
```

## Read the dashboard

Click the menu bar rings to show or hide the dashboard. Closing the window leaves the collector running. Use the power button in the sidebar to quit.

- **Agents** compares each session’s last 15 minutes with the previous 15 minutes. Search by model, source or abbreviated session ID. Click a row to see the breakdown. Recent means activity in the last two minutes. Busy requires a provider signal.
- **Performance** ranks AI processes by CPU, physical footprint, read rate or write rate. Select a client to inspect its processes. Click a process for its parent and measured data. The headline, chart and rows all use total CPU capacity. Seven cores busy for a full sample on an 18-core machine is 38.9%. This measures CPU time, with each logical core weighted equally. The CPU bar splits direct clients, tools and an estimated remainder of system load. Filter by name or PID, or choose Clients or Tools to narrow the table. The selection summary covers matches. The charts cover the entire monitored set.
- **Disk I/O** separates measured client writes, descendant writes and other sampled user processes. Disk0 has a separate counter because per-process accounting includes other volumes and can differ from device I/O. Neither counter measures physical NAND wear.
- **Diagnostics** flags resource thresholds, sustained busy signals without usage, large changes in token consumption, stale data and quota risks. The monitor reports its own load separately.
- **History** supports today, seven days, current calendar month, trailing 30 days, all indexed history and custom inclusive dates. Hover over a chart or switch the table between providers, accounts, models, sessions and days. Short ranges support minute-level detail.
- **Quotas** shows available five-hour and weekly windows. Gray means unknown. The menu uses the lowest fresh balance. Next-hour projections use the last 60 completed minutes. Estimated exhaustion needs 15 minutes of observations and one percentage point of change within a window.
- **Settings** lets you choose the startup page, live window (5–60 minutes), CPU chart and cores column. It adjusts sampling from 3 to 30 seconds, thresholds, source folders, menu rings, child attribution, additional executable names and Antigravity polling. Automatic monitoring is read-only. It never terminates your agents.

### What can be attributed

A local process and a model session are different identities. Multiple sessions can share one desktop app. AgentMeter matches same-user client executable names and follows live parent PIDs to the closest recognized client. This includes interface overhead and can include manually started terminals and builds. Turn off child attribution to isolate direct client counters. Short-lived jobs, detached processes, remote work, processes hidden by macOS and generic runtimes may be missed. Other user processes are reported as an aggregate only. The app does not read command arguments. No process is assigned to a session based on timing alone.

The first import reads available logs in background batches. Reports marked partial may change during indexing. The index saves event counters and file positions together, so restarts can resume. Machine history begins with monitoring and stores approximately one-minute summaries. Live charts cover up to an hour in the current run. Long gaps break live chart lines. In history the cards give peaks of observed samples, and charts show interval-average CPU and end-of-interval memory. Totals are observed values only.

## A small interface for agents

Give your coding assistant this instruction: “Run `agentmeter -q` when deciding where to start work. Treat ? as unknown. If the snapshot is stale, report that instead of assuming capacity.”

| Command | Result |
|---|---|
| `agentmeter -q` | One line of remaining percentages in 5h/7d order, recent activity, total and pace |
| `agentmeter impact --sort write --limit 3` | Top AI-linked writers in the latest sampling interval |
| `agentmeter impact --provider Claude --sort ram --json` | Global totals, filtered Claude totals and rows in bytes, seconds, whole-machine CPU percent and cores |
| `agentmeter disk` | Device and classified process write deltas |
| `agentmeter diagnose` | Signals for troubleshooting |
| `agentmeter tokens` | Integer counts per provider and combined, including a total excluding cache reads |
| `agentmeter agents` | Recent session IDs, models, counts and last activity |
| `agentmeter models` | Today's usage by provider and model |
| `agentmeter history 5m` | Total and provider counts by interval. Also accepts 1m, 15m, 1h and 1d |
| `agentmeter alerts` | Low balances, forecast warnings and collector notices |
| `agentmeter resets` | Reported reset countdowns |
| `agentmeter --json` | Snapshot, source order, exact counts, timestamps and validLimits |

For narrow answers, use `agentmeter query --help` or `agentmeter help --json`. The following examples return a short ranking, a model breakdown or measured disk totals.

```sh
agentmeter query --since 15m --metric uncached --by session --compare --limit 5
agentmeter query --since 1h --provider claude --by model --metric output --json
agentmeter query --since today --by account --metric cache-rate
agentmeter impact --by provider --sort write --limit 3
agentmeter impact --scope children --sort cpu --limit 3
agentmeter impact --since today --json
agentmeter disk
```

Queries read local snapshots and never call an AI. A stale or absent snapshot returns exit code 2. Local log changes are collected in the background. The CLI snapshot normally refreshes every 15–30 seconds. The reduced-write setting extends this to about a minute. Time rows refresh once per minute. Use `agentmeter impact --help` for resource filters. CLI date ranges use an exclusive upper bound.

## How counting works

**Total = input excluding cache reads + cache reads + output.** Cache creation is part of input. Thinking is part of output when reported. These columns are subsets and may have partial coverage. This measures token traffic and does not estimate bills, context capacity or tokens left on a subscription.

| Source | Collection and limits |
|---|---|
| Codex | Local session JSONL response usage records, deduplicated by response ID. Reads quota windows by duration. Older logs without token_usage_record are unsupported. |
| Claude Code | Local project and subagent JSONL, deduplicated by message ID. For quotas, choose **Settings → Connect Claude quotas**. It backs up personal settings locally and adds the status-line helper only when no status line exists. Limits need a compatible Claude session and may first appear in your next session. |
| Antigravity | Reads the local CLI conversation databases using SQLite read-only mode and a version-dependent metadata decoder. Counts cache reads separately from input. Events use the first associated step time. Calls the installed `agy usage` about every three minutes for quota groups. |
| Grok | Local updates.jsonl turn completion records, with model usage when available. Experimental. No quota ring data. |
| Other | Dedicated JSONL folder as described above. No quota ring data. |

Tested against Codex CLI 0.177.1, Claude Code 2.1.311 and agy 1.6.3. Log formats can change. Unlogged sessions, unsupported formats, remote agents and delayed writes can leave gaps.

## Local data and removal

AgentMeter reads local session files, which may contain sensitive content, to extract usage fields. It stores usage event timestamps and counts, source labels and paths, disk samples, aggregate counters, model names, shortened session identifiers and quota samples under `~/Library/Application Support/AgentMeter`. The SQLite index retains recorded usage and minute summaries locally until removed. The latest impact snapshot contains AI-related process names and PIDs. Disabling a source hides its usage and stops new log collection. The optional Claude integration also stores a private settings backup there. Treat this directory as sensitive. No transcript or usage data is uploaded by AgentMeter. The provider's own CLI may contact its service for quotas.

To remove, quit the app, remove only the AgentMeter statusLine entry from your Claude settings if you enabled it, then remove the helper symlink and application. Keep the backup until you verify your settings. Deleting local snapshots is optional.

## Credits

MIT licensed. The provider marks are for identification and belong to their respective owners. SVG assets adapted from [Lobe Icons](https://github.com/lobehub/lobe-icons) are covered by [their license](Logos/LICENSE). Independent project, unaffiliated with any provider.


## Portability and measurement contract

The shipped desktop app requires macOS. The Swift package builds the command-line reader separately. Run `swift test` and `swift run agentmeter help --json` for a portable smoke test. Linux uses the system SQLite headers (`libsqlite3-dev`). A Linux or Windows desktop collector is still required to generate live data on those platforms.

Port the sampler first. Follow [the synthetic counter test](Tests/Portable/CounterTests.swift) and feed [ProcessTracker](src/Impact.swift) one dictionary keyed by PID per sample. Supply each same-user process’s PID, parent PID, process start identity, executable name, cumulative user plus system CPU seconds, current footprint bytes and cumulative read/write bytes. Use a monotonic sample interval and a Unix timestamp in seconds. Keep unknown counters absent. A new PID, changed identity, wake or counter reset needs a new baseline. Use each process once and exclude the monitor tree. Supply system busy percent, logical processor count and physical memory separately.

The current macOS adapters are [MacProbe](src/MacProbe.swift) and [Drive](src/Drive.swift). Other platforms should document different memory and I/O semantics, implement their own change notifications and keep platform APIs out of the report and attribution code. The macOS interface uses SwiftUI.

### Reading impact JSON

`agentmeter impact --json` returns global `load`, all filtered totals in `matched`, ranked `rows`, `ageSeconds`, `returnedCount` and diagnostic `notes`. With `--by provider`, use the `clients` array. The limit only applies to returned rows. The live provider identifies a client executable family, which may host multiple accounts. Use `query --by account` for token traffic.

- `cpuPercent` = 100 × CPU seconds / (sample seconds × logical cores). `cpuCores` = CPU seconds / sample seconds. Legacy `cpu`, `monitorCPU`, `directCPU` and `childCPU` use 100 per core. Use `directCPUPercent` and `childCPUPercent` for normalized shares.
- `memory` is the sum of measured process footprints. `read` and `written` are bytes for the interval. Divide by `seconds` to get rates. Missing counters are unknown. `measuredCPU` counts usable deltas.
- `--scope direct`, `--scope children` and `--pid N` filter live processes. `--since` queries aggregate machine history without retaining process identities.
