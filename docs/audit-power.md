# Power, energy and AI attribution

**Question.** How much power did the reporting computer draw, and which part is linked to AI work on it? These are different quantities. This document audits AgentMeter 0.9.3. The [calculation error report](audit-power-errors.md) includes independent numerical comparisons and the [operating guide](power.md) describes the controls.

## Observation boundary

The inputs are values exposed by the reporting OS. This audit concerns the software that chooses, converts, combines and labels them. It does not assign a hardware accuracy specification. An operating system, driver or firmware update may change availability or meaning.

| Source | Acceptance rule | Quantity |
|---|---|---|
| Apple silicon | [Read](../SharedCore/MacSystemPower.c) only key `PSTR` through [IOKit](https://developer.apple.com/documentation/iokit/1514274-ioconnectcallstructmethod). Check response size, metadata, status, four-byte floating-point format and 0.01–1,000 W range. | Mac system load in W. The key is undocumented. The interpretation follows the [same channel identified by Stats](https://github.com/exelban/stats/blob/v3.1.6/Modules/Sensors/values.swift#L692). Different firmware may return no reading. |
| Battery | [Check discharge direction, external power and units](../SharedCore/PowerSensor.c). On a Mac prefer the validated system channel. Windows and Linux check discharge first. | Discharge in W. On macOS, `mV × (−mA) / 10⁶`. On Windows, negate the signed milliwatt discharge rate and divide by 1,000. Linux uses power in µW or current and voltage in µA and µV with checked signs and units. |
| Linux ACPI | [One input covering the system bus](power-linux-meter.md), with known non-battery scope. | Average µW / 10⁶. Reject known averaging intervals outside 1–95,000 ms. |
| Windows PMI | [One system input](power-windows-meter.md) with explicit scope, correct reporting version and compatible sample and averaging periods. | mW / 1,000. The power meter interface must be available to the reporting user. |
| Device-assisted or generic estimate | No whole-system reading. [Check](../src/Engine/PowerHardware.swift) the observed components and CPU load. | An estimate in W. Package energy, a GPU board and a service can overlap. None of those alone is a system meter. |
| Missing | No valid source and no usable system CPU interval. | No host watts. Missing readings neither establish zero power nor extend the last reading. |

An input meter may include charging. A battery endpoint and an internal load sensor have other boundaries. None implies wall power including adapter loss. The observations are machine-wide, not a chip power specification, electricity invoice or remote cloud energy reading. **Never sum rows describing different boundaries.**

In `power --json`, `systemMeasured` describes the total, `estimatedAI` describes the attribution and `powerBasis` identifies the source. Older entries have no new evidence retroactively assigned. The compatible `device` tag alone does not establish a direct measurement. For a mixed period, use `sensorSeconds` and `seconds`. An older mixed sample can make sensor coverage unknown. A live value, the largest retained chart point, a mean over covered seconds and [Stats' cumulative calculation](https://github.com/exelban/stats/blob/v3.1.6/Modules/Sensors/readers.swift#L250-L263) can differ even when a single-time reading agrees.

## From counters to watts

For one matched process with monotonically increasing cumulative energy `E` in nanojoules and a valid elapsed time `d` in seconds,

`P_task = (E₂ − E₁) / (10⁹ × d)`.

Apple's [public RUSAGE_INFO_V6 structure](https://github.com/apple-oss-distributions/xnu/blob/f6217f891ac0bb64f3d375211650a4c1ff8ca1ea/bsd/sys/resource.h#L360-L410) supplies `ri_energy_nj`. [The kernel writes that field](https://github.com/apple-oss-distributions/xnu/blob/f6217f891ac0bb64f3d375211650a4c1ff8ca1ea/osfmk/kern/bsd_kern.c#L1188-L1207) from [per-task CPU accounting](https://github.com/apple-oss-distributions/xnu/blob/f6217f891ac0bb64f3d375211650a4c1ff8ca1ea/osfmk/kern/recount.c#L865-L899). The performance-core subtotal and terminated-child counters must not be added again. [Apple tests both cumulative fields for monotonicity](https://github.com/apple-oss-distributions/xnu/blob/f6217f891ac0bb64f3d375211650a4c1ff8ca1ea/tests/recount/recount_tests.c#L291-L323). This is an OS accounting quantity. It cannot identify the person who requested the work or establish energy the machine would have used without it.

1. The [shared Mac adapter](../SharedCore/Tasks.c) asks for v6 on Apple silicon, falling back to the older counters if necessary. The native and Qt clients match process birth, name and AI ownership. The initial, changed-owner or reversed pair cannot supply an energy delta.
2. [Subtract the two integers first](../SharedCore/include/PowerSensor.h). Even a 1 nJ delta above 2⁵⁵ nJ survives. Subtracting two rounded floating-point lifetime totals could yield zero. A continuously zero counter is inconclusive. The conversion accepts a paired interval from 0.1 through 95 s and up to 1,000 W per task. Accepted deltas are below 2⁵³ nJ, so they remain exact in the Qt numerical handoff.
3. On a supported measured Mac sample, use a positive, matched CPU energy delta **in place of that task’s CPU-time estimate**. Other tasks still use the model. The included subtotal appears in `taskCPUW` and `taskCPUWh`. Those fields are never extra power. Missing coverage cannot be reconstructed from a lifetime counter.
4. A 4,000,000,000 nJ change over 2 s gives 2 W. A worker changing by 12,000,000,000 nJ contributes another 6 W. The CPU subtotal is 8 W or 16/3,600 Wh. If the simultaneous total is 45 W and nothing else is allocated, 37 W remains unassigned. If the reported total is 5 W, the conflicting attribution is withheld.

See [the paired-task tests](../Tests/Portable/TaskEnergyTests.swift), [process tests](../Tests/Portable/PerformanceAuditTests.swift) and [Fleet transport tests](../Tests/Portable/FleetPowerSourceTests.swift). Other platforms use the same partition and coverage semantics. Their current adapters lack a comparable verified per-task energy ledger.

## Model and bounds

The [estimator](../src/Engine/PowerEstimator.swift) uses four disjoint groups, in order. They are direct local runtimes, direct AI clients, children of local runtimes and children of other AI clients. Descendants include ordinary compilers and shells. Only work attributed during the polling interval is represented. Independent background services, reused daemons, short-lived processes and unobserved user accounts may escape attribution. Cloud computation is excluded.

Let `c` and `g` be busy fractions, `N` the logical processor count, `B` the baseline in W and `R` the modeled CPU range in W. With a valid calibration, `B` is the configured idle power and `R` is full CPU power minus idle. The default parameters follow these rules.

- `B = 5 + min(128, 0.25 × RAM_GiB)`
- `R = 4 × min(1,024, N)`
- `C = R × c`, limited by the measured CPU package when using one without calibration.
- `G = g × boardW` with a matched GPU board, otherwise `g × min(120, R/2)`. A missing busy fraction supplies no modeled active GPU allocation.

The nominal power curve has **no device-specific error guarantee**. If a supported CPU package is present, its uncalibrated input replaces the modeled CPU term in the system estimate. A package power measurement uses `ΔµJ / (10⁶ × d)`. A missing poll, changed package, wrap or reset can break the pair. To avoid applying a long average to a short burst, require the difference between package and process durations to be at most `min(0.25, max(0.06, 0.05 × d))` seconds. This is a scheduling tolerance. Even two equal-length intervals need not start together.

For modeled host watts `M`, begin with the baseline and CPU term. Use the maximum with a single AMD chip reading since its domains can overlap. Add a separate NVIDIA board when uncalibrated. For an uncalibrated CPU package without a board, do not add another GPU proxy. Otherwise add the modeled active GPU term. These choices can miss unobserved devices or include idle hardware. A valid direct reading `S` replaces `M` as the system total. With no such reading, `S = M`.

**Why allocated power cannot exceed the host total.** Let `D = C + G`. For a measured and calibrated host the allowed dynamic power is `max(0, min(M, S) − B)`. Otherwise it is `max(0, M − B) × min(1, S/M)`. Cap that amount by `D` and split it in proportion to `C` and `G`. A zero or tiny denominator is protected by a positive floor. The sum of the resulting budgets is at most `S`. With calibration and sensor input it is also at most `max(0, S − B)`. If an active workload contradicts a measured idle baseline, the host reading remains available while allocation can be withheld.

For CPU, divide task core-percentages by the greater of the whole-machine busy core-percentages and the sum over linked rows. For graphics, use the greater of `1,000g` and total linked queue milliseconds per second. Both divisors are floored at 0.000001. Each set of weights is nonnegative and sums to at most one, even if queues overlap.

Let `T` be the paired task-energy subtotal in watts, `U` the combined CPU and GPU budget and `F` the sum of remaining weighted estimates. Reject inconsistent `T > S` or `T > S − B` when anchored to a calibration. When `T > 0`, cap the remaining estimate at `min(F, max(0, U − T))` and reduce the corresponding buckets proportionally. The resulting cases prove the bound.

- If `T ≤ U`, the total is at most `T + U − T = U ≤ S`.
- If `T > U`, the unmeasured portion gets no additional budget. The retained total is `T ≤ S`.
- If `T = 0`, the weight bound gives `F ≤ U ≤ S` directly.

The leftover `S − AI` includes idle and unattributed work. The [1,920-case conservation grid](../Tests/Portable/PowerConservationTests.swift) varies CPU, graphics, linked demand, components, calibration and host watts. **Conservation alone does not establish causality.** Two workloads with identical elapsed CPU time can use very different energy. [The error analysis](audit-power-errors.md) quantifies that sensitivity and gives a bound for clipping a stored average.

## Integrating and checking history

A sample ending at Unix second `t` covers `[t+1−d, t+1)`. Intersect that interval with the query, remove any overlap with a previous observation and multiply by the fraction actually covered. If the resulting duration is `uᵢ`, the energy is `Σ(Pᵢ × uᵢ) / 3,600` Wh. The mean is `3,600 × Wh / Σuᵢ` W when covered time is positive. The per-bucket average already includes its coverage in the numerator. Multiplying by an attribution or sensor fraction again would undercount. A 60 W observation over 20 minutes yields 20 Wh even in a one-hour query. Unobserved energy stays unknown.

[New local archive rows](../src/Engine/PowerSlices.swift) retain bounded intra-minute timing for variable samples. At a clipped boundary, the [integrator](../src/Engine/PowerEnergy.swift) can reconstruct which parts belong to the query. Very dense intervals may be combined. Old, incompatible or oversized detail falls back to the window average. Neither procedure reconstructs activity between polls. The compact chart uses a separate reduction and milliwatt rounding. It is never integrated as a substitute for the archive.

Run the following in the project root. Only the last, optional command reads a live Mac. It accepts a trusted local build and an already installed signed Stats helper. It does not change power settings. A stable bracket means both surrounding reads agree. It is a test of channel selection and software conversion only.

```sh
swift test --filter 'TaskEnergyTests|Power.*Tests|FleetPowerSourceTests'
python3 -B Tests/power_history.py .build/debug/agentmeter
python3 -B Tests/mac_gauge_reference.py --self-test
python3 -B Tests/mac_gauge_reference.py --engine "$PWD/.build/debug/libAgentMeterEngine.dylib" --stats --samples 30
```
