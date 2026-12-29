# Execution trees

Open **Activity → Execution tree**. Start with the last hour, select a row to inspect its evidence, and choose **Focus branch** to follow a job and the tools beneath it. **Branch** includes descendants. **Direct** shows only measurements assigned to the row itself. Use **Refresh** to load another snapshot. The time under the table identifies the selection.

The CLI reads the same local index and snapshots. It does not contact a provider, enumerate processes or reach out to a fleet.

```sh
agentmeter tree --since 1h --json
agentmeter tree --root CC-example --details --json
agentmeter tree --state busy --account CX --limit 20
agentmeter tree --since yesterday --state finished --json
```

## Following a branch

Use a returned `id` with `--root`. Rows arrive parent first. Each row has a kind, a state, an evidence code and confidence in the association. The detailed view explains the connection and includes model and measurement coverage when present. Process keys include the OS start counter. These counters use platform-specific units and only identify a lifetime on the sampled host.

- **Session** groups recorded responses under the account's short session ID. Two providers can use the same model without sharing a session. A provider can issue more than one turn per session.
- **Turn** groups Codex responses carrying the same provider turn ID. The archive stores a local fingerprint of that ID. Start, completion and interruption can arrive in different batches. A completion never adds cumulative token totals. Older archives can retain usage without turn links.
- **Helper** holds responses linked through a Claude subagent log. A helper's cost and token usage already contribute to the parent branch. Older responses without a helper link stay at session level.
- **Job** is a terminal job reported by a collector. On macOS a bounded check of Claude's child output descriptors can tie a shell to a session without reading command arguments, output or prompts.
- **Process** reports a sampled process and its own counters. Linking to a session requires a unique matching PID, process birth, provider and observation time. The observed OS parent chain can continue across providers. A missing parent, unknown birth, newer parent, cycle or competing claim breaks the affected association. Detached or unverified processes remain visible separately. Provider-specific process identities are not always available.
- **Unassigned** keeps usage with conflicting helper claims or impossible turn times visible under its known session. A matching time or provider alone never assigns a process's CPU to a session.

A busy signal means the provider or a verified terminal job reported activity. **Recent** means a signal in the last two minutes and does not prove a job is still running. **Waiting** requires an explicit wait signal and a matching process lifetime. **Finished** applies to a reported end and includes interrupted turns, which also show an aborted outcome. Missing, conflicting or silent evidence can leave the state **Unknown**. A running model server does not prove inference. Branch state describes the selected node, even if its descendants have different states.

### Codex sessions without token records

An older Codex log can report a task start and completion without a turn ID. These markers establish session activity only. They do not create a separate turn row or establish elapsed time across two unidentified markers. A start expires after 15 minutes of silence. A response from a different named turn cannot renew an expired start.

Usage requires a response-level `token_usage_record`. The reader counts each response ID once per account. Repeated `token_count.info` summaries, cumulative thread totals and completion totals contribute no extra tokens. When a branch has no measured responses, its detailed result has `records: 0` and omits the token total. That branch can still be busy or finished.

## Reading the measurements

`overall` covers all matched rows before pagination. Add each direct measurement once, or use the inclusive values of the selected roots. Never sum inclusive values from every level. A synthetic session with 60 tokens of its own, 10 from a helper and 20 from a verified nested session has 90 branch tokens. Each helper, turn or nested session owns its own responses. Tool-call and finish counts include only events reporting those fields. Check the known counts beside them. API estimates include priced responses only. An asterisk indicates incomplete price coverage.

The period uses local calendar dates or ISO timestamps with an exclusive end. By default the CLI starts at local midnight. `--state` selects matching nodes and their descendants once. `--account` removes other sources and unrelated processes before summing. `--limit` defaults to 50 rows and accepts 1 through 1,000. Use `nextOffset` with `--offset` for the next page. Live sources can change between queries. A selection of more than 50,000 nodes requires a narrower date range.

Current counters use the last sample, which can cover a different interval than the usage query. `cpuPercent` is total host capacity and `cpuCores` is logical core equivalents. Reads and writes are process byte deltas over `sampleSeconds`. Windows can include network and device transfers. [Linux uses paired task counters](storage-linux.md) to avoid counting completed children again. Older process-based samples could include a child's writes after it exited. Process memory can include shared pages. No process sum measures physical SSD wear. Missing readings stay unavailable. Measured zero is retained. Read the per-counter known counts to check partial coverage.

An explicit historical end omits live process measurements. Archived minute totals omit PIDs. For a tool such as a compiler launched through a build script, use [Storage → Overview](storage.md) to inspect recorded writer groups. **Storage → Live I/O** shows current counters. Elapsed time requires a verified start and either a matching end or a current busy signal. Idle time records an explicit waiting interval only. The time since the last logged signal cannot prove how long a process was idle. Activity and process snapshots older than 90 seconds or over five seconds ahead of the query clock are excluded.

See [history and recovery](history.md) and [measurement definitions](../METRICS.md) for the underlying index, pricing and attribution limits.
