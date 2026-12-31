# Fleet measurement and export audit

A Fleet total answers which computers supplied a current reading for each
metric. A machine's last report can still explain earlier activity while
its measurements are excluded from that total. The examples below use
synthetic observations and isolated controller and reporter profiles.

## Which observations count

[MachineReport](../src/Machines.swift) checks the installation identity,
report shape and enrollment policy before choosing one report per computer.
Among current routes, direct collection takes precedence over a shared
folder, followed by a linked hub. Two observations from one installation
never supply separate parts of a single live row. An alias conflict with
two different installation IDs marks the inventory incomplete.

The shared report clock accepts ages through 150 seconds and allows a clock
lead of 10 seconds. Displayed age has a minimum of zero. The reporter's
timestamp stays intact. A managed inspection has separate observation,
receipt and permission deadlines.

Three issues were found in the inventory and export paths.

- **Pausing** could leave a recent report contributing to live CPU, usage
  and cost. The controller now checks the selected route before deduplication
  and summation. With 10 tokens on a paused direct connection, an active
  linked observation of 100 tokens from five seconds earlier supplies 100.
  Pausing both leaves zero live hosts. An eligible folder copy of 40 tokens
  then contributes 40. Resuming the current direct connection restores 10.
  The saved report stays byte-for-byte unchanged.
- **Clock lead** could display a negative age, and one excessively future
  timestamp could invalidate an entire forwarded bundle. A report 10 seconds
  ahead shows age zero. A report 11 seconds ahead stays outside live totals
  and forwarded bundles.
- **Phone timestamps** could advance on a report that supplied nothing to
  an aggregate. The comparison subtotal now uses the newest current
  observation with comparison data. Paused routes are omitted from the
  phone and linked exports because older recipients cannot represent the
  pause. Older historical observations retain their individual timestamps.
  A resources-only report at age zero leaves a 21-second-old token count
  at age 21. An observed zero remains zero. Missing token or agent counts
  are omitted, as allowed by the [phone feed](../Phone/SPEC.md).

See [Fleet collection](../src/FleetPeer.swift), the
[desktop bridge](../src/Engine/FleetBridge.swift), the
[hub](../src/Aggregator.swift) and the [phone feed](../src/PhoneFeed.swift).

## Two reporting computers

One eight-core machine reported 150 seconds ago and one four-core machine
reported now. Their process counters each cover five seconds. A third
report at age 151 seconds and a fourth with an 11-second clock lead are
excluded. The same two machines supply each subtotal below.

| Quantity | Calculation |
|---|---|
| Linked AI CPU | Each machine reports 200% of one core. Their shares are 25% and 50%. The combined share is (25 × 8 + 50 × 4) / 12 = 33⅓%. Adding a current 64-core host with unknown CPU leaves the denominator at 12 cores and the CPU reporter count at two. |
| Process memory | 400 + 400 = 800 bytes. The platform's accounting basis travels with the machine. |
| Writes | Each process group writes 150 bytes / 5 s. Together they report 60 B/s. Each host separately records 1,500 bytes / 5 s = 300 B/s for the whole disk. Windows process transfer counters may include other I/O. |
| Tokens | Fresh input + cached input + output gives 4 + 5 + 1 = 10 and 14 + 5 + 1 = 20. The total is 30, including 10 cached tokens. Two records have cache evidence. A legacy subtotal alone cannot establish a record count. |
| API cost | Two priced records contribute $0.25 + $0.50 = $0.75 estimated. Unpriced records have separate coverage. |
| Power | Two 72 W system measurements total 144 W. Each has 9 W local, 3 W other AI clients and 2 + 4 W children. The estimated AI share is 36 W within the 144 W. |

[FleetSummary](../src/Machines.swift) uses tool totals when available and
falls back to the older token table. Per-metric reporter counts distinguish
an observed zero from a missing value. [Power](../src/Engine/PowerCommand.swift)
includes this computer once in `power --fleet` and reports the number of
hosts supplying each wattage. Cloud provider hardware is outside this scope.

## Sensor evidence and energy

The delivery source and the power source describe different things.
`power.systemSensor` identifies a supported whole-system measurement on
the reporting platform. Older `device` readings can represent component
meters, so that value alone cannot establish a measured system total.
Battery discharge is a separate source. AI attribution remains estimated.

