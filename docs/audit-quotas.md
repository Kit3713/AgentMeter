# Allowance measurements and forecasts

Reviewed for AgentMeter 0.9.3 on December 31, 2026. All examples use synthetic readings. The arithmetic below can be checked from observed percentages and timestamps. An actual provider can change its rules or refill an account early. A prediction describes what would happen under the stated activity assumptions.

## What is measured

The [provider parsers](../src/Engine/QuotaParsing.swift) read Codex session or account limits, Claude Code status-line or usage counters and Antigravity usage rows. AgentMeter stores one observation per profile, duration and instant. The supported durations are 300 minutes and 10,080 minutes. Each has its own used percentage, time and provider reset in Unix seconds. A reading of 90.9% **remaining** represents 9.1% **used**. Token counts cannot establish either number.

The [window policy](../src/Engine/QuotaBridge.swift) binds readings to enabled profiles. The latest eligible observation wins independently for each duration. A newer observation whose reset has passed retires the old balance. A missing reading leaves the percentage unknown. Only explicit weekly-only plan evidence and the absence of a fresh 5h reading establish no 5h cap.

For observation time `t`, reset `R`, current time `n` and used percentage `u`, the [freshness rule](../SharedCore/include/AgentMeterCore.h) requires `0 ≤ u ≤ 100`, `0 < t < R`, `t ≤ n + 5` and `n < min(R, t + lifetime)`. The lifetime is 1,800 seconds for Codex and Claude and 600 seconds for Antigravity. The reporter must also supply a valid timestamp in seconds. The CLI displays the remaining percentage rounded to at most four fractional digits in the numeric report. Display precision never supplies the pace or wait threshold.

## Recent pace and the first constraint

The [pace calculation](../src/Engine/QuotaPace.swift) walks backward from the current reading over one nondecreasing series with matching account, source, plan, duration and reset. A decrease, changed deadline or corrected observation begins a new interval. An unmarked conflict at the same instant blocks the earlier history. Comparable endpoints must fit within the advertised cycle, allowing 90 seconds of timestamp tolerance.

| Window | Maximum history | Largest allowed gap | Preferred recent interval | Flat interval that supersedes earlier activity |
| --- | --- | --- | --- | --- |
| 5h | 3 hours | 1 hour | 1 hour | 30 minutes |
| 7d | 24 hours | 6 hours | 3 hours | 3 hours |

The preferred interval needs at least three distinct readings and a measurable change. Otherwise the calculation tries the longer continuous history. A measured change requires at least 900 seconds and one percentage point, or at least 10,800 seconds and 0.25 points for a weekly allowance. A flat qualifying span reports no observed change. Too little evidence gives no countdown. A reading of 100% used takes precedence.

Let the two readings be `a` and `u` separated by `s` seconds. The observed rate is `v = (u − a) × 3600 / s` percentage points per hour. At that rate, solving `u + v × d / 3600 = 100` gives `d = (100 − u) × s / (u − a)` seconds from `t`. Round once to the nearest second, ties upward, with a one-second minimum. The sustainable average to reset is `(100 − u) × 3600 / (R − t)`. It stays anchored to the reading. At view time, the displayed countdown subtracts `max(0, n − t)`. It disappears at its first deadline.

For example, 30% to 50% in 1,800 seconds gives 40 points/hour. The 50 points left last 4,500 seconds, or 75 minutes. After 5 minutes without another reading the display says 70 minutes. With 2.5 hours until reset the sustainable rate is 20 points/hour. If the reset is exactly 75 minutes away, the forecast lasts to reset.

The [plan comparison](../src/Engine/QuotaGuidance.swift) uses absolute depletion times `t + d`, since the windows can have different observation times. A 5h limit measured now with 30 minutes left comes after a 7d limit measured 5 minutes ago with 32 minutes left. The weekly limit has 27 minutes left now. An exhausted window blocks use immediately. When both are exhausted, the later reset matters. Missing balances or rates mark the comparison partial. Summing percentages across durations or billing accounts would count distinct constraints as a single balance.

## Weekday and hour model

The [history reader](../src/Engine/QuotaPatternHistory.swift) considers up to 84 completed local dates. Its compacted observations preserve endpoints, discontinuities and the first exhaustion within ten-minute buckets. History can train a model but cannot renew a current balance.

