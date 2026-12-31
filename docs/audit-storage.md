# Storage measurement audit

**A writer, an occupied byte and a drive health counter answer different questions.** A compiler can rewrite a file, leave its size unchanged and exit before writeback. The three observations can also include the same activity. Never add them together or multiply a process share by the drive's endurance estimate.

This audit covers the shared Swift reporting engine and its storage adapters for 0.9.3. The examples use synthetic inputs. [Storage commands and Fleet permissions](storage.md) describe how to select the reporter, time zone and period. Check the response's source, sample times, age, counter kind, notes and coverage. A fresh response can contain old observations.

## Counter boundaries

| Platform | Ordinary process history | Host history |
|---|---|---|
| macOS | Darwin task disk bytes from `proc_pid_rusage`, including charges for disk requests across volumes. Deferred writes may land in a later sample or under a different task. [XNU accounting](https://github.com/apple-oss-distributions/xnu/blob/main/osfmk/kern/bsd_kern.c#L1229-L1243) | IOKit statistics from the parent of `disk0`, with a matching registry identity. This covers all workloads on that disk. [Mac evidence](storage-evidence-macos.md) |
| Linux | Paired `read_bytes` and `write_bytes` per task under `/proc/PID/task/TID/io`. Charging dirty pages can precede completion or cancellation. Truncation may cancel another task's work, so subtracting `cancelled_write_bytes` per writer would misassign it. [Kernel accounting](https://docs.kernel.org/filesystems/proc.html) | Sum of completed read or written sectors × 512 bytes on eligible whole devices under `/sys/block`. Ignore partitions, upper layers and duplicate paths. Changes in device identity or failed pairing break the interval. [Kernel block statistics](https://docs.kernel.org/block/stat.html) |
| Windows | `ReadTransferCount` and `WriteTransferCount` from [process I/O counters](https://learn.microsoft.com/en-us/windows/win32/api/winnt/ns-winnt-io_counters). File, network and other device traffic can contribute. Process share of disk writes is unavailable. | Cumulative bytes behind the PDH `PhysicalDisk(_Total)` rates. Check counter type, valid status, advancing timestamp and nondecreasing bytes. Device changes can alter the aggregate's scope. [Windows evidence](storage-evidence-windows.md) |

For an accepted counter pair, `bytes = end − start` and `bytes/s = bytes ÷ elapsed seconds`. A fresh unchanged pair measures zero. A missing baseline or a reset leaves the delta unknown. The Qt bridge reconstructs bytes by rounding the product of rate and measured seconds. Process pairing requires the same executable and lifetime, plus the same recognized owner for a child. Detached services and inaccessible processes can escape attribution.

Linux whole-process counters can include a [reaped child's accounting](https://github.com/torvalds/linux/blob/v6.12/fs/proc/base.c#L2856-L2922). Current collection follows individual threads. An independently timed birth after the previous capture permits an initial thread charge only alongside a stable task in the same process and time namespace. Churn still marks that poll partial. Old inclusive histories retain observed totals with a warning and suppress process-to-host and child shares. [Linux pairing rules](storage-evidence-linux.md)

## Time and coverage

The [collector](../src/Engine/StorageObservation.swift) accepts bounded poll durations of 0.1–95 seconds. It sums observed deltas until at least 60 seconds or 120 polls, with earlier flushes on discontinuity. Activity in gaps is unknown. The [report](../src/Engine/StorageReport.swift) uses integer end times in `[from, until)`. Calendar buckets follow the selected time zone. Ordinary ranges assign the whole delta to its ending bucket. Writer queries with `--whole-samples` and joins to inventory or drive checks exclude the opening straddler. A check from A to B uses archive bounds `[A + 1, B + 1)`.

Each accepted end must advance. To allow for integral timestamps, an elapsed interval may exceed the separation of ends by up to 1.05 seconds. Larger overlaps are rejected before rollup and on archive read. Coverage accumulates measured durations with clipping at the selected range, caps them at the range length and rounds to seconds once. Boundary buckets may show partial coverage even with a continuous collector.

- `coveragePct = 100 × measuredSeconds / rangeSeconds` uses host write observations.
- `observerCoveragePct = 100 × observerSeconds / rangeSeconds` uses process write observations. A partial process inventory can still measure bytes. Neither duration measures how many tools escaped observation.
- `aiSharePct = 100 × Σ matchedAIWriteBytes / Σ matchedHostWriteBytes`. Use coincident eligible subtotals, including only the clean parts of mixed minutes. Require positive host bytes and compatible counters. If process bytes exceed host bytes, the ratio and arithmetic remainder are unknown. When available, `otherWriteBytes = matchedHostWriteBytes − matchedAIWriteBytes` has no established owner. Legacy aggregate-only windows use coarser alignment.
- `indirectPct = 100 × childWriteBytes / aiWriteBytes` requires a positive denominator balanced by direct and child subtotals. Disabling child tracking limits scope and suppresses this share. The host ratio can still describe direct-only intervals. Independent service or runtime views can overlap these totals.

A measured process may lose its endpoint later. Missing final readings, including PID reuse, are part of `missingProcessSamples`. Never add `lostProcessEndpoints` again. An incomplete survey cannot establish a disappearance count, and a tool born and gone between polls is invisible. Known gaps prevent a claim of zero share even when the measured polls are quiet.

**Example.** Four 10-second polls each measure 100 host bytes. The processes report 50, 4, 0 and 25 bytes. The first inventory was incomplete, so the first two pairs lack reliable boundaries. Both time coverages can reach 100% with `partial = true`. Preserve 400 host and 79 process bytes. The last 20 seconds support a ratio of 25 / 200 = 12.5% on comparable platforms. Dropping the final active poll leaves a zero numerator with known gaps, so the share is unavailable.

## Writer rankings and launch chains

[Attribution](../src/Engine/StorageWork.swift) checks stable, age-ordered parent links up to the same recognized owner at both polls. The writer contributes its own delta once. Its ancestors supply context. The first recognized build launcher anchors a run. A stable matching session, terminal job or opted-in working directory provides additional evidence. A directory match describes where a process worked and cannot establish a file destination.

The archive retains up to 16 leading process groups and a separate top 16 launch records per window. Their rankings overlap. Repeated keys or contradictory detail exceeding independently known byte totals invalidate the affected breakdown. Aggregate observations remain available. Missing attribution can also reflect short lifetimes, ambiguity, truncation or older samples.

- `unlinkedWriteBytes = aiWriteBytes − trackedWriteBytes` when both are known. Without any retained detail the whole observed total remains unlinked.
- `breakdownPct = 100 × trackedWriteBytes / aiWriteBytes`. A row's `sharePct` uses the selected bytes after filtering and before the row limit. A row's peak is its largest retained writer rate. The overview peak is the highest aggregate poll rate when poll detail exists.
- A synthetic client writes 2 bytes, its launcher 5, its compiler 80 and its linker 13. The run has 98 bytes. The machine's linked total is 100. The compiler supplies 80% of all linked bytes and about 81.6% when filtering to the run.

## Occupied space and growth

[Folder walks](../SharedCore/StorageFolders.c) inspect metadata. Logical bytes sum file lengths. On Unix, allocation uses [allocated blocks](https://developer.apple.com/library/archive/documentation/System/Conceptual/ManPages_iPhoneOS/man2/stat.2.html) × 512. Windows uses [allocation size](https://learn.microsoft.com/en-us/windows/win32/api/winbase/ns-winbase-file_standard_info) or [compressed allocation](https://learn.microsoft.com/en-us/windows/win32/api/winbase/ns-winbase-file_compression_info) for sparse or compressed files. Allocation can include shared blocks. Neither the allocation nor a drop in it guarantees space recoverable by deletion.

Each inventory credits a hard-linked file once by volume and file identity. The built-in inventory credits the first eligible root. A registered project has its own standalone total. Separate projects can share files, and projects can overlap built-in locations. Links, nested mounts, cloud placeholders, denied metadata, time limits and a changing filesystem restrict coverage. Incomplete scans show observed subtotals and preserve the prior complete baseline.

| Reading | Calculation |
|---|---|
| Tool footprint | `growthBytes = current allocated − baseline allocated`. When measured on the home volume, `used = volume total − volume free`. Exclude incompatible Windows caller quotas. Report share only for a complete allocation within positive used space. |
| Capacity chart | `spaceChangeBytes = first available − last available` to the caller. A capacity change invalidates this difference. A matching size alone cannot prove disk identity. |
| Build folder | `growthBytes` measures logical change here. `allocatedGrowthBytes` measures allocation change. A changed directory identity starts a new baseline. |
| Same-period balance | `gapBytes = change in home used − change in tool allocation`. Retain the sign. Search complete pairs for the largest positive gap with positive home growth, preferring a shorter interval on ties. |

A confirmed home volume or capacity change breaks comparison even across missing metadata. Legacy comparisons can remain unverified. For example, a rise in used space of 4,500 bytes with 120 additional tool bytes leaves a gap of 4,380 bytes. That difference alone identifies no writer.

[Build evidence](../src/Engine/StorageBuildEvidence.swift) classifies current allocation by file creation and modification times in `[from, until)`. A created file whose last modification predates the end contributes to `unchangedBytes`. A pre-existing file modified in the interval contributes its entire current allocation to `changedBytes`. Require paired evidence on eligible files. APFS private size and full-clone references have independent availability. Older records lacking those distinctions can lose an unproven zero. Deleted files disappear, copied dates can mislead, and the walk spans time. See [scan budgets and continuation limits](storage-folders.md).

## Device health and explicit checks

The [NVMe health log](https://learn.microsoft.com/en-us/windows/win32/api/nvme/ns-nvme-nvme_health_info_log) counts host data in thousands of 512-byte units, rounded up. Device-internal flash writes and metadata are outside this count. A raw zero for this counter supplies no reading. Keep decimal strings for counters beyond signed integer range.

For a change of five units the conversion gives 2,560,000 bytes. Either endpoint can be rounded up by as much as 999 × 512 bytes. The difference therefore lies between 2,048,512 and 3,071,488 bytes under this rounding model. Even an unchanged counter can conceal 511,488 bytes. A [daily average](../src/Engine/StorageDeviceHistory.swift) requires three or more consecutive eligible readings over 1–30 days and at least 100 units of change. Round `deltaBytes × 86,400 / elapsedSeconds` once. Device changes, ambiguous identity and counter decreases break continuity.

The vendor's lifetime endurance estimate can exceed 100%. A move from 7% to 10% is three displayed percentage points. A value of 255 is saturated and cannot support a precise delta. A clear critical-warning mask means no reported warning. An explicit pass is a separate result. Current health expires after 15 minutes for live adapter readings, one hour for smartd and one day for imports. Historical changes keep their original dates. Imported reports never acquire this machine's process evidence. [Drive interpretation](storage-evidence-drives.md)

An authorized 1–30 second check uses different evidence on each platform. Its results stay separate from the minute archive.

- [macOS](storage-mac-audit.md) aims for four process polls per second. It can recover a verified exited process's final delta once. A unique matched NVMe controller may provide a surrounding interval separate from `disk0` and the processes.
- [Linux](storage-linux.md) compares [cgroup v2 write charges](https://docs.kernel.org/admin-guide/cgroup-v2.html#io) for eligible, stable, isolated groups against surrounding whole-disk changes. Exclude a shared terminal and withhold group bytes on a per-disk excess. No process split follows from a group charge.
- [Windows](storage-audit.md) matches completed disk writes to verified [issuing threads](https://learn.microsoft.com/en-us/windows/win32/etw/diskio-typegroup1). Loss, corrupt events or completions exceeding the host bracket suppress attribution. When linked, observed bytes equal linked plus unassigned bytes. The bracket is a check on the total.

## Collection cost, Fleet and reproduction

Normal history reuses the machine archive. Minute rollups hold up to eight pending records. The Mac collector bounds its subsequent queue at 60. A blocked writer can therefore leave gaps. The [headless watcher](../src/Engine/FleetSync.swift) yields to a fresh collector or an already observed UTC minute. The history query merges overlapping indexed ranges and skips unnecessary detail. `monitorWriteBytes` measures observed AgentMeter process activity, including work beyond persistence and subject to the same OS limitations. Database size cannot establish cumulative write traffic. No fixed per-day overhead is assumed.

**Measured overhead in a synthetic fixture.** The [week replay](../Tests/storage_benchmark.py) stored 10,080 minute records in a 10,465,280-byte SQLite file. Compact, overview, chain and run queries all preserved the record count and file size. On macOS, three additional debug CLI launches per mode measured a median 36,864 process write bytes each for compact, overview and run queries. A version check in the same marked fixture had the same median. The test profile loads its feed catalog before dispatch. A 60-row control observed the [SQLite shared-memory index](https://www.sqlite.org/walformat.html) change even on a version check while the main file retained its size and modification time. [Read-only queries can require companion files](https://www.sqlite.org/wal.html). These measurements include test setup within each launched process. They cannot isolate the query's incremental cost or establish production collector overhead.

Manual checks are the default. Optional schedules run at six or 24 hours. Working-directory matching is opt-in on supported systems, with up to 512 matches attempted per poll and a six-millisecond work budget checked between calls. A weekly warning compares observed bytes over the last 168 hours with a user budget in decimal TB. Warning starts at 80% and `over` at 100%. Windows and older inclusive Linux counters leave only host writes eligible.

Fleet inspection requires the storage grant. A new remote audit or scan additionally requires the corresponding control permission and reviewed action. Stale history describes its original interval. Unavailable evidence on a selected machine cannot be filled with the controller's counters. Private names, paths, device identifiers and working-directory consent stay local. Check older reporters for missing detail and narrower coverage.

Run the synthetic cases from the repository root with SwiftPM, Clang and Python on macOS. The Linux fixture redirects all counter reads to generated files. The CLI fixture marks a temporary profile and verifies it cannot start an actual disk check.

```sh
scratch=$(mktemp -d)
swift test --jobs 2 --scratch-path "$scratch/build" --filter Storage
python3 Tests/storage.py "$scratch/build/debug/agentmeter"
python3 -B Tests/storage_benchmark.py "$scratch/build/debug/agentmeter" --repeat 1
clang -std=gnu11 -DAM_LINUX_IO_FIXTURE=1 -I SharedCore/include Tests/StorageLinuxIO.c SharedCore/LinuxStorageIO.c -o "$scratch/linux-io"
"$scratch/linux-io"
clang -std=gnu11 -I SharedCore/include Tests/StorageFoldersEvidence.c SharedCore/StorageFolders.c -o "$scratch/folders"
"$scratch/folders"
```

[Coverage](../Tests/Portable/StorageEndpointTests.swift), [overlap](../Tests/Portable/StorageTests.swift), [writer chains](../Tests/Portable/StorageWriterTests.swift), [volume changes](../Tests/Portable/StorageCapacityTests.swift), [file evidence](../Tests/Portable/StorageBuildEvidenceTests.swift) and [drive continuity](../Tests/Portable/StorageDeviceEvidenceTests.swift) are independently reproducible. Synthetic checks establish arithmetic and failure behavior. A hardware-specific claim still requires the corresponding native counter and its access conditions.

## Second audit

The second pass compared the counter contracts with source and challenged the first implementation with synthetic events, including failures. No hardware queries, background scans, tracing sessions or new privileges were used.

| Evidence | What changed or was verified |
|---|---|
| Linux task charges | A stable thread moved from 10 to 30 bytes. A replacement worker reused an ID, was born on tick 101 after the first capture closed at 100, and had 4,096 bytes by tick 200. The old calculation counted 20. The corrected result is 4,116 with partial coverage. A birth on tick 100 remains ambiguous. Linux [initializes](https://github.com/torvalds/linux/blob/v6.12/kernel/fork.c#L2155) and [zeroes](https://github.com/torvalds/linux/blob/v6.12/include/linux/task_io_accounting_ops.h#L41-L44) each new task's counters. The reader checks the [boot clock and namespace](https://github.com/torvalds/linux/blob/v6.12/fs/proc/array.c#L554-L556) and requires a stable sibling in the same process. |
| macOS task and device | A failed inventory at the baseline, an intermediate poll or the end now makes a foreground disk audit partial, even if every visible task paired. Verified bytes remain available. [XNU v2](https://github.com/apple-oss-distributions/xnu/blob/main/bsd/kern/kern_resource.c#L3200-L3217) reads the individual task's [I/O statistics](https://github.com/apple-oss-distributions/xnu/blob/main/osfmk/kern/bsd_kern.c#L1229-L1243). XNU can itself return zero if those statistics are absent. A zero pair only establishes an unchanged reported counter. |
| Windows process and disk | The managed summary also suppresses host percentages and remainders derived from [process transfers](https://learn.microsoft.com/en-us/previous-versions/aa394323%28v%3Dvs.85%29). A receipt cannot contain more positive-byte completions than bytes or allocate unmatched requests to writers. The portable event ledger uses distinct [start](https://learn.microsoft.com/en-us/windows/win32/etw/diskio-typegroup2) and [completion](https://learn.microsoft.com/en-us/windows/win32/etw/diskio-typegroup1) events. It checked 128,000 completions across 64 combinations of thread loss, decode errors, lost events, dropped buffers and host-counter contradiction. |
| NVMe history | A same-second replacement could erase evidence of a drop from four power cycles to three, creating a false 210-unit change of 107,520,000 bytes. The affected baseline now breaks if the replacement loses a continuity counter, retreats, or conceals an earlier reset. Fleet verifies a daily rate against visible cumulative readings, ordering and elapsed time. With more than 32 earlier readings the controller can check only the visible suffix and the claimed aggregate. Signed chart values may be missing above the integer limit. |

**Observed time.** Per-field byte rates divide a delta by the time its own counter was measured. In a 60-second rollup with 1,000 bytes over ten measured seconds and 50 missing seconds, the rate is 100 B/s. A measured zero over those final 50 seconds would instead give 16.67 B/s. Direct, child, monitor and host measurements may cover different seconds. Add measured byte counts when their scopes form a partition. Rates with different denominators cannot be added. Integer Fleet fields retain their previous whole-byte-per-second precision.

The [timing record](../src/Engine/StorageTiming.swift) is local and optional. It stores partial durations and up to 16 measured runs each for host, process and coincident coverage. A complete rollup needs no extra record. Older windows retain their original host and process durations when present. Individual read or subgroup durations absent from older archives use the original whole-window convention. If a selected range includes only the tail of a mixed window, known positions determine coverage. Without positions, the guaranteed duration is `max(0, observed − excluded seconds)`. This lower bound can understate coverage. Ordinary totals still assign a whole sample's bytes and rates to its end. Use `--whole-samples` for comparisons requiring a complete writer interval inside the range.

Timestamp rounding now has a shared allowance across consecutive samples. For each accepted interval the earliest feasible end offset is `max(0, prior offset + duration − separation of ends)`. Above 1.05 seconds, the collector and archive reject the overlap. A growing gap closes the rollup instead. Twenty alleged two-second samples with one-second timestamp steps previously supplied 40 seconds. The nominal span is 21 seconds, or at most 22 seconds allowing for endpoint precision. The new reducer admits 11 deltas. Actual subsecond alignment and the timing of an individual write inside a poll remain unknown.

**Limits.** An exited thread's unobserved tail and an entire short-lived process between polls remain missing. A [Linux cancellation](https://docs.kernel.org/filesystems/proc.html) can affect another task's dirty pages, so gross charges are retained. Whole-device [completed sectors](https://docs.kernel.org/block/stat.html) remain separate. The Mac disk, Linux device set and Windows host bracket cover all workloads within their respective scopes. Deferred writes, unrelated volumes and controller rounding prevent assigning flash wear to a tool. The [NVMe log](https://learn.microsoft.com/en-us/windows/win32/api/nvme/ns-nvme-nvme_health_info_log) reports rounded host data and a vendor endurance estimate. An unchanged unit counter can still conceal 511,488 host bytes. The synthetic proofs cannot establish driver availability, firmware accuracy or unobserved NAND traffic on a particular machine.

The [coverage tests](../Tests/Portable/StorageTimingTests.swift) compare six polls in every one of 64 availability patterns against a separate per-second count for all 60 trailing ranges. The [drive tests](../Tests/Portable/StorageDeviceEvidenceTests.swift) include an internally consistent but incorrect rate, and the [Windows receipt tests](../Tests/Portable/FleetStorageControlTests.swift) include impossible counts. Run the storage suite above plus the following checks.

```sh
swift test --jobs 2 --scratch-path "$scratch/build" --filter FleetInspectionFormatTests
clang -std=gnu11 -Wall -Wextra -Werror -I SharedCore/include Tests/StorageETWLedger.c SharedCore/StorageDiskAudit.c -o "$scratch/etw-ledger"
"$scratch/etw-ledger"
```
