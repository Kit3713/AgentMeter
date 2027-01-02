# AgentMeter 0.9.7 verification

**Development build · January 2, 2027 UTC.** This is a build and test record. The current downloads remain at 0.9.6. No 0.9.7 Developer ID signing, notarization, release or installation is represented here.

[Widget guide](widgets.md) · [Design research](desktop-widgets-research.md) · [Plan estimates](plan-forecasts.md) · [Alert coverage](security-0.9.7.md) · [Interface controls](agent-access.md)

## Which source was exercised?

The [first candidate](https://github.com/Kit3713/AgentMeter/commit/7adff154c2221f351fc65926bff2d62ee214ae79) ran through the hosted [desktop](https://github.com/Kit3713/AgentMeter/actions/runs/53234362441) and [companion](https://github.com/Kit3713/AgentMeter/actions/runs/53234362434) checks. **Those runs were not green.** The corrections below were tested locally. Hosted checks still need the corrected revision before release.

| Finding | Correction and evidence |
| --- | --- |
| The two agent plugin manifests still referenced the previous release. | Updated both versions and reran the 13 packaging tests. The reproducible ZIP contains the two local plugin definitions. |
| Linux Swift required a nonoptional buffer for the registered-user lookup. | Check the address before calling the OS. Built the shared Swift engine and exercised the CLI on Ubuntu 24.04 x86-64 with Swift 6.4.3. |
| The command coverage checklist looked for a second reporter hop for `glance`. | Classify it as a controller operation. Both [the Swift test](../Tests/Portable/FleetCoverageTests.swift) and [the CLI inventory check](../Tests/fleet_coverage.py) now verify local and managed scopes and the explicit notification switch. |
| The Linux panel job lacked Qt’s declarative type metadata. The terminal test tried to run escaped display text. | Include the declarative development package. Run the exact configured command through tmux. Both checks passed in isolated Ubuntu, including a path containing spaces. |
| Linux Foundation stopped in `DateFormatter` for a recognized time-zone alias, `America/Godthab`. | [ReportClock](../src/Engine/ReportClock.swift) uses the actual offset at each instant and formats the shifted wall clock in UTC. The original instant and drill interval are unchanged. Tests include the alias, a quarter-hour offset and repeated local hours. |
| The Linux Qt CLI could produce a locale warning in a headless shell. | When no locale is specified, choose UTF-8 for character encoding before starting Qt. An explicit locale still takes precedence. A [minimal-environment test](../Tests/glance.py) checks stderr as well as JSON. |

## Desktop, CLI and Fleet

- **macOS** · The optimized Apple silicon dashboard linked with a minimum target of macOS 14. The link check was deliberately unsigned. The native dashboard fixture, engine checks and 1,133 portable tests passed. All 13 Qt tests passed. Native and Qt CLI checks covered 48 typed reports, 37 changes, 22 device requirements and the shared widget projections.
- **Linux** · An isolated Ubuntu 24.04 container exercised the common engine, desktop and headless CLI. The corrected engine passed 1,123 portable tests including the remaining-allowance watchdog. All 13 Qt desktop tests passed with Qt 6.8.3. An additional pass on the final shared reminder rule exercised the Qt transition, expiry and repeat behavior, plus four Swift graphics and reminder tests. The 54-metric ledger, 17 chart and export comparisons and 15 dashboard pages also passed. KRunner was activated on a private message bus. A headless Weston session tested the COSMIC handoff. GJS, QML, the six add-on archives and the terminal helper ran against synthetic input.
- **Windows** · The [Windows runner](https://github.com/Kit3713/AgentMeter/actions/runs/53234362441/job/164854704128) passed 13 desktop checks plus separate single-instance and terminal tests on the first candidate. Its verified portable QA artifact contained 127 files. An independent Windows host ran the revised Fleet checklist, five widget formats, stream expiry, plugin and original watchdog tests using that CLI and temporary test profiles. The final [shared reminder logic](../SharedCore/include/GlanceActivity.h) also passed a separate [Windows executable test](../Tests/GlanceNotifications.c) across three synthetic timelines. It covered both sides of the signed 32-bit timestamp boundary, transitions after missing readings, the 15-minute cooldown, the optional repeat and sustained activity going quiet. No installer or notification service was used. The later remaining-allowance rule and subsequent engine changes still need a fresh Windows app build.

### Checks across surfaces

| Feature | Observed evidence | What it does not establish |
| --- | --- | --- |
| Pins and layouts | Synthetic desktop checks cover selection, stale and missing hosts, reassigned aliases, visibility, saved-layout limits, settings isolation and Presentation mode. | Physical monitor placement and shell behavior on every compositor. |
| Waiting notifications | With synthetic reports at 15-second intervals, a Mac that lost a reading could send a second waiting banner only 45 seconds after the first. After the correction, the same sequence produces one banner. [Local, pinned and Fleet dashboard tests](../Tests/GlanceMac.swift) cover the gap, concealment, time moving backwards in a report and recovery. The [Windows check](../Tests/GlanceNotifications.c) exercises every whole-second offset from 3 to 901 seconds after a pause. | Actual OS delivery or a global cooldown across app restarts and different pins. |
| Quota icons | Depleted quadrants match full and monochrome pixel references. Two-provider artwork uses the same angle on each half. See [test design](desktop-widgets-research.md#quota-art). | Perceptual precision of a very small logo. |
| Plan forecasts | [Paired historical and synthetic evaluations](plan-forecasts.md) include missing observations, repeated schedules, drift and abrupt changes. [The allowance audit](audit-quotas.md) separates numerical integration error from forecasting error. | Accuracy on an unseen real account or an unscheduled service reset. |
| Watchdogs | Strict and inclusive remaining-balance comparisons, window identity, missing evidence, intervening corrections, older reporters and withdrawal are covered by [synthetic checks](../Tests/Portable/QuotaLeftWatchTests.swift). | That a provider has unlocked another allowance or accepted a request. |
| Background warnings | [Grouping tests](../Tests/Portable/GuardBackgroundTests.swift), [Fleet authorization tests](../Tests/Portable/GuardNoticeTests.swift) and [Mac view tests](../Tests/SecurityAlertsMac.swift) cover matching, interruption, stale responses, deduplication, identity prompts and dismissal. | Overnight uptime, delivery through an OS Focus mode, genuine user verification or observation of arbitrary process activity. |
| Program access | Existing MCP connections and repeating CLI reads react to policy changes. The Windows [DPAPI test](../Tests/AgentAccessProtectionWindows.c) exercised synthetic counters in all 24 slots using the local Windows API. Mac and Linux use account-owned files. | Isolation from every program running as the same user or direct access to other local archives. |

### Companion scope

- **Apple** · Ten offline check groups included 147 appearance combinations, spoken values, widget intent metadata, signed-layout simulations and two unsigned installer fixtures. Discovery in the gallery, the pause control, VoiceOver operation and Live Activities need a compatible installed build.
- **Windows** · On a native x64 Windows host, the Microsoft SDK test exercised two PowerToys Dock bands, a shared reader, artwork, revocation and teardown. Both Windows widget interfaces activated under a transient test identifier. All 1,110 card assertions passed. The tests used self-contained .NET 10.0.16 fixtures and the verified CLI, with no production registration. The shared artwork was cross-compiled for x64. The separate Rainmeter checks covered 3,030 crops and a synthetic archive. Real host placement, trusted MSIX distribution and end-to-end Rainmeter operation still need testing.
- **Editors and hardware** · Raycast, VS Code and Stream Deck passed 10, 9 and 15 component tests respectively. The VS Code stream reader also passed on Windows with a local fixture, a selected reporter, an aggregate, a denied host and a missing host, with both current and expired reports. A physical Stream Deck and installed marketplace integrations were not exercised.
- **Terminal clients** · Tests covered a private tmux server, the Starship shell command, WezTerm callbacks, synthetic iTerm2 and SketchyBar hosts, a shared CLI process, report expiry and revocation. They made no changes to real shell profiles.
- **Website** · 18 site tests, 3 project-subdirectory tests and browser checks from 320 to 1,440 pixels passed. The preview distinguishes synthetic examples from available downloads. The gallery cannot query an actual machine.

## Before distribution

1. Run the hosted test workflows on the exact final source and verify the platform archives and matching helper versions. Keep optional Windows packages separate until a trusted distribution path is available.
2. Check native host registration and interaction after authorized signing and installation. Verify notifications with permission granted, denied and system-suppressed. Check dismissal and focus changes with a person present.
3. On a controlled Fleet, verify current approvals, expiry and revocation without changing a machine’s existing grant. Confirm only one collector owns each report. A software update must never silently grant an observer access or turn on remote warnings.
4. Verify downloads and digests before linking a new release from the website, package manifests or wiki. A source preview has no release status.
