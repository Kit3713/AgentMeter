# Verification for AgentMeter 0.9.4

**Release scope.** This version shows what the current observer can measure, how old the readings are and where coverage is missing. The updates discussed in the [security roadmap](../TODO-0.9.4.md) continue beyond this release. There is no privileged security service, automatic blocking, incident upload or new background hook.

## What passed in development

- The [integrated development build](https://github.com/Kit3713/AgentMeter/actions/runs/53063455439) passed all five jobs. The [synthetic behavior replay](../Tests/observer_scenarios.py) passed on macOS, Windows and Linux. Run it with `python3 -B Tests/observer_scenarios.py` from a checkout with Swift and Clang. The macOS check adds an unlinked compile test. No entitlement, real secrets or device probes are needed.
- The same three invented device-query categories in a verified process lifetime produced the same high-priority review under five different labels. Hook claims alone, repeated single queries and observations split across a coverage gap did not establish a device survey. Other cases include sensitive reads, a new destination, settings changes, monitor interference, PID reuse and revocation.
- The integrated Mac run passed 1,047 shared tests, 35 native dashboard checks and 12 Qt checks. The [coverage suite](../Tests/Portable/AIObserverCoverageTests.swift) exercises unavailable readings, sample age, missing permissions, older reporters, headless history and stale caches. [Privacy integration](../Tests/Portable/PrivacyIntegrationTests.swift) checks that revocation removes private evidence. No existing grant gains access to incidents.
- [Update Center](verified-updates.md) compares Grok CLI releases within the installed channel and checks Antigravity CLI for the selected platform and CPU. The GUI, IDE and CLI have separate releases. An isolated Mac test checked 28 public feeds. Supported update previews did not launch third-party installers. A later inventory is required to establish any version change.

## Limits of the evidence

The existing process and connection checks are snapshots. The replay exercises rules on supplied events. It cannot prove that a vendor performed an action or that any specific OS exposes the needed evidence. The source labels do not establish live support for those vendors. See the [coverage table](behavior-monitoring.md) and [measurement audit](measurement-audit.md).

The Apple Endpoint Security request and the SignPath Foundation application are separate from this release. Apple Developer ID signing and notarization cover the macOS package. The Windows and Linux downloads are unsigned. Check the published SHA-256 values and keep operating system warnings enabled.
