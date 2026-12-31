# Qt charts and visual measurements

Reviewed for AgentMeter 0.9.3 on December 31, 2026. The Qt desktop renders the same controller reports for this computer and an authorized selected computer. The proofs below concern the transformation **from a reported observation to a mark and a selection**. A line between observations supplies no extra sample, token, byte or watt-hour. Hardware accuracy, process attribution and completeness require their own checks.

## Time series and the cursor

[Performance](../Desktop/performance.h) and the [machine activity view](../Desktop/machineactivity.h) use ordered sample timestamps in Unix seconds. Write `a` for the first, `b` for the last, `W` for widget width, `p` for horizontal padding and `d` for the width of the vertical scale. All distances are in logical pixels. The display scale converts them to physical pixels once during painting.

For several points, the horizontal position of the sample at `t` is

```text
u(t) = (t − a) / (b − a)
x(t) = p + d + (W − 2p − d) × u(t)
```

A single sample sits at `u = ½`. With positive span, substituting `x(t)` into the inverse `a + (b − a) × (x − p − d) / (W − 2p − d)` returns `t`. The rendered marker, dashed cursor and hit test therefore use the same origin and span. Between adjacent observations, the nearest sample wins, with ties going to the earlier one. Keyboard selection walks real entries in order. The renderer uses each bounded point and performs no second averaging pass.

| View | Geometry at standard text size |
| --- | --- |
| Performance and power | `p = 13`. At widths below 262, `d = 0`. Otherwise `d = 45` for percentages, 53 for power and 73 for other units. Padding and the width threshold follow text scaling. |
| Other selected-machine activity plots | `p = 12`, `d = 0`. The same elapsed-time fraction applies. |
| [Local activity, Live I/O and Fleet reported hour](../Desktop/insights.h) | For a plot beginning at `L` with available width `V` and `n` entries, set `c = V / n`. Use `x = L + c/2 + (V − c) × u`. Uniform samples land at `L + (i + ½)c` for zero-based index `i`. Irregular samples retain their elapsed spacing. The CPU scale reserves 46 logical pixels at widths of at least 285. |

**Worked example.** The [cursor regression](../Tests/PowerPresentationPanels.h) places four readings at elapsed times 0, 1,800, 6,000 and 7,200 seconds. The second sample is one quarter of the way across. Its ordinal fraction would have been one third. At width 377 the horizontal span is `377 − 26 − 53 = 298`, giving `x = 66 + 298/4 = 140.5`. At 125% scale that is 175.625 physical pixels. The test selects the 8 W observation with a 3 W AI estimate, then compares pixels before and after in a band above the marker. It checks both lines and sparse bars at widths 244, 377 and 862.

With graph top `T`, bottom `B`, and positive maximum `M`, each nonnegative amount `v` lands at `B − (B − T) × v / M`. Zero is the baseline. CPU has `M = max(100, peak)`. Other resource measurements use the largest observed amount, with 1 as the fallback for an all-zero plot. The system and AI power traces share this scale. Other charts can have different maxima, so equal heights across panels do not imply equal values.

For a historical bar take the smaller of the chart interval and each available neighboring separation. Convert that time to width with the same horizontal scale. The Performance bar uses 68% of the result, capped at 11 scaled pixels. The ordinary machine chart uses 66%, capped at 12 pixels. Each half-width is strictly less than half the distance to the next center, so adjacent bars cannot overlap mathematically. Pixel rounding can merge very close observations. A positive interval can be narrower than one display pixel. Arrow keys and the text readout preserve access to the figures.

## Gaps, sampling and reduction

The [activity presenter](../src/Engine/FleetActivityPresentation.swift) and [power presenter](../src/Engine/PowerPresentation.swift) send `bucketOrigin` and `bucketSeconds` for chart adjacency. The index of time `t` is `floor((t − origin) / seconds)`. Draw a segment only within the same or next occupied bucket. During a break, a pointer over the blank gap returns no sample. A click within the painted bar selects the observation even where the edge crosses a bucket boundary. An explicit missing value also ends its trace. Missing AI attribution breaks the AI trace independently of system power.

