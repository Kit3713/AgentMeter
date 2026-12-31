# AgentMeter 0.9.2 verification

[Release](https://github.com/Kit3713/AgentMeter/releases/tag/v0.9.2) · [Source](https://github.com/Kit3713/AgentMeter/commit/c42c733d4c8e7d0a5e77cc54212117bbe339e223) · [Build and test checks](https://github.com/Kit3713/AgentMeter/actions/runs/52883764185) · [Privacy evidence](ai-privacy.md) · [Update Center](verified-updates.md)

[Native Mac app](https://github.com/Kit3713/AgentMeter/actions/runs/52883764185/job/163718605390) · [Linux engine](https://github.com/Kit3713/AgentMeter/actions/runs/52883764185/job/163718605703) · [Linux Qt and CLI](https://github.com/Kit3713/AgentMeter/actions/runs/52883764185/job/163718605734) · [Mac Qt](https://github.com/Kit3713/AgentMeter/actions/runs/52883764185/job/163718605785) · [Windows Qt and Setup](https://github.com/Kit3713/AgentMeter/actions/runs/52883764185/job/163718605899)

## Privacy, consent and activity

- The shared tests exercise an explicit review, empty and incomplete app records, current and prior reporters, age cutoffs, the separate AI privacy permission, offline cache access and invalidation on withdrawal. The generic agent plugin response omits the private review. The copyable summary omits app names and settings.
- The [command-line test](../Tests/privacy_cli.py) checks a disposable profile containing four supported AI app settings files. Shared and historical selections get no local action buttons. No application settings change. A stale update cannot be acted on.
- [Numeric response tests](../Tests/Portable/PrivacyActivityTests.swift) distinguish missing fields from explicit zeroes and count only the selected time window. A separate synthetic replay of 5,203 records returned 2,343 indexed observations within its profile budgets. Short and large replays preserved the archive and excluded a random text marker.
- The Mac socket check used only its own IPv4 and IPv6 loopback sockets. A Windows runner verified its own process lifetime and loopback listener, including stale creation times. Linux exercised a synthetic process filesystem with namespace and socket changes. These checks do not measure packet contents or prove that a program sent data.
- The 0.9.2 viewer switched between real Windows and Linux 0.9.1 reporters with existing shared access. It received the correct operating system, host-specific app activity, power and version. The 14 existing machine views remained reachable. No private settings, controls or new grants appeared. Live private app data on those machines was not requested.

## Update Center

The publisher check obtained all nine source records and six AgentMeter package checksums. An AgentMeter-only retry preserved the independent timestamps for the other tools. Tests cover partial failures, mixed version schemes, unknown installations, deferred reminders, exact version binding, rollback, saved downloads and removal after preview. Publisher guides remain manual. A selected machine cannot launch an installer on the viewer.

## Dashboard and measurements

The native Mac dashboard passed 29 test groups. Qt passed all 12 desktop and engine checks, with additional desktop and panel runs at 125% and 150% scaling. The native app and Qt command-line clients matched on 54 metrics, eight model groups and six incidents. They returned the same energy totals for 10,080 synthetic minutes and preserved the observed gaps. A five-test phone feed check also passed.

The Mac collector publishes paired live snapshots before archive maintenance. Synthetic delayed work checks cover incomplete session scans, recovery and skipping missed ticks. A slow system call or sleeping machine can still produce a real gap. See [power coverage](power.md) for interpretation.

## Release packages

All five hosted jobs passed. The Windows layout test uses controlled child viewports so that a small display at 150% cannot turn the wide test into another compact test. The checks cover both sizes, keyboard navigation and expansion of the selected tool.

- Apple accepted the Developer ID signed app and installer. Both tickets were stapled, validated and assessed with Gatekeeper. A private build mask initially made the added ticket readable only by the packaging account. That installer was withheld. The replacement used a readable ticket, passed the install-mode check and matched the ZIP across all 12 application files. The signed app was built from [this revision](https://github.com/Kit3713/AgentMeter/commit/5dd07302462a331b8568f7dfe9721f2fca2aa827). Both source trees were verified against Git. The only differences in the tagged revision were the two Qt layout test headers.
- The signed helper passed disposable upgrades from 0.6.1, 0.7.0, 0.8.1, 0.9.0 and 0.9.1. A return to 0.9.1 preserved usage, account choices, a write warning and folder history. The Claude Code and Codex plugin packages were installed and removed in isolated profiles.
- Windows Setup and the stand-alone CLI package were compared with the installed test payload of 127 files. Windows and Linux packages are unsigned. Verify them with the [published checksums](https://github.com/Kit3713/AgentMeter/releases/download/v0.9.2/SHA256SUMS).
- All nine files were independently fetched through the public release links. Their sizes and SHA-256 hashes matched the verified local set.

## Storage checks

The same [storage replay](../Tests/storage.py) was also exercised with CMake and Clang in place of Cargo and Rust. The highlighted child changed to **Codex → clang** and the eight observed build runs reconciled with the drill-down. These were numerical records only. The simulated builds wrote no real project data.

Reading [drive health](storage-health.md) uses existing health counters. No drive benchmark was run. Process writes, host writes and flash endurance remain separate measures.

## Three-machine check after publication

The signed Mac app, Windows desktop and one headless Linux history collector reported version 0.9.2. Each computer passed an archive integrity check. All three update checks identified the public release as current. The Mac retained the prior archive records and existing connection policies. The Linux service switched to the new per-user CLI and retained the earlier binary for recovery.

Windows Setup initially left five files unmatched while the previous dashboard was still open. The operator requested a normal quit from only that AgentMeter process, then ran Setup again with application closing and reboots disabled. All 127 application files matched the expected hashes. The restarted dashboard responded in the same user session. To avoid a partial upgrade, use **Quit** from the tray before running Setup.

The installed Mac dashboard switched between the Windows and Linux reporters, the overall Fleet and the local machine. The checks covered 14 existing machine routes plus Update Center, System & drivers and the Privacy & permissions review. Shared reports showed activity without private settings or system settings buttons. The local and selected Performance readings matched the corresponding CLI presentations. Each remote energy snapshot agreed with its source archive for the same interval. The Linux server also reported an active speech service. The direct-access policy remained unchanged.

An independent Mac and Linux test used disposable profiles over the existing SSH route. Both sides agreed on three minutes of synthetic history, handled a duplicate route, changed the reporting interval, restored it and exercised revocation. This test does not certify the SSH server’s command restrictions or grant any live operator permissions.

Power checks verify presentation, timestamps and sums. They do not calibrate system wattage or validate per-process estimates against an external meter. Gaps stay visible, and a stale machine is excluded from the affected live total.
