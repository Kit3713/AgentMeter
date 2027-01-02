# How long will my allowance last?

Open **Usage → Quotas** and choose an account. Check the computer, source and reading time.

- **Will I reach reset?** Check the plan outlook for the first likely limit. An empty weekly allowance takes priority even with five-hour capacity left.
- **What might next week look like?** Open **History & changes → Forecast**. In the Qt desktop app, select **Day history and forecast → Forecast**. This view estimates daily use, shows usual hours and lets you check past misses.
- **What changed?** Use **Explain change** to compare measured consumption with recorded activity.

AgentMeter compares end times without adding balances. **Partial** means a window or its pace is unknown. Confirmed weekly-only plans need just the weekly window. Grouping accounts for billing keeps their forecasts separate.

## Read the estimates

| Reading | How to use it |
| --- | --- |
| **Budget** | Even spending from the reading to reset. With 10 points left and one hour to reset, the budget is 10 points per hour, even with only one reading. |
| **Early** | A provisional estimate from a small change. A rise from 88% to 90% used in two minutes implies about ten more minutes at that rate. A single update can move it substantially. |
| **Recent pace** | Time left if the measured rate continues. |
| **Usual pattern** | Personal forecast based on matching weekdays and hours. Guides the outlook when available. |
| **Lasts to reset** | The provider’s scheduled reset should arrive before or at depletion. |
| **20m before the 5h reset** | If current conditions continue, the five-hour allowance could run out in 30 minutes with 50 minutes until reset. The projected gap is 20 minutes. Actual service restrictions depend on the provider. |

**Working longer than usual?** The outlook also flags an earlier limit if recent pace could exhaust a window sooner. Your usual breaks might let the five-hour balance reach reset. Working through them could exhaust that balance in 1h 15m even though your usual pattern points to the weekly limit in 2h 30m. Both projections use the actual time of each reading. This comparison appears on the plan and does not send a notification.

One **pp** is one percentage point of allowance. If measured use rises by `d` points in `s` seconds and `L` points remain, recent pace is `3,600 × d / s` pp/h. Projected time left at that reading is `L × s / d` seconds, rounded once to the nearest second with a one-second minimum. A flat interval never supplies a depletion rate.

An early estimate needs two comparable readings at least 60 seconds apart and a rise of at least 0.1 pp. It stays provisional, cannot trigger an alert and supplies no training data. Recent pace requires a rise of at least 1 pp over at least 15 minutes. A weekly rise of 0.25 pp over three hours also qualifies. The [pace calculation](../src/Engine/QuotaPace.swift) prefers a recent measurable segment and can extend it within these limits.

| Window | Maximum lookback | Maximum gap between readings |
| --- | --- | --- |
| 5h | 3 hours | 1 hour |
| 7d | 24 hours | 6 hours |

## How quiet days affect the outlook

AgentMeter uses up to 84 completed days on the reporting computer. It compares same-account, same-source readings within one reset cycle, at most an hour apart. Unchanged balances can show quiet time. Missing readings and exhausted periods cannot.

The [personal forecast](../src/Engine/QuotaPattern.swift) requires seven observed dates, three hours of coverage and one point of measured use. Each matching hour needs 15 observed minutes on at least three matching weekdays, including one within the last 28 days. Older hourly rates receive half as much weight for each 21 days of age. Matching weekdays borrow one vote from the same hour across all observed dates.

Recent pace starts with 90% of the weight in a supported hour. Its share decays continuously as `0.9 × exp(−elapsed seconds / τ)`, with `τ` equal to 30 minutes for five-hour allowances and 90 minutes for weekly ones. Unsupported hours use recent pace alone. A personal estimate requires at least two-thirds of the forecast interval and 15 minutes overall to be supported. The matched percentage describes time coverage. It cannot tell you the chance of running out.

A gap longer than three consecutive hours, unsupported time accounting for more than a third of the balance, or a projected limit in an unsupported hour leaves only recent pace. A laptop asleep every night gives no evidence of what the same account might do elsewhere.

In a [synthetic test](../Tests/Portable/QuotaPatternTests.swift), six weeks showed Tuesdays off. With 12 points left at half a point per hour, recent pace predicted 24 hours. The unseen test days took 48 hours. The personal forecast was within eight hours. Removing Tuesday observations left only recent pace.

