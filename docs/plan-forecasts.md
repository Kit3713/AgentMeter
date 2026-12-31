# How long will my allowance last?

Open **Usage → Quotas** and choose an account. Check the computer, source and reading time. The plan outlook shows the first likely limit and its reset. An empty weekly allowance takes priority even with five-hour capacity left.

AgentMeter compares end times without adding balances. **Partial** means a window or its pace is unknown. Confirmed weekly-only plans need just one reading. Grouping accounts for billing alone cannot combine their forecasts.

## Read the estimates

| Reading | How to use it |
| --- | --- |
| **Recent pace** | Time left if the measured rate continues. |
| **Usual pattern** | Personal forecast based on matching weekdays and hours. Guides the outlook when available. |
| **Lasts to reset** | The provider’s scheduled reset should arrive before or at depletion. |
| **20m before the 5h reset** | If current conditions continue, the five-hour allowance could run out in 30 minutes with 50 minutes until reset. The projected gap is 20 minutes. Actual service restrictions depend on the provider. |
| **Points/h to reach reset** | With 40% left and four hours until reset, spending 10 percentage points per hour would last four hours. At 20, expect two hours. |

**Working longer than usual?** The outlook also flags an earlier limit if your recent pace could exhaust a window sooner. For example, your usual lunch break might let the five-hour balance reach reset. If you keep working, that balance could run out in 1h 15m even though your usual pattern points to the weekly limit in 2h 30m. Both projections use the actual time of each reading. This comparison appears on the plan and does not send a notification.

Recent pace requires a one-point change over at least 15 minutes. A weekly change of 0.25 points over three hours also qualifies. Flat or insufficient readings give no countdown.

| Window | Maximum lookback | Maximum gap between readings |
| --- | --- | --- |
| 5h | 3 hours | 1 hour |
| 7d | 24 hours | 6 hours |

## How quiet days affect the outlook

AgentMeter uses up to 84 completed days on the reporting computer. It compares same-account, same-source readings within one reset cycle, at most an hour apart. Unchanged balances can show quiet time. Missing readings and exhausted periods cannot.

The personal forecast requires seven observed days, three hours of coverage and one point of measured use. Each matching hour needs 15 observed minutes on at least three matching weekdays. Matches must cover at least two thirds of the forecast interval and at least 15 minutes overall. Recent pace carries more weight initially and fills unsupported hours. If those gaps alone would consume more than a third of the remaining allowance, only recent pace is shown. The matched percentage describes coverage. It does not predict the chance of running out.

A gap longer than three consecutive hours, or a predicted run-out during an unobserved hour, also leaves only recent pace. A laptop asleep every night gives no evidence of what the same account might do elsewhere.

In a [synthetic test](../Tests/Portable/QuotaPatternTests.swift), six weeks showed Tuesdays off. With 12 points left at half a point per hour, recent pace predicted 24 hours. The personal forecast predicted 43.6 hours. The unseen test days took 48 hours. Removing Tuesday observations left only recent pace.

The [overnight test](../Tests/Portable/ForecastCoverageTests.swift) varies the start time, balance and day length across 672 synthetic cases. In the 182 cases with measured quiet nights from 10 p.m. to 8 a.m., the average error fell from about 11 hours at recent pace to 12 minutes with a personal forecast. Removing nighttime observations made 146 of those cases fall back to recent pace, which assumed work continued overnight. These regular schedules test a particular failure mode. They cannot tell you how accurate the forecast will be for a real account.

The [irregular schedule test](../Tests/Portable/ForecastScheduleTests.swift) uses eight weeks of synthetic history and an unseen week. When variable work hours continued, the personal estimate averaged 9.9 hours of absolute error compared with 27.0 hours for recent pace. When the new week suddenly had much longer shifts, recent pace did better at 9.6 hours compared with 21.4 hours for the personal estimate. These comparisons include only cases with both estimates and cap the outcome at reset. Use the earlier time when deciding whether a long unattended build is worth starting.

## Explain a change

Open **History & changes → Explain change** or run the following commands. Replace `CX` with your [account key](quotas.md).

```sh
agentmeter quotas --account CX
agentmeter quotas --account CX --window 5h --explain
agentmeter quotas --account CX --window 7d --explain --latest --json
```

Each indexed response after the first reading through the last counts once. Anonymous model and session rankings describe those same responses. Other clients may contribute. A change without matching records stays unexplained. Tokens cannot establish a quota charge.

With one account, `--explain` includes daily changes and weekday averages. Check time coverage. Averages count measured zeroes and skip missing dates. Gaps over one hour and changes across midnight or a reset are excluded.

## Refreshes and managed computers

A changed deadline or early refill restarts the forecast at the next provider reading. AgentMeter cannot predict surprise resets. Readings expire at reset or after 30 minutes for Codex and Claude, 10 for Antigravity, whichever comes first. A new balance requires fresh evidence.

The CLI reads saved data without contacting providers. `--latest` includes newer indexed readings and receipts. In JSON, `pace.remainingSeconds` and optional `pace.pattern.remainingSeconds` count from `pace.asOf` in Unix seconds. Stop using estimates at `validUntil`.

An earlier recent limit appears in `plans[].recentLimit`. Add its own `remainingSeconds` to its own `asOf` to get the projected time. Its `minutes` identifies the window. The plan's `recentWarning` summarizes the comparison when the displayed times or windows differ.

For a projection before reset, `plans[].secondsBeforeReset` gives the gap in seconds. A separate `recentLimit.secondsBeforeReset` uses the reset of the window named in that warning. A personal estimate can last to reset while recent pace predicts an earlier limit. In that case only the recent estimate has a gap. The gap stays fixed between readings while the countdown changes. At a tie or after expiry, that estimate has no gap.

For a [managed reporter](fleet-management.md) on 0.9.0 or later with the `insights` grant, replace `studio` with its name and `ACCOUNT_ID` with the ID from the first command.

```sh
agentmeter manage inspect studio quotas --by all --latest --source live --json
agentmeter manage inspect studio quotas --by 7d --account ACCOUNT_ID --explain --latest --source live --json
```

The hourly schedule stays on the reporter. An explicit explanation can share anonymous rankings and daily aggregates. Historical reports cannot renew a live estimate.
