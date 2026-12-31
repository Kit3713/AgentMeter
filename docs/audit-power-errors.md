# Power calculation and estimate errors

This second pass treats each OS reading as an input. It measures arithmetic
error against independent sums and tests how estimates respond to known
changes in a synthetic workload. A percentage from these fixtures describes
only that example. None establishes the accuracy of a physical sensor or
the typical error on an owner's computer.

## Changes with measurable effects

| Fixed input | Earlier result | Current result | Reduction in absolute error |
|---|---|---|---|
| Battery at 15 W, 10 W calibrated idle, 100 W full CPU, all CPU linked | 13.5 W linked, leaving just 1.5 W idle | 5 W linked, 10 W idle | 8.5 W excess over the allowable share removed, or 0.14167 Wh for one minute at that rate |
| Two tasks with equal CPU time and 50 J and 150 J of OS-accounted CPU energy over five seconds | 20 W each | 10 W and 30 W, totaling the same 40 W | 10 W per task removed relative to the two supplied energy counters |
| First half of a minute with 30 seconds at 10 W followed by 30 seconds at 110 W | 0.5 Wh | 0.083333 Wh | Worst absolute error across all 59 whole-second cuts fell from 0.416667 Wh to below 0.000000000001 Wh |
| A CPU package counter covering ten seconds, paired with a five-second process sample | A 50 W average could be applied to five seconds actually at 100 W | Mismatched component omitted, new baseline retained | Avoids a 50 W mismatch, or 0.06944 Wh for that interval. The fallback's error remains unknown |
| 500 ms/s of linked GPU work with no usable busy counter | A complete 0 W attribution could be shown | Incomplete allocation, system watts retained | Prevents a false zero from qualifying as a complete sample |

The two tasks in the second example occupied four of eight cores on a
50 W machine with 10 W idle and 90 W at full CPU. A paired task counter
replaces the CPU-time estimate for its own task. Adding both would double
count that task. When the 40 W task total exceeds the 25 W remaining on
a 35 W host with 10 W idle, the allocation is withheld.

## Arithmetic over a day

[The independent test](../Tests/Portable/PowerErrorAuditTests.swift)
enumerates 8,640 ten-second records. The reference accumulates integer
milliwatt-seconds and eighths of a sensor second. Every fourth record has
the same coverage pattern, and every seventh lacks an AI allocation.
Only covered time contributes. The same input goes through both individual
polls and 1,440 minute summaries.

| Quantity | Independent reference | Largest absolute residual in the two paths |
|---|---|---|
| System energy | 3,106,339,920 mW·s / 3,600,000 = 862.8722 Wh | 1.03 × 10⁻¹² Wh or less |
| Linked AI energy | 68,805,502 mW·s / 3,600,000 ≈ 19.11263944 Wh | 3.20 × 10⁻¹⁴ Wh or less |
| System time observed | 54,000 s out of 86,400 s | 0 s |
| Direct sensor or discharge coverage | 32,400 s out of the 54,000 s observed | 0 s |
| Time with AI attribution | 46,280 s out of the 54,000 s observed | 0 s |

These residuals were observed in a macOS debug run. Portable assertions
allow 10⁻⁸ Wh or seconds for the day to accommodate summation order.
The observed watts are already averages over covered host time.
Multiplying the energy by the attribution or sensor fraction again would
understate it. An old mixed reading without a recorded fraction leaves
direct sensor coverage unknown.

## Range boundaries and storage

[PowerEnergy](../src/Engine/PowerEnergy.swift) uses an exclusive end. A
poll ending at second `t` covers `[t + 1 − duration, t + 1)`. Fractional
durations come from the collector's elapsed clock. Integer timestamps
limit how precisely an event can be located in civil time.

The two-state minute above sums to exactly 1 Wh either way. A 60 W
average loses the order of events. It also assigns 15 seconds of direct
measurement to each half when the first half alone used a system sensor.
[Private archive detail](../src/Engine/PowerSlices.swift) now preserves
the 30 and 0 second split. An independent overlap calculation checked all
1,830 nonempty whole-second ranges in a separate minute containing two
gaps. Flat and nested summaries agreed, including measured subtotals,
children and the observation times on clipped edges.

Only a clipped interval needs the extra detail. A full row still uses its
existing aggregate. The supplementary numbers contain no process names,
IDs, paths or text from tools. An archive round trip tests that ordinary
JSON and Fleet reports omit the detail. In the varying-rate fixture it
added 736 bytes per minute at five-second cadence and 1,912 bytes at
one-second cadence, before database overhead. Constant intervals need
no extra data. The supplement is capped at 2 KiB per saved interval.

Very dense windows may combine adjacent readings only when their source,
coverage and available counters agree. A one-second fixture with task,
child and GPU evidence changes used 1,959 extra bytes. The middle 58
seconds retained no task, child or linked GPU evidence. Alternating
incompatible readings could not fit and used the original average.
Absent, oversized or inconsistent supplements also fall back to that
average. For a complete interval of `L` seconds and rate range `ΔP` watts,
estimating a slice of `q` seconds by that average has absolute error at most
`ΔP × q × (L − q) / (3,600 × L)` Wh. The two portions' means can differ
by at most `ΔP`. The bound is tight for the example above and applies to
each unresolved group. If gaps have lost their position, a duration of
`D` covered seconds can overlap that slice by anywhere from
`max(0, D − (L − q))` to `min(D, q)` seconds.

## Sensitivity of the estimates