| Endpoints relative to origin | 60-second indexes | Consequence |
| --- | --- | --- |
| 0 and 119 | 0 and 1 | Adjacent, even though the elapsed time is 119 seconds |
| 59 and 120 | 0 and 2 | Empty interval from 60 to 120. No connecting segment and no reading at second 90. |

Compact history retains up to 60 recent observations, using the latest available sample per UTC minute. The [archive reducer](../src/Engine/ResourceHistory.swift) instead limits a positive range `[F, U)` to 120 buckets of width `s = ceil((U − F) / 120)`. For any accepted sample, `0 ≤ t − F < U − F ≤ 120s`, so its index lies in 0 through 119. Each occupied bucket is plotted at the latest sample end in that bucket. That timestamp can be later than a particular field's last valid observation.

* In a one-hour query `s = 30`, but an archive may only record once per minute. For `s ≤ 60` the **drawing** rule uses UTC minutes. For `s > 60` it uses the actual start `F` and width `s`. A one-day interval gives 720-second buckets. An empty reduction bucket below minute resolution alone cannot establish an interruption.
* For raw polls or older charts without the interval fields, take the lower median of the positive separations among the first 64 adjacent pairs. With no pair use one second. Break lines beyond the smaller of 100 seconds and 2.5 times that median. The selection radius is half this cutoff for lines or half the typical interval for bars. This is a visual heuristic. It cannot recover missing coverage.
* Archive CPU is a duration-weighted mean of the available percentage samples for that field. I/O rates divide measured byte deltas by [the contributing seconds for that counter](../src/Engine/StorageTiming.swift). Peak memory is the highest reported peak or available memory reading for the AI processes in that bucket. A 10-second CPU reading of 25% and a 20-second reading of 50% give `(25 × 10 + 50 × 20)/30 = 41⅔%`. If only the first reading reported 100 written bytes, the graph shows 10 B/s. Dividing those bytes by 30 would understate the rate.
* Power uses `duration × measured fraction` as its weight. Incomplete attribution can suppress an AI point even with valid system watts. Historical bars represent average watts. Energy in Wh integrates covered intervals separately. For compact power, four milliwatt-rounded quantities can disagree by up to `4 × 0.5 mW = 0.002 W`. The presenter caps an AI estimate within that tolerance at the system value and omits a larger discrepancy.

The local and managed [power panels](../Desktop/machineactivity.h) show the source next to the current amount, with independent labels for a sensor, battery discharge, estimate or mixed history. The AI amount is estimated even with a measured system total. The colored share uses the supplied ratio. A missing share has no gauge. The last hour may combine different sources from the latest observation. See [resource evidence](audit-performance.md) and [power scopes](power.md).

## Usage, dates and grouped comparisons

[Usage history](../Desktop/usagechart.h) uses integer epoch minutes. Bucket `i` with anchor `A` and positive step `s` contains `[A + is, min(A + (i + 1)s, U))`, where `U` is the minute after the observation. Each accepted minute belongs to exactly one index `floor((minute − A)/s)`. A click at horizontal distance `x` inside the plot selects `floor(n × x / width)`. This maps every bar center back to its index. The left scale is excluded, and an interval wholly in the future cannot be selected.

The recent views use 60 one-minute or five-minute bins. Today uses 30-minute bins bounded by the first instant of this date and the next. A 23-hour date has 46 bins and a 25-hour date has 50. Repeated clock labels refer to distinct instants. A historical selection has at most 60 displayed bins with the step chosen for the range. At a five-minute step, an observation in minute `A + 12` clips the final selected interval to `[A + 10, A + 13)`.

The [Swift metric adapter](../src/Engine/AgentMetrics.swift) selects the [shared aggregation](../src/Query.swift). For total tokens, fresh input, cache reads and output have disjoint heights whose sum equals the bar height. Reported cache writes and reasoning are subsets. The compact overview uses one fill. Missing optional values on recorded work have an amber mark. A minute with no record is identified in the readout. API cost ranks by rounded millionths of USD and displays currency with an asterisk for partial pricing. For example, one priced record of 0.15 USD and one unpriced record give a plotted value of 150,000 and a caption of `$0.15*`. See [usage](audit-usage.md) and [pricing](audit-costs.md).

