# Measuring AgentMeter overhead

Use the [benchmark harness](benchmark.py) on an otherwise quiet machine with release builds. It never opens the GUI or contacts a provider. Each binary gets its own temporary directory, marker file and synthetic logs. Before writing an index the harness requires the CLI to confirm an empty test profile. The script needs Python 3.10 or newer and the standard library.

## Run a comparison

From the repository root on Linux or macOS, supply the native and Qt console paths in a consistent order. On Windows use `python Tests/benchmark.py build-desktop/Release/agentmeter.exe`. Supplying one CLI also works on macOS and Linux.

```sh
mkdir -p work
python3 Tests/benchmark.py --output work/before.json .build/release/agentmeter build-desktop/agentmeter
# Rebuild the same targets in release mode with the change being evaluated.
python3 Tests/benchmark.py --baseline work/before.json --max-regression-pct 25 \
  --output work/after.json .build/release/agentmeter build-desktop/agentmeter
```

With no output filename the script prints JSON. It refuses to replace an existing report. Keep the same OS release, CPU model, core count, workload parameters and client order. The harness checks baseline compatibility before starting a long run and verifies each client’s identity before comparing results. Reports omit hostnames, personal directories, model output and account identifiers. They include hardware type, platform, method, sample counts, unavailable counters and the SHA-256 digest of the launcher. A launcher digest alone does not identify every linked library. Where available, the report records host load averages over one, five and fifteen minutes before and after the trial. These provide context for timing variation and do not measure AgentMeter’s CPU use. Run `python3 -B Tests/benchmark_test.py` to check fixture generation, aggregation and threshold behavior.

For a large history and a longer idle observation, use more records and polls. Each client below runs for at least 59 minutes.

```sh
python3 Tests/benchmark.py --records 500000 --hours 24 --repeat 15 --idle-count 60 --interval 60 \
  --output work/long-run.json build-desktop/agentmeter
```

## What each phase measures

| Phase | Work |
|---|---|
| firstLaunch, warmLaunch | The first and subsequent new CLI processes answering `--version --json`. The OS cache is left alone. |
| coldIndex | First import into an empty database. Two providers reuse response IDs, with one duplicate every ten records. The default 2,000 unique events account for 58,000 tokens. |
| firstQuery, warmQuery | First and subsequent detailed model queries over the complete indexed range. Elapsed time includes process startup and JSON serialization. |
| incidents | Read-only diagnostic queries must observe the archive without raising alerts for the uniform workload. The number of assessed checks can be zero with insufficient history. |
| warmIndex | Each unchanged reindex must consume no new JSONL bytes and insert no new events. |
| append, afterAppend | Add two events, verify precisely those bytes were consumed and both records appear in the next query. |
| idle | An index watcher polls unchanged logs five times by default, one second apart. Includes one process launch, four waits, polling and exit. No GUI, process sampler or network traffic is measured. |

The default five warm repetitions can be changed with `--repeat`. The watcher count and interval in seconds must multiply to at most 3,600. Set `--idle-count 0` for a short smoke test. Input size can range from two to one million records. Timestamps step back one second per event and wrap every hour by default. Use `--hours 24 --records 100000` to exercise a full day of historical diagnostics. The harness reports medians and nearest-rank p95 for each counter. With few samples the p95 is often the maximum. Treat the single first launch, import and idle window as individual observations.

Add `--chronological` to spread events evenly in ascending time order across the requested span. This models a sequential log. The default cyclic order stresses repeated insertion into earlier time ranges. The two modes have the same source byte count and usage totals. The harness checks the timestamp order before comparing against a baseline. Earlier reports used cyclic order.