Four deliberately different inputs exercise the uncalibrated fallback.
The reference watts were chosen for the test. The model uses the
[documented coefficients](power.md#where-watts-come-from).

| Cores | GiB | CPU | GPU | Seconds | Model | Supplied input |
|---:|---:|---:|---:|---:|---:|---:|
| 8 | 16 | 25% | 0% | 5 | 17 W | 24 W Mac system |
| 12 | 32 | 50% | 75% | 10 | 55 W | 44 W Linux system |
| 32 | 64 | 75% | 0% | 20 | 117 W | 95 W Windows system |
| 16 | 16 | 12.5% | 50% | 30 | 33 W | 26 W discharge |

Weighting absolute differences by time gives 795 W·s / 65 s = 12.23077 W.
That is 24.537% of the 3,240 W·s reference. Signed energy error is smaller
because the first row underestimates by 35 W·s. The net error is
(3,965 − 3,240) / 3,600 ≈ +0.20139 Wh. Selecting each supplied system
reading eliminates this particular substitution error. With no such
reading or a suitable calibration, there is no general percentage bound.

- **CPU intensity.** For an active budget of 40 W and half the CPU time,
  equal cost per CPU second gives 20 W. If that workload consumes half to
  twice the energy per CPU second of its peers, its share ranges from
  13⅓ to 26⅔ W. The ±6⅔ W sensitivity follows from this assumed range.
- **Concurrent GPU queues.** Two 500 ms counters in a fully busy second
  can overlap completely or cover separate halves. With a uniform 16 W
  active budget the corresponding share ranges from 8 to 16 W. The
  normalization caps the estimate at 16 W and cannot recover overlap.
- **Firmware averaging.** Assume a trailing average over `a` seconds
  ending exactly with a poll of duration `d`. If the rates span `ΔP`,
  the error from using this mean for the poll is bounded by
  `d × ΔP × (1 − min(a,d) / max(a,d)) / 3,600` Wh. Four seconds at
  10 W and one at 110 W give 150 W·s. Applying the last one-second
  average to all five gives 550 W·s, an excess of 0.11111 Wh. Matching
  five-second windows remove that error. Unknown acquisition times or
  cached readings invalidate the alignment assumption.

## Input contracts and fallbacks

| Input | Calculation and scope |
|---|---|
| Apple Silicon | The [Stats sensor list](https://github.com/exelban/stats/blob/master/Modules/Sensors/values.swift) and [reader](https://github.com/exelban/stats/blob/master/Modules/Sensors/readers.swift) use PSTR for total watts. AgentMeter accepts the four-byte float representation. Promotion to Double is exact. At the 1,000 W upper limit, a correctly rounded Float32 has at most 0.00003052 W rounding error. This is a representation bound. |
| Mac battery and CPU | [IOPMPowerSource](https://github.com/apple-oss-distributions/xnu/blob/main/iokit/IOKit/pwr_mgt/IOPMPowerSource.h) gives mV and mA. For discharge, 15,250 × 2,000 / 1,000,000 = 30.5 W. The [task usage fields](https://github.com/apple-oss-distributions/xnu/blob/main/bsd/sys/resource.h), [task counters](https://github.com/apple-oss-distributions/xnu/blob/main/osfmk/kern/task.c) and [energy ledger](https://github.com/apple-oss-distributions/xnu/blob/main/osfmk/kern/recount.c) distinguish task energy from GPU time. Integer subtraction precedes conversion from nJ to J. |
| Linux | A qualifying [ACPI system domain](https://uefi.org/specs/ACPI/6.6/10_Power_Source_and_Power_Meter_Devices.html) supplies [averaged power](https://docs.kernel.org/hwmon/acpi_power_meter.html). The [driver](https://github.com/torvalds/linux/blob/master/drivers/hwmon/acpi_power_meter.c) converts firmware mW to µW. Divide by 10⁶. For [discharge](https://docs.kernel.org/power/power_supply_class.html), µV × µA / 10¹² gives watts. [Powercap](https://docs.kernel.org/power/powercap/powercap.html) package deltas in µJ divided by 10⁶ and elapsed seconds give package watts only. |
| Windows | [PMI scope](https://learn.microsoft.com/en-us/windows-hardware/drivers/ddi/pmi/ns-pmi-_pmi_metered_hardware_information) must indicate a single system input. [CurrentPower](https://learn.microsoft.com/en-us/windows-hardware/drivers/ddi/pmi/ns-pmi-_pmi_measurement_data) uses mW and the [averaging interval](https://learn.microsoft.com/en-us/windows-hardware/drivers/ddi/pmi/ns-pmi-_pmi_measurement_configuration) uses ms. The signed [battery discharge rate](https://learn.microsoft.com/en-us/windows/win32/api/winnt/ns-winnt-system_battery_state) of −30,500 mW gives 30.5 W. |
| Graphics | [AMD SoC power](https://docs.kernel.org/6.16/gpu/amdgpu/thermal.html) includes CPU power on APUs. [NVIDIA NVML](https://docs.nvidia.com/deploy/nvml-api/latest/api/group__nvmlDeviceQueries.html) covers GPU and related circuitry and can report instantaneous or one-second average power. Neither component is added to an observed system total. A Mac queue-time delta of 1.5 billion ns over five seconds gives 300 ms/s under the adapter's nanosecond convention. |

The reporter prefers the Mac system channel where supported. On Linux
and Windows it checks confirmed battery discharge before the eligible
system meter. Missing, conflicting or unsupported readings can leave a
calibrated, component-assisted or generic estimate. Component overlap,
unmeasured processes and changing CPU intensity remain sources of
uncertainty. A saved report cannot reconstruct energy from a missing poll.