[PowerEnergy](../src/Engine/PowerEnergy.swift) clips a poll ending at Unix
second `t` to the requested interval. The poll covers
`[t + 1 − duration, t + 1)`. Overlapping time contributes once and gaps
stay unmeasured. In a 61-second interval with a 72 W direct sample for 10
seconds and a 36 W estimate for 5 seconds, the expected results are

- **Covered time** is 15 seconds, including 10 seconds of sensor coverage.
- **System energy** is (72 × 10 + 36 × 5) / 3,600 = 0.25 Wh. Mean power
  over covered time is 60 W.
- **AI energy** is (18 × 10 + 6 × 5) / 3,600 ≈ 0.05833 Wh.

The sensor fraction describes evidence for the covered seconds. Applying
it again to energy would undercount consumption. A legacy mixed sample with
unknown coverage leaves that fraction unknown. The compact
[power history](../src/Engine/PowerReport.swift) holds up to 60 spot
readings. The first sample gives `[t, 72000, 9000, 3000, 6000]`, with
the Unix timestamp in seconds followed by four values in milliwatts.
The graph points never supply the energy integral.

## Inspection and export checks

[Managed inspection](../src/Engine/FleetInspection.swift) uses the existing
Insights grant for `impact live`, `impact --at` and `impact` periods.
An optional typed field carries provenance beside the strictly checked
legacy report. Earlier controllers can read the original watts and
watt-hours. Current controllers validate platform, source, timing and
coverage before restoring provenance. A sample observed 10 seconds before
the test clock becomes historical at clock + 81 seconds even if delivered
later. Cached history remains available only while the binding and grant
permit it. Expiry or withdrawal blocks access.

[CSV exports](../Tests/Portable/FleetToolCSVTests.swift) support analytics,
analytics costs, storage and storage writers. A cached comparison after
200 seconds keeps 15 current-period tokens, 19 previous and a signed
delta of −4. Its source and stale fields identify the cached receipt.
Price rows use microUSD under the costs grant. Storage rows preserve
5 direct + 145 child = 150 AI bytes alongside 110 host bytes. A missing
writer breakdown stays blank while a measured zero reads as 0. Power
details are available in JSON. The phone feed has no sensor fields.

The separate `lab devices` inspection reports component readings. A
synthetic NVML reading of 0 W remains a measured zero. A Linux AMD
observation of 18.25 W can be an average while the next device reports an
instantaneous 20 W. Both SoC readings include CPU power on an APU.
An older reporter with only the adapter name leaves averaging unknown.
The controller binds these descriptions to their original device rows and
retains them on authorized historical reads. None of these values adds to
the Fleet system wattage.

The [Fleet power and routing tests](../Tests/Portable/FleetPowerSourceTests.swift),
[managed power tests](../Tests/Portable/FleetPowerTests.swift) and
[timeline tests](../Tests/Portable/FleetTimelineTests.swift) exercise these
boundaries without a live connection. These checks cover arithmetic,
compatibility and permission handling. Physical sensor availability and
accuracy still depend on the reporting hardware and operating system.

## Second pass on selection, units and calculation error

The [calculation tests](../Tests/Portable/FleetMeasurementTests.swift)
use fixed Unix timestamps and synthetic reports. The same inputs went
through the first-pass engine and the revised engine. Errors below are
the displayed result minus the independently calculated result. They
describe these examples and do not estimate hardware accuracy.

| Test | First result | Correct calculation | Remaining error in the fixture |
|---|---|---|---|
| Select `beta` with `fleet --by hosts --filter beta` | One matching row but two live hosts, 45 tokens and 77.5% CPU | One live host, 5 tokens and 100% CPU. The previous total included 40 unrelated tokens, an 800% overcount, and understated CPU by 22.5 percentage points. | 0 tokens and 0 percentage points |
| Four cores at 10% plus a 64-core legacy host reporting 101% | 95.6471% AI CPU | The compact history already excluded the impossible host share. Excluding it from the numerator and denominator gives 10% on four reporting cores. The prior error was +85.6471 percentage points. | 0 percentage points |
| Capture at second 1,800,000,000 with a point at 1,799,999,400 | Age 0 s | The point is 600 s old. The timestamp of its enclosing report had understated the age by 600 s. | 0 s |
| The same legacy name moves from Windows at 1,000 B/s to Linux at 10 B/s | Averaging the two saved Windows and Linux points would yield 505 B/s | Linux has only one applicable point, at 10 B/s. Mixing in the Windows transfer rate would add 495 B/s, or 4,950%. | 0 B/s for the selected platform |
| Seven reported shell jobs and an empty tool list | 0 jobs | Seven jobs were measured independently of the tool list. | 0 jobs |
| One resource-only host | Zero tokens and approximately zero agents in the summary | These counts are unknown. The summary displays a dash. An explicit empty tool list reports zero. | No fabricated measurement |
| One $0.15 priced response plus 12 legacy tokens without a response count | $0.15 shown as complete | $0.15 covers only the priced record. The response count for the legacy tokens is unknown. | No claim of complete price coverage |

