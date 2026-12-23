# AgentMeter

A native macOS menu bar app and a compact terminal command for people running **Codex, Claude Code, Antigravity and Grok** at the same time.

[Download the latest release](https://github.com/Kit3713/AgentMeter/releases/latest) · [Release notes](CHANGELOG.md) · [Contributing](CONTRIBUTING.md) · [MIT](LICENSE)

| <img src="Logos/codex.svg" width="24" alt=""> Codex | <img src="Logos/claude.svg" width="24" alt=""> Claude Code | <img src="Logos/antigravity.svg" width="24" alt=""> <img src="Logos/gemini.svg" width="24" alt=""> Antigravity Gemini | <img src="Logos/antigravity.svg" width="24" alt=""> <img src="Logos/claude.svg" width="24" alt=""> Antigravity Claude/GPT |
|---|---|---|---|
| CX | CC | AGG | AGC |

## Get started

Download the Apple silicon ZIP and SHA256SUMS from Releases. From the download directory, run `shasum -a 256 -c SHA256SUMS`. Expand the ZIP and move AgentMeter.app to Applications before opening it. The app targets macOS 14 or newer. The binary is ad hoc signed and has no Apple notarization. If macOS blocks it, build locally from the reviewed source.

```sh
git clone https://github.com/Kit3713/AgentMeter.git
cd AgentMeter
bash test.sh
bash build.sh
mkdir -p ~/Applications
ditto AgentMeter.app ~/Applications/AgentMeter.app
open ~/Applications/AgentMeter.app
```

Use a recent Xcode or Swift command-line toolchain with the macOS SDK. No third-party packages. Quit AgentMeter before replacing an existing build. On startup it links its helper at `~/.local/bin/agentmeter` if the name is free. Put that folder on PATH or call the helper there directly.

## Set up your sources

Review detected folders on first launch, then choose **Show dashboard**. Missing folders can mean the provider has never run. Run a task and reopen AgentMeter. For separate accounts, add a unique label and a separate log directory per account, then save and reopen. Accounts sharing logs cannot be separated. Extra profiles track tokens only. Setup allows up to 32 sources including default entries. The menu shows up to five active sources. Scroll horizontally inside the dashboard for more.

To add another service, choose **Other • AgentMeter JSONL** and point to a dedicated folder containing newline-terminated `.jsonl` records like this one. Supply current ISO 8601 timestamps, a unique ID per event, a model name and integer token counts. Input excludes cache reads. Session is optional and shortened for display.

```json
{"timestamp":"2026-12-23T12:00:00Z","id":"r1","session":"example","model":"custom","input":22,"cached":100,"output":14}
```

## Read the dashboard

Click the menu bar rings to show or hide the dashboard. Closing the window leaves the collector running. Use the ••• menu to quit.

- **Rings** show the lowest fresh percentage remaining among reported five-hour and weekly windows. The dashboard gives each window's reset countdown. Gray means unavailable or stale. Zero observed tokens may mean a missing data source.
- **Providers** shows today or seven local calendar days. Hover over chart bars for exact totals. Today includes a rolling chart of 24 clock hours.
- **Agents** ranks sessions by the last 15 minutes excluding cache reads, change from the preceding 15 minutes, last activity or today's total. Search by provider, model or ID and select a row for the breakdown. Copy CLI targets the selected session. The **Models** tab groups today's traffic. Session IDs are abbreviated. Busy or recent combines available busy signals with events seen in the past two minutes. It is an activity indicator, not a process inventory.
- **Time** groups usage by start time in local time. Choose one, five or fifteen minutes, hours or days. The newest interval can be incomplete.
- **SSD** shows up to 24 hours of observed host writes on disk0. Samples roughly a minute apart are grouped by whether agents looked busy or recent at sample time. Sleep gaps are excluded. Other apps and the OS contribute. These readings cannot establish per-agent writes, drive wear or remaining life.
- **Forecast** uses the previous 60 completed minutes for the next-hour estimate. The pace uses 15 completed minutes. Quota projections use up to three hours within a reset window and require 15 minutes of observations and one percentage point of change. They assume the recent pace continues.

## A small interface for agents

Give your coding assistant this instruction: “Run `agentmeter -q` when deciding where to start work. Treat ? as unknown. If the snapshot is stale, report that instead of assuming capacity.”

| Command | Result |
|---|---|
| `agentmeter -q` | One line of remaining percentages in 5h/7d order, recent activity, total and pace |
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
agentmeter disk
```

Queries read local snapshots and never call an AI. A stale or absent snapshot returns exit code 2. Local log changes are collected in the background. The CLI snapshot refreshes roughly every 10–45 seconds and time rows refresh once per minute. An initial seven-day scan can take several seconds on large histories.

## How counting works

**Total = input excluding cache reads + cache reads + output.** Cache creation is part of input. Thinking is part of output when reported. These columns are subsets and may have partial coverage. This measures token traffic and does not estimate bills, context capacity or tokens left on a subscription.

| Source | Collection and limits |
|---|---|
| Codex | Local session JSONL response usage records, deduplicated by response ID. Reads quota windows by duration. Older logs without token_usage_record are unsupported. |
| Claude Code | Local project and subagent JSONL, deduplicated by message ID. For quotas, choose **••• → Connect Claude quotas**. It backs up personal settings locally and adds the status-line helper only when no status line exists. Limits need a compatible Claude session and may first appear in your next session. |
| Antigravity | Reads the local CLI conversation databases using SQLite read-only mode and a version-dependent metadata decoder. Counts cache reads separately from input. Events use the first associated step time. Calls the installed `agy usage` about every three minutes for quota groups. |
| Grok | Local updates.jsonl turn completion records, with model usage when available. Experimental. No quota ring data. |
| Other | Dedicated JSONL folder as described above. No quota ring data. |

Tested against Codex CLI 0.177.1, Claude Code 2.1.311 and agy 1.6.3. Log formats can change. Unlogged sessions, unsupported formats, remote agents and delayed writes can leave gaps.

## Local data and removal

AgentMeter reads local session files, which may contain sensitive content, to extract usage fields. It stores usage event timestamps and counts, source labels and paths, disk samples, aggregate counters, model names, shortened session identifiers and quota samples under `~/Library/Application Support/AgentMeter`. The optional Claude integration also stores a private settings backup there. Treat this directory as sensitive. No transcript or usage data is uploaded by AgentMeter. The provider's own CLI may contact its service for quotas.

To remove, quit the app, remove only the AgentMeter statusLine entry from your Claude settings if you enabled it, then remove the helper symlink and application. Keep the backup until you verify your settings. Deleting local snapshots is optional.

## Credits

MIT licensed. The provider marks are for identification and belong to their respective owners. SVG assets adapted from [Lobe Icons](https://github.com/lobehub/lobe-icons) are covered by [their license](Logos/LICENSE). Independent project, unaffiliated with any provider.


## Portability

The Swift package builds the command line reader separately with `swift build`. The collector and desktop UI target macOS. Other operating systems need a compatible snapshot producer, file watcher and native system metrics. Linux and Windows are untested.
