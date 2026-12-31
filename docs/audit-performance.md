# Performance measurement audit

Open **Activity → Performance** and select a computer. Check the capture time,
whether the report is live or historical, and the number of processes with
usable counters. For example, a compiler can account for much of an AI
session's CPU while the client itself waits. The process tree and the aggregate
describe the same work. Adding them would count it twice.

## Reading the numbers

| Reading | Calculation | Example |
| --- | --- | --- |
| Process CPU | Change in accumulated user and kernel CPU seconds divided by elapsed seconds, times 100. This is the legacy per-core `cpu` value. | Four CPU seconds over two elapsed seconds give 200%. |
| CPU cores | Divide the per-core percentage by 100. | 200% gives two occupied logical cores on average. |
| Machine share | Divide the per-core percentage by the sampled number of logical processors. | Two cores on a 16-core host give 12.5%. |
| System CPU | Divide the rise in busy ticks by the rise in total ticks. | A change of 25 busy ticks out of 100 total gives 25%. |
| Process memory | Add the current, available process readings once per linked PID. | Two readings of 800 MB give 1.6 GB. Some physical pages may be shared. |
| Available memory | Use the reporting OS's host statistic or the labeled Mac estimate below. | Five billion bytes appear as 5 GB. A host with 34,359,738,368 bytes of physical RAM has 32 GiB. |
| Runtime service | Use one Linux control group's own counters, including its descendants. | A two-second rise in `usage_usec` of 4,000,000 on eight logical processors gives 25%. |
| GPU time | For each matched queue set, divide the change in accumulated nanoseconds by one million and then by elapsed seconds. | 100 million nanoseconds over two seconds give 50 ms/s. |

Machine capacity measures time. A performance core and an efficiency core
each contribute one logical processor. Clock speed, throughput and energy can
differ. The legacy `cpuPct` gauge stops at 100%. Raw `cpuPercent` and
`cpuPctRaw` preserve timing disagreements. A sample is flagged when linked
CPU exceeds 100% or exceeds observed host use by more than three percentage
points. Such a sample cannot establish a high-CPU warning.

## Platform evidence

### macOS

