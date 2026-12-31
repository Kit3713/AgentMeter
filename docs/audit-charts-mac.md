# Mac chart measurements and selection

Reviewed for AgentMeter 0.9.3 on December 31, 2026. These checks cover how the native dashboard draws and selects observations. They use synthetic values from the same Swift report builders as the local and selected-machine views. A rendering check can establish that a point is drawn at the reported value. Sensor accuracy, process attribution and archive coverage require separate evidence.

## Time and position

[PlotTimeAxis](../src/Views.swift) receives ordered timestamps in Unix seconds. Let `a` and `b` be the first and last timestamps. The interval `s` comes from the report’s bucket duration when available. For older reports and raw observations it is the lower median positive separation among the first 64 adjacent pairs. With no pair the fallback is one second.

| Shape | Start | Span |
| --- | --- | --- |
| Line with several samples | `a` | `b − a` |
| Bars or a single point | `a − s/2` | `b − a + s` |

The span is at least one second. A point at `t` has fraction `f = (t − start) / span`. With left margin `p` and usable width `W`, the horizontal position is `p + W × f`. Pointer lookup inverts the same transform, clamps to the endpoints and binary-searches the observed times. Equal distances favor the earlier observation. Arrow keys visit actual samples in order. The chart never supplies an interpolated reading for a missing timestamp.

The outer time labels follow the first and last sample. With six or more points the dashboard also tries the sample nearest the elapsed midpoint, using its actual position. It skips labels that would overlap or fall in an unobserved gap. A series at seconds 1, 11, 21, 31, 41, 51 and 101 therefore gets its middle tick at 51 seconds. The fourth array element would be 31 seconds, only 30% across this graph.

For a bar, the available time width is the smallest of `s` and the distances to its existing immediate neighbors. Ordinary bars use 82% of that width. Paired power bars use 78% for system and 44% for AI. A shortened last interval cannot push an adjacent bar outside its own space. The wider selection band stays centered on the same timestamp and clips at the plot edge.

## Missing observations

The [shared activity report](../src/Engine/FleetActivityPresentation.swift) and [power report](../src/Engine/PowerPresentation.swift) supply an origin and interval when the source has known buckets. Two samples can share a continuous line when the later bucket index is at most one greater than the earlier index. The index is `floor((t − origin) / bucketSeconds)`. The reporter can preserve the actual last timestamp in each occupied bucket.

| Example with one-minute buckets | Bucket indexes | Drawing and selection |
| --- | --- | --- |
| Seconds 1 and 119 | 0 and 1 | Adjacent observations, even with 118 elapsed seconds |
| Seconds 59 and 120 | 0 and 2 | A line break and no reading over the empty middle interval |

A bar may extend past a clock boundary. The painted portion selects its own timestamp, while the blank between bars stays empty. The regression shifts the origin by 17 seconds to exercise reports whose windows start away from the Unix epoch boundary. The rule is unchanged. Raw traces without interval metadata use a visual break beyond the smaller of 100 seconds and 2.5 typical intervals. This is a display heuristic. A connecting segment supplies no additional measured time or watt-hours.

The general line renderer keeps each horizontal display column’s first, low, high and last samples in their original time order. It starts a new path at a gap. Cursor lookup retains the original samples, including values omitted from this drawing reduction. [ResourceSeries](../src/Engine/ResourceHistory.swift) already bounds historical profiles to 120 buckets and keeps the per-field coverage denominator. The [power chart](../src/PerformanceView.swift) draws the bounded sample list directly. The AI line breaks independently whenever attribution is absent. A measured zero can have a marker at the baseline.

For visual adjacency, minute archives use UTC minutes even if a short requested interval would otherwise create buckets shorter than one minute. Longer reductions use the archive window’s start and step. For example, one hour divided into 120 potential buckets gives 30 seconds per bucket, but one record per minute still represents adjacent observations. This rule affects the drawn line only. The Wh calculation uses covered time.

For a nonpercentage chart with positive peak `M`, a value `v` occupies fraction `v / M` of the scale. A peak of 0.625 ms therefore reaches the top and 0.3125 ms reaches halfway. A wholly zero series uses an axis ceiling of one and still labels the observed peak as zero. Percent charts use at least 100 as their ceiling. On a chart with room for 57 points above a one-point baseline, 50% reaches 28.5 points above that baseline.

## Reproducing the power pin

The [native regression](../Tests/MachineDashboardPanels.swift) renders the actual SwiftUI canvas at 2×. It uses a 320 × 110 point frame with a five-point margin on each edge. The usable plot is 620 × 200 physical pixels. The selected observation falls 438 seconds into a 1,500-second span, so `f = 438 / 1500 = 0.292`.

* The vertical guide and both markers use the same absolute column, `10 + 620 × 0.292 = 191.04` pixels from the outer edge. Their center is 181.04 pixels from the grid’s left edge. The previous offset placed the guide half a chart width too far right, near pixel 501.
* With a peak of 100 W, the vertical coordinate in pixels is `10 + 200 × (1 − watts / 100)`. The 75 W system marker lands at 60. The 25 W AI estimate lands at 160.
* The test inspects guide pixels above, between and below the two markers. It verifies both fill colors and white outlines, absence of the displaced line, the rightmost zero marker, the general chart’s selection band and non-overlapping bar intervals.

The most recent reading in the same fixture is 77 W system and 0 W estimated AI. The selected time appears below the graph. The main figures retain the observation described by the panel. System sensor, battery draw, system estimate and mixed history labels come from the engine. A measured system total still has **estimated** AI attribution. A shared hour can have a different measurement basis from the current sample.

