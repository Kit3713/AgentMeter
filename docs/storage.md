# Understanding disk writes, growth and SSD health

A build can write hundreds of gigabytes and leave only a small cache. A downloaded model can occupy most of your free space without producing any writes today. Start in **Storage → Overview** and choose the question you need to answer.

| Question | Where to look | What the number means |
|---|---|---|
| Which tools are driving writes? | **AI app writes**, **Top writers → Explore** and **Live I/O** | Activity charged to recognized AI clients and their children, such as compilers. Windows reports process transfers. |
| What is still taking up space? | **AI tool folders → Measure AI data** and **Build folders** | Filesystem allocation in known tool folders and changes in projects you select. |
| What reached storage? | **Check disk writes** and **Drive health → Check now** | Short observations of disk activity and device-wide changes between controller readings, when available. |
| How much endurance has the SSD used? | **Drive health → Details** | The device or storage provider's estimate across all workloads. No platform reports an agent's share of flash wear. |

## Read an existing history

```sh
agentmeter storage --since 7d --json
agentmeter storage --since 24h --bucket hour --labels --limit 10
agentmeter storage --since 30d --compact --json
agentmeter storage --since 90d --bucket day --csv
```

The overview reads the local archive, saved scans and current filesystem capacity. Refreshing it does not walk projects, check SMART or contact a peer. Use **Storage → Live I/O** or `agentmeter impact --json` for current process activity. A new installation cannot reconstruct process writes from old AI usage logs.

- **Time.** The default `7d` is the preceding 168 hours. The 24-hour, 30-day and 90-day presets also roll. Calendar dates start at local midnight unless you specify `--timezone`. Use Unix seconds for an exact interval. The start is inclusive and the end exclusive. Each sample belongs to the bucket containing its end timestamp. Calendar buckets follow daylight saving changes.
- **Coverage.** `summary.coveragePct` measures time with host write counters. `observerCoveragePct` measures time with process counters. Check `partial`, `gapSeconds` and `notes`. A minute of observed activity contributes only the measured bytes, even when it is the only sample in an hour. A short-lived process can escape observation even in a well-covered hour.
- **Range and export.** Query up to 366 days, subject to local retention. Hourly output covers at most 31 days. `--compact` returns totals, the rolling weekly budget and notes without the chart, drive details or folder inventories. Overview CSV contains time buckets and counter type. Unknown numeric readings are null in JSON and blank in CSV. Zero means an observed zero.

### Interpret the percentages

`directWriteBytes` belongs to AI client processes. `childWriteBytes` belongs to tools in their observed process trees. `aiWriteBytes` includes both. `monitorWriteBytes` tracks AgentMeter separately. Do not add process bytes to the host counter.

| Reading | Numerator | Denominator |
|---|---|---|
| `indirectPct` | Child process bytes | All measured AI process bytes in the period, including the direct clients |
| `aiSharePct` | `matchedAIWriteBytes` | `matchedHostWriteBytes` during intervals when both counters were available |
| Writer row `sharePct` | That group's bytes | `selectedWriteBytes` in this writer query after filtering |
| Footprint `sharePct` | Known AI folder allocation | All space in use on the home volume at scan time |

For example, the [repeated-build test](../Tests/storage.py) records 24 GB of direct writes and 1,176 GB from eight compiler runs. Children account for **98% of 1,200 GB** of AI process activity. Over the same measured intervals, 2,400 GB of host writes give a **50% process-to-host ratio** where the counters are comparable. The fixture samples only 24 minutes of a day. Neither percentage tells you the drive's wear, the bytes still on disk or what happened during the gaps.

AgentMeter withholds the child share if the split is incomplete or inconsistent, if child tracking was off during the period or if old Linux counters could duplicate child writes. Turning on **Include tools launched by AI clients** improves future samples. A missing percentage is not evidence that children were idle.

## Trace a write spike

The overview highlights the largest observed child-process chain by bytes for the selected computer and time range. The headline names the AI client and the last tool. For example, **Codex → clang** can include an intermediate shell and CMake. Open the card to see the chain. When the app detects repeated builds, the count refers to distinct observed build-tool launches. A single build can start many compiler processes. The app omits the headline when there is no qualifying evidence.

