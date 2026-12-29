# Historical analytics

Open **Workspace → Analytics** to inspect indexed usage on this machine or observations already held by a Fleet controller. Both dashboards and both command-line clients use the same Swift calculations. Use [indexed history](history.md) to check an import, preview retention or recover a backup. The analytics query itself never starts an import, contacts a peer or calls a model.

## Find a spike

1. Choose **This machine**, **Provider** and **All tokens**. The initial view spans seven local calendar dates including today.
2. Choose a period or set exact dates and a time zone. **Compare** adds the immediately preceding equal number of seconds. Custom dates also allow a different comparison period. Totals stay unadjusted when the intervals differ in length. Overlapping periods can contain the same observations.
3. Select a weekday/hour cell to narrow the breakdown. Each cell combines that clock hour on every matching day. Select a row to follow a provider into an account, model, session and helper. Drill-downs and page changes fix the displayed time boundaries so neither period shifts during inspection. Use **Filter** to add or edit a field directly. Use Back or remove a filter to broaden the view.
4. Inspect the reporting counts, longest gaps, API-equivalent estimate and timing ranges. Save the dashboard to repeat the same selection. Relative dates are resolved when the saved view opens.

The following queries inspect the controller's own archive. Use exact keys from a local query with `--labels` to drill down. That option can expose private identifiers.

```sh
agentmeter analytics --since 7d --by provider --compare --heatmap --json
agentmeter analytics --since 1h --by model --metric decode-tps --compact --limit 5 --json
agentmeter analytics --since 7d --weekday 1 --hour 14 --provider codex --by account --labels
agentmeter analytics --account CX --by model --metric ttft-ms --details --labels
agentmeter analytics --since all --by session --metric span-seconds --limit 10 --json
agentmeter analytics --since all --session CC-example --by helper --details --json
agentmeter analytics --since 2026-12-08 --until 2026-12-15 --timezone UTC \
  --compare-since 2026-12-01 --compare-until 2026-12-08 --by day --json
```

## Select a period and a breakdown

`--since` includes its time. `--until` excludes its time. Boundaries accept Unix seconds, ISO 8601 with an offset, a date such as `2026-12-08`, or the shortcuts accepted by `agentmeter query`. A date is midnight in `--timezone` or the system time zone. The default end includes the current second. A start of `yesterday` ends at today's midnight by default. Use `--since all` for all retained records. Comparing that unbounded selection with an earlier period requires explicit comparison dates.

| Group | Interpretation |
|---|---|
| `all`, `machine` | One selected total or one row per reporting machine. |
| `provider`, `account`, `model` | A provider family, configured profile or exact recorded model. Use `--model` for a substring or `--exact-model` for an exact match. |
| `project`, `task` | Explicit [finance allocations](finance.md). A helper allocation overrides its parent per field. Missing allocations remain unassigned. A session title or working folder alone cannot establish the project. |
| `session`, `helper` | A session includes its helpers once. A helper breakdown assigns each event to one helper or the unassigned group, which includes parent traffic and conflicting links. |
| `agent` | Separate rows for a session's own usage and each linked helper. Conflicting links remain unassigned. Each recorded response contributes to one row. |
| `day`, `hour` | Chronological local buckets clipped to the selected interval. Both occurrences of a repeated hour retain their UTC offsets. Adjacent periods compare calendar day position or elapsed time from the first clock-hour boundary. |
| `weekday`, `heatmap` | Weekday totals or weekday by clock hour. Monday is 1 and Sunday is 7. Hours run from 0 to 23. Repeated clock hours share a cell. No value is inserted for a skipped hour. |

Combine filters for a specific scope. Use `--unassigned-helper`, `--unassigned-project` or `--unassigned-task` to examine unmatched local usage. Only enabled source profiles participate. Optional `--heatmap` returns the weekday/hour cells alongside the ordinary breakdown. The cells describe the same activity, so adding the two totals would count it twice.

The default is 50 rows, or 168 for `--by heatmap`. Use `--offset` and `--limit` for another page. `overall` and the heatmap cover all matching records before pagination. Regular dimensions are ranked by the current metric. Time dimensions follow the calendar. Use `--compact` to limit each row to its value, token total and reporting coverage. Choose `--details` instead for timing distributions and individual coverage counts. A query can return up to 1,000 ordinary or 250 detailed rows at once. Narrow the interval if it contains more than 16,384 groups, or 4,096 with detailed profiles.

