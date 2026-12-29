# Understanding disk writes, growth and SSD health

Start in **Storage → Overview**. A build can write hundreds of gigabytes while keeping only a small new cache. A downloaded model can occupy most of your free space while producing no writes today. Use the three measurements together.

| Question | Look at | What it establishes |
|---|---|---|
| Which tools wrote during the spike? | **Writers** and **Live I/O** | Measured writes or transfers from recognized clients and their child processes, such as compilers. Select a chart interval to narrow the ranking. |
| What is still on disk? | **AI data** and **Folders** | Space allocated to known tool data and changes in selected development directories. |
| What reached a drive? | **Drive health** and the foreground disk check | Host disk counters, controller writes, and vendor-reported wear when supported. |

## Read an existing history

```sh
agentmeter storage --since 7d --json
agentmeter storage --since 24h --bucket hour --labels --limit 10
agentmeter storage --since 30d --compact --json
agentmeter storage --since 90d --bucket day --csv
```

The overview reads saved data and current filesystem capacity. It never walks your projects, starts a benchmark or contacts a peer. For real-time rates, use **Live I/O** or `agentmeter impact --json`. Enable process monitoring on the desktop or run a headless reporter with `fleet watch --history` to accumulate history. A new installation has no retrospective process attribution.

- `--since 7d` means the preceding 168 hours. The same rolling rule applies to 24h, 30d and 90d. Calendar dates use local midnight unless you give a time zone. Use Unix seconds for an exact range, with an inclusive start and exclusive end. Each saved sample belongs to the bucket containing its end timestamp. Buckets follow the selected time zone, including daylight saving changes.
- Query up to 366 days, subject to the history retained on this machine. Hourly results cover at most 31 days. The archive contains only observed deltas. Missing periods never get a projected total.
- The **summary** includes `hostWriteBytes`, `aiWriteBytes`, `directWriteBytes`, `childWriteBytes`, `monitorWriteBytes`, `coveragePct`, `observerCoveragePct` and `partial`. The monitor's own counter helps quantify collection overhead. It is already part of the machine's traffic.
- `--compact` returns the summary, weekly budget and coverage notes without the chart, names, drive details or folder inventories. CSV contains numeric time buckets and the counter type. Missing fields are blank in CSV and null in JSON. A measured zero stays zero.
- Process names and providers appear as numbered groups unless you request `--labels`. Each saved interval keeps up to 16 active writer groups by client, executable basename and direct or child role. A group can include several processes. Overflow sets `writersLimited`. Overall measured byte totals do not depend on that ranking. Older archives can supply aggregate writes with no writer names.
- The collectors roll up deltas from successive polls. Restarting a process, reusing a PID, losing its parent or crossing a long gap can prevent pairing. Check for missing processes and whether child tracking was enabled. A tool that starts and exits between polls can go unobserved.

## Compare disk and process bytes