| Visual | What the scale means |
| --- | --- |
| [Activity row](../Desktop/activitydelegate.h) | Each session has 15 clock slots ending with the current minute. Height uses fresh input plus output divided by that session's peak. Positive values get at least three pixels. A muted two-pixel baseline can mean zero or no record. This differs from the completed-minute counters on [dashboard cards](audit-display.md). |
| [Grouped usage](../Desktop/machineusage.h) | The [presenter](../src/Engine/MachineUsagePanel.swift) supplies aligned titles, cells and series. Equal-width groups contain side-by-side bars on one scale, including an earlier period when supplied. The maximum is the highest displayed value, or 100 for remaining allowance. A known zero retains a 1.5-pixel mark. A missing number produces no bar. |
| [Analytics](../Desktop/analyticspanel.h) | Rank shading has width proportional to the row's fraction of the largest **displayed** value. A positive maximum below one still fills the scale. Changing pages can change it. The table preserves the number and coverage. |
| Local and selected-machine heatmaps | A cell has index `24 × weekday + hour` with Monday at zero. The selected period uses opacity `0.18 + 0.82 × √(v / peak)`. A quarter of the maximum gives 0.59. A dot marks a measured zero. A missing cell has no dot. Local Analytics also marks unknown evidence with a question mark. A blank selected-machine cell means no reading on this page. Its caption clears the previous hour's reading. |
| [Day history](../Desktop/dayhistory.h) | [The engine](../src/Engine/ActivityDayDisplay.swift) divides by the largest value across all rows and columns within the date or weekday view. A negative sentinel means missing. A positive result has at least one pixel. The column widths match for Fleet comparisons. Weekday means exclude today and missing dates. [Date and timezone evidence](audit-activity.md) |
| [Fleet CPU](../Desktop/fleetcontrol.h) | [Sixty complete clock minutes](../src/Engine/FleetDisplay.swift) carry percentages, including zero. The filled height clamps to 0–100% with a three-pixel minimum for a known reading. A missing minute receives a muted one-pixel dash. A chart with a different slot count is hidden. |
| [Model Lab](../Desktop/labpanel.h) | [The query](../src/Engine/LabCommand.swift) uses `ceil(elapsed seconds / 48)` and sends sparse bins. Empty slots keep their position. Horizontal marks indicate missing measurements, and a two-pixel baseline preserves known zero. A caption carries the selected unit from [the metric guide](../src/Engine/LabStatistics.swift) plus reporting, failure and restart counts when available. [Request measurement evidence](audit-lab.md) |

## Distributions, paired bars and gauges

[Model distributions](../Desktop/modelprofile.h) use the [fixed model profile](../SharedCore/include/ModelProfile.h). Each nonnegative observation enters the first bin whose inclusive upper bound it meets, or the open final bin. The bins partition the measured values, so summing bin counts recovers the reporting count. For input, output and tokens excluding reads, the volume toggle divides each bin's token sum by total measured tokens. The percentile still ranks records. The marked bin is the first cumulative count at least `ceil(p × n / 100)`. It contains the ranked sample but cannot establish its exact value inside the bin. Pair comparisons share the larger nonnegative amount as their denominator. Missing or incomplete cache evidence suppresses the cache-rate difference.

