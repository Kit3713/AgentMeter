# AgentMeter commands for coding agents

In **AgentMeter 0.9.7**, use [privacy snapshots](security-coverage.md) with `agentmeter privacy --machine studio --watch --samples 3 --json`. Omit the machine selector for local use. The agent plugin has no security incident tool. The desktop owner can [restrict CLI or MCP requests](agent-access.md). Use `agentmeter glance --json` for a compact saved reading.

[AgentMeter](../README.md) · [Guides](../README.md#guides) · [How we measure](measurement-audit.md)

Check the selected machine and the age of a reading before using it. For chat tools, see [Claude Code and Codex setup](agent-plugins.md). For data held on another computer, use [managed reports](machine-reports.md#use-a-tool-on-another-machine).

## A small interface for agents

Give your coding assistant a short instruction. “Run `agentmeter -q` when deciding where to start work. Treat ? as unknown. If the snapshot is stale, report that instead of assuming capacity.”

| Command | Result |
|---|---|
| `agentmeter brief --json` | CPU, memory, write leaders and up to two notices from cached data |
| `agentmeter agents --view attention --json` | Review response issues, cache drops and long runs |
| `agentmeter agents --view running --filter codex` | Search busy sessions, jobs and child IDs |
| `agentmeter agents --json` | Busy and recent sessions, status evidence and recent subagents |
| `agentmeter quotas --json` | Used and remaining percentages, source, timestamps and missing windows |
| `agentmeter query --by model --metric peak-input --details --limit 5` | Five models ranked by largest recorded input, including cache reads |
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