## Follow an agent across retained history

Choose **Agent lifetimes** above the breakdown on **This machine**. This opens all retained records by **Agent (direct)** and ranks them by token count. Provider, account, project and task filters carry over. The date, hour, weekday, model, comparison and page reset. Select a row to inspect the contributing models. Hover over a row for its first and last observations, active minutes, gap and API price coverage.

An agent key represents recorded software activity. It does not identify a person. The key is the source profile plus session ID for direct usage, with a helper ID appended for linked work. Each key covers only the retained observations in the selected scope. Previous imports, disabled accounts or retention can leave gaps.

| Selection | What the lifetime button opens |
|---|---|
| Project or task | All retained agents within that allocation, including helpers that inherit it. |
| One session | **Session lifetime** shows all of its direct and helper rows across projects and models. |
| One agent or helper | **Agent lifetime** shows only that key across projects and models. |

```sh
agentmeter analytics --since all --by agent --details --json
agentmeter analytics --since all --project Atlas --by agent --metric active-minutes --json
agentmeter analytics --since all --session CC-example --by agent --json
agentmeter analytics --since all --agent CC-example --by model --json
agentmeter analytics --since all --agent CC-example/worker --by day --csv
agentmeter analytics --since all --unassigned-agent --by session --json
```

Use `--labels` on a trusted local screen to find keys. The `agentKind` column remains available in masked agent exports and distinguishes `direct`, `helper` and `unassigned`. A direct session row excludes attributed helpers. Use the inclusive session total once when reconciling agent rows.

## Read a comparison

Select an **Earlier only** row to inspect its comparison data even when the current period has no matching observations. A calendar day or clock hour opens both corresponding intervals when possible. If only one interval has that position, for example the final day of a longer comparison, the chart opens that single interval.

- `records` counts observed events or sampled host minutes. `known` counts the measurements contributing to the selected metric. `null` means no usable measurement. An explicit zero remains visible. `previous` contains the comparison readings. `delta` is the selected value minus the earlier value and stays unknown when either reading is missing or partially measured. A percentage change is expressed in percentage points.
- For local `--metric cached` and `--metric cache-reads`, `known` counts records that report cache data. One explicit zero and one missing record give a measured subtotal of zero with 1 of 2 reporting. No observations yield a blank CSV value and JSON `null`. The `cached` field and the `cachedRecords` field in `query --details` remain numeric subtotals. Check `cacheKnown` against `records` when using them. Fleet synchronization includes aggregate recorded reads only and cannot establish per-request coverage.
- `firstAt`, `lastAt`, `spanSeconds`, `activeMinutes`, `peakMinuteAt` and `longestGapSeconds` describe the matching usage records. A session's observed span runs from its first record to its last. A gap can reflect missing coverage or time spent waiting. These statistics cannot establish how long the process ran.
- `coverage` describes the index across enabled profiles. Its first and last events can lie outside the selected range. Check `warnings`, retained dates and the import's `partial` flag before drawing conclusions. A quiet period does not establish continuous collection.
- `estimatedUSD` covers only priced records and excludes subscriptions. Use `pricedRecords` to inspect coverage. `--metric api-microusd` ranks by millionths of a US dollar.
- Timings use only measured samples. P50, P90, P95 and P99 are the **ranges** containing the ranked record. In JSON these are zero-based bin indices into `counts`. Each `upperInclusive` bound belongs to its bin. The last bin contains values above the final bound. Min and max are observed values in the stated unit. Local `--heatmap` queries include the overall timing profile unless compact. Add `--details` for per-row profiles. See [measurement definitions](../METRICS.md).
- `decode-tps` and `prefill-tps` use eligible tokens and their evaluation durations. `reported-tps` averages rates supplied by the runtime. `observedOutput` uses complete clock minutes including quiet minutes and parallel work. The engine omits this wall-clock rate for discontinuous clock-cell selections.

## Inspect the Fleet cache