| Visual | Normalization and limitation |
| --- | --- |
| [Storage](../Desktop/storagepanel.h) and [writer ranking](../Desktop/storagewriters.h) | Host and application amounts share the larger series peak. A known zero gets a two-pixel bar. A dot marks a missing side. The selected interval mirrors in right-to-left layouts. Writer bars compare with the largest listed writer. The folder gauge uses the reported percentage of used space and stays hidden for partial scans. Windows process transfers can include network or device work. [Storage evidence](audit-storage.md) |
| [Costs](../Desktop/financepanel.h) | [The presenter](../src/Engine/FinanceDisplay.swift) supplies each priced group's fraction of the priced total or the budget usage ratio. Fill clamps to 0–1, while the printed percentage can exceed 100. With 125 USD against 100 USD the bar is full and the caption is 125%. |
| [Incidents](../Desktop/incidentspanel.h) and [selected reports](../Desktop/machineextras.h) | The observed and baseline amounts use the larger of the pair. Both zero gives two zero fractions. Unavailable comparisons do not gain invented bars. These marks describe the selected rule and period. [Diagnostic evidence](audit-diagnostics.md) |
| [Provider rings and miniatures](../Desktop/navigation.h) | Use the smallest available remaining percentage across eligible five-hour and weekly windows. The arc subtends `3.6 × percentage` degrees, rounded to a sixteenth of a degree. A missing allowance has no arc. Host miniatures share the corresponding full plot's values and gap rule. Their vertical scale uses that miniature's own peak. |
| [Tray icon](../Desktop/main.cpp) | The arc uses the numeric CPU, cache or remaining allowance percentage. Only the text rounds to whole percentages. Compact labels use `<1` and `>99` near the ends. An absent value uses the app icon. Check the corresponding [display counters](audit-display.md) for scope and denominators. |
| [Timed disk check](../Desktop/storageaudit.h) and [Diagnostics](../Desktop/developerchecks.h) | The disk check shows elapsed milliseconds divided by requested milliseconds, capped at one. An indeterminate Diagnostics indicator shows a task in progress, with no completion percentage or measurement implied. |

A progress bar with 1,000 integer steps rounds its fraction to the nearest 0.001 before painting. This introduces at most 0.05 percentage points of rounding error before display resolution. Minimum visible marks, rounded corners, clipped fills and colors limit what can be inferred from pixel counts. The original number, units, observation age and evidence take priority.

## Second review

[The paired review](audit-charts-mac.md#second-review-of-calculation-and-display-error) recovered the original observation in all 29,664 Qt time round trips. It also tested a bar edge crossing into a skipped minute and a blank point between the bars. A tray quota of 15.46% formerly became 15.5% in a card label and then 16% when read back. The tray now reads 15.46% directly, drawing 55.656° before angle rounding and labeling it 15%. A sixteenth-degree arc step adds at most 0.03125° of angle rounding, equivalent to about 0.0087 percentage points. An abbreviated label does not enter any estimate, warning or permission decision. [Quota regression](../Tests/QuotaPacePanels.h)

## Verification

[ChartAuditPanels](../Tests/ChartAuditPanels.h) checks actual pointer and keyboard events, known zero versus missing, calendar order independent of row ranking, clipped intervals, sparse lab results, restored units, close bar spacing, a blank hour after a known reading and mirrored Storage selection. It also compares images of identical points with different adjacency metadata to detect a false line or a missing line. [PowerPresentationPanels](../Tests/PowerPresentationPanels.h) checks the marker position, source text, accessible captions, older reports and narrow layouts. [MachineReportPanels](../Tests/MachineReportPanels.h) checks Swift-generated local measurements, managed panels and historical energy. [Portable tests](../Tests/Portable/FleetActivityPresentationTests.swift) exercise checked scoped reports and the reduction boundaries.

With the [Qt desktop build](../Desktop/README.md) configured in a disposable build directory, run these synthetic checks.

```sh
cmake --build build-desktop --config Release --target AgentMeterDesktop panel_tests
ctest --test-dir build-desktop -C Release --output-on-failure -R '^(desktop|panels)$'
swift test --filter FleetActivityPresentationTests
```

Repeat the desktop checks with `QT_SCALE_FACTOR` set to 1, 1.25 and 1.5. The tests use synthetic data and offscreen widgets. They cannot validate the calibration of a physical power sensor, a remote machine's permissions or an actual provider invoice. [Mac rendering evidence](audit-charts-mac.md) covers the native implementation.