1. The [model](../src/Engine/QuotaPattern.swift) forms same-cycle pairs at most one hour apart, excluding time already at 100%. It spreads each change across matching local hours in proportion to elapsed seconds. A change of two points over 30 minutes, ten before the hour and twenty after, contributes ⅔ and 1⅓ points. They sum to the original two.
2. Each date and hour needs 900 observed seconds. At least seven dates, three observed hours and one point of use are required overall. A weekday/hour cell needs three matching dates. Each date contributes one rate. With five or more dates the typical value is 75% of the trimmed mean and 25% of the full mean. Each end loses `max(1, floor(count / 6))` observations for the trimmed mean.
3. With `k` matching dates, the cell rate is `(k × typical(matching dates) + typical(all dates at that hour)) / (k + 1)`. Missing hours provide no votes. Observed flat intervals contribute zero.
4. Starting at the latest reading, advance by at most 900 seconds per step, stopping at hour boundaries, depletion or reset. At each step midpoint `m` seconds into the forecast, the recent-rate weight is `w = 0.9 × exp(−m / τ)`. The time constant `τ` is 1,800 seconds for 5h and 5,400 seconds for 7d. Subtract `(w × recent + (1 − w) × cell) × step / 3600` points. Without a cell, use recent pace alone.
5. The producer requires at least 15 matched minutes and two-thirds matched time. Unmatched time may consume at most one third of the starting balance. A gap over three consecutive hours or an exhaustion inside an unmatched hour suppresses the personal estimate. An earlier limit at recent pace still appears as a warning. A forecast cannot extend the validity of its underlying readings.

## Daily history and evidence

[Daily history](../src/Engine/QuotaDays.swift) reports measured percentage-point changes. It excludes pairs crossing a reset, a correction, midnight or a gap over an hour. Separate cycles within one date can sum to more than 100 points. Daily coverage is observed seconds divided by elapsed local-day seconds. A 23-hour day with 11.5 measured hours has 50% coverage. Both occurrences of an autumn repeated hour count elapsed seconds on one date.

Weekday averages divide by observed dates. For three Sundays with 16 points, a measured zero and no evidence, the mean is `(16 + 0) / 2 = 8` points per observed Sunday. The missing date contributes to the coverage denominator. [Explain change](../src/Engine/QuotaExplanation.swift) counts indexed responses after the first observation through the last. Model and session rankings describe the same responses. These records can explain concurrent activity without proving a provider charge.

## Corrections and checks

| Boundary | Synthetic check |
| --- | --- |
| Decimal differences | [Pace tests](../Tests/Portable/QuotaPaceTests.swift) exercise 7.2 → 8.2 in 15 minutes and 7.78 → 8.03 in three hours. Both reach their exact gates. The first gives 4 points/hour and the second 1/12 point/hour. |
| Half seconds | 1.9 → 66.7 in 900 seconds leaves `33.3 × 900 / 64.8 = 462.5` seconds, rounded to 463. For decimal inputs that round-trip at eight fractional digits, the scaled product is bounded by `100 × 10⁸ × 86,400 < 2⁵³`. The division happens last. Higher precision is preserved. |
| Input units | [Parser and wait tests](../Tests/Portable/QuotaTests.swift) reject a 15h row as a 5h allowance, ambiguous labels and present-day millisecond timestamps passed as seconds. A malformed window leaves its valid sibling intact. |
| Strict waits | A balance of 90.9% remaining cannot qualify for `--below 9.1`. A positive deadline excludes a result arriving at or after it. Zero timeout permits one immediate check. |
| Profile and clock boundaries | [Pattern archive](../Tests/Portable/QuotaPatternArchiveTests.swift), [daily changes](../Tests/Portable/QuotaDaysTests.swift) and [forecast tests](../Tests/Portable/QuotaPatternTests.swift) cover missing intervals, reordered accounts, corrections, DST and held-out schedules. |
| Fleet | [Pace](../Tests/Portable/FleetQuotaPaceTests.swift), [explanations](../Tests/Portable/FleetQuotaExplanationTests.swift) and [waits](../Tests/Portable/FleetQuotaWaitTests.swift) exercise the same measurement rules under the selected reporter’s grant. Cached history cannot satisfy a live wait. |

For representative held-out error measurements and the limits of those examples, see [Plan forecasts](plan-forecasts.md). The controller receives numeric evidence and forecast support. The reporter’s underlying weekday/hour schedule stays local.

## Reproduction

The December 31 Mac filter below passed 94 tests covering quotas, managed reports, forecasts, indexing and related consumers. The independent integer check covers all 990 non-exhausting one-point increases starting at 0.0%, 0.1%, …, 98.9% over 900 seconds. For start index `i`, the remaining time is exactly `(990 − i) × 90` seconds. At `i = 890` the 9,000-second reset and depletion coincide. Each following index projects depletion before this reset. The synthetic provider programs read fixture counters only.

An older reporter may return 462 seconds for the 462.5-second example. A viewer accepts that receipt only if the earlier arithmetic reproduces its state, rate, duration and original deadline. Changing the figure to 461, extending the deadline or substituting another account’s observation invalidates the evidence.

```sh
swift test --filter 'Quota|ForecastCoverageTests|ForecastScheduleTests|FinancePlanPaceTests'
```
