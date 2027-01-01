# Verification for AgentMeter 0.9.5

[Release source](https://github.com/Kit3713/AgentMeter/tree/17a0e27e881cd1c101478fe5919138eeb8c30b01) · [Build and test record](https://github.com/Kit3713/AgentMeter/actions/runs/53157400959) · [Coverage by platform](security-coverage.md) · [Private alerts guide](private-alerts.md)

## What a successful check establishes

A viewer can request a sealed summary from a single authorized CLI collector. A separate, short-lived approval binds the reporter to the viewer's public key. Opening the summary requires a fresh desktop identity check and confirmation from the same collector. Ordinary Fleet readers, the CLI and MCP do not receive the notice details. A successful request can return a quiet report, and an unavailable source cannot establish that nothing happened.

| Check | What was exercised | What remains outside the check |
| --- | --- | --- |
| [Device survey replay](../Tests/observer_scenarios.py) | The same invented sequence across vendor labels, unrelated processes, incomplete sequences and gaps | Collection of real hardware identity, security chip or security product queries |
| [Private review](../Tests/Portable/GuardReviewTests.swift) | One-use review, malformed input, changed identities, stale data, older reporters, lost access and withdrawal before opening | A person's native authentication on a particular desktop |
| [Separate processes](../Tests/guard_processes.sh) | Approval, a single reporter, a disposable settings change and an independent test recipient. Checks that ordinary reports exclude private notices | Attribution of the change to an actor or evidence of an upload |
| [Packaged Linux reporter](../Tests/fleet_ssh.py) | Two test accounts, restricted SSH, a file-access fixture, a quiet interval, a repeat notice and withdrawal | Every possible SSH server and filesystem, or the identity of a file reader |
| [Windows adapter](../Tests/LiveGuardWindows.c) | Temporary folders and registry settings. Separate event-channel tests use a disposable publisher | A live Security log subscription with an appropriate file audit policy on a user's PC |
| [Desktop review](../Tests/PrivateReviewViewTests.swift) and [Qt controls](../Tests/PrivateReviewPanels.h) | The public pairing controls and presentation with test doubles | Universal availability of Touch ID, Windows Hello or Linux desktop authentication |

[Reproduction notes and raw trial counts](security-0.9.5.md) separate configuration watches, optional sensitive-file notices and sampled TCP connections. The short idle trials measure process counters for the listed workloads. They cannot establish a detection rate, an upper limit on latency or the number of physical SSD writes. [Manual review checklist](https://github.com/Kit3713/AgentMeter/wiki/Private-review-checklist) covers checks a person performs without sharing their reports.

## Measurements on the release revision

- [Linux shared tests](https://github.com/Kit3713/AgentMeter/actions/runs/53157400959/job/164610009624) passed 1,059 tests. In one separate-process trial the control consumed 0.203 ms of CPU in 65.200 seconds. The idle watch consumed 45.552 ms over the same duration, or about 0.070% of one core (100 × 0.045552 ÷ 65.200). Its resident set went from 38,608,896 to 38,621,184 bytes. Both intervals had a zero process write-counter delta. From replacing a disposable setting to an independent test decode took 828.5 ms. The [packaged Linux test](https://github.com/Kit3713/AgentMeter/actions/runs/53157400959/job/164610009617) also passed the restricted SSH round trip, a repeat notice and withdrawal before opening.
- [Windows settings adapter](https://github.com/Kit3713/AgentMeter/actions/runs/53157400959/job/164610009647) ran a 65.250-second control and a 65.547-second watch with eleven areas. Neither advanced the process CPU nor write-transfer counter at the available resolution. The watch working set was 3,645,440 bytes at both endpoints. The separate [event delivery test](https://github.com/Kit3713/AgentMeter/actions/runs/53157400959/job/164610009612) received six of six matching synthetic records and excluded 18 of 18 controls on the test channel.
- [Native macOS](https://github.com/Kit3713/AgentMeter/actions/runs/53157400959/job/164610009520) passed 1,068 Swift tests with zero failures. The dashboard checks included dismissal, peer isolation and five-minute follow-up. The separate-process test verified that private notices stayed out of the ordinary brief, privacy check, diagnostics and MCP. It took 628.4 ms from a disposable setting replacement to an independent test decode. This check excludes the network and the human identity check.
- The [Mac Qt run](https://github.com/Kit3713/AgentMeter/actions/runs/53157400959/job/164610009601) exercised the native and Qt clients in both controller directions with disposable data. The tests included a 60 → 120 → 60 second polling change and withdrawal. The public pairing controls, focus loss and dismissal are tested separately from operating system identity verification.

The [Qt review tests](../Tests/PrivateReviewPanels.h) check the descriptions for the optional sources, and the [accessibility controls](../Tests/AccessibilityPanels.h) have a separate isolated exercise. These checks cannot certify screen reader interaction or native desktop prompts. That work continues in [issue 21](https://github.com/Kit3713/AgentMeter/issues/21).

The idle intervals above cover different adapters and exclude normal indexing, background builds and optional network checks. A counter that did not advance places no bound on physical SSD wear. Event counts describe only the supplied test inputs. The Windows delivery test says nothing about an individual user's Security log access or audit policy.

## Packaging and upgrades

- On Apple silicon, the signed app and installer passed Apple notarization, stapling validation and Gatekeeper assessment. The ZIP and installer carry the same app. Both the app and bundled CLI declare macOS 14.0 as their minimum. This metadata check does not demonstrate a launch on every supported macOS version.
- The Mac viewer in this release uses a session recipient. Keep the app running. If you quit it, generate a new recipient, check its fingerprint, approve it on the reporter and restart its single collector. No Endpoint Security extension ships in this build.
- [Upgrade tests](../Tests/package_upgrade.py) exercised histories from 0.6.1, 0.7.0, 0.8.1, 0.9.0, 0.9.1 and 0.9.2 with disposable data. They include account, plan, offline usage and earlier machine history cases.
- Windows and Linux downloads are unsigned. Compare the file with the [published checksums](https://github.com/Kit3713/AgentMeter/releases/download/v0.9.5/SHA256SUMS) and keep operating system warnings enabled. Checksums verify file integrity against that list.

## Safe reporting

When reporting a failure, give the OS and app version, the source marked unavailable and the step that failed. Keep IDs, pairing keys, personal paths, commands, fingerprints and private notices out of public issues. For sensitive reports, follow [SECURITY.md](../SECURITY.md).
