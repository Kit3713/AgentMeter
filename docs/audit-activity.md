# Activity by date and clock hour

The questions differ. [Day history](day-history.md) averages recorded
dates for each weekday. [Analytics](analytics.md) groups the selected
measurements by date, hour, weekday or weekday and hour. The same response
can appear in both reports. Adding their totals would count it twice.

## Scope and units

| Reading | Evidence and denominator |
|---|---|
| Recorded tokens | For an enabled source, add input excluding cache reads, cached input and output once. Excluding cache reads leaves input plus output. Local AI is the subset from dedicated Local AI feeds. See the [response audit](audit-usage.md). |
| Date | Sum the matching responses in the half-open interval from the first instant of this civil date to the first instant of the next one. Today ends just after the selected observation second. |
| Day history weekday | Average the nonmissing prior dates for that weekday and that column. Round to whole tokens, ties upward. An explicit zero participates. An absent date supplies no denominator. Today is excluded. |
| Analytics weekday or heatmap | Monday is 1 and Sunday is 7. Clock hours are 0 through 23. The heatmap cell index is `24 × (weekday − 1) + hour`. Token totals sum recorded work across all matching dates. The cells and the main table describe the same events. |
| Fleet resource analytics | Divide the sum of reported resource readings by measured host-minutes. Missing or unknown readings supply no value. CPU and runtime CPU are percentages of machine capacity. Memory uses bytes and write rate uses bytes/s. This is a mean of measurements, with no interpolation over gaps. |

For example, 40 input tokens, 4 cache reads and 5 output tokens give
49 total and 45 excluding reads. A second machine reporting 11 brings the
Fleet total to 60 if both are eligible. A machine reporting that same
installation through two names contributes once. Different machines can
independently log the same work.

Suppose the three prior Mondays show 0, a missing value and 5. The
weekday average is `round((0 + 5) / 2) = 3`. A Monday still in progress
with 9,000 tokens contributes nothing to that average. In Analytics, the
same prior Mondays contribute a total of 5 tokens. An hour with three
eligible host-minutes, CPU readings of 20% and 40%, and one missing
reading yields 30% with 2/3 coverage.

## Dates, time zones and clock changes

The [day reader](../src/Engine/ActivityDays.swift) uses one viewer time
zone for all selected hosts. It walks backward from each date boundary.
[The query parser](../src/Query.swift) accepts an actual first instant
when a valid local date lacks midnight. It rejects dates skipped entirely.
`today`, `yesterday` and `7d` use calendar boundaries. `7d` includes
today and six previous local dates. Other numeric durations such as
`24h` and `28d` count elapsed seconds. Analytics accepts a named IANA
zone. A synchronized Fleet Analytics query uses the controller’s selected
zone. A managed inspection runs on the reporter and uses its zone unless
the inspection specifies another one. Its [transport interval](../src/Engine/FleetTools.swift)
uses elapsed durations, so `manage inspect --since 7d` requests 168 hours.
Use matching absolute bounds and a common zone to compare these routes.

At 16:00 UTC on 8 March 2026, New York was at noon after the spring clock
change. The local Analytics command and two synchronized Fleet Analytics
selections each cover 155 hours plus the current second when `--since 7d`
starts at Monday midnight. Managed inspection and [Storage](storage.md)
both cover 168 hours for their duration preset. Replaying the calendar
selection’s two Unix bounds through managed inspection reproduces the
same interval even when the request is made later.

For two chronological Analytics periods, the day position is the
difference between their respective **local date numbers** and each
period’s first local date number. Compute a date number as
`floor((Unix seconds + UTC offset at that instant) / 86,400)`. The divisor
labels the civil date. Elapsed duration still comes from the actual start
and end instants. A default comparison covers the preceding equal number
of elapsed seconds. Choose explicit comparison dates to compare named
calendar periods.

