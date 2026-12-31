# AgentMeter measurement audit

**Version 0.9.3 · Two review passes · macOS, Windows, Linux and Fleet**

The [measurement glossary](../METRICS.md) defines the fields. This audit describes how to verify them. Start with the OS or provider reading, then follow the transformation into the archive, a time window, a plotted value and the selected machine’s report.

**What an error figure means.** The reference is the specified input or an independently computed answer. The unit is part of the claim. A zero error on one ledger means the fixture reconciled. The fixture cannot certify a sensor, recover missing records, prove who caused a write or guarantee what someone will do next. No aggregate “percent accurate” combines these unrelated quantities.

## Findings that change a reading

The first pass traced collection, formulas, units and coverage. A second review used counterexamples, independent ledgers, saved inputs and chart geometry to challenge those results. Where the comparison uses the intermediate implementation, “before” means the [first 0.9.3 audit snapshot](https://github.com/Kit3713/AgentMeter/commit/b51c7ce05fa8b70a293f430bf1cd6d784cecdf6d). The linked studies distinguish this from 0.9.2 and from isolated comparisons of two algorithms. The inputs below are synthetic.

| Question | Before | Corrected result on the stated input | Evidence and limits |
|---|---|---|---|
| What is the machine drawing? | A generic 18-core, 64 GiB, 100% CPU, 21% GPU calculation gives 100.56 W. | With an available 76 W system reading the answer is 76 W. Component readings add nothing to it. | [Source selection and fallback](audit-power.md). The difference in this example is model error against that input. |
| What did the linked tasks use? | Two equal-time CPU workloads were assigned 20 W each. | A 50 J and 150 J ledger over five seconds gives 10 W and 30 W. | [Task counter proof](audit-power-errors.md). The OS CPU subtotal is already included. GPU and ownership remain estimates. |
| Did we integrate the right part of the minute? | An average included a later burst, giving 0.5 Wh for the first 30 s. | A retained 10 W first half gives 0.08333 Wh. Across 59 whole-second cuts the maximum example error falls from 0.416667 to below 10⁻¹² Wh. | [Edge integration](audit-power-errors.md). Legacy averages cannot reconstruct the subinterval. |
| What is CPU utilization? | Two occupied cores over equal durations on 4 then 8 online cores could show 25%. | Averaging 50% and 25% yields 37.5%. A changed core count breaks an incompatible pair. | [CPU, RAM, I/O and GPU](audit-performance.md). A working set or footprint has its own scope. |
| How fast was the build writing? | 1,000 bytes over 10 observed seconds could be divided by all 60 seconds. | 100 B/s over 10 s. Unknown time remains outside the rate denominator. | [Partial write coverage](audit-storage.md) and [all six-poll patterns](../Tests/Portable/StorageTimingTests.swift). |
| Can a replacement worker inherit a counter? | A reused Linux thread ID could lose a proven 4,096-byte initial write. | The synthetic total is 4,116 bytes, including 20 bytes from a stable sibling. | [Thread lifetimes and canceled writes](audit-storage.md). Unproven starts stay incomplete. |
| How much SSD endurance was used? | A same-second correction could join counters across a reset. | The conflicting baseline is retired. An endurance value still comes directly from firmware. | [Device continuity and counter bounds](audit-storage.md). An AI wear percentage cannot be derived from process transfers. |
| How many responses and tokens? | The independent multi-format replay counted 95 responses and 11,632 tokens. | 96 responses and 11,705 tokens, matching the ledger. | [Usage partitions and replay](audit-usage.md). Older archived omissions stay visible as a historical limit. |
| How close is the API-equivalent cost? | A synthetic month came to $0.022061. | $0.022211 against $0.022211. The greatest absolute discrepancy across the fixture’s published dollar values is 10⁻¹⁰ USD. | [Pricing and tiers](audit-costs.md). A rate-card calculation cannot predict discounts or a subscription invoice. |
| Is the runtime really slower? | Millisecond rounding changed 28 of 32 timing cases. Mean absolute error was 0.25 ms, maximum 0.5 ms. | All 32 retained the reference value. Four apparent stream completions became one. | [Model lab](audit-lab.md). A first-token delay can include queuing or network time. |
| When might a plan run out? | For a known consumption curve, the prior midpoint approximation had 170.46 s and 17.65 s mean absolute timing errors. | Exact integration reduced these to 0.221 s and 0.189 s for the tested short and weekly curves. | [Forecast audit](audit-quotas.md). **Behavioral uncertainty is much larger.** See the separate held-out results below. |
| Which date or plotted point is selected? | Some local times merged two dates. On Mac, 232 of 30,516 exact storage boundaries selected the wrong bin. | Each tested boundary selects the intended bin. The power cursor and both dots share one coordinate. | [Civil-time audit](audit-activity.md) · [Mac chart audit](audit-charts-mac.md) · [Qt chart audit](audit-charts-qt.md). The display remains pixel-limited. |
| What belongs in the Fleet total? | A filtered report could show one host’s row and totals for both. | The 5-token selection shows 5 rather than the combined 45. A missing counter has zero reporters, distinct from a measured zero. | [Fleet calculations](audit-fleet.md). Results can have different observation times. |

## Comparing the three platforms

The same Swift code performs the shared calculations. A thin platform adapter cannot make different OS counters equivalent. Always compare the unit, elapsed window, included processes, source, age and coverage. A named remote computer uses its own operating system and its own observations.

| Quantity | macOS | Windows | Linux |
|---|---|---|---|
| System CPU | Mach busy / total tick change | Busy / total system time change | Busy / total tick change from `/proc/stat` |
| Individual CPU | Task user + system time | User + kernel process times | Process user + system ticks |
| Linked memory | Sum of readable physical footprints | Sum of readable working sets | Sum of readable RSS |
| Available memory | Free + inactive page estimate | OS available physical memory | Kernel `MemAvailable` estimate |
| Process writes | Task storage counters | Process transfers can include non-disk I/O | Matched thread storage charges |
| Disk evidence | Drive counter and eligible process deltas | Drive counter and optional disk-event trace | Device counter and optional isolated cgroup charges |
| SSD endurance | Controller fields where supported | Controller fields where supported | Controller fields where supported |
| System power | PSTR on supported Apple silicon, then discharge | Discharge or qualifying PMI input | Discharge or qualifying ACPI meter |
| CPU contribution to AI watts | Paired task energy when eligible, otherwise CPU time | Modeled using CPU time | Modeled using CPU time, with package context if available |
| Graphics | First supported accelerator and paired queues | Supported board and driver counters | Supported board, package and driver counters |
| Usage, prices, quota and history | Shared engine with local source adapters | Same engine, available adapters only | Same engine, including headless operation |

No qualifying whole-system meter or discharge means the system total is modeled if possible. A device-only sensor cannot turn the whole host into a measured value. Model runtime, thermal and GPU details vary by permissions, device and operating system. A missing ETW trace, unreadable group or unsupported drive is a coverage limitation. The app never uses the viewer’s devices to fill gaps in another machine’s data.

## Error definitions

For a reference value `xᵢ` and result `yᵢ` in the same unit and time window, let `eᵢ = yᵢ − xᵢ`. Report the number of eligible pairs `n` separately from missing, excluded or censored cases.

| Measure | Definition | Interpretation |
|---|---|---|
| Bias | `Σeᵢ / n` | Direction of the average discrepancy. Opposite signs can cancel. |
| Mean absolute error, MAE | `Σ abs(eᵢ) / n` | Typical absolute difference in the sample. |
| Root mean square error, RMSE | `√(Σeᵢ² / n)` | Larger misses matter more. |
| Maximum absolute error | `max abs(eᵢ)` | Worst tested case. A global bound needs a separate argument. |
| Percentage-point error | Difference of two percentages | 40% versus 38% is 2 percentage points. Relative error would require dividing by 38%. |
| Coverage | Eligible duration / requested duration or reporting observations / expected observations | The denominator is identified for each field. No denominator means no percentage. |

**Predictions have two errors.** The known-curve tests check a mathematical integration against a closed-form reference. The [forecast replay](../Tests/Portable/QuotaForecastReplayTests.swift) also scores time-ordered synthetic usage schedules with idle periods, work bursts and schedule changes. On 112 scorable cases per window, the displayed method’s mean absolute behavioral timing errors were about 0.60 h for the short window and 25.33 h for the weekly window. These numbers apply to those schedules. Improving integration changed those behavioral means by less than 0.2 seconds. A limit first observed between samples has a crossing interval. A balance that stays positive through the last observation supplies a lower bound on survival. An unexpected reset ends a comparison. Forecasting surprise resets is outside this release.

**Plots have two resolutions.** Numerical coordinate tests and rendered-pixel tests are separate. Both desktop clients round-tripped 29,664 time coordinates in the synthetic sweep with a worst pre-rasterization error below 2.33 × 10⁻¹⁰ s. A chart covering an hour across 600 pixels still represents about six seconds per pixel. A retained maximum of bucket means need not equal an instantaneous maximum.

## Reproduce and challenge a result

Run from the source revision matching the installed release. Tests use temporary, explicitly marked profiles. No private transcripts are required. Substitute the installed CLI path for the example where appropriate.

```sh
swift test
python3 -B Tests/measurement_parity.py .build/debug/agentmeter
python3 -B Tests/protocol_ledger.py .build/debug/agentmeter
python3 -B Tests/price_oracle.py
python3 -B Tests/lab_accuracy.py .build/debug/agentmeter
python3 -B Tests/power_history.py .build/debug/agentmeter
python3 -B Tests/storage.py .build/debug/agentmeter
python3 -B Tests/resource_reference.py --self-test
```

The [54-metric parity ledger](../Tests/measurement-parity.md) exercises CLI, JSON, models, aggregation, coverage, cost and laboratory results. A matching digest establishes agreement for the specified inputs. Two clients can share the same error, so separate ledgers also compute expected values independently. The [platform workflow](../.github/workflows/check.yml) runs native builds and fixtures. The [measurement issue form](https://github.com/Kit3713/AgentMeter/issues/new?template=measurement.md) asks for the calculation, units, comparison window and smallest synthetic example that disagrees.

## Additional evidence

- [Activity, daily totals and civil time](audit-activity.md) · [Status indicators, sessions, processes and optional speed feeds](audit-display.md) · [Watchdog thresholds and clocks](audit-watchdogs.md)
- [Diagnostics, warnings and privacy inference](audit-diagnostics.md) · [Archive identity, replay and write overhead](audit-archive.md) · [Scope and authorization in Fleet](audit-fleet.md)
- [Power derivation](audit-power.md) · [Power error cases](audit-power-errors.md) · [Linux meter scope](power-linux-meter.md) · [Windows meter scope](power-windows-meter.md)
- [Drive and storage](audit-storage.md) · [Performance and process attribution](audit-performance.md) · [Mac graphs](audit-charts-mac.md) · [Qt graphs](audit-charts-qt.md)
- [Usage counters](audit-usage.md) · [Costs and ranking](audit-costs.md) · [Quota arithmetic and forecasts](audit-quotas.md) · [Local AI and Model lab](audit-lab.md)