```sh
agentmeter analytics --fleet --since 24h --by machine --metric cpu-pct --heatmap --json
agentmeter analytics --fleet --machine studio --since 7d --by provider --json
agentmeter analytics --fleet --machine studio --provider claude --by account --labels
agentmeter analytics --fleet --machine studio --provider claude --account CC --by model --compare --heatmap --json
agentmeter analytics --fleet --machine studio --by session --unassigned-model --json
agentmeter analytics --fleet --machine studio --by helper --csv
```

**Fleet resources** reads cached samples. `cpu-pct` and `runtime-cpu-pct` use the reporting host's total processor capacity. `memory-bytes` and `write-bps` use the host's process counters. Windows transfers can include network and device activity. A multi-host resource reading is the arithmetic mean of measured host-minute samples. It cannot establish physical storage writes or combined capacity. A sleeping computer can retain historical samples. Inspect its reported state separately from the sample values.

Read **Coverage** as measured host-minutes out of the selected total. Count one slot per eligible machine per complete UTC minute after the retention and clock filters. A partial minute at either end counts only if it contains a sample. The JSON field `coverage.resources` gives the selected, sampled and measured counts. JSON and CSV rows distinguish `missingHostMinutes` (no sample) from `unknownHostMinutes` (sample without this counter). Slower polling, a new installation or sleep can all leave gaps.

For example, if one laptop reports four samples over 30 minutes and three have write counters, coverage is **3 / 30**. The displayed average uses those three readings, including any measured zero. The 26 missing minutes and the one unknown counter stay out of the average. A partial observation cannot produce a comparison delta.

**Fleet usage** reads previously synchronized usage for complete minutes only. A period from 10:00:15 through 10:03:00 includes the two whole minutes starting at 10:01 and 10:02. A current-day counter cannot fill gaps. The controller keeps up to 30 days of observations. Analytics reads this history locally and never contacts the reporter.

### Follow a Fleet spike

1. Open **Workspace → Analytics → Fleet usage**. Select a heatmap cell or choose a date range. Turn on **Compare** to keep the corresponding earlier period alongside the current one.
2. Start at **Machine**. Select a row to move through **Provider → Account → Model → Session → Helper**. Select a helper to inspect hourly usage. The app carries the machine identity, provider, account and selected keys forward. An account key can occur on more than one machine.
3. Check attribution coverage before interpreting a low total. A minute contributes either its complete breakdown or its aggregate once. A helper's usage already contributes to the session. **No linked helper** includes direct session traffic, conflicting helper links and records without a usable breakdown.

Detailed history needs [separate Fleet permission](fleet-management.md). The reporter grants `history,usage,details` to the controller. The controller enrolls the specific machine with `--sync manual-details` for on-request synchronization or `--sync details` for automatic catch-up. A manual `manage sync` requests `--sync details`. Enabling the Analytics view, using `--labels` or asking for `analytics --details` cannot grant access. The latter option selects statistical profiles for local queries.

The reporter supplies opaque model, session and helper IDs scoped to this connection and profile. Names, original session IDs, titles and helper names stay on the reporter. The dashboard abbreviates the IDs. Use **Views → Show CLI query** or the `drill` arguments from a local `--labels --json` result for the full filters. Use `--exact-model` or `--session` with the corresponding 32-character lowercase hexadecimal ID. The `--helper` filter takes the session and helper IDs joined by a slash. Model substring search, project and task allocations, direct-agent lifetimes and request timings require the reporter’s own archive.

An older reporter, a missing permission or an incomplete breakdown can leave a minute with only aggregate usage. These records remain visible under **Unassigned**. Use `--unassigned-account`, `--unassigned-model`, `--unassigned-session` or `--unassigned-helper` to isolate a missing association. An exact filter excludes records with no matching key. An asterisk marks partial coverage, and differences across partially covered intervals stay blank.