The [overnight test](../Tests/Portable/ForecastCoverageTests.swift) varies the start time, balance and day length across 672 synthetic cases. In the 182 cases with measured quiet nights from 10 p.m. to 8 a.m., the average error fell from about 11 hours at recent pace to 12 minutes with a personal forecast. Removing nighttime observations made 146 of those cases fall back to recent pace, which assumed work continued overnight. These regular schedules test a particular failure mode. They cannot tell you how accurate the forecast will be for a real account.

The [irregular schedule test](../Tests/Portable/ForecastScheduleTests.swift) uses eight weeks of synthetic history and an unseen week. When variable work hours continued, personal timing error averaged 10.2 hours versus 27.3 for recent pace, across 821 of 830 eligible cases. When shifts suddenly lengthened, recent pace did better at 9.5 hours versus 20.7 for the personal estimate, across 857 of 875 cases. These are absolute errors on cases with both estimates. Survival until reset counts as the time to reset. Use the earlier time when deciding whether to start a long unattended build.

## Explain a change

Open **History & changes → Explain change** or run the following commands. Replace `CX` with your [account key](quotas.md).

```sh
agentmeter quotas --account CX
agentmeter quotas --account CX --window 5h --explain
agentmeter quotas --account CX --window 7d --explain --latest --json
```

Each indexed response after the first reading through the last counts once. Anonymous model and session rankings describe those same responses. Other clients may contribute. A change without matching records stays unexplained. Tokens cannot establish a quota charge.

Use `--account` with `--explain` to include a single account’s daily changes, weekday averages and forecast. Choose `--window` to select one allowance. Otherwise the detailed history follows the plan’s selected window when available. Omit `--window` to compare the overlapping limits in `plans[]`.

## Read the next seven days

The daily outlook asks **how many points might I use each day if observation coverage stays similar?** It starts the day after the report date in the reporting computer’s time zone. It never changes a live balance or triggers an alert. The forecast can exceed 100 pp. If one cycle consumed 60 points and another consumed 50 on the same date, the measured total is 110 pp.

The [daily history](../src/Engine/QuotaDays.swift) includes up to 84 local dates. Each date sums measured increases within a cycle. It counts observed zeroes and skips gaps over an hour, decreases, corrections and pairs spanning midnight or a reset. More time observed can mean a higher total even with an unchanged rate.

- **Daily forecast** uses up to 83 completed dates. The open date is excluded. At least two dates need 15 minutes of observations each, including one within 14 days. A truncated history suppresses the seven predictions. Unobserved time stays unknown.
- **Usual hours** pools completed dates by local clock hour. A date contributes to an hour after 15 minutes of coverage in that hour. Changes crossing an hour boundary split in proportion to elapsed seconds. Each bar shows total points divided by observed hours. A repeated autumn hour counts its actual elapsed time on one date. This chart summarizes past rates.
- **Forecast check** compares earlier one-day-ahead predictions with what was subsequently observed. A smaller average miss is better. The comparison with the earlier daily average helps you see when the added modeling has helped.

In JSON, `days.forecast.days[]` contains one row per predicted date. `points` is the estimate, `offset` is 1 through 7 and `basis` identifies the method. `days.forecast.hours[]` uses pp/h. A missing number means the evidence was insufficient. The reporting computer’s local dates apply even across time zones and daylight saving changes.

## Refreshes and managed computers

A changed deadline or early refill restarts the forecast at the next provider reading. AgentMeter cannot predict surprise resets. Readings expire at reset or after 30 minutes for Codex and Claude, 10 for Antigravity, whichever comes first. A new balance requires fresh evidence.

The CLI reads saved data without contacting providers. `--latest` includes newer indexed readings and receipts. In JSON, `windows[].pace.remainingSeconds` and optional `pace.pattern.remainingSeconds` count from `pace.asOf` in Unix seconds. Stop using estimates at `validUntil`. The forecast can expire before the balance.

An earlier recent limit appears in `plans[].recentLimit`. Add its own `remainingSeconds` to its own `asOf` to get the projected time. Its `minutes` identifies the window. The plan's `recentWarning` summarizes the comparison when the displayed times or windows differ.

