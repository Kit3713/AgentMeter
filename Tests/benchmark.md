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

## Interpret regressions

Exit 0 means all workload checks passed and no comparable threshold was exceeded. Exit 1 indicates a failed measurement or inconsistent workload. Exit 2 indicates a flagged regression after a comparison or invalid command syntax. A metric triggers a regression only if its median increases by more than both the requested percentage and its noise floor. The floors are two milliseconds for elapsed or CPU time, one MiB for peak memory and 64 KiB for reads or writes. A change from zero has a null percentage and uses the absolute floor. Review flagged changes in repeated runs on equivalent hardware. Concurrent builds, filesystem cache state and hosted-runner variability can dominate short phases.

To collect pre-bridge evidence on macOS or Linux, add `--legacy` when generating the baseline. The previous native helper requires a synthetic SQLite archive and snapshot seeded before timing. The previous Qt helper rescans logs with an explicit date range. Neither supports the index or watch command. The report marks comparisons between different query methods as informational. Only like-for-like phases contribute to a regression decision. Legacy Windows profiles cannot be isolated by changing HOME, so the harness declines that mode on Windows.

CI stores one synthetic report for each desktop OS with the workflow artifacts. These runs check accounting invariants. Differences across separate hosted machines do not establish a performance change.

## Development measurements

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