On Mac, the host counter covers disk0 and the process counter is Darwin disk I/O across volumes. On Linux the host counter covers whole device-backed disks. Linux [process I/O](https://docs.kernel.org/filesystems/proc.html) is charged when pages become dirty. Writes can later be cancelled. Waited-for children can also appear in a parent's counters. Summing process counters can therefore overcount or miss storage activity. On Windows the regular process counter includes network and other transfers, so AgentMeter withholds a process-to-disk ratio.

`matchedAIWriteBytes` and `matchedHostWriteBytes` use only intervals with both readings. Earlier records have coarser alignment, marked `legacy-window`. Where the counters permit comparison, `aiSharePct` gives the ratio of those two byte totals. It can help locate unusually busy days. It cannot be interpreted as a measured fraction of a drive's writes or wear. A zero denominator, incompatible counters or a numerator larger than the host value leave the ratio unavailable. Any displayed remainder is an arithmetic difference with no claim about its owner.

For stronger evidence over a short workload, use the [foreground disk check](storage-audit.md). It requires an explicit start. [Mac](storage-mac-audit.md) compares process, disk and NVMe counters. [Linux](storage-linux.md) checks eligible cgroups with block I/O accounting. [Windows](storage-audit.md) can match completed disk requests to verified issuing threads when access is already available. The check never changes permissions. System writeback, filesystem metadata and internal flash writes can remain unattributed.

## Find space that accumulated

```sh
agentmeter storage footprint scan --json
agentmeter storage footprint
agentmeter storage folders add --path "$PWD" --alias Project --apply
agentmeter storage folders scan --alias Project --labels --json
```

**Measure AI data** checks an allowlist on the home volume, including supported model stores, application data, session history, worktrees and AgentMeter itself. It reads filesystem metadata and saves totals by tool. No individual filename or file content is saved. The result can include downloads or human-created files managed by a tool. It excludes unrelated projects, arbitrary alternate locations and caches shared by many development tools. An empty completed inventory is zero. A partial scan gives only the subtotal it measured.

The space share compares allocated bytes to used bytes on that volume at scan time. File length, allocation, unique physical blocks and recoverable space can all differ. Sparse files, clones, compression, shared blocks and snapshots matter. The walker deduplicates hard links across the known roots. It skips links, placeholders and nested filesystems, stops after 250,000 entries or 64 levels and has a ten-second work budget. An individual filesystem call can take longer. `history` retains the latest complete allocation observations, up to 366 earlier points. `growthBytes` compares complete measurements. A negative change means less allocation in that scope.

Use [development folders](storage-folders.md) for shared source trees, dependency caches and build products. Folder groups highlight growth in directories such as `target`, `.build` and `node_modules`. Compare that change with the writer timeline. The folder may also contain work by a person or another program. Do not add project totals to the built-in inventory because their contents can overlap. Removing a folder from AgentMeter leaves every project file in place.

## Watch the SSD

```sh
agentmeter storage health --refresh --json
agentmeter storage health --json
```

One refresh establishes a baseline if the system supplies a stable device identity. A later check of the same device can show host bytes written, percentage points of rated endurance consumed and media error changes. For up to 90 days between eligible native checks, `change.observed` also includes complete machine samples inside the drive interval. It lists coverage separately for host and process readings. The same machine totals can appear beside multiple drives. Never add those copies or assign them to a particular SSD. An imported report may come from another machine, so it receives no local process comparison.

Endurance used is the vendor's estimate. A device-wide change of zero percentage points can accompany many gigabytes of writes. The host counter excludes internal write amplification. A before/after difference cannot allocate flash wear to a specific app. The [drive health guide](storage-health.md) lists supported counters, access requirements, imports and stale readings.

## Optional schedules and warning threshold

Manual checks are the default. Each schedule needs its own opt-in. In the dashboard open the corresponding detail view, or use the following commands. Omit `--apply` to preview a change.

```sh
agentmeter storage health schedule --every-hours 6 --apply
agentmeter storage footprint schedule --every-hours 24 --apply
agentmeter storage budget --weekly-tb 1.5 --apply
agentmeter storage health schedule --every-hours off --apply
agentmeter storage footprint schedule --every-hours off --apply
agentmeter storage budget --weekly-tb off --apply
```

The desktop collector and a headless history writer check for due work while running. No separate service is installed. Health checks can wake a drive. A footprint check walks only the built-in roots. Both offer six-hour or daily intervals. An explicit check postpones the next scheduled one. A missed interval causes at most one attempt, including after a failure. Each project has its own independent dashboard schedule. All preferences stay local.

The budget is a user-selected threshold in decimal terabytes per rolling week. The dashboard warns at 80% and marks the threshold reached at 100%. It shows actual covered bytes, never an extrapolation across gaps. A Windows transfer total cannot trigger the disk budget. Choosing a budget does not supply an SSD endurance rating or stop any process.
