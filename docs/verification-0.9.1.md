# AgentMeter 0.9.1 power checks

[Release](https://github.com/Kit3713/AgentMeter/releases/tag/v0.9.1) · [Source](https://github.com/Kit3713/AgentMeter/commit/515db66d4ff5b836bb237084cd00d4cefc08ca99) · [Builds and tests](https://github.com/Kit3713/AgentMeter/actions/runs/52866159631) · [Checksums](https://github.com/Kit3713/AgentMeter/releases/download/v0.9.1/SHA256SUMS)

## What changed

Version 0.9.0 could discard a usable power reading when a busy desktop took several seconds to refresh. Resource sampling compared a wall-clock time from before the delay with an elapsed-time reading from after it. In 0.9.1 the collector reads both clocks together. After publishing a gap, it can publish the first usable pair early.

A machine still needs two compatible readings. Sleep, a clock change or a long interval can interrupt a measurement. The display identifies an unpaired reading. Historical energy covers only observed time. Updating leaves old gaps in place.

## Reproducible checks

- [Timing and recovery](../Tests/Portable/PowerGapTests.swift) simulates a seven-second delay and a real clock mismatch of the same size. The valid interval survives. A backward clock step, sleep and a 96-second interval still break the pair. Recovery tolerates a failed cache write and works with reduced writes enabled.
- The same tests switch a desktop reader between two isolated profiles. A pending measurement stays with its original profile. A read-only look at a different profile leaves the active window intact.
- [Power attribution](../Tests/Portable/PowerEstimatorTests.swift) separates local runtimes, other clients and their child processes. Device and service evidence can overlap.
- [Power history](../Tests/power_history.py) exercises a week of synthetic data, including unobserved minutes. The energy total uses covered intervals. It never fills a gap from a neighboring power value.
- [Fleet power](../Tests/Portable/FleetPowerTests.swift) checks older readers, filtered fields, time boundaries and the Insights grant. [Fleet detail](../Tests/Portable/FleetDetailTests.swift) checks retention, expiry and revocation. The gap tests also cover a stale desktop, a missing snapshot, clock skew and an active headless collector.

## Release artifacts

The [native Mac build](https://github.com/Kit3713/AgentMeter/actions/runs/52866159631/job/163659829426) passed 760 Swift tests. The [release commit](https://github.com/Kit3713/AgentMeter/commit/515db66d4ff5b836bb237084cd00d4cefc08ca99) adds 0.9.0 to the set of upgrade packages expected by one test. All 759 other tracked files matched the snapshot used to sign the Mac downloads. Apple accepted the Developer ID signed app and installer for notarization. Both stapled tickets validated, and Gatekeeper accepted the app and package. The extracted app passed [upgrade checks](../Tests/package_upgrade.py) from 0.6.1, 0.7.0, 0.8.1 and 0.9.0 using temporary profiles.

| Build | Evidence |
|---|---|
| [Linux engine](https://github.com/Kit3713/AgentMeter/actions/runs/52866159631/job/163659830009) | All 756 Swift tests and 11 packaging checks passed. |
| [Linux desktop and CLI](https://github.com/Kit3713/AgentMeter/actions/runs/52866159631/job/163659829835) | The AppImage and the standalone CLI passed the same energy fixture. The headless client passed the upgrade checks and the restricted SSH test. |
| [Windows desktop and CLI](https://github.com/Kit3713/AgentMeter/actions/runs/52866159631/job/163659829824) | A disposable runner exercised Setup and upgrades from four releases. All 108 standalone CLI files also matched the corresponding installed files. |
| [Qt on macOS](https://github.com/Kit3713/AgentMeter/actions/runs/52866159631/job/163659829845) | The desktop tests, Fleet checks and energy fixture passed. The engine matched the other platforms on the [measurement comparison](../Tests/measurement_parity.py). |

With the same 10,080 synthetic minutes, each platform reported 8,400 Wh of system energy and 3,360 Wh attributed to AI. The 1,680 Wh for local AI and the 1,344 Wh for child processes overlap where a local runtime started a child. The test also divides a minute across a boundary and checks that querying leaves the archive unchanged.

The [Claude Code and Codex bundle](agent-plugins.md) installed and uninstalled in isolated profiles. One plugin connection switched between synthetic Linux and Windows reports. It excluded stale readings and recognized missing fields from an older reporter.

## Mixed versions

A Mac running 0.9.1 selected read-only reports from Windows and headless Linux on 0.9.0. Each exposed all 14 dashboard pages with the existing permissions. The Mac CLI reported the startup gap until the first valid pair. All three computers then contributed current readings to 113 consecutive checks ten seconds apart. A cached reading can appear in several checks.

## After updating all three computers

The published files matched their SHA-256 checksums. Each installed client recognized 0.9.1 as the current release. The checks used existing read-only reporting connections.

- **Mac** · The app matched both Mac downloads. The CLI and local Fleet row showed the same watts at the same timestamp. Existing history and saved permissions survived the update.
- **Windows** · All 125 expected files matched the installer payload. The desktop reopened in the original session. Nine synthetic machine views ran at each of 100%, 125% and 150% scaling.
- **Linux** · All 99 package files matched. One CLI collector recorded system activity and runtime service evidence without a desktop. A service total can include its children. The report left the separate child estimate unavailable when it could not distinguish them.

For each reporter, a direct local observation matched the selected dashboard data, the single-machine CLI response and the Fleet row at the same timestamp. The preceding hour of energy also matched the reporter’s own archive over the same interval. The dashboard check inspected the data supplied to the views. It did not require control rights.

The two-client management test used disposable profiles on macOS and Linux for permission denial, an interval change, recovery and revocation. It left the operating machines’ access settings in place. It did not test production enrollment or a new SSH key.

## How to check your own fleet

1. Run `agentmeter power --fleet --json` on the controller. Check `reporting` and the number of current hosts for each metric. A machine can supply system watts while the AI estimate is unknown.
2. Run `agentmeter power --machine studio --json`, substituting the name of the computer. Compare the source, observation time, age and sample length. A stale reading stays out of current totals.
3. On the reporting computer, run `agentmeter power --since 1h --details --json`. Check `powerEnergy.seconds` for system coverage and `powerEnergy.localSeconds` for attribution coverage. Compare identical time intervals when checking two views.

The [power guide](power.md) explains the assumptions. A test can verify arithmetic and delivery to another computer. It cannot establish accuracy at the wall socket or the electricity use of a cloud provider.

[0.9.0 results and known limits](verification-0.9.0.md) · [Fleet permissions](fleet-coverage.md)
