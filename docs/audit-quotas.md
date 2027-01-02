# Allowance measurements and forecasts

Reviewed for AgentMeter 0.9.3 on December 31, 2026. All examples use synthetic readings. The arithmetic below can be checked from observed percentages and timestamps. An actual provider can change its rules or refill an account early. A prediction describes what would happen under the stated activity assumptions.

## What is measured

The [provider parsers](../src/Engine/QuotaParsing.swift) read Codex session or account limits, Claude Code status-line or usage counters and Antigravity usage rows. AgentMeter stores one observation per profile, duration and instant. The supported durations are 300 minutes and 10,080 minutes. Each has its own used percentage, time and provider reset in Unix seconds. A reading of 90.9% **remaining** represents 9.1% **used**. Token counts cannot establish either number.

The [Codex window schema](https://github.com/openai/codex/blob/main/codex-rs/protocol/src/protocol.rs#L2622-L2631) allows usage above 100%. The [account server](https://github.com/openai/codex/blob/main/codex-rs/app-server-protocol/src/protocol/v2/account.rs#L900-L914) rounds the raw percentage to a signed 32-bit integer. For a nonnegative, finite raw usage `x`, the allowance consumed is `min(100, x)` and the remaining balance is `max(0, 100 − x)`. These sum to 100. An account observation of 101% or a session observation of 100.25% therefore replaces an earlier 70% reading with **zero allowance remaining**. Rejecting that newer reading previously left 30% visible. AgentMeter records allowance consumption, so the size or cost of an overage cannot be recovered from this capped value. Account overages must fit the integer schema. Existing in-range decimal readings remain supported. The rule applies only at the two raw Codex entry points. Saved readings and Fleet payloads still require 0–100.

The [Claude status line](https://code.claude.com/docs/en/statusline) exposes separate five-hour and seven-day allowance fields. Its spend-limit counter belongs to a separate budget. The [Antigravity usage command](https://antigravity.google/docs/cli/commands/usage/) reports model groups. Missing or ambiguous labels do not supply an allowance.

The [window policy](../src/Engine/QuotaBridge.swift) binds readings to enabled profiles. The latest eligible observation wins independently for each duration. A newer observation whose reset has passed retires the old balance. A missing reading leaves the percentage unknown. Only explicit weekly-only plan evidence and the absence of a fresh 5h reading establish no 5h cap.

For observation time `t`, reset `R`, current time `n` and used percentage `u`, the [freshness rule](../SharedCore/include/AgentMeterCore.h) requires `0 ≤ u ≤ 100`, `0 < t < R`, `t ≤ n + 5` and `n < min(R, t + lifetime)`. The lifetime is 1,800 seconds for Codex and Claude and 600 seconds for Antigravity. The reporter must also supply a valid timestamp in seconds. The CLI displays the remaining percentage rounded to at most four fractional digits in the numeric report. Display precision never supplies the pace or wait threshold.

The [low-balance rule](../src/Shared.swift) is `100 − u ≤ 15`, equivalent to `u ≥ 85` for a valid allowance. Comparing the original used percentage avoids both subtraction and display rounding. At 84.51% used, the exact remaining 15.49% previously rounded down to 15% and triggered an early warning. At 84.999999% used, even four displayed decimals can conceal the difference. Neither triggers a low-balance warning. Exactly 85% used does. A supported projection of earlier exhaustion is an independent reason to warn.

## Recent pace and the first constraint

The [pace calculation](../src/Engine/QuotaPace.swift) walks backward from the current reading over one nondecreasing series with matching account, source, plan, duration and reset. A decrease, changed deadline or corrected observation begins a new interval. An unmarked conflict at the same instant blocks the earlier history. Comparable endpoints must fit within the advertised cycle, allowing 90 seconds of timestamp tolerance.

| Window | Maximum history | Largest allowed gap | Preferred recent interval | Flat interval that supersedes earlier activity |
| --- | --- | --- | --- | --- |
| 5h | 3 hours | 1 hour | 1 hour | 30 minutes |
| 7d | 24 hours | 6 hours | 3 hours | 3 hours |

The preferred interval needs at least three distinct readings and a measurable change. Otherwise the calculation tries the longer continuous history. A measured change requires at least 900 seconds and one percentage point, or at least 10,800 seconds and 0.25 points for a weekly allowance. A flat qualifying span reports no observed change. An optional early estimate needs two comparable points spanning at least 60 seconds and 0.1 percentage points. It uses the same equation, carries an Early label and cannot trigger a warning. A single reading supplies only the sustainable hourly budget. A reading of 100% used takes precedence.

Let the two readings be `a` and `u` separated by `s` seconds. The observed rate is `v = (u − a) × 3600 / s` percentage points per hour. At that rate, solving `u + v × d / 3600 = 100` gives `d = (100 − u) × s / (u − a)` seconds from `t`. Round once to the nearest second, ties upward, with a one-second minimum. The sustainable average to reset is `(100 − u) × 3600 / (R − t)`. It stays anchored to the reading. At view time, the displayed countdown subtracts `max(0, n − t)`. It disappears at its first deadline.

For example, 30% to 50% in 1,800 seconds gives 40 points/hour. The 50 points left last 4,500 seconds, or 75 minutes. After 5 minutes without another reading the display says 70 minutes. With 2.5 hours until reset the sustainable rate is 20 points/hour. If the reset is exactly 75 minutes away, the forecast lasts to reset.

The [plan comparison](../src/Engine/QuotaGuidance.swift) uses absolute depletion times `t + d`, since the windows can have different observation times. A 5h limit measured now with 30 minutes left comes after a 7d limit measured 5 minutes ago with 32 minutes left. The weekly limit has 27 minutes left now. The outlook prioritizes reported exhaustion. When both are exhausted, it shows the later reset. Missing balances or rates mark the comparison partial. Summing percentages across durations or billing accounts would count distinct constraints as a single balance.

For a live projection strictly before its own reset, `secondsBeforeReset = R − (t + d)`. The gap stays fixed as the clock advances because `(R − n) − (t + d − n) = R − t − d`. For a projected limit in 30 minutes with reset in 50, the gap is `3,000 − 1,800 = 1,200` seconds. A tie reaches reset. A separate recent-pace warning uses its own observation and deadline, even when it concerns the other window. No gap is attached to an exhausted, reset-first, idle, missing or expired estimate. This calculation cannot establish when a provider might resume or restrict service.

## Weekday and hour model

The [history reader](../src/Engine/QuotaPatternHistory.swift) considers up to 84 completed local dates. Its compacted observations preserve endpoints, discontinuities and the first exhaustion within ten-minute buckets. History can train a model but cannot renew a current balance.

1. The [model](../src/Engine/QuotaPattern.swift) forms same-cycle pairs at most one hour apart, excluding time already at 100%. It spreads each change across matching local hours in proportion to elapsed seconds. A change of two points over 30 minutes, ten before the hour and twenty after, contributes ⅔ and 1⅓ points. They sum to the original two.
2. Each date and hour needs 900 observed seconds. At least seven dates, three observed hours and one point of use are required overall. A weekday/hour cell needs three matching dates, with at least one in the last 28 days. Each date contributes one rate. Its weight at age `d` local calendar days is `2^(−d/21)`. The average is the weighted sum divided by the sum of weights. With at least five dates we mix 25% of this rate and 75% of a winsorized rate. For the latter, clamp values outside ranks `k+1` through `count−k` to those boundaries, where `k = max(1, floor(count / 6))` and the first rank is 1. Keep the original date weights, including for clamped values. A constant series returns its exact rate to avoid a rounding change at an hour boundary.
3. With `k` matching dates, the cell rate is `(k × typical(matching dates) + typical(all dates at that hour)) / (k + 1)`. Missing hours provide no votes. Observed flat intervals contribute zero.
4. Starting at the latest reading, stop at each local hour boundary, depletion or reset. The recent-rate weight at elapsed second `s` is `w(s) = 0.9 × exp(−s / τ)`. The time constant `τ` is 1,800 seconds for 5h and 5,400 seconds for 7d. Integrate the blended rate over the elapsed interval as shown below. Without a cell, use recent pace alone.
5. The producer requires at least 15 matched minutes and two-thirds matched time. Unmatched time may consume at most one third of the starting balance. A gap over three consecutive hours or an exhaustion inside an unmatched hour suppresses the personal estimate. An earlier limit at recent pace still appears as a warning. A forecast cannot extend the validity of its underlying readings.

### Calculation error for a known curve

Let `r` be the recent rate and `c` the learned rate for the local hour, both in points per hour. For a segment beginning `s` seconds after the observation and lasting `d` seconds within that hour, the exact integrated weight on recent pace is

```text
A = ∫[s,s+d] w(x) dx = 0.9 × τ × exp(−s/τ) × (1 − exp(−d/τ))
points spent = (r × A + c × (d − A)) / 3600
```

Differentiating with respect to `d` gives `(r × w(s+d) + c × (1 − w(s+d))) / 3600`. This is nonnegative, so depletion can be located by binary search in the first segment that spends the balance. The engine compares at half seconds, with ties rounded up. Twelve comparisons suffice because an hour contains at most 3,601 candidate integer offsets and `2¹² = 4,096`. Only the overall duration has a one-second minimum. A crossing 0.25 seconds into a second hour can round to exactly 3,600 seconds.

Earlier releases used a constant midpoint weight within each 15-minute step. The exponential is convex, so its midpoint value underestimates its average over a nonzero interval. When recent use is faster than usual, this can delay or miss a projected limit. For an independent check, set the learned future rate to zero and define `B = 0.9 × r × τ / 3600`. For a balance `L < B`, solve `L = B × (1 − exp(−d/τ))` to obtain `d = −τ × ln(1 − L/B)`. If `L ≥ B` the curve cannot spend the balance in finite time. Cap both answers at the known reset.

The [closed-form test](../Tests/Portable/QuotaForecastReplayTests.swift) sets reset three hours away. For 5h it uses `r = 40` and balances from 40% through 105% of `B` in one-percent steps. For 7d it uses `r = 4` and 16% through 105% of `B`. With `L = 17.82`, `r = 40` and `B = 18`, the answer is `−1800 × ln(0.01) ≈ 8,289.31` seconds. The earlier calculation forecast survival to the 10,800-second reset.

| Window and calculation | Cases | Bias in seconds | MAE in seconds | RMSE in seconds | Wrong limit outcomes |
|---|---:|---:|---:|---:|---:|
| 5h, 0.9.2 midpoint | 66 | +170.460 | 170.460 | 389.120 | 1 |
| 5h, 0.9.3 integral | 66 | +0.020 | 0.221 | 0.267 | 0 |
| 7d, 0.9.2 midpoint | 90 | +17.649 | 17.649 | 21.928 | 0 |
| 7d, 0.9.3 integral | 90 | −0.040 | 0.189 | 0.262 | 0 |

Each new duration matched the independently rounded result. Remaining-balance error was below `10⁻¹⁰` percentage points in each case. A separate check starts with ten known crossing times across the two durations and derives each starting balance when activity increases from 8 to 24 points per hour. All ten also rounded correctly. These numbers quantify the calculation for a specified curve. **They give no assurance that a person will follow that curve.**

### Out-of-sample forecast error

The [chronological replay](../Tests/Portable/QuotaForecastReplayTests.swift) uses synthetic observations only. It builds six weeks of history and withholds the final 5h or 7d cycle from the weekday model. The recent-rate baseline sees the current cycle only up to the forecast time. Each case issues at most one forecast. The simulator then consumes the untouched suffix, using integer rates until the crossing and interpolating within the final constant-rate slot. The [scoring code](../Tests/Portable/QuotaForecastScore.swift) calls the production pace and pattern calculations directly. This test bypasses ingestion and the archive cache.

For each duration, ten schedules and 16 seeds give 160 cases. They cover constant rates, scheduled breaks, a recurring day off, bursts, longer shifts, unexpected pauses, missing observations, idle time, corrections and unscheduled resets. The scenarios deliberately stress extremes. They have equal weight, and some are deterministic repetitions. They provide neither a population sample nor a confidence interval.

* Each duration produced 128 forecasts out of 160 origins. The 16 idle and 16 corrected cases abstained. Of those 128 forecasts, 107 short and 108 weekly cases included a personal estimate. The other 21 and 20 used recent pace alone.
* A later unannounced reset invalidated 16 targets. The 112 scorable cases per duration included 91 short and 92 weekly personal forecasts. Comparing errors only where a personal forecast appeared could favor a method that abstains more often. The tables show both the displayed estimate with fallback and a comparison on the same matched cases within each window.
* The time target is the earlier of actual exhaustion and the scheduled reset. An exact tie counts as reaching reset. The balance target is percentage points left just before reset, floored at zero. For error `e = predicted − observed`, bias is `Σe/n`, mean absolute error is `Σ|e|/n` and root mean square error is `√(Σe²/n)`. Positive time bias means later predictions. The [forecast evaluation reference](https://otexts.com/fpp3/accuracy.html) explains these measures.

| Window and estimate | Cases | Time bias (h) | MAE (h) | RMSE (h) | Balance MAE (pp) | Correct limit outcomes |
|---|---:|---:|---:|---:|---:|---:|
| 5h recent | 112 | −1.051 | 1.120 | 1.415 | 15.547 | 56 |
| 5h displayed | 112 | +0.004 | 0.594 | 0.996 | 11.237 | 80 |
| 5h recent, matched only | 91 | −1.014 | 1.017 | 1.353 | 17.714 | 48 |
| 5h personal, matched only | 91 | +0.285 | 0.371 | 0.766 | 12.409 | 72 |
| 7d recent | 112 | −57.983 | 58.590 | 70.126 | 14.061 | 79 |
| 7d displayed | 112 | −9.119 | 25.345 | 41.323 | 12.967 | 89 |
| 7d recent, matched only | 92 | −56.699 | 56.699 | 69.617 | 16.030 | 66 |
| 7d personal, matched only | 92 | +2.788 | 16.227 | 30.638 | 14.699 | 76 |

The displayed estimate missed 10 of 47 actual short limits and 7 of 69 weekly limits, with 22 and 16 false alarms respectively. Recent pace alone missed 2 and 0, with 54 and 33 false alarms. The balance between early warnings and late surprises matters. When shifts suddenly lengthened, the weekly estimate missed by 52.99 hours on average, compared with 21.00 hours for recent pace. That is why an earlier recent limit remains visible.

In 0.9.7, weighting recent dates more strongly moved mean absolute error by −0.005 h on five-hour cases and +0.019 h on weekly cases relative to 0.9.6. One short burst now crosses in an unsupported hour, which requires fallback to recent pace. These changes are mixed. An abrupt change in workload can still dominate any numerical improvement. The [day-ahead evaluation](plan-forecasts.md) measures a different target, observed percentage points per day.

The observed gain over recent pace comes from using the existing schedule model. The frozen 0.9.2 and corrected 0.9.3 calculations had practically identical schedule errors. Displayed MAE changed from 0.59916 to 0.59920 hours for 5h, and 25.32546 to 25.32551 for 7d. The more accurate integration did not improve behavior prediction in this suite. Removing first-exhaustion intervals from training improved a steady trace but raised weekly MAE to 33.30 hours as coverage fell. Assigning zero to repeatedly flat hours without the usual cross-day averaging also increased weekly MAE. Both experiments were discarded.

### What an observed history can establish

An actual provider trace rarely gives an exact crossing time. If a last sub-100% reading is at elapsed time `a` and the first 100% reading is at `b`, the crossing lies in `(a,b]`. For prediction `p` the signed error lies in `[p − b, p − a)`. A lower bound on absolute error is the distance to the closed bracket `[a,b]`. For a last sub-100% reading at 30 minutes and first 100% at 40 minutes, a 55-minute estimate is at least 15 minutes late. A 35-minute estimate is compatible with the observations.

A positive balance last observed at `c` establishes survival through `c` only. A prediction at `p < c` was early by at least `c − p`. Later predictions have an unknown outcome. This is [right censoring](https://www.itl.nist.gov/div898/handbook/apr/section1/apr131.htm). Keep those bounds separate from timed exhaustion errors. A changed deadline, early refill, source change, correction or excessive gap ends a comparison. Multiple observations of the same cycle are correlated. Report distinct cycles alongside forecast counts, and average within each cycle before assigning cycles equal weight. A [rolling evaluation](https://otexts.com/fpp3/tscv.html) can train on earlier completed cycles only. No private account measurements enter the public examples.

## Daily history and evidence

[Daily history](../src/Engine/QuotaDays.swift) reports measured percentage-point changes. It excludes pairs crossing a reset, a correction, midnight or a gap over an hour. Separate cycles within one date can sum to more than 100 points. Daily coverage is observed seconds divided by elapsed local-day seconds. A 23-hour day with 11.5 measured hours has 50% coverage. Both occurrences of an autumn repeated hour count elapsed seconds on one date.

Weekday averages divide by observed dates. For three Sundays with 16 points, a measured zero and no evidence, the mean is `(16 + 0) / 2 = 8` points per observed Sunday. The missing date contributes to the coverage denominator. [Explain change](../src/Engine/QuotaExplanation.swift) counts indexed responses after the first observation through the last. Model and session rankings describe the same responses. These records can explain concurrent activity without proving a provider charge.

## Corrections and checks

| Boundary | Synthetic check |
| --- | --- |
| Decimal differences | [Pace tests](../Tests/Portable/QuotaPaceTests.swift) exercise 7.2 → 8.2 in 15 minutes and 7.78 → 8.03 in three hours. Both reach their exact gates. The first gives 4 points/hour and the second 1/12 point/hour. |
| Half seconds | 1.9 → 66.7 in 900 seconds leaves `33.3 × 900 / 64.8 = 462.5` seconds, rounded to 463. For decimal inputs that round-trip at eight fractional digits, the scaled product is bounded by `100 × 10⁸ × 86,400 < 2⁵³`. The division happens last. Higher precision is preserved. |
| Input units | [Parser and wait tests](../Tests/Portable/QuotaTests.swift) reject a 15h row as a 5h allowance, ambiguous labels and present-day millisecond timestamps passed as seconds. A malformed window leaves its valid sibling intact. |
| Codex overage | [Provider boundary tests](../Tests/Portable/QuotaTests.swift) compare exactly 100%, over 100%, an earlier positive balance, a strict wait and invalid numbers. Exhaustion never renews a countdown. |
| Strict waits | A balance of 90.9% remaining cannot qualify for `--below 9.1`. A positive deadline excludes a result arriving at or after it. Zero timeout permits one immediate check. |
| Warning and reset gap | [Local and Fleet checks](../Tests/Portable/FleetQuotaPaceTests.swift) compare alerts, diagnostics and separate personal and recent estimates. [Plan checks](../Tests/Portable/QuotaExplanationTests.swift) cover a one-second gap, a tie, different observation times and expiry. |
| Profile and clock boundaries | [Pattern archive](../Tests/Portable/QuotaPatternArchiveTests.swift), [daily changes](../Tests/Portable/QuotaDaysTests.swift) and [forecast tests](../Tests/Portable/QuotaPatternTests.swift) cover missing intervals, reordered accounts, corrections, DST and held-out schedules. |
| Fleet | [Pace](../Tests/Portable/FleetQuotaPaceTests.swift), [explanations](../Tests/Portable/FleetQuotaExplanationTests.swift) and [waits](../Tests/Portable/FleetQuotaWaitTests.swift) exercise the same measurement rules under the selected reporter’s grant. Cached history cannot satisfy a live wait. |

For representative held-out error measurements and the limits of those examples, see [Plan forecasts](plan-forecasts.md). The controller receives numeric evidence and forecast support. The reporter’s underlying weekday/hour schedule stays local.

## Reproduction

The independent integer check covers all 990 non-exhausting one-point increases starting at 0.0%, 0.1%, …, 98.9% over 900 seconds. For start index `i`, the remaining time is exactly `(990 − i) × 90` seconds. At `i = 890` the 9,000-second reset and depletion coincide. Each following index projects depletion before this reset. The synthetic provider programs read fixture counters only.

An older reporter may return 462 seconds for the 462.5-second example. A viewer accepts that receipt only if the earlier arithmetic reproduces its state, rate, duration and original deadline. Changing the figure to 461, extending the deadline or substituting another account’s observation invalidates the evidence.

```sh
swift test --filter QuotaForecastReplayTests
swift test --filter 'Quota|ForecastCoverageTests|ForecastScheduleTests|FinancePlanPaceTests'
```

`FORECAST_INTEGRAL` prints the earlier midpoint and current known-curve errors in seconds, plus current reserve errors in points. `FORECAST_REPLAY` prints per-schedule and combined results in hours and points, including counts for issued, personal, fallback, unscorable and abstained forecasts. The replay uses fixed UTC dates and seeds 101 through 116. To check the earlier schedule results, place the two `QuotaForecast*.swift` test files in `Tests/Portable` in a disposable copy of the 0.9.2 source and run only `swift test --filter QuotaForecastReplayTests.testChronologicalReplayOfIndependentCycles`. Public tests read no personal observations.