1. Select a bar in **Storage → Overview** to narrow the writer ranking to that hour or day. Arrow keys and Return also work. Choose **All dates** to clear the selection.
2. Open **Explore** under **Top writers** or **Top transfers**. The interval carries over. The highlighted finding on the overview can also open the relevant group directly.
3. Change **Group by** and select a row. The inspector shows the process chain and evidence when known, direct and child counters, sample count, peak rate, first and last observation and share of the selection.
4. Choose **Show runs** on a chain or **Show chains** on a run, tool or provider. One filter applies at a time. Focusing a different group replaces the prior filter. **Back** returns to an earlier local report. **Coverage** explains missing bytes and **Findings** identifies prominent child chains and repeated builds when supported.

```sh
agentmeter storage writers --since 7d --by chain --labels --json
agentmeter storage writers --since START --until END --by run --filter-by chain --filter CHAIN_KEY --labels --json
agentmeter storage writers --since START --until END --by tool --filter-by run --filter RUN_KEY --labels --json
```

Replace `START` and `END` with the first report's `from` and `until`. Use a chain's `rows[].key` as `CHAIN_KEY`, then a run's key as `RUN_KEY`. Alternatively, use the overview's `writerFinding.by` and `writerFinding.key` together. The key is a 16-character lowercase hexadecimal selector. Keep the same machine and time bounds. Captions such as **Run 1** are assigned within a report and can change order.

| `--by` | What gets grouped |
|---|---|
| `chain` | A provider and the ordered executable names from the recognized client to the writer. Repeated launches can share a chain. |
| `run` | A sampled launcher lifetime. An observed build tool such as Cargo groups its compiler and linker children. Otherwise the first non-shell child, or the first child if all are shells, anchors the group. Direct clients have their own lifetime. |
| `category` | The writer's tool class, such as compilers, build tools, file tools or AI clients. |
| `tool` | The executable at the writing end of the chain. |
| `provider` | The AI client family associated with the chain. |
| `folder` | A working directory matched at both polls against a [locally opted-in project](storage-work-folder.md). A matching process may write elsewhere. |
| `session` | A unique provider session matched to the AI process lifetime across both polls. |
| `job` | A provider terminal job matched to that session and its child branch across both polls. |

A run is an observed process lifetime. A persistent build daemon can handle several builds, and one build can start several launchers. A restart or gap can break the link. The writer report only ranks positive observed write deltas. A process must retain its identity and parent chain across consecutive polls. Coincident activity alone cannot identify a writer. When folder, session or job evidence is missing, a **No … match** row keeps that activity visible.

**Check attribution coverage before interpreting the ranking.** `trackedWriteBytes` is the amount with retained chain detail. `unlinkedWriteBytes` is the remainder of the AI process total. `breakdownPct` measures how much AI activity has chain evidence. `selectedWriteBytes` follows the active filter. The host total and `indirectPct` still refer to the entire interval. The chart compares host bytes with that selection. A row's `peakWriteBps` is the highest retained writer rate in the group, not a sum of individual peaks.

The summary and ranking can differ. Each interval retains up to 16 leading tool groups and a separately bounded set of up to 16 chain records. Old history can have totals without names or chains. Short-lived, reparented or unpaired processes can leave gaps. Check `legacySamples`, `limited`, `runsLimited`, `breakdownPartial` and the notes. Returning fewer rows with `--limit` leaves the underlying totals unchanged. `--compact` on the writer command omits its time series.

Local CLI output masks names by default. `--labels` can show providers, executable basenames and enrolled folder aliases. It keeps session and job labels anonymous. Writer CSV leaves out names and paths, even with `--labels`. Treat exports as private usage information.

## Compare disk and process bytes

The platform evidence guides cover [Mac process and controller counters](storage-evidence-macos.md), [Windows transfers and disk requests](storage-evidence-windows.md), [Linux task and cgroup charges](storage-evidence-linux.md) and [SSD firmware counters](storage-evidence-drives.md). Missing final process observations appear as `lostProcessEndpoints` including the subset `lostChildEndpoints`. These count observed lifetimes whose final counters could not be verified. Short jobs entirely between polls remain unobserved. A missing count on older history stays unknown. New matched comparisons exclude polls known to lack process evidence. Observed bytes remain in the totals.

The matched ratio compares counters with different scopes and timing. Cached writes, writeback, metadata and other volumes can make them diverge. Earlier windows with coarser alignment are marked `legacy-window`. A zero denominator, incompatible counters or process bytes above host bytes leave the ratio unavailable. Any remainder is an arithmetic difference, with no established owner.