- The native and Qt adapters use the active CPU count and Mach host ticks.
  User, system and nice ticks count as busy. Idle contributes only to the
  denominator. [XNU host statistics](https://github.com/apple-oss-distributions/xnu/blob/main/osfmk/kern/host.c)
- Per-process user and system time are Mach time units. Convert with
  `numer / denom / 1,000,000,000` before taking a CPU time difference.
  Child totals in the resource structure are separate and are excluded.
  [XNU task accounting](https://github.com/apple-oss-distributions/xnu/blob/main/osfmk/kern/task.c)
  and [resource counters](https://github.com/apple-oss-distributions/xnu/blob/main/osfmk/kern/bsd_kern.c)
- AI memory sums current `ri_phys_footprint` from readable processes. The
  kernel charges compressed memory and some mapped memory to task ledgers.
  Resident bytes and historical maximum footprint answer different questions.
  [XNU physical-footprint ledger](https://github.com/apple-oss-distributions/xnu/blob/main/osfmk/kern/task.c#L1143-L1150)
- The adapter reads `HOST_VM_INFO64` directly. The comparable `vm_stat`
  estimate uses `(free_count + inactive_count) × host page size`. Speculative
  pages already contribute to free pages. An inactive page can still take work
  to reclaim. The sampler rejects zero page sizes, counts outside physical
  capacity and a combined page count that cannot fit. It checks wired pages
  and the physical compressor page count independently. It never subtracts
  these from unsigned totals or adds the original uncompressed size.
  [XNU VM statistics](https://github.com/apple-oss-distributions/xnu/blob/main/osfmk/mach/vm_statistics.h)
- For a question about memory pressure, use Activity Monitor's **Memory**
  tab. Its pressure indicator also considers swap rate, wired pages and file
  cache. Subtracting the available estimate from installed RAM cannot
  reconstruct that indicator or its Memory Used figure.
  [Apple's memory guide](https://support.apple.com/guide/activity-monitor/view-memory-usage-actmntr1004/mac)
- The GPU adapter queries the first matching `IOAccelerator` device.
  Registry statistics are driver-specific and can be absent. The API permits
  property reads. It does not guarantee these particular keys, their units
  across every driver, or complete coverage of multiple GPUs.
  [Apple IOKit registry API](https://developer.apple.com/documentation/iokit/1514293-ioregistryentrycreatecfproperty)

### Windows

- Process user plus kernel time is in 100 ns ticks. Host kernel time already
  includes idle. The host denominator is kernel plus user, and busy time
  subtracts idle once. On machines with more than 64 logical processors,
  `GetSystemTimes` covers just the calling thread's primary processor group.
  The dashboard withholds this incomplete whole-system percentage. Process
  shares still use the count across all active groups.
  [GetProcessTimes](https://learn.microsoft.com/en-us/windows/win32/api/processthreadsapi/nf-processthreadsapi-getprocesstimes),
  [GetSystemTimes](https://learn.microsoft.com/en-us/windows/win32/api/processthreadsapi/nf-processthreadsapi-getsystemtimes)
  and [GetActiveProcessorCount](https://learn.microsoft.com/en-us/windows/win32/api/winbase/nf-winbase-getactiveprocessorcount)
- `WorkingSetSize` counts current resident bytes, including pages another
  process can share. `ullAvailPhys` includes reusable standby, free and zero
  pages. `ullTotalPhys` is total physical memory. Neither process totals nor
  commit limits establish unique RAM in use.
  [Process memory counters](https://learn.microsoft.com/en-us/windows/win32/api/psapi/ns-psapi-process_memory_counters),
  [working-set page sharing](https://learn.microsoft.com/en-us/windows/win32/api/psapi/ns-psapi-psapi_working_set_block)
  and [memory status](https://learn.microsoft.com/en-us/windows/win32/api/sysinfoapi/ns-sysinfoapi-memorystatusex)

### Linux

- Read the first eight `/proc/stat` CPU counters once. Guest counters already
  contribute to user and nice time. Idle and I/O wait are excluded from busy
  time. Steal remains in the non-idle figure, so a virtual machine can show
  time denied by the hypervisor. I/O wait can regress. A decrease in any
  of the eight source counters or a nonpositive total delta leaves the
  pair unknown. [Linux procfs](https://docs.kernel.org/filesystems/proc.html)
- For a same-user process, divide `utime + stime` by clock ticks per second.
  Exclude accumulated CPU of waited-for children. Multiply the current RSS
  page count by the system page size. RSS accounting can lag and includes
  shared pages in multiple processes. A detailed proportional memory scan
  would have different costs and semantics.
  [Process stat fields](https://man7.org/linux/man-pages/man5/proc_pid_stat.5.html)
- `MemTotal` means usable RAM after kernel reservations. `MemAvailable` is
  the kernel's estimate of capacity for new workloads without swapping.
  Convert the reported kB by multiplying by 1,024. Process affinity,
  containers, CPU quotas and memory limits can narrow what one process can
  use. Host counters describe the OS view exposed to the reporter.
  [Kernel memory fields](https://docs.kernel.org/filesystems/proc.html)
  and [online processor count](https://man7.org/linux/man-pages/man3/sysconf.3.html)
- A supported active cgroup v2 service can include other users and multiple
  descendants. CPU uses matched group IDs and cumulative `usage_usec`.
  `memory.current` is an instantaneous group charge that can include cache.
  A repeated or ambiguous unit is excluded. A service and linked processes
  can overlap. Read their values separately.
  [Linux cgroup v2](https://docs.kernel.org/admin-guide/cgroup-v2.html)

## Coverage and attribution

1. Pair monotonic intervals between 0.1 and 95 seconds against nondecreasing
   wall time, allowing up to two seconds of clock difference. A rejected
   interval establishes a new baseline. Memory remains readable while a
   CPU, I/O or GPU delta warms up. An explicit zero survives.
2. Verify PID, unrounded birth time, executable and, for a child, owner PID,
   lifetime and provider at both ends. A directly recognized application owns
   its own counters. A tool uses its nearest visible AI ancestor. Break links
   at missing or newer births. Exclude the monitor's own tree. Short-lived
   work between polls can escape detection.
3. GPU driver time also requires a stable set of registry clients, matching
   queue counts and nondecreasing counters in each reported queue position.
   Overlapping queues can exceed 1,000 ms/s. Worker GPU time excludes UI
   rendering and unidentified children. GPU time alone cannot establish
   local inference. A missing worker counter stays unknown.
4. Join a session to a process only when the process and usage snapshots
   have the same stamp and a unique matching provider, PID and birth.
   Conflicting wait and active states cannot validate a wait. The execution
   tree adds each process once across direct values. A parent's inclusive
   total already includes its descendants.
5. Current Qt samples carry the CPU divisor through display, CLI and Fleet.
   A worker thread can have a different CPU affinity from the viewer.
   [Qt thread count](https://doc.qt.io/qt-6/qthread.html#idealThreadCount)
   reports this limitation. A supplied Fleet report cannot replace the
   measurement interval or the CPU count of an existing pair.

## History and charts

The archive groups polls into windows. CPU means use only seconds carrying
that CPU measurement. The process and host durations are independent.
Suppose a four-core host recorded two active cores for five seconds followed
by a 55-second gap. The next minute has 15 seconds of measured zero and 45
seconds missing. The combined mean is `(50 × 5 + 0 × 15) / 20 = 12.5%`, with
20 observed CPU seconds. The two windows still cover 120 seconds of resource
sampling. Older archives without the optional partial-duration fields keep
their original duration assumption. Historical memory is the highest
observed process sum, or the end-of-window reading for an individual
sample. A high-water mark cannot reconstruct an average.

### Precision and assumptions

- One pair assumes stable CPU capacity and counter scope over the elapsed
  interval. Enumeration is sequential. Process start, exit, clock changes,
  CPU hot-plug and a busy scheduler can put the counters out of alignment.
  The collector rejects contradictory tick pairs. It cannot recover work
  that begins and ends between polls.
- Capture labels use whole Unix seconds. Durations use a monotonic clock
  with fractional seconds. The native and Qt on-demand paths wait roughly
  700 ms between baselines and samples. They calculate rates with the
  actual elapsed interval. Tick quantization matters most on short samples.
  For example, one 10 ms process tick over 0.7 seconds on eight cores
  changes machine share by about 0.18 percentage points.
- JSON interval counters use bytes. CLI live rates retain fractional B/s.
  Shared tool summaries round rates down to whole B/s. Qt converts sampled
  rates back to the nearest interval byte for the shared engine. One MB is
  1,000,000 bytes, one GB is 1,000,000,000 bytes and one GiB is
  1,073,741,824 bytes. Compare raw bytes before judging a rounded label.
- The CLI keeps up to 120 nonempty chart buckets, each keyed to its latest
  sample end. Compact Fleet charts retain the latest reading per UTC minute
  for up to 60 minutes, with CPU rounded to tenths of a percentage point
  and power to milliwatts. Use covered intervals for totals. Reading a
  peak, a downsampled curve and an interval-weighted average answers three
  different questions.

System and AI power points compare the same covered seconds. Ten seconds
at 70 W system and 60 W linked, followed by ten seconds at 20 W with no
attribution, produce 45 W system and a gap in the AI overlay. The energy
report still includes `60 × 10 / 3,600` Wh linked to AI. A measured zero
remains a valid point. The rule applies both within an archived minute and
across wider graph buckets. See [power and coverage](power.md).

## Second pass on calculation errors

These are synthetic inputs with known arithmetic. Each difference below
compares two calculations on exactly the same counters. The examples give
no estimate of sensor error, capture bias or how often each case occurs.

| Constructed case | Previous result | Corrected result |
| --- | --- | --- |
| Six processes each occupy one core for one second on six active cores. | Qt summed six rounded copies of 100 ÷ 6, yielding 100.00000000000001%. The excess of about 1.42 × 10⁻¹⁴ percentage points tripped the skew check. | Sum the one-core rates first. Both clients give 600 ÷ 6 = 100% and no skew. |
| Two measured 10-second intervals each occupy two cores, first on four active cores and then on eight. | The final divisor gave 200 ÷ 8 = 25%, 12.5 percentage points low. | The time-weighted mean is (50 × 10 + 25 × 10) ÷ 20 = 37.5%. The mean occupied-core count stays 2. |
| Three 60-second archive rows end at seconds 60, 90 and 120 with AI shares of 25%, 100% and 0%. | Including the overlapping middle row counted 180 seconds and reported 41.67%. | The two compatible rows cover 120 seconds and average 12.5%. The extra 60 seconds overstated coverage by 50% and CPU by about 29.17 percentage points. |
| Two minute summaries contain 5 seconds at 40% GPU utilization and 15 seconds at 0%. The remaining time has no readings. | Equal minute weights gave 20%. | (40 × 5 + 0 × 15) ÷ 20 = 10%. For linked rates of 500 and 0 ms/s, the same correction gives 125 ms/s instead of 250 ms/s. |

### When a calculation has no defensible result

- **Process eligibility.** A client leaving the monitor's excluded tree or
  being added to a custom list needs a new baseline. In a two-second
  fixture, the process gained two CPU seconds, 400 written bytes and
  250 nJ between an excluded poll and its first eligible poll. The native
  reader previously attributed the entire interval. Both readers now
  require eligibility at both endpoints. The current 800-byte memory
  reading is still usable. On the next stable pair the same fixture gives
  50% of one core, 10 written bytes and 50 nJ.
- **CPU capacity.** Both readers refresh the online core count at each
  poll. A change during a pair leaves that CPU rate unknown. Independent
  memory, storage and GPU evidence remains usable. A summary spanning
  different capacities keeps the weighted machine share alongside occupied
  cores. Older summaries without this field retain their recorded divisor.
  See [Windows active processors](https://learn.microsoft.com/en-us/windows/win32/api/winbase/nf-winbase-getactiveprocessorcount)
  and [Linux online processors](https://man7.org/linux/man-pages/man3/sysconf.3.html).
- **I/O wait.** On Linux, suppose busy ticks rise by 30, idle rises by 75
  and I/O wait falls by five. The combined idle increase of 70 used to
  conceal the reversal and yield an apparent 30%. The
  [kernel documents that I/O wait can decrease](https://docs.kernel.org/filesystems/proc.html).
  Both readers reject this pair and use the new counters as the baseline.
- **Memory.** Linux reports an estimate of the RAM available without
  swapping. Both clients now require the kernel's kB unit and multiply by
  1,024. For example, 524,288 kB gives 536,870,912 bytes. A missing or
  unexpected unit cannot establish a byte value. On Linux and macOS the
  availability title identifies an estimate. Windows reports
  [immediately reusable physical bytes](https://learn.microsoft.com/en-us/windows/win32/api/sysinfoapi/ns-sysinfoapi-memorystatusex).
  When availability is missing, an OS total remains labeled as a total.
  For two 800 MB resident sets sharing 200 MB, the process sum is 1.6 GB.
  With no other overlap the union is 1.4 GB. The sum alone cannot identify
  the shared 200 MB.
- **GPU pairing.** On macOS, Qt now takes the initial queue observation
  during warm-up just as the native reader does. If two cumulative queue
  times move from 100 and 10 ms to 1 and 250 ms over two seconds, subtracting
  their sums would show 70.5 ms/s. The first queue reset, so the process
  rate is unknown. A new, lost or unreadable client also breaks the pair.
  [Apple's IOKit iterator guidance](https://github.com/apple-oss-distributions/IOKitUser/blob/main/IOKitLib.h)
  calls for checking that traversal stayed valid. Invalid traversal or a
  client allocation limit clears the baseline. The sampler bounds each
  collection to 1,024 client entries and 256 queues per client. Driver
  keys do not provide a portable, stable queue identity. A replacement at
  the same position whose counter also increased can escape detection.
  A worker rate for fewer observed seconds cannot be compared with the
  entire linked interval, so that aggregate worker field stays unavailable.
- **History.** Resource queries select samples by end timestamp. For
  example, a ten-second sample ending at the first selected second still
  represents its original ten-second average. The coverage duration is
  clipped to the requested period. Summary and chart reject the same
  conflicting rows. The shared timeline allows up to 1.05 seconds of
  cumulative timestamp rounding in a contiguous sequence. An invalid
  sample contributes no CPU, memory peak or bytes. Power integration has
  its own interval clipping rules.

The [portable regression suite](../Tests/Portable/PerformanceAuditTests.swift)
checks the reported CPU means and overlap counts in both local and
permissioned Fleet projections. The [Qt fixture](../Desktop/resource_tests.cpp)
uses the same counter examples. The [Mac GPU fixture](../Tests/MacGPUCounters.c)
substitutes synthetic registry objects and exercises the real queue
pairing code, including disappearance, reappearance, PID reuse, reset,
invalid traversal and recovery. Run it on macOS without starting a live
sampler.

    fixture=$(mktemp -d)
    clang -std=c11 -Wall -Wextra -Werror -ISharedCore/include Tests/MacGPUCounters.c -framework CoreFoundation -o "$fixture/gpu"
    "$fixture/gpu"

## Verification

`PerformanceAuditTests` uses an isolated temporary archive, a synthetic
desktop adapter and the same validated managed report projection as Fleet.
It covers changing process owners, clock reversal, CPU resets, measured
zeros, missing and partial attribution, sparse chart points, memory units,
service overlap, duplicate session states and changed report denominators.
`Desktop/resource_tests.cpp` supports `--counter-fixtures` for the in-memory
counter cases without starting a live sampler. The existing process fixture
in `Tests/process-attribution.tsv` supplies identical lifetimes to both
adapters. These tests check arithmetic and disclosure. Real hardware and
OS driver availability require separate verification.

The audit run passed nine new portable tests and 52 existing cases covering
counters, execution, process attribution, paired samples, Fleet timelines,
shared resources and power. The isolated macOS Qt counter and attribution
fixtures passed. The reference script's synthetic examples passed for all
three platform formats. These are fixture results, independent of any
packaged-CLI measurements.

To reproduce the synthetic component checks, run the first command from
the repository root and the second from an existing Qt test build.

```sh
swift test --filter 'PerformanceAuditTests|DiagnosticsAuditTests'
./resource_tests --counter-fixtures
```

### One comparison with a packaged CLI

[The reference check](../Tests/resource_reference.py) requires only Python 3
and a trusted local CLI. Run it in the foreground once on each target.
With no arguments it runs synthetic fixtures only. For the live comparison,
replace the example path with the full path to the installed executable.

```sh
python3 -B Tests/resource_reference.py --self-test
python3 -B Tests/resource_reference.py --cli /absolute/path/to/agentmeter
```

```powershell
py -3 -B Tests/resource_reference.py --cli 'C:\path\to\agentmeter.exe'
```

The comparison brackets one `impact --sample --compact --json` call with
read-only OS snapshots. It creates no artificial workload, writes no result
file and starts no trace session. Output contains only predefined labels,
aggregate quantities, timestamps, availability and check results. CLI notes,
errors, account details and process identities stay out of the report.

- **CPU** reports the outer OS busy percentage, the CLI's shorter paired
  measurement, their absolute difference in percentage points and both
  elapsed times. The AI core-seconds value multiplies average occupied cores
  by the actual paired interval. Averages cover different windows. A busy
  build can produce a large discrepancy even when both samples are correct.
  Compare consecutive runs under similar workloads before drawing a conclusion.
- **Memory** reports total and available bytes alongside the two endpoint
  readings. macOS uses `hw.memsize`, `hw.activecpu`, Mach CPU ticks and the
  independent output of `vm_stat`. Its printed free count has already
  subtracted speculative pages. The reference therefore adds the printed
  free, speculative and inactive counts once, then multiplies by the page
  size in the header. [Apple's vm_stat formatting](https://github.com/apple-oss-distributions/system_cmds/blob/main/vm_stat/vm_stat.c#L126-L132)
  Windows uses `GlobalMemoryStatusEx` and all-active processor count. Linux
  reads aggregate procfs counters. A changing available-memory figure may
  legitimately fall outside both endpoint values.
- **GPU** compares the first Mac accelerator's aggregate utilization where
  exposed. Linux and Windows have no matching reference for this chart.
  The two GPU time fields use ms/s and can exceed 1,000 when queues overlap.
  The script verifies that the worker subset fits within the linked total.
- **I/O** compares each reported rate with interval bytes divided by the
  corresponding sample seconds, in bytes/s. Windows transfer counts can
  include network and device operations. The CLI has no network-only rate.
  The reference never subtracts host disk I/O to manufacture one and never
  treats these consistency checks as independent evidence of SSD wear.
  See [Windows transfer scope](storage-evidence-windows.md).

Exit code 0 means the available deterministic checks passed. Code 1 means
at least one count, stable capacity, scope or arithmetic check disagreed.
Code 2 means the CLI or OS comparison could not run. Check `unavailable`
even when the exit code is zero. Missing readings have explicit nulls.
Stable integer counts and capacities use exact comparison. Floating-point
identities use relative and absolute tolerances of `1e-12` for numerical
rounding. The summed worker subset may exceed the linked sum by at most
`1e-9` ms/s of rounding noise. The script sets no pass threshold on
volatile OS differences.
