# Menu, desktop and external speed measurements

The Mac [menu](../src/App.swift) and [desktop panel](../src/DesktopPanel.swift) format the collector's latest local snapshot. The [Qt cards and tray](../Desktop/main.cpp) use the shared engine and their platform's process sampler. Reading a card does not make a new provider observation. Check the sample time when reconciling these displays with a later CLI request or a [selected machine](audit-fleet.md).

## Counters and denominators

| Reading | Method and limits |
|---|---|
| Tokens today | Sum the enabled sources' input excluding cache reads, cached input and output since local midnight. Writes and thinking are subsets. Day boundaries and completed clock minutes differ. [Usage evidence](audit-usage.md) |
| Tokens per minute | Let `B = 60 × floor(sampleTime / 60)`. Sum tokens in `[B − 900, B)`, divide by 15 and truncate to a whole number. Fourteen recorded tokens over those minutes display 0 per minute. Gaps can depress the recorded rate. |
| Previous hour and five-hour tokens | Sum recorded tokens in `[B − 3600, B)` and `[B − 18000, B)`. The historical JSON name `projectedHour` means the preceding 60 complete minutes. The five-hour total is independent of provider reset times. [Snapshot calculation](../src/History.swift) |
| Cache hit | Divide recorded reads by all input, including those reads. An asterisk indicates incomplete coverage. An unavailable percentage and an observed zero are distinct. [Cache evidence](../src/Shared.swift) |
| Remaining allowance | Select the highest used percentage among the account's eligible windows at the observation. The Mac status menu uses whole remaining percentages. The dashboard ring and desktop bar use the numeric remaining percentage before text rounding. A 65% arc spans 234 degrees. A reset countdown and estimated time to depletion refer to different events. [Allowance evidence](audit-quotas.md) |
| AI processes | Use the greater of the number of linked detail rows and the sampler's linked count. Count direct clients and included descendants once. A process can contribute to the count without a paired CPU or I/O measurement. A missing sample displays a dash. [Resource scope](audit-performance.md) |
| CPU, memory, GPU and I/O | CPU is the share of machine capacity. Memory uses bytes. Device GPU utilization uses percent, process GPU time uses milliseconds per second. Per-second byte readings divide a paired delta by measured seconds. Windows process transfers can include network and device traffic. [Storage evidence](audit-storage.md) |
| Estimated costs | The dashboard shows API equivalents on priced records. The Mac panel's separate local comparison uses Claude list prices for today, the calendar week starting Monday, this month and all recorded history. [Price and savings assumptions](audit-costs.md) |

**Example.** A client and a compiler supply two process rows. A direct write delta of 7,847,936 bytes leaves that count at two. If the sampler reports four linked lifetimes but only those two rows arrive, show four. The detail identifies only two. A sample with zero linked rows and no higher count yields zero observed processes. The result depends on visibility, process recognition and child tracking.

[Mac formatting](../src/Shared.swift) uses decimal thousands, millions and billions. A compact token value has two decimals below 100 of the selected unit and none at or above 100. [Byte labels](../src/Impact.swift) use powers of 1,000 and one decimal above the byte unit. Mac resource plots and desktop rate labels retain fractional bytes per second. A one-byte increase across ten seconds displays as 0.1 B/s. Older integer transport fields can lose less than one byte per second before display. Use raw deltas and duration for low rates and avoid adding rounded labels.

## Sessions, commands and workers

The [activity policy](../src/Engine/AgentPolicy.swift) counts busy sessions separately from recent-only sessions. A recent signal includes the 120-second boundary. A verified wait belongs to the waiting list. Local inference is excluded from these activity lists. The Mac panel lists up to five busy or recent sessions with the count taken before truncation. A terminal job, a session and its processes can refer to the same work.

For each supported agent family let `S` count running sessions plus other qualifying sessions with activity newer than 60 seconds. A reported Codex end or activity no later than the latest child's activity cannot qualify a quiet parent. Let `H` count recent child signals newer than 60 seconds and `N` count recognized nested AI launches. The [estimate](../src/Shared.swift) sums [`max(S + H, N)`](../SharedCore/include/AgentMeterCore.h) across families. With two qualifying sessions, one child and two nested launches for the same family, the estimate is three. Independent launches can be missed, a sleeping command can remain visible and simultaneous parent and child signals can collide. The method reduces duplicate counts without proving concurrency or identifying the user who initiated each command. See [execution evidence](execution.md).

## Optional external speed monitor

When enabled and visible, the Mac panel requests the configured monitor's `/api/state` approximately every four seconds, with at most one request in flight. Its [decoder](../src/Machines.swift) accepts responses up to 1 MiB. This is a separate display source. It never supplies tokens, temperatures or rates to Fleet, the usage archive, [model speed calculations](../METRICS.md) or [hardware readings](audit-lab.md). A failed request hides the old values.

The following rules describe AgentMeter's interpretation of the supplied fields. They cannot validate an upstream clock, inference interval, device calibration or attribution to one model.

* The panel ages the nonnegative `seen_ago` in seconds from the local request start, including response latency. Current readings require age strictly below 60 seconds. A missing age, a negative age or a clock reading before the request prevents a live reading.
* **Live** uses positive finite `live_write` in tokens per second on a current host unless the phase is idle. **Last** uses a positive finite `last_write`. The reply's completion time is unknown. A reported zero supplies no speed. A rate below 0.01 displays as `<0.01`. The green indicator means there is a current rate, a writing phase or a positive recent count on a fresh host.
* The panel accepts `mem.gpu_temp` from 0 through 250 °C on current hosts. The display highlights at or above the monitor's `hot` threshold, using 80 °C if omitted. An out-of-range threshold disables the highlight. These are display rules with no hardware safety interpretation.
* The first eight eligible entries appear in feed order. A fresh host without activity is hidden when a nonempty `periods.week` array consists entirely of zeroes. An empty array cannot prove an idle week.

For example, a reply reporting age 57 seconds, live rate 12, last rate 7 and GPU temperature 80 °C shows **Live 12** after two seconds. After three seconds it shows **Last 7** and no current temperature. A subsequent successful request can supply new evidence.

## Reproduction

Run `swift test --filter ReportTests` for the [synthetic feed tests](../Tests/Portable/ReportTests.swift). They inject JSON and clocks without contacting a monitor. On a test Mac, `bash Tests/dashboard.sh` runs the [native fixtures](../Tests/DashboardTests.swift), including the child, missing detail and missing sample examples. [Chart checks](audit-charts-mac.md) cover separate rendering behavior.