For a projection before reset, `plans[].secondsBeforeReset` gives the gap in seconds. A separate `recentLimit.secondsBeforeReset` uses the reset of the window named in that warning. A personal estimate can last to reset while recent pace predicts an earlier limit. In that case only the recent estimate has a gap. The gap stays fixed between readings while the countdown changes. At a tie or after expiry, that estimate has no gap.

For a [managed reporter](fleet-management.md) with the `insights` grant, replace `studio` with its name and `ACCOUNT_ID` with the ID from the first command. These commands explicitly ask that reporter for saved evidence.

```sh
agentmeter manage inspect studio quotas --by all --latest --source live --json
agentmeter manage inspect studio quotas --by 7d --account ACCOUNT_ID --explain --latest --source live --json
```

For a cached summary, use `agentmeter glance --preset quota --json` locally or `agentmeter glance --machine studio --preset quota --json`. Glance can show a separate forecast for each current window. Its first row has the lowest remaining percentage, which can differ from the first limit by time. Respect both the report’s `validUntil` and each optional `quotas[].forecastUntil`. A missing forecast can mean the saved report lacks matching evidence. An offline host supplies no live balance.

### What is shared

Glance exposes provider labels, window summaries and optional short forecast text. It omits private profile labels, account keys, daily history and hourly schedules. The detailed history requires a selected account and an explicit explanation. Compatible reporters can send daily totals, time boundaries, coverage, indexed token totals when available and 24 pooled hour-of-day cells. These aggregates can reveal work patterns. The per-date hourly observations and the personal weekday-by-hour model stay on the reporter. The controller rebuilds the outlook from validated measurements. Older reporters can omit hours or history.

Historical reports can remain visible under a valid grant. Check the report date before interpreting their outlook. A historical report cannot renew a live countdown. A superseded window or lost grant removes the selected managed detail.

## How daily predictions are calculated

The [daily model](../src/Engine/PlanForecast.swift) uses one value per qualifying date. It never adds a predicted value to its training data. Each of the next seven dates starts from the same completed history.

**Weighted history.** A measurement `a` calendar days old gets weight `2^(−a/h)` for a half-life of `h` days. For five or more values, clamp the lowest and highest `max(1, floor(n/6))` values to the nearest remaining values. Use 75% of the weighted mean after clamping and 25% of the original weighted mean. This reduces the influence of a single exceptional day.

1. Compute the overall level `L` with a 7-day half-life and the matching-weekday level `W` with a 21-day half-life.
2. Let `S` be the sum of matching weekday weights with a 42-day half-life. The weekday estimate is `C = (S × W + L) / (S + 1)`. Without a match, use `L`.
3. Compare the two candidates on the latest 28 completed one-day checks, skipping checks without weekday matches. Sum their absolute misses with a 14-day half-life to obtain `E_L` and `E_C`. The weekday share is `E_L / (E_L + E_C)`, bounded between 0.1 and 0.9. Use 0.5 when total error is negligible or no comparison exists. The prediction is `L + share × (C − L)`.

**Three-week trend.** An alternative applies only after 21 consecutive completed dates, each with at least an hour measured. The longest coverage can be at most 1.5 times the shortest. Compare the same weekdays from week one to two, then two to three. In each comparison at least six of seven differences must point in the same direction. The direction must persist across both comparisons for both total points and points per observed hour. Increasing observation time alone cannot establish this trend.

Use the smaller absolute change of the two median weekly point changes, retaining its sign. For each target weekday, project each of its three observed values by that change times the number of weeks to the target. Take the median and floor it at zero. For example, three previous Tuesdays at 10, 12 and 14 pp with a weekly change of +2 all project 16 pp for the following Tuesday. Using the median limits the effect of one exceptional Tuesday. The seventh forecast date shares its weekday with the open date, so the most recent completed match is two weeks before that target.

## How the forecast is checked

