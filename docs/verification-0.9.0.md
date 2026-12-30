# AgentMeter 0.9.0 release checks

[Release](https://github.com/Kit3713/AgentMeter/releases/tag/v0.9.0) · [Source](https://github.com/Kit3713/AgentMeter/commit/6cc009fada3367a609d1ab0b063bcb6292d15d92) · [Release builds and test logs](https://github.com/Kit3713/AgentMeter/actions/runs/52697233273) · [Checksums](https://github.com/Kit3713/AgentMeter/releases/download/v0.9.0/SHA256SUMS)

The [community review](usage-research-0.9.md) describes five recurring problems and suggested workarounds. The checks below use synthetic workloads to test the corresponding behavior. They measure software behavior under those conditions. There has been no comparative user trial.

## Community questions

| Question | What we checked | What remains uncertain |
| --- | --- | --- |
| Will a build outlast my plan? | [Six profile fixtures](../Tests/quota_pace.py) cover independent windows, billing groups, weekly-only plans, conflicts, stale readings and refills. [The reporter](../Tests/Portable/FleetQuotaPaceTests.swift) sends a forecast with aggregate support. | A future change in your routine or a provider policy can invalidate the estimate. An unscheduled refill has no predicted date. |
| Why did my balance change? | [Quota explanations](../Tests/Portable/QuotaExplanationTests.swift) count the interval between readings once. [Managed explanations](../Tests/Portable/FleetQuotaExplanationTests.swift) require the selected account and mask contributors. | A provider may see other clients. These rankings cannot establish the price of a request. |
| Is a task waiting for me? | [Wait tests](../Tests/Portable/FleetWaitingTests.swift) exercise process identity, duplicate evidence, resumed jobs and expiry. Pending requests are reported separately from silent processes. | Only a verified Claude wait can produce this signal. The app cannot answer a prompt or guarantee delivery to a closed agent session. |
| Why did my disk fill up? | [Folder tests](../Tests/Portable/StorageRetainedTests.swift) separate retained Git objects, worktrees, databases and model data. [Storage](storage.md) keeps process writes separate from occupied space and drive endurance. | Shared blocks can complicate attribution. Windows process transfer counters can include non-disk activity. |
| Why is a busy machine empty? | [Host coverage](../Tests/Portable/HostCoverageTests.swift) checks missing counters and measured zeroes. [Headless tests](../Tests/Portable/HeadlessSampleTests.swift) pair the last committed archive minute with the reporter's own sample. [Linux service tests](../Tests/Portable/LinuxRuntimeTests.swift) exercise separate runtime counters. | CPU, memory and disk visibility vary by OS, driver and grant. A runtime service can overlap process totals. |

## Forecast accuracy in controlled schedules

The [overnight test](../Tests/Portable/ForecastCoverageTests.swift) trains on six synthetic weeks. It holds out the target days and varies the balance, start time and daily work hours. It predicts at the beginning of each trial before replaying the outcome.

| Daily working hours | Nighttime evidence | Cases | Personal forecast | Recent pace only |
| --- | --- | ---: | ---: | ---: |
| 08:00–22:00 | Measured flat balances | 182 | 182 | 0 |
| 08:00–22:00 | No readings | 182 | 36 | 146 |
| 06:00–22:00 | No readings | 182 | 36 | 146 |
| 08:00–18:00 | No readings | 126 | 16 | 110 |

With measured nights, the mean absolute error was about 12 minutes for the personal forecast versus 11 hours for recent pace. None of the 270 supported personal forecasts missed by eight hours or more. **All 402 recent-only estimates missed by at least eight hours** in the deliberately regular sleep schedules that crossed unsupported periods. An active-hour rate assumes the same rate continues. The result is conditional, and a laptop being asleep does not establish that an account was idle elsewhere.

A [separate Tuesday test](../Tests/Portable/QuotaPatternTests.swift) compares a 24-hour recent projection and a 43.6-hour personal estimate with a 48-hour outcome. Removing the Tuesday readings removes the personal estimate. See [the evidence thresholds](plan-forecasts.md) before interpreting a forecast.

### When work hours change

The [schedule test](../Tests/Portable/ForecastScheduleTests.swift) generates twelve eight-week histories in each group and reserves an independent week for testing. It varies start times, days and remaining balances. Only the previous three hours from the test week inform the recent rate. All three times stop at the next scheduled reset. The error columns compare only cases where both estimates were available.

| Simulated schedule | Recent pace available | Both available | Mean error with history | Mean error at recent pace |
| --- | ---: | ---: | ---: | ---: |
| Variable shifts with Tuesdays off | 830 | 809 | 9.9 h | 27.0 h |
| Same shifts, missing nights | 830 | 122 | 9.2 h | 9.8 h |
| Variable shifts with occasional bursts | 870 | 855 | 10.0 h | 26.6 h |
| A sudden change to longer shifts | 875 | 852 | 21.4 h | 9.6 h |
| Different hours each day | 270 | 261 | 11.5 h | 26.8 h |

In the longer-shift trial the usual pattern projected exhaustion more than eight hours late in 587 cases. In 545 of those, the plan could show an earlier recent limit that was at most eight hours late. That earlier time could also be too early. This finding led to the conditional comparison on the plan. Both forecasts can miss, especially when habits change. No production accounts were used.

## Devices, energy and alerts

- The [power estimator tests](../Tests/Portable/PowerEstimatorTests.swift) check local runtimes, cloud clients, compilers, unavailable counters and power sources that can overlap. [The energy tests](../Tests/Portable/FinanceEnergyTests.swift) check source priority, incomplete intervals and budget behavior. A system-wide discharge reading still requires an estimate to attribute it to individual processes.
- [Timer evidence](../Tests/Portable/TimerEvidenceTests.swift) checks sustained readings and missing intervals. The [CLI test](../Tests/watchdog_timers.py) uses independent writers and a listener. Managed checks cover [approval, change and expiry](../Tests/Portable/FleetTimerActionTests.swift) and [live waiting](../Tests/Portable/FleetTimerWaitTests.swift). Quota alerts in this release address default plans.
- The [plugin check](../Tests/agent_plugins.py) uses the actual bidirectional command-line server. An alert created through the plugin can be received by a different CLI process. A single client visits two active machines, a stale machine and an older reporter. The test checks resource units, energy, date totals and permissions. No model response is required.
- [Developer diagnostics](developer-system.md) separate observed installation details from publisher data. [Updater tests](../Tests/Portable/AppUpdateTests.swift) exercise release identity, download integrity and handoff. A separate local trial used both signed 0.8.1 Mac packages with an offline download replay. The verifier accepted their signatures and expected contents. The trial stopped before installation.

## Desktop and Fleet verification

All five [hosted jobs](https://github.com/Kit3713/AgentMeter/actions/runs/52697233273) passed for the release source.

| Build | Evidence |
| --- | --- |
| [Native Mac](https://github.com/Kit3713/AgentMeter/actions/runs/52697233273/job/163087846755) | 752 Swift tests. The app, command-line helper, upgrade path and paired account fixtures ran on Apple silicon. |
| [Linux engine](https://github.com/Kit3713/AgentMeter/actions/runs/52697233273/job/163087847259) | 748 Swift tests. Additional Linux checks measured 1,835,008 bytes in a disposable control group, headless history and offline transport cases. |
| [Qt on Mac](https://github.com/Kit3713/AgentMeter/actions/runs/52697233273/job/163087847102) | The native and Qt clients exchanged reports in both directions. The Mac adapter supplied whole-machine CPU and power on the first headless report. A second test compared those values with the selected dashboard and CLI. |
| [Qt on Windows](https://github.com/Kit3713/AgentMeter/actions/runs/52697233273/job/163087847100) | The job upgraded an earlier installation, checked the installed files, exercised all three display scales and ran isolated desktop and terminal checks. |
| [Qt on Linux](https://github.com/Kit3713/AgentMeter/actions/runs/52697233273/job/163087847110) | The job checked the AppImage, a CLI-only installation, an earlier profile and a restricted SSH connection between separate test accounts. |

The [measurement comparison](../Tests/measurement_parity.py) gave the same digest for 54 metrics, eight models and six incidents across platforms. The [desktop fixture](../Desktop/check.py) checks a fresh reading and verifies that an aged machine stops contributing to current power totals. The [dashboard test](../Tests/fleet_dashboard.py) covers 14 machine pages and a separate 64-machine workload. Testing also covered a local midnight boundary, four Qt display scales on the Mac and synthetic previews on narrow and wide screens.

The [SSH exercise](../Tests/fleet_ssh.py) completed 33 authenticated operations. It synchronized one record with 35 tokens, deduplicated routes, rejected an unexpected controller, checked revocation, and changed the polling interval from 60 to 120 seconds and back. Sending a fixed 64 KiB payload took a median of 211 ms for opening SSH and starting a process versus 0.24 ms on a reused connection. The corresponding fresh and reused mutual TLS trials measured 1.47 ms and 0.08 ms. These are loopback measurements of a test payload. They exclude actual model activity, network distance and dashboard rendering. See [the transport comparison](fleet-transport-research.md).

### Repeated work and storage

Physical Windows and Linux hosts ran the exact release packages in disposable profiles. Both matched the 54-metric digest. Each recognized a synthetic build and its compiler while excluding an unrelated compiler. The Linux check used storage counters. The Windows check used process transfers. Neither ran a machine-wide trace. An ordinary Linux account detected a separately owned speech runtime even when there were zero linked user processes. Its CPU and memory were available. Per-service disk counters remained unknown.

The [energy fixture](../Tests/power_history.py) contains 10,080 minute slots. It accounts for 8,400 Wh of system energy and 3,360 Wh attributed to AI. The local share of 1,680 Wh and the child-process share of 1,344 Wh overlap. A second trial with weekday shifts over 90 days included 30,720 recorded minutes. The Linux and Windows builds both reported 25,600 Wh for the host, 10,240 Wh for AI, 23.7% host write coverage and no data on the last Sunday. The stored archive remained byte-for-byte unchanged. Synthetic energy and writes check accounting only.

Earlier candidates exposed contention when several agents set, read and canceled timers at once. The release [test](../Tests/watchdog_timers.py) holds a writer for one second. A reader still sees the last complete save and the pending change appears exactly once after release. Each additional stress round created 48 unique timers, canceled all 48 and interleaved 16 reads. The Windows host passed three rounds. The Linux host passed six. A separate set of six listeners on each host received all six alerts within the expected second on that run. Scheduling and notification latency can vary.

### Installation checks

The public GitHub tag resolves to the tested commit. GitHub’s latest release was marked stable. All nine files, including the checksums, were downloaded again anonymously. Their sizes and SHA-256 digests matched the tested copies. The plugin ZIP also matched both independent packaging runs.

| Installed package | Result |
| --- | --- |
| macOS, Apple silicon | Both the app and installer were signed with Developer ID, accepted by Apple, stapled and validated. Gatekeeper accepted the extracted application. We checked its signing team and hardened runtime, upgraded the existing installation and compared every previous record’s identity, timestamp and token counters. The app and CLI reopened the same archive. |
| Windows x64 | The per-user upgrade retained a rollback copy and matched all 125 release files. The dashboard responded after launch without a restart or forced app closure. Nine synthetic machine views passed at 100%, 125% and 150% using the native Windows display driver. |
| Linux x86-64 | All 99 CLI files matched. The existing user service changed to the new launcher and remained the only persistent collector. The server supplied CPU, memory, host I/O, power and runtime service evidence without the GUI or elevated privileges. |

The Windows offscreen plugin initially picked a symbol font and introduced 60 logical pixels of horizontal overflow at 660 pixels wide. Native Windows showed readable text and zero overflow. Repeating the offscreen fixture with a test-only Segoe UI directory and `--self-test -platform offscreen` produced zero overflow at all three scales. No user font or dashboard preference changed.

The installed Mac controller selected the Windows then Linux reports and repeated the comparison. The GUI visited all 14 pages for each machine, checked the host readings on Performance and Storage, found the day history control in the Fleet overview and returned to the local dashboard. The CLI checked the dates, weekday breakdowns, timer summaries and sum of fresh machine power. Each installed updater identified 0.9.0 as current. The initial energy check had no complete interval on the desktops. Both produced their first energy totals after the first full sample.

The live links were read-only. We compared all saved connection and permission files before and after. Separate temporary Mac and Linux profiles tested a settings preview, change, restoration and revocation over the existing SSH connection. Those profiles used synthetic activity, never granted additional access to a live profile and were removed after the check. Full detail, expired permissions and write actions were tested in isolated profiles.

The optional Claude Code and Codex packages passed discovery, connection and removal in disposable profiles using the signed Mac helper. No model or paid request was needed.

## Compatibility and limits

- On a later two-minute power check the Windows and Linux reporters supplied current readings at all 25 checks. The local Mac had a usable value at 18. Only current values contributed to the total. A separate follow-up captured a zero-second interval without a power value. In 0.9.0 the local Fleet fallback can omit the observation time and the cause. Check the number of reporting hosts before comparing watts.

- [Older installations](../Tests/package_upgrade.py) use known package digests. A separate two-way local check opened the same synthetic archive in 0.8.1 and 0.9.0. It retained the indexed response, filter, write warning, tracked folder and growth history. Keep your own backups when upgrading a working installation.
- Existing read-only links stay read-only. Shared reports can show the selected host’s available measurements, power and summary counts. More detailed queries, costs and actions each require the relevant [permissions](fleet-coverage.md). The app cannot recover readings the old reporter never recorded.
- Apple silicon packages require macOS 14 or later. Windows x64 and Linux x86-64 downloads are unsigned. See the [package guide](verified-updates.md).
- [Accessibility](../ACCESSIBILITY.md) includes keyboard and text alternatives, verified layouts and a checklist for assistive technologies. Real VoiceOver, Narrator and Orca sessions have not all been verified.