[The shared clock](../src/Engine/AnalyticsTime.swift) splits intervals at
offset changes. Chronological hour labels include the UTC offset. Both
occurrences of a repeated clock hour feed the same weekday/hour cell.
Missing hours supply no invented zero. The recent history contains
24 clock slots including the open one. A split slot can be shorter than
60 minutes.

| Synthetic case | Result |
|---|---|
| Santiago, 8 September 2024 | The date began at 01:00 local, 04:00 UTC. The next date began at 03:00 UTC on 9 September. The interval lasts 23 hours. Observations of 6 and 7 tokens on the first date sum to 13. An observation of 9 at the next boundary remains on 9 September. |
| New York, 1 November 2026 | 05:30 and 06:30 UTC both read 01:30 local. The two chronological hours retain distinct offsets. With 15 and 25 tokens their shared Sunday 01:00 cell contains 40. |
| Lord Howe, 4 October 2026 | The clock jumps from 01:59:59 to 02:30. The 02:00 clock cell covers 1,800 elapsed seconds. Its chronological row starts at 02:30 with the new offset. |
| Apia, December 2011 | The date after 29 December is 31 December. An explicit 30 December selection has no matching day or drill range. |

The [IANA time-zone database](https://data.iana.org/time-zones/tzdb/theory.html)
describes changing civil offsets. Its [South American rules](https://github.com/eggert/tz/blob/main/southamerica)
and [Australasian rules](https://github.com/eggert/tz/blob/main/australasia)
document the relevant changes. The [Swift Foundation calendar](https://github.com/swiftlang/swift-foundation/blob/main/Sources/FoundationEssentials/Calendar/Calendar.swift)
defines the start of a day as its first valid instant. Results depend
on the time-zone rules installed on the machine doing the grouping.

## Fleet coverage and interpretation

Day history selects authorized machines by installation ID and can resolve
an alternate direct name to the selected installation. Each row keeps its
source and timestamp. A complete synchronized minute must fit in the
selected date. The first retained date can be partial at the 30-day cutoff.
A cumulative [day receipt](../src/Engine/ActivityReceipts.swift) is usable
only when its start matches the viewer’s day boundary and its observation
lies inside that day. Use the later applicable observation for the date.
On an equal timestamp the synchronized minutes win. Never add a day
snapshot to those minutes. A snapshot can miss later work and is marked
partial.

If a reporter has gone offline, historical results can remain visible.
Its saved reading for today is excluded from the current Fleet total.
A synchronized [Fleet Analytics](../src/Engine/AnalyticsFleet.swift)
history uses complete minutes without cumulative snapshots. A range
from 10:00:15 through the exclusive end at 10:03:00 includes 10:01 and
10:02 only. Empty minutes can reflect gaps in synchronization.

Changing machine coverage, partial dates and varying lengths of days
affect comparisons. Calendar effects can change raw totals even at the
same underlying rate, as discussed by Hyndman and Athanasopoulos in
[Forecasting: Principles and Practice](https://otexts.com/fpp3/transformations.html).
An average over observed dates is descriptive. Inferring a typical
calendar day would require assumptions about missing dates. See Rubin’s
[Inference and missing data](https://doi.org/10.1093/biomet/63.3.581).
The reports do not estimate hours worked or human productivity.

## Reproduce

Run the portable `ActivityClockTests`, `ActivityDaysTests`, `AnalyticsTests`
and `AnalyticsFleetTests` suites against synthetic data. The
[clock sweep](../Tests/Portable/ActivityClockTests.swift) samples ten
instants around every transition exposed by the installed zone database
from 2020 through 2030. Each timestamp must fall inside its selected
clock slot and date. Each date must map back to the same drill interval.
The [day tests](../Tests/Portable/ActivityDaysTests.swift) cover identity,
retention, explicit zero, missing dates, snapshots and revocation. The
[local](../Tests/Portable/AnalyticsTests.swift) and
[Fleet](../Tests/Portable/AnalyticsFleetTests.swift) fixtures test indexed
records, repeated hours, filtering, authorization and overlapping sources.
