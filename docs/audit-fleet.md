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