| Platform | Ordinary history | Stronger evidence during a workload |
|---|---|---|
| macOS | Process disk I/O across volumes and host writes on `disk0` | [Mac disk check](storage-mac-audit.md) compares process and disk counters with a uniquely matched NVMe controller when possible. |
| Linux | Per-thread write charges and whole-device disk activity | [Linux disk check](storage-linux.md) reads block writes charged to eligible, isolated AI control groups. |
| Windows | Process transfers can include network and device traffic. Disk share is withheld. | [Windows disk check](storage-audit.md) can link completed disk requests to verified issuing threads when access is available. |

On Linux, [the kernel can charge a write when a page becomes dirty](https://docs.kernel.org/filesystems/proc.html). Deleting a temporary file can prevent a later disk write. Current collection pairs each task across observations. Older process-wide counters can include children that a parent waited for. A range containing those readings can show `comparison: inclusive-children`. Both ratios are withheld because the historical totals may count some child activity twice. Narrow the window to newer samples to compare like counters.

Use **Check disk writes** during the workload you want to investigate, or explicitly start one short foreground check. This check does not change permissions or run automatically.

```sh
agentmeter storage audit --seconds 10 --start --json
```

## Find space that accumulated

For a cleanup followed by a build spike, check [Where space changed and retained build files](storage-folders.md#investigate-a-rise-in-occupied-space). The `footprint.balance` object includes the signed difference for the selected complete inventories and, where present, a `peak` covering the largest unexplained rise. The same evidence is available on an authorized Fleet reporter.

**Explore writers** in the inventory details keeps both endpoints and omits any sample crossing the opening boundary. The CLI equivalent uses the returned `observed.from` and `observed.until` values with `storage writers --since START --until END --whole-samples --by chain`. Normal chart ranges continue grouping by sample end. A large process byte count and a similar change in occupied space can be coincidental. Use a project inventory as additional evidence.

```sh
agentmeter storage footprint scan --json
agentmeter storage footprint --json
agentmeter storage folders add --path "$PWD" --alias Project --apply --json
agentmeter storage folders scan --alias Project --labels --json
agentmeter storage folders history --alias Project --json
```

Run the project commands from the folder you intend to track. **Measure AI data** checks known tool folders on the home volume, including supported model stores, app data, session history, worktrees and AgentMeter itself. Its inventory uses filesystem metadata and stores totals by tool. It excludes unrelated projects, arbitrary alternate paths and general development caches. It can include human-created data and downloads managed by a tool.

**Details** shows which files contribute to each measured total. Codex worktrees separate checkouts, builds, dependencies and Git objects. Cursor desktop separates user data, caches, the state database and its [SQLite log and shared-memory files](https://www.sqlite.org/wal.html). The default Ollama, LM Studio and Hugging Face model stores show blobs, manifests, snapshots and weight files where their names identify the format. The scanner never opens a model or database.

**Build folders → Details** separates [Git object packs and indexes](https://git-scm.com/docs/gitrepository-layout) under `.git/objects/pack` from other object-store files. The walk stays inside the chosen folder. When a worktree has a pointer file in place of a Git directory, select the main checkout separately to measure its object store. Multiple worktrees can use it.

The local and Fleet reports put these subtotals in `retained.rows`. They are already included in their parent. Links between categories count once under **Shared file links**. Across known tool folders, the first location receives the allocation. A partial scan shows observed files only. Older scans without the breakdown and replaced directories need a new baseline. Two comparable scans give changes in allocation and file length, even when a category shrinks to zero. Overwriting a file can produce many writes while its size stays constant.

**Writers between scans** uses `retained.writers.from` and `until` with the whole-sample query above for intervals up to 90 days. On a managed machine, include both scans in the selected period. The writer list covers the machine and cannot establish which process changed a particular file.

**Largest increase** identifies the known tool folder with the biggest measured gain since the prior complete scan. The largest folder might have stayed the same size. One folder can grow while total allocation shrinks. Local and managed reports expose the label and byte change in `largestIncrease`, with `baselineAt` and `at` for the comparison. Partial scans do not replace this baseline. A new folder needs an earlier measurement or a confirmed absence. The scan identifies where space accumulated. It cannot establish which process created every file.

**AI tool folders → Details** shows the last scan, recent complete snapshots and a breakdown by tool. `allocatedBytes` measures space charged to files. `logicalBytes` measures file lengths. Compression, sparse files, clones, shared blocks and snapshots can separate these figures from unique physical space or the space a cleanup would recover. A complete empty inventory is zero. A partial scan reports only observed allocation and withholds the share. Check `at`, `stale` and `partial` before comparing it with today's free space.

The scanner deduplicates hard links across known roots, skips symlinks, placeholders and nested filesystems, and stops after 250,000 entries, 64 levels or a ten-second work budget. A slow filesystem call can extend elapsed time. `history` can contain 366 earlier complete points plus the current complete scan. `growthBytes` compares complete allocations across scans. `spaceChangeBytes` in the main summary instead tracks changes in system volume availability across the selected period, including non-AI activity.

Use [Build folders](storage-folders.md) for source trees, dependency caches and build products. Compare changes in `target`, `.build` and `node_modules` with the writer timeline. On Mac and Linux, **Link working directory** is a separate per-folder opt-in. [Working-directory evidence](storage-work-folder.md) helps identify the project a tool was working in. It cannot prove the destination or authorship of individual files. The project and built-in inventories can overlap. Avoid adding them. Removing a tracked folder leaves its files in place.

Compare `growthBytes` with `homeUsedChangeBytes` for the same two complete scans. The first measures change in known tool allocations. The second measures change in space used on the home volume. Each can rise or fall independently. Both can overlap, so their difference cannot identify a writer. Use **Build folders** to investigate projects or caches outside the known folders. Check the baseline if you move your home directory. The system capacity chart uses the period you selected separately.

## Watch the SSD

```sh
agentmeter storage health --refresh --json
agentmeter storage health --json
```

One explicit check establishes a baseline when the system supplies a stable device identity. Check again later for the change in host bytes written, percentage points of estimated endurance consumed and media errors. For eligible native intervals beginning within the past 90 days, `change.observed` can include contemporaneous whole-machine readings. The [drive health guide](storage-health.md) explains matching, stale readings, imports and access limits.

An unchanged endurance estimate can accompany many gigabytes of writes. Device host bytes cover all workloads and omit internal flash writes. Avoid multiplying a write ratio by the lifetime wear estimate. Their time spans and scopes differ.

## Optional schedules and warning threshold

Checks default to manual. Open **Details** on **Drive health**, **AI tool folders** or a selected build folder. Choose a six-hour or daily interval and save it separately for each. The CLI previews each change unless you include `--apply`.

```sh
agentmeter storage health schedule --every-hours 6 --apply --json
agentmeter storage footprint schedule --every-hours 24 --apply --json
agentmeter storage folders schedule --alias Project --every-hours 24 --apply --json
agentmeter storage budget --weekly-tb 1.5 --apply --json
```

Use `off` in place of the interval or threshold to disable a setting. The `schedule` object on health and footprint reports exposes `state`, `everyHours`, `lastAttempt` and `nextAt`. Folder rows report `nextScan`. An explicit check postpones the next scheduled one. The collector does not backfill missed intervals. Health checks can wake a drive and folder inventories do metadata work even if you are not building.

On macOS, leave **Measure AI processes and system load** enabled. Closing the window can leave the collector running. Quitting stops it. Windows and Linux use the active desktop collector. It checks for due work about every five minutes during collection. Scheduled scans do not install an operating-system task.

For a headless installation use `agentmeter fleet watch --history` as a continuing watcher. This also polls any configured Fleet registrations. It yields to an active desktop collector. Check `localHistory.state` in the watch result. After an accepted local history sample, the watcher finishes at most one due drive, AI tool or project check, including with `--once`. Skipped or duplicate minutes start no work. A continuing watcher is needed to pair process lifetimes across cycles. Plain `fleet watch` and `report --history` do not run these scheduled checks.

For session and job attribution, a hub can reuse the usage snapshot captured with the process sample. A history-only watcher can check bounded local status metadata for active or waiting Claude sessions in enabled profiles. Probing for Claude terminal jobs is available on Mac only. An attribution needs matching evidence at both polls. Earlier status cannot fill in a missing observation. The writer history keeps anonymous links and does not store raw session or job IDs.

The weekly alert compares a user-selected decimal TB threshold with covered bytes in the preceding 168 hours, regardless of chart selection. It warns at 80% and records whether 100% was reached. On Windows only the host disk counter can trigger it. A threshold neither predicts SSD life nor stops a process.

## Inspect a managed machine

While viewing Storage, choose a machine from **This computer**. You can also open **Tools** under **Fleet → Management** and choose **Storage** or **Write attribution**. Inspect the machine identity and age first. Live inspection requires a reporter with AgentMeter 0.8.0 or later. The largest unexplained increase, retained build categories and complete-sample writer filter require 0.8.1 on both ends. A cached report is read-only. Changing the period or writer grouping can require a new snapshot. **Review live read** lets you confirm a request to the selected reporter. A live read of a saved scan does not run a new scan.

Open **Details** on the remote overview to see saved schedules where reported. **Next check due** is the earliest eligible time for the collector. **Last scheduled attempt** can be a failed check. Compare it with the actual measurement time and status. Older snapshots can omit the schedule entirely.

```sh
agentmeter manage tools studio --json
agentmeter manage inspect studio storage --since 7d --source cached --json
agentmeter manage inspect studio storage --since 24h --bucket hour --timezone UTC --source live --expected-id MACHINE --json
agentmeter manage inspect studio storage writers --since 7d --by chain --source live --expected-id MACHINE --json
agentmeter manage inspect studio storage writers --since 7d --by chain --source cached --csv
agentmeter manage inspect studio storage writers --since START --until END --by run --filter-by chain --filter CHAIN_KEY --source live --expected-id MACHINE --json
agentmeter manage inspect studio storage footprint --source cached --json
agentmeter manage inspect studio storage folders --source cached --json
agentmeter manage inspect studio storage health --source cached --json
agentmeter manage inspect studio storage budget --source cached --json
```

Replace `studio` with the enrolled alias and `MACHINE` with its verified installation ID. Use the bounds and opaque key returned by that reporter. Managed keys differ from local ones. Managed requests reject `--labels`. Recognized tool names can appear, while custom executable names, project aliases and paths stay private. Check `fleet.sampledAt`, `fleet.stale` and `fleet.expiresAt`. The default cache lookup needs the exact selection and valid authorization. A new query may have no cached result.

Managed queries support up to 90 days and 100 rows, with up to 31 days for hourly storage buckets. To align calendar boundaries and display times across machines, request the same time zone, such as `--timezone UTC`. The reporter's default geographic zone stays private. Without a selection, the controller displays timestamps in its own zone. If a response exceeds 256 KiB, shorten the interval or request fewer rows.

Use `--csv` in place of `--json` for the managed overview or writer ranking. The controller renders the selected report with the machine ID, enrollment alias, observation time, source and counter type. Protect the export as private data. See [tracing a build across managed reports](fleet-tools.md#trace-a-build) and [saved selections](fleet-coverage.md#save-the-selection-on-this-controller).

### Review a managed change

Inspection requires the reporter's `storage` grant. The following changes require an operator or administrator with both `storage` and `storage-control`. In **Fleet → Management**, select the target, choose an available action and review it before applying. Each example creates an independent preview. Use only the one you intend to request.

```sh
agentmeter manage preview studio write-budget 1.5 --expected-id MACHINE --json
agentmeter manage preview studio health-schedule 6 --expected-id MACHINE --json
agentmeter manage preview studio footprint-schedule 24 --expected-id MACHINE --json
agentmeter manage preview studio folder-schedule FOLDER_ID 24 --expected-id MACHINE --json
agentmeter manage preview studio health-refresh --expected-id MACHINE --json
agentmeter manage preview studio footprint-scan --expected-id MACHINE --json
agentmeter manage preview studio folder-scan FOLDER_ID 5000 --expected-id MACHINE --json
agentmeter manage preview studio folders-scan --expected-id MACHINE --json
agentmeter manage preview studio disk-audit 10 --expected-id MACHINE --json
```

Use the opaque `id` from the target's managed `storage folders` report for `FOLDER_ID`. A `folder-scan` measures one registered project. A `folders-scan` shares one work budget across all registered folders. Both accept a budget of 1–30,000 milliseconds and default to 5,000. A `disk-audit` samples for 1–30 seconds. Choosing a project path, linking a working directory, changing device access and importing SMART reports stay local. [Forgetting imported readings](storage-health.md#inspect-or-refresh-a-managed-machine) requires a separate administrator grant.

Check the installation ID, operation, expected effect and expiry in the preview. To proceed, replace `REQUEST` with that preview's request ID and apply it once before expiry. If it expires, request a new preview.

```sh
agentmeter manage apply studio REQUEST --apply --json
agentmeter manage status studio REQUEST --json
```

For a one-time check, inspect `measurement.state`. A completed request can still have missing or denied counters. Use a new live read to see the saved inventory or drive snapshot. A disk audit returns bounded measurements directly. A completed scan cannot be reversed. Settings changes may offer a recovery preview. See the [managed tools reference](fleet-coverage.md#operations-and-limits) and [control procedure](fleet-management.md).
