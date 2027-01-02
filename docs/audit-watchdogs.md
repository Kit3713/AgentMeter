# Watchdog timing and threshold audit

This audit follows [timer parsing](../src/Engine/TimerCommand.swift),
[observation rules](../src/Engine/TimerEvidence.swift) and the
[reporter's timer store](../src/Engine/TimerStore.swift). See
[Watchdog timers](watchdog-timers.md) for commands and examples.

## When an alert fires

All timestamps are whole Unix seconds. Let `a` be the last check-in or
creation time, `D` the duration and `t` the reporter's observation time.
Durations use one positive integer and one of `s`, `m`, `h`, `d`, scaled by
1, 60, 3,600 or 86,400. The maximum is 2,592,000 seconds.

- **Countdown and heartbeat** expire when `now ≥ a + D`, including when
  sleep spans the deadline. Remaining time is `max(0, a + D − now)`.
  A successful check-in before expiry replaces `a` and resets the streak.
- **Threshold rules** require `value > threshold` for `--above` and
  `value ≥ threshold` for `--at-least`. Omitting the duration sets `D = 0`.
  A single qualifying observation at or after `a` can then trigger.
- **Sustained conditions** start at `s = max(a, first covered second)`.
  The alert fires on the first qualifying observation with `t − s ≥ D`.
  Its deadline is `t`. No intermediate threshold crossing is inferred.
  For example, a 20-second watch and consecutive high 10-second samples
  ending at 100 and 110 can trigger at 110 if armed by 90. Arming at 95
  leaves only 15 covered seconds at 110.

Reading the same timestamp again adds no duration. Consecutive observations
must agree on source and reset time and meet the gap rules below. A false
predicate clears the streak. Missing or stale evidence cannot extend it.
A status read may preserve a newer verified clear or observing record for
up to 90 seconds when the saved snapshot lags the collector. A previously
fired alert remains expired until acknowledged. Notification delivery and
acknowledgment are independent.

## Measurements and boundaries

| Watch | Value and evidence |
| --- | --- |
| `system-cpu` | Host busy percent in [0, 100]. |
| `ai-cpu` | Sum of linked process CPU percentages on the one-core scale divided by logical cores. Reject partial scope, sample skew or a known mismatch between linked and measured process counts. A complete no-AI sample gives zero. |
| `host-writes` | Host disk write bytes divided by the exact sampled seconds. |
| `ai-writes` | Linked storage write bytes divided by the exact sampled seconds, with complete visible row counters. Windows process transfers also include pipes and networking, so this watch is unavailable on Windows. |
| `ai-watts` | Estimated direct local + client watts + both child-process buckets. |
| `local-watts` | Estimated local runtime watts + local child watts. Both power rules require a valid sample, full system and attribution coverage and no partial flag. A measured host total leaves these shares estimated. |
| `quota-used` | Observed percent of a 5-hour or 7-day allowance used. Never derive this from tokens. |
| `quota-left` | 100 minus the observed percent used in the selected 5-hour or 7-day allowance. Uses the same provider, profile binding and freshness requirements as `quota-used`. |
| `quota-burn` | `3,600 × (end percent − start percent) / elapsed seconds`, in percentage points per hour. A measured idle interval gives zero. An unavailable or insufficient trend gives no comparison. |
| `tokens-today` | Fresh input + cached input + output since the reporter's local midnight. Include today's latest observation and end the streak at the next local midnight. Calendar days can change length. |
| `tokens-minute` | The same sum over `[e − 60, e)`, where `e = stamp − stamp % 60` and `stamp` is the latest accepted index or meter cutoff. A record exactly at `e` belongs to the next minute. |
| `inactive` | Elapsed seconds since the latest of arming, verified coverage start and the last positive token event for this provider. A positive event at `t` clears the watch. Requires a duration and a provider. |
| `waiting` | Currently verified Claude waits for input or permission. For an integer threshold `n`, the required count `k` is `n + 1` for strict comparison and `n` for inclusive comparison. When `k > 0`, current overlap begins at the kth oldest wait start. |

Thresholds are nonnegative. The [metric catalog](../src/Engine/WatchdogTimer.swift)
caps percentages at 100, pace at 400 points/hour, power at 100,000 W,
waiting at 65,536 and token and write thresholds at 10¹⁵. Counts require
whole numbers. Decimal input allows at most six fractional digits. A
nonzero fraction that rounds to an integer during conversion is rejected,
including `1000000000000000.000001`.

## Remaining allowance at a boundary

For a reported usage percentage `u` and threshold `t`, a strict rule
requires `100 − u > t`, equivalently `u < 100 − t`. An inclusive rule
requires `u ≤ 100 − t`. Thus at 85% used, `--above 15` fails and
`--at-least 15` passes. A forecast, the wall clock passing the reset, or
an empty window supplies no value for `u`.

The [shared quota arithmetic](../src/Engine/QuotaBridge.swift) computes the
complement in integer hundred-millionths of a percentage point when the
original number round-trips at that precision. With `0 ≤ u ≤ 100`, all
such integers are at most 10¹⁰, well below the 2⁵³ exact-integer limit of
a binary64 value. This keeps 90.9% used exactly on the 9.1% rule boundary.
For finer inputs the engine keeps the original binary reading. If subtraction
lands exactly on a legal six-place threshold, it compares the original
usage against that threshold’s complement. When necessary it moves the
reported result one representable value toward the correct side. The
largest spacing in 0–100 is 2⁻⁴⁶ percentage points, much smaller than the
10⁻⁶ separation of allowed thresholds. No second threshold can be crossed
by that adjustment. The provider may independently round its reported
usage. These comparisons cannot recover precision the source never sent.

The [synthetic tests](../Tests/Portable/QuotaLeftWatchTests.swift) exercise
both sides of the boundary, exact equality, 0 and 100, a sample of the
six-decimal grid and the adjacent representable usage values.

## Continuity checks

- **Resources.** Samples must be no older than 90 seconds, have 1–65,536
  logical cores and cover 0.1–95 seconds. An interval ending at `t` begins at
  `t − floor(seconds)` for streak timing. Adjacent timestamps may differ by
  at most `floor(current seconds) + 1` to allow whole-second clock rounding.
  For example, 400% process CPU across eight cores gives 50% of capacity.
  1,000,000 bytes in 10 seconds gives 100,000 B/s.
- **Quota.** The window must match the enabled account and its reset must
  still be in the future. The reading must be younger than 1,800 seconds
  for Codex and Claude or 600 seconds for Antigravity. Maximum gap between
  qualifying observations is 360 seconds. A changed reset, a recorded
  interval break or a drop in cumulative usage breaks continuity. For a
  remaining-balance watch ordinary consumption reduces the value. A rise
  in the balance starts a new interval, even if both readings qualify.
  The engine also checks available intervening history for corrections or
  refills. Changes never observed or retained can still be missed. The
  [pace calculation](audit-quotas.md) needs at least 900 seconds and one
  point of change, or 0.25 points over at least three hours for a weekly
  window. A decline in a valid burn rate alone can still qualify.
- **Usage.** Require a cutoff no older than 90 seconds. The maximum gap
  between complete-minute observations is 60 seconds. Today's total and
  inactivity use 90 seconds. A daily total that decreases starts again.
  [Archive queries](../src/Engine/TimerUsageEvidence.swift) admit at most
  100,000 token records per count. Inactivity checks at most 64 latest
  events and leaves an unresolved all-zero tail unavailable. Recovery uses
  up to 512 paired machine rows, stops at an interval gap over two seconds
  and requires the latest paired stamp within 90 seconds. Missing provider
  evidence cannot prove inactivity.
- **Waiting.** The observation must be at most 90 seconds old. On both a
  desktop and a headless reporter, the current decision times determine
  the overlap. If two sessions have waited for 240 and 1 seconds, a rule
  requiring two waits for 60 seconds has one qualifying second, even if
  two sessions also appeared on the previous poll. The reporter consults
  the private saved decisions and sends only aggregate evidence.

## Wait timeouts and Fleet

A local wait polls at most once per second. It uses the greater of elapsed
uptime and wall-clock progress. The default and maximum wait are 30 days.
Zero checks once. An alert with deadline equal to the wait cutoff qualifies.
An alert due after that cutoff remains available to a later wait.

Fleet summaries include current permitted reports only. Expired freshness,
a paused route or a next deadline that has already passed requires updated
evidence before that report can contribute. A different current route can
supply one complete report for the same installation. A controller never
adds duplicate copies or manufactures a remote expiration.

[Managed waits](../src/Engine/FleetTimerWait.swift) check a pinned live
route at most once per 15 seconds. They require `timers` and, for conditions,
`insights`. A positive timeout is at most seven days. A result arriving at
or after that timeout cannot trigger. Zero allows one immediate inspection.
Receipts cannot extend the reporter's deadline, allowance reset, measurement
freshness or grant. A stale or cached result cannot trigger a live wait.

## Reproducible checks

[Timer evidence tests](../Tests/Portable/TimerEvidenceTests.swift) cover
equal thresholds, exact overlaps, reset and refill boundaries, minute edges,
missing data, and headless replacement of the second wait. The
[store tests](../Tests/Portable/WatchdogTimerTests.swift) cover check-ins,
concurrency, sleep and decimal rounding. The Fleet suites cover
[typed reads](../Tests/Portable/FleetTimerTests.swift),
[reviewed changes](../Tests/Portable/FleetTimerActionTests.swift) and
[live waits](../Tests/Portable/FleetTimerWaitTests.swift).

```sh
swift test --filter 'TimerEvidenceTests|WatchdogTimerTests|FleetTimer'
```