| Coverage field | Interpretation |
|---|---|
| `coverage.usage.scopeRecords` | Records in the selected time, clock, machine, provider and account scope before applying model, session and helper filters. |
| `observedMinutes`, `firstMinute`, `lastMinute` | Distinct UTC minutes containing records and their outer timestamps. Empty minutes may reflect inactivity or a synchronization gap. |
| `offlineRecords`, `partialRecords` | Records from currently stale or missing reporters, and records with partial source coverage. These sets can overlap. |
| `unlinkedAccountRecords`, `excludedUnlinkedRecords` | Records in scope with no account, and unknown-account records excluded by an exact account filter. |
| `detailRecords`, `aggregateOnlyRecords` | Records with an authorized breakdown and records available only in the parent total. Detailed queries report both counts. |
| `missingModelRecords`, `missingSessionRecords`, `unlinkedHelperRecords`, `conflictingHelperRecords` | Missing associations within detailed records. Conflicting links are a subset of records with no linked helper. |

The comparison has its own `comparison.coverage`. CSV repeats the coverage of each period on each row. Use those fields once per period. The normal `known` and `records` columns describe the selected measurement, independently of attribution.

If a machine disconnects, its authorized history stays readable until the recorded grant expires. A stale report contributes no live measurement. Resynchronizing a complete minute updates that minute in place. Revoked devices and clock-skewed reports are excluded. An offline controller cannot learn of a new denial until it reconnects. Local revocation blocks the enrollment immediately. On expiry the desktop clears a detailed selection, and a saved filter cannot restore access. Aggregate-only history can remain available under its own policy. Keep any earlier exports and saved filters private.

## Review retention

Select **This machine** and choose **Views → History retention** or **Review retention** below the breakdown. The policy covers every local profile, including disabled ones. It applies to the archive on this computer. It cannot change how long a remote computer keeps its own records.

Enter a number of local calendar days including today, or `all`. **Preview** shows the cutoff and the number of usage records and machine samples affected. Changing the chart's time zone has no effect on the retention calendar. The policy also expires related telemetry, quota history and execution links. Extending the policy cannot recover deleted records.

**Back up and apply** needs confirmation. The engine verifies that the preview still matches and makes a verified SQLite backup before applying the policy. A failed backup leaves the existing policy in place. Keep enough free space for a copy of the archive. The source files, existing exports and separate backups retain their own lifetimes. Use the displayed backup name to [preview recovery](history.md#upgrade-and-recovery).

On macOS the active app serializes the change on the collector's queue. Live charts refresh on the next normal sample. If indexing is underway, let it finish and preview the change again. If another process holds the writer lock, wait for its import to finish or quit that collector and reopen AgentMeter. The [guarded CLI workflow](history.md#retention) works while collectors are stopped.

## Save or export

```sh
agentmeter analytics save weekly --since 7d --compare --by project --heatmap
agentmeter analytics list
agentmeter analytics open weekly --json > weekly.json
agentmeter analytics open weekly --csv > weekly.csv
agentmeter analytics --by heatmap --since 7d --csv > clock-hours.csv
agentmeter analytics remove weekly --apply
```

Names use 1–48 lowercase letters, digits, hyphens or underscores and start with a letter or digit. Use `--replace` to change an existing named selection. Choose **Views → Save as** on Mac or **Views → Save dashboard as** in Qt. The local Analytics folder stores query options, which can include private filter values. It contains no saved event copies. Opening a saved view never restores `--labels` automatically.

Choose **Views → Show CLI query** to inspect the same page, filters, time zone and exact start and end seconds for both periods. This read-only preview contains **private filter values**. The app does not execute it or copy it to the clipboard. Ordinary values appear as a shell command for Bash, Zsh or PowerShell. Special characters switch the preview to a JSON argument array, starting with the executable name. Pass that array directly to a process API. Swap `--json` for `--csv` to reproduce the table. Running the query again reads the latest records, allocations and prices within those boundaries.

CSV exports the selected breakdown page with its time boundaries, measurement units, coverage counts and any comparison columns. A missing measurement is blank. JSON also includes the full selected totals, warnings, and optional sparse heatmap. GUI exports use the already displayed query snapshot. Session, agent, helper, account, machine, model, task and project identifiers are masked by default. The private command preview is excluded. A masked row number applies only to that result. Timestamps and activity patterns can still be sensitive. Check exports before sharing them.

Run `python3 Tests/analytics_parity.py /path/to/agentmeter [second-host]` to verify both export formats and drill-downs against a temporary synthetic archive shared by the specified CLI hosts.