Selection applies before totals and pagination. Selecting both machines
with `--limit 1` keeps the full 45-token total even though only one row
fits. For the unfiltered example, 40% of one core across four cores gives
10% of that host. Another 1,200% of one core across 12 cores gives 100%
of its host. The combined percentage is
`(10 × 4 + 100 × 12) / 16 = 77.5%`. A resource-only host with no CPU
counter, an expired report, a future report above the allowed lead, or
a duplicate installation cannot increase the CPU denominator.

### How to read the reported counts

The [summary](../src/Machines.swift) retains its existing numeric subtotals.
Check the corresponding host count in `reporting` for `tokens`,
`estimatedAgents`, `jobs`, `records`, `estimatedUSD`, `cpuPercent`,
`memoryBytes`, `writeBps` and `runtimeCPUPercent`. A count of zero means
no contributing host in the current summary. Older summaries can omit
these counts altogether. `reportingCores` is the actual CPU weight.
`reporting.incompletePricing` counts hosts with incomplete price coverage.
The price subtotal is marked with an asterisk when coverage is incomplete.
These fields are computed by the reader. They add no reporter fields or
permissions.

The [minute projection](../src/Engine/FleetTimeline.swift) uses the
newest observation in each UTC minute. The full observation takes
precedence over a conflicting embedded point at that same timestamp.
If the latest observation lacks CPU, an earlier 90% sample cannot fill
the gap. A later measured zero remains zero. An invalid CPU value leaves
other fields intact. The [history command](../src/FleetPeer.swift)
computes age from the individual point. Clock lead within the existing
allowance still displays age zero.

### Precision and mixed operating systems

Live CPU uses the reported percentage. A compact history point stores the
nearest tenth of a percentage point. On a valid value, this contributes
at most 0.05 percentage points of rounding error. A weighted mean of such
values has the same bound when all other inputs and weights are fixed.
The tests check the bound across 32 cases.

Version 1 publishes an integer number of bytes per second for each known
process group. Each nonnegative rate is rounded downward independently.
For a sum `S` from `n` reporting hosts, the sum before that rounding is
in `[S, S + n)` B/s. For example, 5 B over 2 s and 15 B over 2 s give
2 and 7 B/s after rounding. The combined 9 B/s differs from 10 B/s by
−1 B/s, or −10% for this deliberately small example. The discarded
fractions are absent from the report, so the controller cannot recover
them. No guessed correction is added.

In that example the first rate comes from macOS storage accounting and
the second from Windows process transfers. The controller reports
`processStorageBps = 2` and `windowsTransferBps = 7` with one contributing
host each. `writeBps = 9` retains the combined outbound process rate.
Windows can count network and device traffic. This sum cannot estimate
disk writes or SSD wear. Likewise, the 50 + 150 = 200 bytes of process
memory combine platform-specific memory accounting. Consult each host’s
memory basis before interpreting that subtotal.

Older reports can lack installation IDs. When the same name appears on
a different operating system, the controller keeps separate minute
series for the two platforms. The selected report supplies the platform.
If no report is cached, the latest saved observation supplies it. The
original archive key, controller selection and version 1 schema remain
usable. Switching back to Windows retrieves the original Windows point
and a new 30 B/s point. The Linux series retains its 10 B/s and measured
zero. These checks cover both an incoming report before storage and a
subsequent archive-only read.

An old archive has one platform label per host entry. Any readings
already mixed under that label before this fix cannot be distinguished
retroactively. The controller leaves those records intact. Reusing a
legacy name on the same OS remains ambiguous without an installation ID.
