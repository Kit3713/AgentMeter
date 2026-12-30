# Inspect one managed machine

Use the [Fleet guide](fleet-coverage.md) for the available reports, [enrollment instructions](fleet-management.md#connect-an-authorized-controller) and [saving a view](fleet-coverage.md#save-the-selection-on-this-controller). This reference explains how to investigate measurements across reports. Replace `studio` with your direct Fleet alias. Replace uppercase placeholders with the IDs or Unix timestamps returned by that machine.

## Choose a report

```sh
agentmeter manage tools studio --json
agentmeter manage inspect studio storage --since 7d --source live --expected-id MACHINE --json
agentmeter manage inspect studio storage --since 7d --source cached --expected-id MACHINE --json
```

The catalog reads controller state only. Check `controlRoute`, `machineID`, `reason` and the tool's `permission`. The reporter checks the controller's current grant on each live request. `unknown` means the controller has no local receipt for that permission. A new controller needs an explicitly granted report scope on the target. A grant for history sync alone cannot read these reports.

Each tool lists its own `groups`, `metrics`, `filters`, `switches`, `bounds`, `timeZone`, `range` and `limited` fields. A filter with an empty choices list expects an opaque ID. Switches take no value. Numeric bounds are inclusive. The controller and reporter reject unknown options and raw labels. The UI builds its tables from validated measurements. The wire contains no UI commands. Never run arguments supplied by a report.

- For reports with a range, `--since` accepts a duration such as `90m`, `24h` or `7d`, or the inclusive start in Unix seconds. `--until` is an exclusive Unix timestamp. The default period is the preceding seven days, except for `tree` which uses one hour. The maximum is 90 days. Retained history can be shorter.
- Use the exact returned `from` and `until` for historical follow-up queries. Repeating a relative period on a live request advances the window. Comparing two hosts works best with the same Unix bounds. For the current execution tree, omit `--until` so the reporter can include its latest process sample.
- For analytics, storage and writer reports, use `--timezone UTC` or an IANA time zone installed on both systems. Omit this option to use the reporter's clock. Storage buckets default to hours through 48 hours and days thereafter. Use `--bucket hour` for up to 31 days or `--bucket day` to compare days.
- Ranked reports default to 20 rows. Request 1–100 with `--limit`. Check `matches`, `truncated`, `partial`, `coverage` and the age of the underlying sample when available. A missing value is unknown. A measured zero is meaningful.
- `--source cached` is the default. It never contacts a machine. A live failure does not substitute a prior result. A host needs a fresh direct report for live access. The target must have managed tools support.

The catalog also lists `liveOnlySwitches` and any known `unavailableSwitches`. An explicit `--sample` on `diagnose`, `impact live` or `disk live` requires `--source live`. A standalone native macOS or Linux reporter reads two sets of counters about 700 ms apart. This does not start a trace, audit or permanent collector. The measurement bypasses the snapshot cache. Audit records still apply. On Windows, omit `--sample` and inspect the collector's most recent reading.

When a process reading is available, `diagnose` includes the number of linked processes and separate direct and child write rates. Windows rates include network and device transfers. `diskWriteBps` measures host disk writes across applications. Older reporters may omit these counters. The existing `insights` grant covers the diagnostic totals. Process names, prompts and personal paths stay off the managed diagnostic report.

## Trace a build

```sh
agentmeter manage inspect studio storage writers --since 7d --by chain --source live --json
agentmeter manage inspect studio storage writers --since START --until END --whole-samples --by chain --source live --json
agentmeter manage inspect studio storage writers --since START --until END --filter-by chain --filter CHAIN_KEY --by run --source live --json
agentmeter manage inspect studio storage writers --since START --until END --filter-by run --filter RUN_KEY --by tool --source live --json
agentmeter manage inspect studio disk live --scope children --sort write --source live --json
```

Pick a chain with a large `childWriteBytes` count. Copy its 16-character lowercase hexadecimal `rows[].key` and the report's time bounds into the next request. A build tool and its compilers can contribute to one run. Group that run by tool to see each writer's contribution. Only one filter applies at a time. The available writer dimensions are `chain`, `run`, `category`, `tool`, `provider`, `folder`, `session` and `job`. Run and session numbers in captions are display labels. For repeat inspections use keys.

Review `summary.trackedWriteBytes`, `unlinkedWriteBytes`, `breakdownPct` and the direct and child subtotals. An incomplete process lifetime, missing parent or a short-lived process between polls can limit attribution. A folder match requires the reporter's local working-directory consent. It identifies a process context. The process can write outside that folder.

Check `storage footprint` for measured tool data, `storage folders` for retained project allocation and `storage health` for drive counters. A deleted build can have large writes and little remaining allocation. Windows process transfers can include network or device activity. Host disk bytes and drive endurance cover the device's workloads together. AgentMeter cannot assign an exact fraction of SSD wear to a particular agent. See [writes, space and health](storage.md) for each counter's scope.

## Follow usage across reports

Use the 32-character lowercase hexadecimal ID for the same dimension, installation, controller and grant. For example, `analytics --by account` and `query --by account` return the same account IDs. The labels of local accounts, sessions, development folders and models stay on the reporter. These IDs differ from the 16-character writer keys, installation IDs and synchronized history selectors.

```sh
agentmeter manage inspect studio analytics --by account --metric output --since 7d --source live --json
agentmeter manage inspect studio query --account ACCOUNT_ID --by session --since START --until END --source live --json
agentmeter manage inspect studio agents --session SESSION_ID --by running --source live --json
agentmeter manage inspect studio tree --account ACCOUNT_ID --since 1h --source live --json
agentmeter manage inspect studio tree --root TREE_ID --since START --until END --source live --json
```

| ID or choice | Obtain it from | Apply it to |
|---|---|---|
| `--account` | `sources[].key`, `accounts[].account`, `windows[].account` or the account grouping | Usage reports, sessions, helpers, tree, quotas, accounts and lab |
| `--session` | The session grouping or `agents` under `sessions[].id` | Usage reports, agents and helpers |
| `--model` | The model grouping, `agents` under `sessions[].model` or a lab row's `model` | Usage reports, agents and lab. The match is exact. |
| `--helper` | Helper grouping or a helper row's `key` | Usage reports |
| `--agent`, `--project`, `--task` | The corresponding analytics grouping | Analytics, including the cost report |
| `--root` | A tree row's `id` | Tree branch including descendants |
| `--left`, `--right` | Two distinct keys with the same model grouping | Query or query costs with that grouping |

Usage reports here mean `query`, `analytics`, their `costs` variants and today's `models`. Combine selections to find matching records before ranking. The provider choices are `codex`, `claude`, `antigravity`, `grok`, `local` and `other`. `accounts` accepts either an account ID or one of `codex` and `claude`. For `analytics`, `--weekday` is 1–7 from Monday and `--hour` is 0–23 on the reporter's clock.

`agents` keeps machine-wide activity totals while narrowing its session list. `tree --state` keeps matching nodes and their descendants. Sum direct values only. A node's inclusive measurement already covers its children. For current process snapshots, `disk live` and `impact live` allow `--scope direct|children|local|all`, `--sort cpu|ram|read|write|gpu` and a public process provider. `impact` covers all workloads observed by the monitor and `matched` covers the filtered processes before the row limit.

### Follow a busy session

```sh
agentmeter manage inspect studio agents --by running --details --source live --json
agentmeter manage inspect studio tree --root JOB_ROOT --details --source live --json
agentmeter manage inspect studio disk live --by tree --pid PROCESS_ID --sort write --source live --json
```

Check `sessions[].last15m`, `previous15m`, `records15m`, review outcomes and the reported context capacity. A terminal job can exist without a linked process. Use `sessions[].jobs[].root` to open its execution branch. A `processID` on a job appears only for an unambiguous same-sample process lifetime. At that point the job's `writtenBytes` covers its own process during `sampleSeconds`. A compiler it launched can contribute separate bytes farther down the tree.

In `tree --details`, compare `direct.writtenBytes` with `inclusive.writtenBytes` and `inclusive.writtenKnown` with `inclusive.processes`. A shell writing 512 bytes and a compiler below it writing 1,024 bytes contribute 1,536 bytes to that branch. The outer session already includes those bytes. Check `evidence` to see how each connection was established. Only recognized public tool names may appear. Process counters describe the sample, while token measurements cover the requested history.

Detailed agent rows retain up to 16 jobs and 16 helpers per session, or fewer with a lower `--limit`. Check `jobsPartial`, `truncated` and whether a matching process was observed. A job can end between requests. Historical storage writer keys represent the lifetimes the collector actually paired. Do not match a historical writer to a session by a similar display number or timestamp.

To isolate a process, use its `rows[].processID` as `--pid`. The ID combines the process and its creation counter under the current grant. A birth time is required. Use `--by tree` to include its descendants. For an earlier moment, `disk --at UNIX` or `impact --at UNIX` reads the archived interval covering that second. Omit `--since` and `--until` in this mode. The reported tokens overlap the interval in time. This overlap alone cannot identify the writer.

## Investigate a change

```sh
agentmeter manage inspect studio analytics --by model --since START --until END --compare-since PRIOR_START --compare-until PRIOR_END --details --source live --json
agentmeter manage inspect studio query --by session --metric output --since 7d --compare --source live --json
agentmeter manage inspect studio incidents --rule child-writes --severity review --details --source live --json
agentmeter manage inspect studio incidents costs --at UNIX --source live --json
```

- Analytics compares the preceding equal period by default. Supply both comparison bounds in Unix seconds for a custom period of up to 90 days. Totals are unadjusted if periods overlap or differ in length. Use `--offset` with analytics and tree reports to page through a large result. For repeatability, pin the time bounds.
- To isolate unassigned records, use `--unassigned-project`, `--unassigned-task`, `--unassigned-agent` or `--unassigned-helper` with analytics. Omit the corresponding ID filter. Synced Fleet history has a different set of assignment fields.
- `query --compare` includes the preceding equal period. Use a separate query for `--details` or a model pair. In analytics and model profiles, `--details` retains measured histograms. Percentiles identify zero-based bins, with inclusive upper bounds and an open final bin.
- `incidents` reports nonfinancial findings under `insights`. `incidents costs` requires `costs`. Filter either by rule and severity. `--at UNIX` replays archived evidence without live session checks or current acknowledgement actions. Each finding shows its state, confidence, observed period and a suggested check. Add `--details` for possible explanations, measured thresholds and masked account or model IDs when available. Both desktops use the controller’s `display.rows[].note`. The reporter sends evidence and a rule ID. The controller supplies the guidance.
- `quotas --latest` includes saved receipts newer than the active dashboard snapshot. `accounts --models` includes today's per-account breakdown. `savings --calendar` compares today, the current week, month and all recorded usage. None of these options calls a provider.
- `alerts --details` shows eligible quota warnings with the observed percentage, reset and projected exhaustion when known. A fresh snapshot with no reported quota windows is distinct from a measured window with no alerts. Check `quotaState`, `validWindows` and `reportedWindows`.
- `history --details` returns account columns in `keys`. Each row's `counts` uses that order. Limited results keep the newest local buckets. `prices --details` includes the rate fields and counts of custom overrides, revisions and unpriced entries. Use `--offset` for further pages or `--model` for an exact catalog ID.

## Compare models and revisions

```sh
agentmeter manage inspect studio query --by model --since 7d --source live --json
agentmeter manage inspect studio query --by model --left FIRST --right SECOND --since START --until END --source live --json
agentmeter manage inspect studio lab --state warm --runtime ollama --since 7d --source live --json
agentmeter manage inspect studio lab compare --vary model --before BEFORE_ID --after AFTER_ID --state warm --since START --until END --source live --json
agentmeter manage inspect studio lab compare --vary runtime --runtime llama.cpp --before b4200-abcdef12 --after b4201-987FEDCB --state warm --since 7d --source live --json
```

Model comparisons accept `model`, `account-model` or `provider-model` grouping. Leave the metric at its default. Each result in `metrics` includes left and right values, their sample counts and the difference computed as left minus right. Percentage differences are percentage points. USD per priced record requires `query costs`. API-equivalent estimates are distinct from subscription bills.

For matched lab comparisons use two `modelRevision` IDs for `--vary model`. For `--vary runtime`, copy two `runtimeVersion` values from the same machine’s lab report. Fleet accepts dotted releases and native llama.cpp build IDs such as `b4200-abcdef12`. Replace the example IDs with actual recorded builds. Hardware, load and other recorded conditions must match. Use `lab --details` for a sparse timeline of measured requests and `lab compare --details` for median token counts and workload bands on each side. The lab reads local history without starting inference. A live `lab devices` request separately reads available GPU sensors.

Detailed lab rows also distinguish configurations by `cohortID`. Opaque hardware, backend and quantization IDs let you compare like configurations without exposing a host identifier or a custom backend name. Missing metadata stays unavailable.

## Review costs and archive metadata

```sh
agentmeter manage inspect studio finance settings --source live --json
agentmeter manage inspect studio finance --details --by model --source live --json
agentmeter manage inspect studio finance backups --limit 12 --source live --json
agentmeter manage inspect studio index status --source live --json
```

With the `costs` grant, `finance settings` includes `hardwareEstimate.purchaseCents`, `months`, `from` and `allocationPct`. The month uses `YYYY-MM`. A missing hardware estimate is null. An explicit zero purchase or allocation is a real setting. The same report shows the current electricity rate in `usdPerKWh` and global monthly API threshold in `apiBudget.limitCents` with its `warnPct`.

The monthly report separates `local.electricityUSD` and `local.amortizationUSD`. When only part of the local cost is known, check `minimumOperatingUSD` and `energySource`. The forecast includes its state and measurement duration. `--details` adds independent alternative estimates and masked subscription totals. Plan quota windows still require `insights`. See [cost changes and recovery](managed-finance.md#review-and-apply-a-change) before changing an estimate.

`finance backups` reports the newest settings and price history entries first. Use `--offset` and `--limit` for further pages. `backupCount` counts matching names. The reporter checks file type and size on the selected page and marks it partial when entries are unusable. Only an opaque ID, kind, timestamp and size travel to the controller.

With `insights`, `index status` includes up to 12 recent eligible backups with grant-scoped IDs, kinds, timestamps and sizes. Check `backupCount` and `backupsTruncated`. Reading either listing cannot copy files or start a restore.

Only current entries offer restore previews. A [finance restore](managed-finance-restore.md) requires administrator access with `costs`, `costs-control` and `finance-restore`. An [index restore](managed-archive.md) requires administrator access with `insights`, `index-control` and `archive-control`. The reporter verifies the selected local source and the current destination again during approval. Refresh the listing after an edit or a new grant.

On reports with `csv` enabled in the catalog, replace `--json` with `--csv` on the controller. The exported table retains the target identity, time and permission fields. Rendering an existing authorized snapshot requires no additional machine contact.

## Cache and permissions

The controller retains up to 128 cached snapshots across its managed machines. Stored [view names and selections](fleet-coverage.md#save-the-selection-on-this-controller) have a separate limit of 64. A cached report can be read until the earlier of 24 hours after collection and the target grant's expiry. Cache hits require matching selection, controller, machine and enrollment. Older cached data and data from a disconnected route are marked stale. Use `fleet.sampledAt`, `fleet.ageSeconds`, `fleet.stale` and `fleet.expiresAt`. Observation times inside reports can be older than their retrieval time.

For a current activity or process report, `fleet.observedAt` and `fleet.observationAgeSeconds` describe the underlying collector reading. The current-sample freshness limit is 90 seconds. The exclusive `fleet.freshUntil` also accounts for report age and grant expiry. A fresh connection can carry an old observation.

Revocation on the controller blocks the enrollment immediately. An offline controller cannot learn about a remote revocation until it reconnects. A verified refusal withdraws the enrollment's earlier snapshots. A replacement grant changes its private IDs and makes previous snapshots unavailable after a successful new request. Repeat the original grouping to obtain current IDs. Saved filters containing an expired ID can give no matches.

The reporter accepts only a bounded, typed request. The controller validates a report again before use, including cache reads. Each report must fit 256 KiB before transport encoding. If a detailed result is too large, reduce the row limit or narrow the period. Consult `manage audit` for request outcomes. Scans, policy changes and other operations use [separate permissions and reviewed actions](fleet-coverage.md#operations-and-limits).