The app replays dates in chronological order. For a forecast issued on Monday, the training data ends on Sunday. Tuesday’s result can first be scored after Tuesday ends. That error can influence Wednesday’s forecasts. It cannot influence forecasts issued on Tuesday. The same cutoff applies to each of the seven offsets. The replay uses the current saved history, which can reflect corrections, gaps or a different retained period from what was available at the time. It does not store a log of predictions. This follows the rolling-origin approach in [Forecasting: Principles and Practice, sections 5.8 and 5.10](https://otexts.com/fpp3/toolbox.html).

- **Forecast check** shows the latest 14 one-day checks, newest first. Its metrics use up to 28 eligible outcomes. The baseline predicts the arithmetic mean of all qualifying dates before each issue date.
- **Error** is predicted minus observed points. Positive bias means predictions ran high. Mean absolute error (MAE) averages the absolute errors. Root mean squared error (RMSE) takes the square root of the average squared error and gives large misses more influence. For errors of −2 and +4 pp, bias is +1 pp, MAE is 3 pp and RMSE is about 3.16 pp. Missing outcomes receive no score.
- **Ranges** appear after at least seven checks at that offset. Sort the latest `n` absolute misses, up to 28, and take the value at rank `ceil(0.75 × n)`, counting from one. Subtract and add that value to the prediction, flooring the lower bound at zero. For example, a six-day forecast uses only earlier six-day misses. The 75th percentile describes past errors. It offers no probability guarantee for the next result.

In `days.forecast.metrics`, `checkCount`, `maePoints`, `baselineMAE` and optional `historicalMiss75` describe the one-day replay. Each future row carries its own `checkCount` and, when supported, `historicalMiss75`, `low` and `high`. These are errors in daily usage points. The separate [depletion audit](audit-quotas.md) measures time to a limit or scheduled reset.

### Reproduce the synthetic checks

Run `swift test --filter ForecastEvaluationTests` against the [published fixtures](../Tests/Portable/ForecastEvaluationTests.swift). They use simulated readings only. The tests compare full forecasts issued from earlier prefixes against replayed values and independently recalculate the errors and ranges.

`FORECAST_EVAL` issues forecasts on six Mondays after 42 to 77 completed dates. Each scenario scores 42 distinct targets from Tuesday through the following Monday. The previous-weekday baseline uses the last completed matching date. All errors below are in pp.

| Simulated workload | Forecast MAE | All earlier dates’ mean MAE | Last seven dates’ mean MAE | Previous weekday MAE | Inside range |
| --- | ---: | ---: | ---: | ---: | ---: |
| Constant 4 pp | 0 | 0 | 0 | 0 | 42/42 |
| 12 pp on weekdays, zero weekends | 1.62 | 4.90 | 4.90 | 0 | 42/42 |
| Jump from 3 to 12 pp on first issue date | 4.07 | 6.63 | 1.50 | 1.50 | 28/42 |
| Increase of 0.25 pp each day | 0 | 8.56 | 2.00 | 2.00 | 42/42 |
| 4 pp with 40 pp every eleventh day | 4.14 | 6.30 | 5.51 | 6.00 | 37/42 |

`FORECAST_HOLDOUT` uses another 16 synthetic histories per scenario and one issue date per history. The weighted comparison uses the same daily totals and half an hour of recorded time per observed date to disable the trend. The regular forecast gets an hour per observed date. Both receive the same observed outcomes. Gaps leave 16 targets unscored.

| Simulated workload | Forecast MAE | Weighted MAE | Bias | RMSE | Inside range |
| --- | ---: | ---: | ---: | ---: | ---: |
| Growth with varying daily use | 0.80 | 5.67 | −0.59 | 0.93 | 80/112 |
| Growth reverses at issue | 1.71 | 3.47 | +1.61 | 2.12 | 47/112 |
| Activity stops at issue | 27.35 | 22.27 | +27.35 | 27.96 | 0/112 |
| Growth with one earlier spike | 0.74 | 5.09 | −0.51 | 0.88 | 86/112 |
| Growth with quiet weekends | 8.70 | 8.70 | −4.66 | 9.00 | 40/112 |
| Growth with unobserved dates | 5.68 | 5.68 | −5.68 | 5.97 | 40/96 |

The trend helped during sustained growth and made the surprise stop worse. Two quiet weekend dates or a gap kept the stricter trend rule from activating. In a separate alternating schedule (`FORECAST_TREND_TRIAL`), MAE rose from 1.34 to 1.52 pp. Forecasts from one history share evidence and their errors can be related. These exercises expose specific failure modes. They cannot establish accuracy on anyone’s real account.