CPU time includes user and system time. A core percentage of 100 represents one logical core, and machine percentage divides this by the logical core count. Peak memory is maximum RSS on Unix or peak working set on Windows. macOS reports disk I/O charged to the process through `proc_pid_rusage`. Linux converts the storage counters returned by `wait4` using the [kernel’s 512-byte accounting units](https://github.com/torvalds/linux/blob/v7.0/include/linux/task_io_accounting_ops.h) and preserves unknowns on systems without measurable task I/O. Windows process transfers include pipes, files and other devices. The script samples the exited child before reaping it where the OS supports that accounting. A missing counter has zero known samples and null percentiles. The separate `consumedBytes` value is the JSONL cursor advance. Cached reads and database journal writes can make process counters quite different. These measurements cannot determine SSD wear.

## Measure a week of build activity

Run `python3 -B Tests/storage_benchmark.py PATH_TO_CLI` with a release build. To change the number of repetitions per view, set `--repeat` to a number from 1 through 10. CI includes the JSON reports in the corresponding `Synthetic-overhead` artifact.

The [storage benchmark](storage_benchmark.py) prepares a fresh, isolated database of about 10 MiB. It simulates one agent and 168 compiler launches across 10,080 consecutive minutes. Each minute contains 4 MB of direct process activity, 196 MB from a compiler and an independent 400 MB host counter. The 2.016 TB of AI activity exists only as numbers in the fixture. Setup never performs that volume of writes.

Each new CLI process reads the same week. The compact view, overview, process chains and individual runs must all report 98% indirect activity. The first 100 rows of the run view must retain totals for all 169 runs including the parent. Comparable counters give a process-to-host ratio of 50%. The Windows fixture uses process transfers and must leave that ratio unknown.

Timings include launching the process and producing JSON. They exclude fixture setup. The test verifies an unchanged row count and database size. Read-only queries can still incur SQLite coordination writes. Windows process I/O includes the JSON pipe. Compare each platform with itself.

## Interpret regressions

If a watcher fails, read the reported counters before repeating it. A nonzero `bytes` or `events` value means the fixture changed or work was repeated. A `partial` result can occur even when `samples` matches and both counters are zero. Check the reported budget, busy and file-state fields. The benchmark keeps the same pass criteria across saturated and quiet hosts.

Exit 0 means all workload checks passed and no comparable threshold was exceeded. Exit 1 indicates a failed measurement or inconsistent workload. Exit 2 indicates a flagged regression after a comparison or invalid command syntax. A metric triggers a regression only if its median increases by more than both the requested percentage and its noise floor. The floors are two milliseconds for elapsed or CPU time, one MiB for peak memory and 64 KiB for reads or writes. A change from zero has a null percentage and uses the absolute floor. Review flagged changes in repeated runs on equivalent hardware. Concurrent builds, filesystem cache state and hosted-runner variability can dominate short phases.

To collect pre-bridge evidence on macOS or Linux, add `--legacy` when generating the baseline. The previous native helper requires a synthetic SQLite archive and snapshot seeded before timing. The previous Qt helper rescans logs with an explicit date range. Neither supports the index or watch command. The report marks comparisons between different query methods as informational. Only like-for-like phases contribute to a regression decision. Legacy Windows profiles cannot be isolated by changing HOME, so the harness declines that mode on Windows.

CI stores index and storage reports for each desktop OS with the workflow artifacts. These runs check accounting invariants. Differences across separate hosted machines do not establish a performance change.

## 0.8.1 storage and Fleet

The [release checks](../docs/verification-0.8.1.md) included the week of synthetic builds described above. Each of the three systems used for 0.8.0 launched a fresh process for each view, three times. Each row gives the median of those three runs. These were separate trials alongside other work. Use them to estimate scale. The trials cannot establish a speed difference between operating systems.

The Apple silicon Mac used the signed native helper. The Windows laptop ran the verified application payload in a temporary directory and the headless Linux server ran the standalone CLI. Windows counts all process write transfers, including output to the JSON pipe. The other systems report storage I/O charged to the process. None of these counters measure wear.

| System | View | Elapsed ms | CPU ms | Peak MiB | Writes B |
|---|---|---:|---:|---:|---:|
| Mac | Compact | 169.2 | 162.3 | 16.98 | 36,864 |
| Mac | Overview | 309.8 | 300.6 | 17.50 | 36,864 |
| Mac | Chains | 254.7 | 247.9 | 17.19 | 36,864 |
| Mac | Runs | 248.1 | 241.8 | 17.44 | 36,864 |
| Windows | Compact | 889.7 | 859.4 | 24.88 | 1,680 |
| Windows | Overview | 1588.6 | 1546.9 | 25.33 | 10,762 |
| Windows | Chains | 1341.4 | 1296.9 | 25.19 | 4,984 |
| Windows | Runs | 1406.9 | 1390.6 | 25.30 | 60,129 |
| Linux | Compact | 354.6 | 350.3 | 39.10 | 32,768 |
| Linux | Overview | 573.1 | 567.7 | 41.90 | 32,768 |
| Linux | Chains | 486.6 | 479.4 | 41.56 | 32,768 |
| Linux | Runs | 649.9 | 641.0 | 41.63 | 32,768 |

### Matching a rise in occupied space to writer activity

The [paired comparison](storage_peak_benchmark.py) opens the same synthetic week in 0.8.0 and 0.8.1. It alternates which version runs first. Each version reads an overview six times. Two folder readings at the edges of the week differ by 1.1 GB while volume usage grows by 6 GB. The 0.8.1 overview identifies the 4.9 GB difference. After each pair, the test also opens the matching whole-sample writer report with 0.8.1.

Run with the paths to trusted 0.8.0 and 0.8.1 CLIs, in that order. The helper verifies that both clients recognize the new isolated test profile before writing a small synthetic database. The report omits paths and host names.

`python3 -B Tests/storage_peak_benchmark.py PATH_TO_0_8_0_CLI PATH_TO_0_8_1_CLI`

| System | Query | Median elapsed ms | Median CPU ms | Median peak MiB | Median writes B |
|---|---|---:|---:|---:|---:|
| Mac | 0.8.0 overview | 328.6 | 304.2 | 17.44 | 36,864 |
| Mac | 0.8.1 overview | 341.7 | 313.1 | 17.62 | 36,864 |
| Mac | 0.8.1 writer chains | 272.4 | 250.6 | 17.25 | 36,864 |
| Windows | 0.8.0 overview | 1567.0 | 1515.6 | 25.33 | 10,435 |
| Windows | 0.8.1 overview | 1584.7 | 1531.3 | 25.44 | 12,320 |
| Windows | 0.8.1 writer chains | 1337.2 | 1304.7 | 25.22 | 5,004 |
| Linux | 0.8.0 overview | 703.1 | 696.8 | 41.68 | 32,768 |
| Linux | 0.8.1 overview | 767.6 | 755.8 | 42.15 | 32,768 |
| Linux | 0.8.1 writer chains | 609.5 | 602.1 | 41.52 | 32,768 |

The writer report reproduced the host, direct and child measurements and coverage for all 168 compiler launches on each system. Database digests stayed unchanged. Each Mac and Linux version incurred the same median number of storage bytes within that system. Windows includes the reply in its transfer count, so additional output can increase the counter. No result here establishes physical writes to flash.

The paired trials ran under varying background load. In an earlier six-pair trial on the same Mac, the medians were 352.1 ms on 0.8.0 and 349.8 ms on 0.8.1, with 36,864 bytes attributed to each. Use comparisons within the same trial. These short samples cannot establish a reliable speed difference.

### Machine selection and transport

The [64-machine fixture](fleet_dashboard.py) expands one selected reporter at a time. The [connection study](../docs/fleet-transport-research.md) measures that local operation separately from a remote refresh and compares restricted SSH with a running service using mutual TLS. The [packaged SSH test](fleet_ssh.py) verifies access checks and the returned data. The [fixed-response comparison](fleet_transport_benchmark.py) isolates connection cost using disposable identities. It omits the work of computing a real report.

## 0.8.0 on three physical machines

These trials used the same Apple M5 Max, Windows 11 laptop and Ryzen 7 Linux server as the [earlier trials](#physical-systems-during-070-development). They ran at reduced priority alongside other work. The Mac used the signed native helper. Windows used the desktop package's console executable and Linux used its standalone CLI. The 0.8.0 clients came from `88f7e4c` and `41a17ae` with identical CLI and shared-engine sources. Separate Windows builds had distinct executable digests.

### Short queries and an unchanged index

Each row shows the median of six runs. A run used 2,000 distinct events, five warm repetitions and a five-poll watcher. Each version went first in three pairs. Idle CPU and I/O cover the entire watcher, including startup. Windows measures transfers, including pipes. The other systems measure process storage I/O.

| Client | Launch ms | Import ms | Query ms | Query peak MiB | Idle CPU ms | Idle reads B | Idle writes B |
|---|---:|---:|---:|---:|---:|---:|---:|
| Mac 0.7.0 | 12.0 | 154.8 | 24.7 | 9.55 | 13.9 | 10,240 | 36,864 |
| Mac 0.8.0 | 12.0 | 130.8 | 28.1 | 9.82 | 14.1 | 4,096 | 36,864 |
| Windows 0.7.0 | 41.4 | 185.7 | 86.4 | 24.46 | 70.3 | 90,632 | 295 |
| Windows 0.8.0 | 47.5 | 157.0 | 93.6 | 24.71 | 85.9 | 90,632 | 295 |
| Linux 0.7.0 | 20.2 | 344.9 | 46.3 | 38.50 | 29.4 | 0 | 32,768 |
| Linux 0.8.0 | 22.4 | 324.8 | 48.9 | 39.04 | 31.6 | 0 | 32,768 |

Earlier standalone runs flagged 13 Mac, 11 Windows and 17 Linux measurements against saved release baselines. In the six paired trials, none of the 50 comparisons on either Unix system crossed the threshold. Windows retained one flag. Median CPU time for a new process checking an unchanged index rose from 54.7 to 70.3 ms. An additional 32 alternating checks per version on two identically seeded profiles recorded medians of 62.5 and 78.125 CPU ms. The Windows CPU samples move in 15.625 ms increments. Wall time rose from 59.0 to 62.7 ms. Both versions transferred 49,352 bytes in and 252 out per request and imported zero new events.

The Windows check above includes launching a process for each request. In another alternating comparison, 12 launches of each version took a median 43.7 and 44.7 ms respectively. Two persistent watchers per version each polled 60 times, one second apart. All four advanced the cursor by zero bytes and transferred 298 bytes out. Mean CPU time over 60 polls was 164 ms in 0.7.0 and 156 ms in 0.8.0. These samples help distinguish startup and reindex costs from continuous monitoring. Two observations per version are too few to establish a steady-state improvement.

### A week of compiler activity

The [weekly benchmark](#measure-a-week-of-build-activity) reconciled all 10,080 minutes on each system. The database was 10,465,280 bytes. We used the signed Mac helper and the Windows and Linux packages from [the release run](https://github.com/Kit3713/AgentMeter/actions/runs/52599259578). Times are medians of three new CLI processes per view. Memory is the median peak during the overview query.

| Client | Compact ms | Overview ms | Chains ms | Runs ms | Overview peak MiB |
|---|---:|---:|---:|---:|---:|
| Mac | 153 | 293 | 239 | 236 | 17.42 |
| Windows | 892 | 1,583 | 1,322 | 1,370 | 25.24 |
| Linux | 220 | 464 | 382 | 383 | 41.47 |

The median overview recorded 36 KiB of process writes on the Mac and 80 KiB on Linux. The earlier Linux run recorded 32 KiB. On Windows it transferred 9,837 bytes out, including the report. Each query opened the existing archive. Folder scans, device queries, inference and real build workloads were outside this test.

### Half a million events and 60 polls

Each Qt console indexed 106,205,558 bytes of synthetic data spanning 24 hours. The long trials used `91ac08b` on the Mac and `88f7e4c` on Windows and Linux. Cold import is one observation. Query and launch times are medians of seven. We collected all 60 polls one minute apart. No watcher consumed a new source byte or inserted a record. The CPU and I/O columns cover the entire watcher process, including startup.

| System | Cold import s | Warm launch ms | Query ms | Idle CPU ms | Idle peak MiB | Idle reads B | Idle writes B |
|---|---:|---:|---:|---:|---:|---:|---:|
| macOS | 8.58 | 19.3 | 710 | 70.0 | 14.44 | 827,392 | 4,096 |
| Windows | 17.96 | 46.6 | 1,969 | 265.6 | 25.02 | 94,728 | 301 |
| Linux | 15.64 | 17.4 | 1,102 | 84.7 | 38.39 | 78,749,696 | 32,768 |

The comparison with the [earlier development builds](#physical-systems-during-070-development) flagged 10 Mac measurements, three on Windows and 15 on Linux. Windows watcher CPU rose from 187.5 to 265.6 ms over 59 minutes. Its transfer counts were unchanged. The one-minute load average on Linux was 15.33 at the start and 15.86 at the end on 16 logical CPUs. Linux charged 75.1 MiB of reads to the watcher, even though it consumed zero log bytes. Its process counters include program and database I/O. These measurements cannot identify which files accounted for the reads.

### Linux comparison with the previous stable release

On the same 16-CPU Linux server, we gave 0.7.0 and 0.8.0 separate temporary databases and byte-identical copies of the two logs. Each client imported all 500,000 events once. Both then read both archives in alternating order. The one-minute load average was 20.29 at the start and 19.07 at the end.

| Linux CLI | Import wall s | Import CPU s | Import writes MiB | Median query ms | Query writes KiB |
|---|---:|---:|---:|---:|---:|
| 0.7.0 | 13.88 | 7.14 | 287.92 | 800.3 | 80 |
| 0.8.0 | 15.59 | 7.07 | 285.82 | 804.9 | 80 |

Each of the 16 model queries returned 14.5 million tokens and both indexes passed integrity checks. The 0.8.0 import took 12.3% longer in this pair. One import per version under load cannot separate storage wait and scheduling effects from a change to the program. Five unchanged polls used 29.2 and 23.0 ms of CPU respectively and recorded 80 KiB of writes each. Neither watcher advanced its cursor.

### Recheck on a single large archive

The Mac Qt query took 710 ms in the long trial compared with 546 ms in the [earlier development run](#physical-systems-during-070-development). We repeated it on a single temporary index shared by the Qt CLIs and signed Mac helpers. The 0.7.0 Qt reader imported 500,000 events spanning 24 hours. Every reader reconciled the same 14.5 million tokens. After a warm-up, eight rounds rotated the order so each reader took each position twice. The one-minute load average was 13.26 before and 13.16 afterward on 18 logical CPUs.

| Mac client | Median query ms | Median CPU ms | Process writes per query |
|---|---:|---:|---:|
| Qt 0.7.0 | 581.8 | 567.9 | 36 KiB |
| Qt 0.8.0 | 601.9 | 587.3 | 36 KiB |
| Signed helper 0.7.0 | 610.8 | 596.2 | 36 KiB |
| Signed helper 0.8.0 | 613.1 | 595.4 | 36 KiB |

The larger elapsed-time difference did not recur in this comparison. Foreground activity, the filesystem cache and the number of records matching a real query can change results.

## Development measurements

### Matched 0.8.0 reader check

On an Apple M5 Max with 18 logical CPUs, macOS 27.4 and open-source Qt 6.11.2, the first [0.8.0 candidate](https://github.com/Kit3713/AgentMeter/commit/91ac08bf468d77a250f661f4a27b411f65aa15f5) needed one retry to finish 80 unchanged scans. Median time across the 81 attempts was 90.7 ms and p95 was 324.4 ms. The much earlier 0.7.0 measurement below ran under a different background load.

To compare under the same load, the 0.7.0 tag and the candidate were built with the same compiler and Qt kit. The [Reader harness](index_reader.py) was identical in the two checkouts. The two processes started 2.5 seconds apart at reduced scheduling priority. Both held the previous dashboard snapshot across polls. Each had 10,000 synthetic files, 80 polls at five-second intervals, ten appends and an offline restart. The following totals cover only the unchanged polls.

| Build | Median ms | p95 ms | Total CPU s | Peak resident MiB | Process reads B | Process writes B | Budget overruns |
|---|---:|---:|---:|---:|---:|---:|---:|
| 0.7.0 | 90.9 | 296.9 | 8.96 | 131.7 | 59,551,744 | 1,740,800 | 0 |
| 0.8.0 candidate | 92.9 | 286.2 | 9.00 | 131.3 | 64,602,112 | 1,748,992 | 0 |

Each reader examined 800,000 directory entries and retained 10,000 records and 110,000 tokens. The candidate wrote 8,192 additional bytes over the 80 polls. These process counters include filesystem work even when the log cursor did not advance. A single paired run cannot isolate small timing changes.

[CI run 52026166632](https://github.com/Kit3713/AgentMeter/actions/runs/52026166632) tested [the first shared-engine checkpoint](https://github.com/Kit3713/AgentMeter/commit/3a73d94f66f86d5b0fb2ad3006a4f89b96c36512). These figures use 2,000 unique responses across two logs, five warm repetitions and one five-poll idle run with a one-second interval. Launch and query are wall-time medians. Idle CPU and writes cover the entire five-poll process, including startup. RSS is the warm query median in MiB.

| Hosted runner | Client | Launch ms | Query ms | RSS MiB | Idle CPU ms | Idle writes KiB |
|---|---|---:|---:|---:|---:|---:|
| macOS arm64, virtual M1, 3 logical CPUs | Swift | 15.1 | 32.5 | 10.6 | 32.4 | 248 |
| macOS arm64, virtual M1, 3 logical CPUs | Qt | 25.4 | 31.0 | 16.8 | 43.0 | 248 |
| Linux x86-64, Xeon 6975P-C, 4 logical CPUs | Swift | 4.5 | 17.1 | 27.7 | 11.5 | Unknown |
| Linux x86-64, Xeon 6975P-C, 4 logical CPUs | Qt | 5.9 | 19.3 | 37.8 | 13.8 | Unknown |

The original Linux harness could not read I/O after process exit. The harness now reads the kernel's final counters through `wait4`. The [updated Linux test](https://github.com/Kit3713/AgentMeter/actions/runs/52028763834/job/160869867111) on a four-CPU AMD EPYC runner measured 28 KiB per warm query and 32 KiB across all five idle polls in both clients. Different hosted processors prevent a direct timing comparison.

The [subsequent Windows run](https://github.com/Kit3713/AgentMeter/actions/runs/52027920619/job/160867154662) used the same 2,000-event workload on Windows Server 2022 x64 with four logical AMD CPUs. Warm launch and query medians were 23.7 and 51.6 ms with a 19.1 MiB median query peak working set. Five unchanged polls used 31.25 ms of CPU time. Process I/O included 156,368 read and 2,831 write transfer bytes. Those transfers include pipes and cannot be compared directly with Mac disk I/O.

The [Mac](https://github.com/Kit3713/AgentMeter/actions/runs/52030860007/job/160876729039) and [Linux](https://github.com/Kit3713/AgentMeter/actions/runs/52030860007/job/160876728700) checks on `69824a6` repeated the workload using the virtual M1 and EPYC configurations above. Both clients wrote 36 KiB on Mac and 28 KiB on Linux over five idle polls. The Mac’s first launch triggered read-volume flags for both clients. Linux’s single Qt cold import took 73.7 ms, up from 57.0 ms, crossing the 25% timing threshold. Neither runner flagged a warm query. Matching processor descriptions cannot establish identical cache state or host load.

On an Apple M5 Max with 18 logical CPUs, the first shared-engine build charged 236 KiB to the native watcher and 248 KiB to Qt across the same five unchanged polls. Keeping the database connection open between polls and sharing the catalog lookup's WAL mapping within each request reduced this to 40 KiB for each client in a local source build. The warm query's process writes fell from 72 to 36 KiB in both. All four watchers advanced the source cursors by zero bytes. The measurement includes SQLite coordination files.

A separate local 50,000-event trial used seven warm repetitions. The original Qt scan took a median 545 ms. Two runs of the newer indexed Qt query measured 82 and 76 ms. The pre-engine native helper read a seeded index in 69 ms. Its successor measured 77 and 70 ms. The older index lacked the newer optional joins. Cold and append wall times varied appreciably during concurrent builds, including threshold flags. Repeat with the same workload and quiet hardware before drawing release conclusions. These observations cover the CLI and index watcher only.

The same Mac processed a 24-hour distribution of 100,000 synthetic events in a later integration build. Each client assessed six incident checks and returned no alerts. Across five repetitions, the median incident query took 161 ms in the native CLI and 202 ms in Qt. Both recorded 36 KiB of process writes per query. No live provider or inference workload was involved.

### Cross-platform check on `13340e0`

[Run 52037458219](https://github.com/Kit3713/AgentMeter/actions/runs/52037458219) repeated the 2,000-response workload with five warm repetitions and five unchanged polls one second apart. These results use the build-tree CLIs. Separate steps checked the installed packages. Idle reads and writes below are bytes for the entire watcher process. The Windows counters include non-storage transfers.

| Hosted runner | Client | Warm launch ms | Warm query ms | Query peak MiB | Idle CPU ms | Idle reads B | Idle writes B |
|---|---|---:|---:|---:|---:|---:|---:|
| [macOS virtual M1, 3 CPUs](https://github.com/Kit3713/AgentMeter/actions/runs/52037458219/job/160898136687) | Swift | 8.7 | 15.7 | 10.8 | 18.0 | 4,096 | 4,096 |
| macOS virtual M1, 3 CPUs | Qt | 12.9 | 20.9 | 17.0 | 24.9 | 4,096 | 36,864 |
| [Linux Xeon 8573C, 4 CPUs](https://github.com/Kit3713/AgentMeter/actions/runs/52037458219/job/160898136611) | Swift | 9.3 | 27.0 | 28.5 | 14.3 | 0 | 28,672 |
| Linux Xeon 8573C, 4 CPUs | Qt | 9.8 | 29.3 | 38.8 | 17.5 | 0 | 28,672 |
| [Windows Server 2022 AMD x64, 4 CPUs](https://github.com/Kit3713/AgentMeter/actions/runs/52037458219/job/160898136613) | Qt | 28.8 | 60.2 | 21.2 | 78.1 | 90,632 | 295 |

Compared with the earlier Windows runner, the 25% threshold flagged first launch, initial import, unchanged index CPU and idle CPU. Idle CPU rose from 31.25 to 78.13 ms over the five polls. Compared with `69824a6`, Mac Qt first-launch time and CPU increased above threshold. Neither comparison flagged a warm query. Linux used a different CPU and was excluded. These are follow-up measurements to repeat on dedicated hardware.

### Sustained polling and large imports

On that M5 Max, two separate development builds reporting 0.6.2 each indexed 500,000 events in two logs. Timestamps wrapped every hour. Each watcher then polled 60 times with 60-second gaps. Both completed all polls, advanced the source cursors by zero bytes and inserted zero records. The following totals include process launch and exit. These runs preceded the later query optimization.

| Client | Wall seconds | CPU ms | Peak RSS MiB | Process reads KiB | Process writes KiB |
|---|---:|---:|---:|---:|---:|
| Native Swift | 3,540.37 | 60.81 | 9.58 | 80 | 4 |
| Qt console | 3,540.49 | 69.59 | 13.44 | 64 | 4 |

The full-history model query in those builds wrote 25.34 MiB per invocation. Across 15 warm repetitions its median elapsed time was 689 ms in Swift and 718 ms in Qt. A later Qt console build using the optimized archive query wrote 48 KiB per invocation, with a 708 ms median and 21.1 MiB median peak RSS over three repetitions. Its unchanged index update wrote 36 KiB. Initial import remained costly at about 888 MiB of process writes for 101.3 MiB of source logs and 181 MiB peak RSS. These numbers include SQLite bookkeeping. Process writes do not quantify physical SSD wear.

The timestamp order matters for imports. With the same Qt executable, a second 500,000-event fixture spread timestamps forward through one hour. The two logs still contained exactly 106,205,558 bytes. Importing them in chronological order wrote 155 MiB and left a 62.3 MiB SQLite database. The 888 MiB result above came from stepping backward through that hour repeatedly. Both trials preceded [the larger import transactions](https://github.com/Kit3713/AgentMeter/commit/d4ace8858bb2fb14f9fc11b168a3f497491001aa). Reproduce each workload with `--records 500000 --hours 1 --repeat 3 --idle-count 0`, adding `--chronological` for the sequential case.

The [Qt Reader experiment](index_reader.py) covers a different workload, including native sampling and projection. In an isolated local run, 40 polls of 2,500 files with five-second gaps took 206 seconds including waits. Every poll returned complete coverage. CPU totaled 2.11 seconds, or about 1.02% of one core and 0.057% of machine capacity. Median poll latency was 52 ms and p95 was 480 ms. Combined I/O was 12 KiB read and 440 KiB written even though the median poll wrote zero bytes. A separate 10,000-file trial stopped on a partial warm poll during concurrent builds. It did not establish sustained full coverage at that size.

A diagnostic repeat retained the previous dashboard snapshot. After the initial 10,000-file import and two complete polls, the next poll exhausted the collection budget on eight consecutive attempts. The attempts examined 9,885 file entries in total while the one-minute host load ranged from 29.4 to 29.9. All 10,000 records remained visible, with no source read errors and no newly consumed bytes. The trial stopped before that poll completed.

### Physical systems during 0.7.0 development

Three Qt console builds processed the same 106,205,558 bytes of synthetic input with 500,000 unique events spanning 24 hours. Use `--records 500000 --hours 24 --repeat 7 --idle-count 60 --interval 60`. Cold import is one observation. Launch and full-history query times are medians of seven new processes. Memory is the median query peak. The Mac used a Release build from source. Windows used the CI-verified desktop application files and Linux the standalone package. The systems were also in use during these trials.

| System and build | Logical CPUs | Cold import s | Warm launch ms | Query ms | Query peak MiB |
|---|---:|---:|---:|---:|---:|
| macOS 27.4, Apple M5 Max, [bce9b92](https://github.com/Kit3713/AgentMeter/commit/bce9b92) | 18 | 8.63 | 13.5 | 546 | 21.2 |
| Windows 11 x64, Intel family 6 model 154, [13340e0](https://github.com/Kit3713/AgentMeter/actions/runs/52037458219) | 20 | 16.52 | 36.2 | 1,884 | 24.7 |
| AlmaLinux 10.3, Ryzen 7 7840HS, [c3f2b80](https://github.com/Kit3713/AgentMeter/actions/runs/52033883036) | 16 | 8.21 | 16.5 | 821 | 38.2 |

All three watchers completed 60 polls with 59 one-minute waits, consumed zero new JSONL bytes and inserted zero records. Totals include one launch and exit. The Windows figures count process transfers including pipes. The two Unix systems use different storage counters. Results from these development commits cannot isolate OS effects or predict a particular disk's lifetime.

| System | Wall seconds | CPU ms | Peak MiB | Process reads B | Process writes B |
|---|---:|---:|---:|---:|---:|
| macOS | 3,540.63 | 62.88 | 13.4 | 8,192 | 4,096 |
| Windows | 3,540.60 | 187.50 | 24.8 | 94,728 | 301 |
| Linux | 3,540.09 | 76.85 | 37.6 | 1,056,768 | 32,768 |

After import batching, the one-hour Mac workload above wrote 276.0 MiB for cyclic timestamps and 148.0 MiB in chronological order. Warm queries wrote 36 KiB per invocation in both trials. Large first imports remain the expensive step.

With the prior snapshot held, the [Qt Reader](../docs/history.md#exercise-the-live-qt-reader) in `bce9b92` completed all 80 unchanged polls on the same Mac with `--files 10000 --repeat 80 --interval 5 --append 10`. No poll exceeded its budget. The median was 75.3 ms and p95 was 135.2 ms. The 80 scans used 6.36 CPU seconds and the process peaked at 125.9 MiB. Process counters recorded zero read bytes and 1 MiB of writes. The reader examined 800,000 directory entries across these polls. The harness also checked appends, offline restart and reconnection. Long file lists still involve directory work even when the logs are unchanged.

A repeat with the 0.7.0 application sources at `0baff5b` also finished all 80 warm polls without partial results or overruns. The median was 61.2 ms, p95 was 110.4 ms and total CPU time was 5.28 seconds. Peak memory rose to 137.3 MiB. The process counters recorded zero read bytes and 1.03 MiB of writes. These two runs took place under different background loads.

### Packaged 0.7.0 clients

The [release build](https://github.com/Kit3713/AgentMeter/actions/runs/52045533732) used the same three physical systems listed above for separate tests outside CI. This shorter workload used 2,000 events, five warm repetitions and five unchanged polls one second apart. The query column includes startup and JSON output. Memory is the median peak during that query. Idle measurements cover the entire five-poll process. No watcher advanced its source cursor.

| Client | Warm launch ms | Cold import ms | Warm query ms | Query peak MiB | Idle CPU ms | Idle reads B | Idle writes B |
|---|---:|---:|---:|---:|---:|---:|---:|
| macOS signed helper | 8.8 | 68.4 | 18.3 | 9.1 | 10.6 | 4,096 | 36,864 |
| Windows desktop CLI | 36.1 | 174.1 | 80.1 | 24.4 | 62.5 | 90,632 | 295 |
| Linux standalone CLI | 13.8 | 69.5 | 29.4 | 38.5 | 24.5 | 0 | 32,768 |

The first comparison with the earlier Windows and Linux builds above flagged the Windows append (76.9 to 166.7 ms), unchanged indexing and idle CPU. Linux crossed the threshold for unchanged index time and CPU and for append CPU. Neither warm query crossed it.

We alternated the earlier and 0.7.0 builds three times on each machine, using the same harness and workload. The median of those runs put Windows append at 76.9 and 81.2 ms respectively, and Linux unchanged indexing at 19.5 and 20.5 ms. None of the original increases exceeded the threshold in that comparison. Windows warm launch CPU did, rising from 46.875 to 62.5 ms. Both builds spanned 31.25 to 78.125 ms in increments of 15.625 ms. Windows idle CPU rose from 62.5 to 78.125 ms. Longer dedicated trials are needed to distinguish a small persistent increase from scheduling variation.
