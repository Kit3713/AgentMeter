# Understand provider records and totals

[AgentMeter](../README.md) · [Guides](../README.md#guides) · [How we measure](measurement-audit.md)

The [usage audit](audit-usage.md) shows the arithmetic and exceptions. See [profile setup](installation.md#multiple-accounts) before importing two sources with overlapping records.

## How counting works

**Total = input excluding cache reads + cache reads + output.** Cache creation is part of input. Thinking is part of output when reported. These columns are subsets and may have partial coverage. This measures token traffic and does not estimate bills, context capacity or tokens left on a subscription.

| Source | Collection and limits |
|---|---|
| Codex | Local session JSONL response usage records, deduplicated by response ID. Reads quota windows by duration. Older logs without token_usage_record are unsupported. |
| Claude Code | Local project and subagent JSONL, deduplicated by message ID and grouped under the parent session. Automatic checks use /usage. For the additional terminal feed, choose **Settings → Optional Claude status line**. It backs up personal settings locally and adds the status-line helper only when no status line exists. Limits need a compatible Claude session and may first appear in your next session. |
| Antigravity | Reads the local CLI conversation databases using SQLite read-only mode and a version-dependent metadata decoder. Counts cache reads separately from input. Events use the first associated step time. Calls the installed `agy usage` about every three minutes for quota groups. |
| Grok | Local updates.jsonl turn completion records, with model usage when available. Experimental. No quota ring data. |
| Other | Dedicated [JSONL folder](installation.md#profiles). No quota ring data. |

Tested against Codex CLI 0.177.1, Claude Code 2.1.311 and agy 1.6.3. Log formats can change. Unlogged sessions, unsupported formats, remote agents and delayed writes can leave gaps.

## Session titles and optional machine totals

Claude Code custom titles appear in **Activity → Agents**, **Usage → History → Sessions**, `agentmeter agents` and session queries when available. Search Agents by title. Titles may contain personal information. Keep CLI output private. Existing indexed subagent activity uses saved file metadata to group by parent without reimporting transcripts. Previously indexed titles might only appear after a rename.

Use `agentmeter report --name lab --tokens` to include Codex, Claude Code, Grok and configured Local AI totals since midnight on that host. This counts local JSONL logs with in-memory cursors and leaves the usage index unchanged. Detailed reports can use a fresh dashboard snapshot, including Antigravity. Explicit `--tokens` always selects the JSONL reader. A long first import can take several intervals in continuous mode. A partial label means the scan is incomplete. Shared reports omit titles, session IDs, account labels and paths. Only `--models` includes model identifiers. Remote totals stay separate from this Mac’s token history.

Thanks to [@abc3-Mac](https://github.com/abc3-Mac) for faster imports, parent session grouping, titles and optional machine token reports.
