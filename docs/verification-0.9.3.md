# AgentMeter 0.9.3 verification

[Stable release](https://github.com/Kit3713/AgentMeter/releases/tag/v0.9.3) · [Reviewed commit](https://github.com/Kit3713/AgentMeter/commit/e07cc28abe82aa347b583be2bb97588521c9bcd3) · [All five hosted jobs](https://github.com/Kit3713/AgentMeter/actions/runs/52902840473) · [Measurement audit](measurement-audit.md)

## Package identity and upgrades

The two Mac packages passed Apple Developer ID signing, notarization, ticket validation and Gatekeeper checks. The signing team matched the previous release. Windows Setup and the Linux AppImage and CLI distributions are unsigned. The standalone Windows archive matched 110 files in the verified installer payload. A live per-user installation matched 127 expected files. The Linux headless package passed checks for all 102 files. The eight public assets and SHA256SUMS matched their staged copies after downloading from GitHub.

- The Mac upgrade harness used archives from 0.6.1, 0.7.0, 0.8.1 and 0.9.0 through 0.9.2. The Windows and Linux CLI tests also reopened the same fixture with 0.9.2 after running 0.9.3.
- The installed sample systems preserved existing archives and access rules. The Mac swap compared preexisting event identities, timestamps and token counts. Existing history can contain earlier modeled readings or missing observations. These have not been recomputed.
- The [Homebrew tap](https://github.com/Kit3713/homebrew-tap) was tested in isolated prefixes on Apple silicon and x86-64 Linux. Installation from a clean prefix, running the delivered CLI and removal succeeded. No second server collector was started. The [Linux desktop formula](https://github.com/Kit3713/homebrew-tap/blob/9fbd91fcf8782c8508f0ee4d53605ac6bacde643/Formula/agentmeter-desktop.rb) passed the packaged Qt self-test offscreen and the command-line health checks. Each Linux formula refused to overwrite the other’s command.
- The [Windows Scoop desktop package](../bucket/agentmeter.json) uses the Windows x64 Setup file. A [clean runner](https://github.com/Kit3713/AgentMeter/actions/runs/52913783779) verified the public manifest, CLI version from another directory, Start menu shortcut, desktop self-test and removal of the app, shortcut and command. The [headless package](../bucket/kit3713-agentmeter.json) was installed from the public bucket on a separate runner. It used the CLI ZIP and passed version and removal checks. Both manifests pin published SHA-256 digests.

## What was measured

The reviewed snapshot passed 1,009 portable Swift tests and all 12 local Qt checks. The [54-metric replay](../Tests/measurement-parity.md) matched on all three operating systems. It uses the same input across readers. The [independent usage oracle](../Tests/protocol_ledger.py), [rate checks](../Tests/price_oracle.py), [Model lab replay](../Tests/lab_accuracy.py) and [counter reference](../Tests/resource_reference.py) provide separate expected answers. See the [second audit](measurement-audit.md) for before-and-after calculation error and platform limitations.

- The synthetic seven-day test contained 10,080 minutes. It integrated 8,400 Wh total system energy including 3,360 Wh linked to AI. Local AI and child work overlap. The same record set was checked with a missing interval, a split minute and an unchanged source archive.
- Live system power used a compatible system sensor on an Apple silicon test machine. A Windows host without a qualifying system input meter used a generic estimate. A Linux server used a model informed by component readings. All AI shares are estimates. The CPU task ledger can inform attribution only for processes with an observed, matched lifetime. Launch ancestry can disappear, and short tasks can fit between samples.
- In an installed Mac check, two of 45 distinct published snapshots used the labeled model fallback. An independent follow-up instrumented 97 direct calls under load and did not reproduce the failure. No failure rate for other systems or particular cause can be inferred from these observations. Check the source on each observation. See [calculations and limitations](audit-power.md).
- A [two-toolchain test](../Tests/storage.py) switched from Cargo and rustc to CMake and clang. The headline and run counts followed the records. A controlled Windows build attributed 262,144 bytes directly, 524,288 to the builder and 1,048,576 to a child compiler. It excluded 1,310,720 bytes from an unrelated compiler. Process transfers do not establish physical media writes.
- The native panel harness checked disclosure text, edges, chevron and a separate update action. Windows desktop tests exercised 11 machine views each at 100%, 125% and 150% scale. These checks cannot establish suitability for every display, user or assistive technology.

## Fleet and plugins

The live Mac controller selected the two existing read-only Windows and Linux connections. Both advertised 14 report pages. Activity, Usage, Performance, Storage, Local AI, Diagnostics, Settings and Fleet navigation were checked. The selected power source, timestamp, power components and available energy matched the corresponding CLI results. The Linux service stayed CLI-only and retained visible local speech-runtime CPU and memory readings.

The broader [permission tests](../Tests/Portable/FleetToolUpgradeTests.swift) use disposable reporters, including expiration, changed grants and replay. They do not grant the live controller new privileges. The packaged [agent tools](../Tests/agent_plugins.py) also cover old, stale and missing reports. The ZIP and public GitHub tag installed in separate temporary Claude Code and Codex profiles. Both exposed the same local MCP command and all eight tools. No live inference or account credentials are needed to replay the checks.

## Update Center limitations

All 22 configured release sources were reachable during a verification pass. Detection and launch are separate checks. A start receipt does not certify the resulting installed version. Recheck it. Close repeat requests can be blocked for two minutes. Third-party installers can need local consent or another channel.

Two issues observed after publication matter for this release. The legacy Grok CLI can be compared with a newer unified channel even when its own branch is current. An Antigravity CLI launcher can be identified without a comparable installed version. The desktop app and IDE also have different release numbers. Check the [publisher's Grok channel](https://docs.grok.com/build/whats-new) or [Antigravity documentation](https://antigravity.google/docs/cli/reference/) before choosing a migration. A publisher handoff requires finishing the update on the target machine.
