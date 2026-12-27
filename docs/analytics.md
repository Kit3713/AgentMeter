# Historical analytics

Open **Workspace → Analytics** to inspect indexed usage on this machine or observations already held by a Fleet controller. Both dashboards and both command-line clients use the same Swift calculations. Use [indexed history](history.md) to check an import, preview retention or recover a backup. The analytics query itself never starts an import, contacts a peer or calls a model.

## Find a spike

1. Choose **This machine**, **Provider** and **All tokens**. The initial view spans seven local calendar dates including today.
2. Choose a period or set exact dates and a time zone. **Compare** adds the immediately preceding equal number of seconds. Custom dates also allow a different comparison period. Totals stay unadjusted when the intervals differ in length. Overlapping periods can contain the same observations.
3. Select a weekday/hour cell to narrow the breakdown. Each cell combines that clock hour on every matching day. Select a row to follow a provider into an account, model, session and helper. A drill-down fixes the displayed time boundaries so the period does not shift during inspection. Use **Filter** to add or edit a field directly. Use Back or remove a filter to broaden the view.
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
| `day`, `hour` | Chronological local buckets clipped to the selected interval. Both occurrences of a repeated hour retain their UTC offsets. Adjacent periods compare calendar day position or elapsed time from the first clock-hour boundary. |
| `weekday`, `heatmap` | Weekday totals or weekday by clock hour. Monday is 1 and Sunday is 7. Hours run from 0 to 23. Repeated clock hours share a cell. No value is inserted for a skipped hour. |

Combine filters for a specific scope. Use `--unassigned-helper`, `--unassigned-project` or `--unassigned-task` to examine unmatched local usage. Only enabled source profiles participate. Optional `--heatmap` returns the weekday/hour cells alongside the ordinary breakdown. The cells describe the same activity, so adding the two totals would count it twice.

The default is 50 rows, or 168 for `--by heatmap`. Use `--offset` and `--limit` for another page. `overall` and the heatmap cover all matching records before pagination. Regular dimensions are ranked by the current metric. Time dimensions follow the calendar. Use `--compact` to limit each row to its value, token total and reporting coverage. Choose `--details` instead for timing distributions and individual coverage counts. A query can return up to 1,000 ordinary or 250 detailed rows at once. Narrow the interval if it contains more than 16,384 groups, or 4,096 with detailed profiles.

## Read a comparison

- `records` counts observed events or sampled host minutes. `known` counts the measurements contributing to the selected metric. `null` means no usable measurement. An explicit zero remains visible. `previous` contains the comparison readings. `delta` is the selected value minus the earlier value and stays unknown when either reading is missing or partially measured. A percentage change is expressed in percentage points.
- `firstAt`, `lastAt`, `spanSeconds`, `activeMinutes`, `peakMinuteAt` and `longestGapSeconds` describe the matching usage records. A session's observed span runs from its first record to its last. A gap can reflect missing coverage or time spent waiting. These statistics cannot establish how long the process ran.
- `coverage` describes the index across enabled profiles. Its first and last events can lie outside the selected range. Check `warnings`, retained dates and the import's `partial` flag before drawing conclusions. A quiet period does not establish continuous collection.
- `estimatedUSD` covers only priced records and excludes subscriptions. Use `pricedRecords` to inspect coverage. `--metric api-microusd` ranks by millionths of a US dollar.
- Timings use only measured samples. P50, P90, P95 and P99 are the **ranges** containing the ranked record. In JSON these are zero-based bin indices into `counts`. Each `upperInclusive` bound belongs to its bin. The last bin contains values above the final bound. Min and max are observed values in the stated unit. See [measurement definitions](../METRICS.md).
- `decode-tps` and `prefill-tps` use eligible tokens and their evaluation durations. `reported-tps` averages rates supplied by the runtime. `observedOutput` uses complete clock minutes including quiet minutes and parallel work. The engine omits this wall-clock rate for discontinuous clock-cell selections.

## Inspect the Fleet cache

```sh
agentmeter analytics --fleet --since 24h --by machine --metric cpu-pct --heatmap --json
agentmeter analytics --fleet --machine studio --since 7d --by provider --json
agentmeter analytics --fleet --machine studio --provider claude --by account --labels
```

**Fleet resources** reads cached samples. `cpu-pct` and `runtime-cpu-pct` use the reporting host's total processor capacity. `memory-bytes` and `write-bps` use the host's process counters. Windows transfers can include network and device activity. A multi-host resource reading is the arithmetic mean of measured host-minute samples. It cannot establish physical storage writes or combined capacity. A sleeping computer can retain historical samples. Inspect its reported state separately from the sample values.

**Fleet usage** reads synchronized provider totals for complete minute buckets only. It requires explicit enrollment and usage synchronization. Older summaries, current-day cumulative counters, revoked devices and clock-skewed observations cannot supply missing minute history. Missing accounts remain unassigned. Use `--unassigned-account` to inspect those minutes. Filter by machine and provider to disambiguate account keys across computers. Remote model, project, session and helper details are unavailable from this aggregate feed. Open the reporter's own archive for deeper inspection.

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

CSV exports the selected breakdown page with its time boundaries, measurement units, coverage counts and any comparison columns. A missing measurement is blank. JSON also includes the full selected totals, warnings, and optional sparse heatmap. GUI exports use the already displayed query snapshot. Session, helper, account, machine, model, task and project identifiers are masked by default. A masked row number applies only to that result. Timestamps and activity patterns can still be sensitive. Check exports before sharing them.