## Other native displays

| Display | Basis and checks |
| --- | --- |
| [Activity and session rows](../src/Dashboard.swift) | Fifteen minute slots show input excluding cache reads plus output. A per-row maximum scales height. [Agent detail](../src/Views.swift) shows a rolling 30-minute span with partial boundary minutes. |
| [Usage history](../src/Views.swift) | Clock buckets retain their timestamps and calendar-day boundaries. Additive token and record counts can be zero in an empty bucket. Optional rates, percentages and latencies require supporting records. An orange mark indicates unknown data. A partial cache reading keeps its marker. |
| [Local analytics](../src/AnalyticsView.swift) and [selected usage](../src/MachineUsageView.swift) | A weekday/hour cell has index `24 × day + hour`, with Monday at zero. Intensity is `0.18 + 0.82 × √(value / peak)` for observed positive cells. A quarter of peak has opacity 0.59. A dot marks observed zero. Missing cells have no dot. Colors compare the displayed data and do not represent a probability. |
| [Performance and Live I/O](../src/MachineActivityView.swift) | Percentages use a 100% reference, expanded for larger values. Byte labels use decimal units. Rates retain the per-second suffix. GPU process time uses milliseconds per second. Fractional rates and [Model Lab](../src/LabView.swift) measurements retain their decimal detail, including sub-millisecond values. |
| [Storage](../src/StorageView.swift) and [writer inspection](../src/StorageWriterView.swift) | Host and AI or selected writes use a common peak. The equal-width interval index is `min(count − 1, floor(count × x / width))`. Missing values are dots. A measured zero has no height above its one-point baseline. Host and process amounts are separate measures. |
| [Fleet minutes](../src/FleetControlView.swift) | Each of 60 clock slots maps to its own timestamp and CPU percentage. Missing samples have a muted baseline. Reported zero retains the series color. The peak and measured count come from the reporter data. |
| [Allowances](audit-quotas.md) and [provider comparisons](../src/ProviderView.swift) | Dashboard rings use the reported remaining fraction. Compact text distinguishes less than 1% from exhausted and more than 99% from full. Comparison bars use the selected provider’s fraction of the eligible total. A missing denominator gives no percentage. |
| [Costs](../src/FinanceView.swift), [incident comparisons](../src/IncidentsView.swift) and [day history](../src/MachineDashboardView.swift) | These controls render fractions from their report builders alongside the original amounts. A full budget bar can represent spending above the budget. Read the amount and scope to distinguish that case. |

## Second review of calculation and display error

The [Mac regression](../Tests/MachineDashboardPanels.swift) and [Qt regression](../Tests/ChartAuditPanels.h) independently run 29,664 time round trips per client over six cadences, three origins, eight widths and both lines and bars. The sequence omits every seventh observation. On the review Mac, both implementations recovered every point. The maximum numerical difference before pixel rounding was `2.33 × 10⁻¹⁰` seconds. The test requires less than one microsecond. This checks the inverse mapping on synthetic data. It supplies no evidence of clock or sensor calibration.

* **Resolution.** Rounding a coordinate to a physical pixel center costs at most half a pixel. A linear plot spanning 1,500 seconds over 620 physical pixels has up to `0.5 × 1500 / 620 ≈ 1.21` seconds of position uncertainty before snapping to a reading. At 100 W over 200 pixels the vertical equivalent is 0.25 W. Mac bars add half an interval at each end. Qt uses inset sample endpoints. The invariant is recovery of each chart’s own observation, independent of units and formatted labels.
* **Reduction.** Three observations of 0, 100 and 8 in the first display column followed by a distant 8 used to draw a spurious decline from 100. Retaining the exit sample gives a flat segment at 8. The 2× image test found the stroke at rows 196–199 around the predicted 198.2. Extrema survive this drawing reduction, but not every intervening turn. A prior archive average can hide a peak entirely. One second at 100% and 59 seconds at zero give a 1.67% average, 98.33 percentage points below the instantaneous peak.
* **Storage and time zones.** Of 30,516 integral left boundaries in widths 200–1,599 with 7, 24, 30, 48, 60 or 90 slots, dividing first misclassified 232. Multiplying first classified all correctly. Usage selection now uses the same civil-day origin as collection. A Kathmandu hour could be pinned 900 seconds early. Lord Howe’s last half-hour on 4 October 2026 previously reached into the next date. The corrected interval ends at midnight.
* **Coverage and precision.** Unavailable CPU, memory, GPU and I/O polls interrupt the path. The [shared rate](../src/Engine/StorageTiming.swift) uses seconds measured for that counter. Sixty bytes over 10 observed seconds inside a 60-second record gives 6 B/s. A sampled-write share requires comparable AI and non-AI evidence. One byte over ten seconds now remains 0.1 B/s instead of losing 100% to integer truncation. Below 1,000 B/s, ordinary two-place rounding has at most 0.005 B/s display error. Smaller positive readings below 0.01 are marked explicitly. Narrow charts can omit overlapping ticks or shorten text. Inspect the selected value or accessibility readout before comparing numbers.

In the root directory on macOS, run `bash Tests/dashboard.sh` for numerical and rendered assertions. On a logged-in test Mac, `bash Tests/panels.sh /tmp/agentmeter-review` also produces `native-power-selection-pinned.png`, narrow and wide power history, and local, shared and managed dashboard views in a disposable profile. The [preview fixture](../Tests/PanelPreviews.swift) contains no live provider calls or remote operations.
