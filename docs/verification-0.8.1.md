# AgentMeter 0.8.1 release checks

[Download 0.8.1](https://github.com/Kit3713/AgentMeter/releases/tag/v0.8.1) · [Source](https://github.com/Kit3713/AgentMeter/tree/v0.8.1) · [Five platform jobs](https://github.com/Kit3713/AgentMeter/actions/runs/52651181697) · [Earlier roadmap evidence](verification-0.8.md)

The [dashboard](fleet-dashboard.md) now keeps the current page when selecting a computer. The machine that recorded the activity computes the report. The controller can read a shared summary, an authorized cached result for that exact query or a report from a directly enrolled machine. What appears on a particular computer depends on its data, permissions and operating system.

## How we checked machine selection

| Check | Result |
| --- | --- |
| Every machine-specific page | A [two-profile test](../Tests/Portable/FleetToolsTests.swift) used the actual default query for each of the 14 pages. The test checked the reporter ID and grant, then compared the data with the same cached report 180 seconds later. The cached report was marked stale and made no network request. |
| Identity and failure | Tests covered an installation replaced under the same alias, lost access and switches while a request was in flight. A cached view uses its original filters. A missing or changed machine requires a new selection before review. Each remote preview and manual sync checks its expected installation ID. |
| Version compatibility | [Mixed-version checks](../Tests/Portable/FleetInspectionFormatTests.swift) exercised twelve report families. A separate two-way comparison against [the previous source](https://github.com/Kit3713/AgentMeter/tree/202ced9) verified the 0.8.0 projection. Older peers retain their original fields. Archive charts and whole-sample writer filters require a 0.8.1 reporter. |
| Restricted SSH | The [isolated Ubuntu job](https://github.com/Kit3713/AgentMeter/actions/runs/52651181697/job/162936561722) exercised a packaged controller and reporter using temporary identities inside a network-isolated container. It compared a local Storage window with the selected machine's report, followed a masked compiler chain, tested recovery and rejected withdrawn access. The run used 33 authenticated control sessions and checked that one synchronized usage record contributed 35 tokens. |
| Headless collection | A single watcher cycle in a disposable Linux profile recorded one machine sample. Two copies of a synthetic usage event produced one record and 35 tokens. No dashboard, permanent watcher or provider sign-in was needed. |
| Display sizing | SwiftUI checks covered normal and narrow layouts. Qt covered a range of widths, extra-wide text, multiple display scales, keyboard navigation and fallback to shared reports. The Windows package also ran the offscreen tests at 100%, 125% and 150% on a physical laptop. |
| Roster cost | The [64-machine fixture](../Tests/fleet_dashboard.py) serialized about 58 kB for the local roster and 226 kB with one selected machine expanded. This is controller-local data. The other machines are not contacted to build the list. |

For operational guidance see [read a report](fleet-tools-ui.md#read-a-report), [permissions and recovery](fleet-management.md) and [the SSH and mutual TLS comparison](fleet-transport-research.md). The tests used synthetic records for detailed access. These tests leave existing connections and grants unchanged.

### Repeating the connection test

For the [connection study](fleet-transport-research.md) and the final package, a disposable Linux runner requested 64 KiB on loopback. Each column is a separate median. Each run opened eight connections per protocol and made 32 more requests per protocol on existing connections.

| Run | New SSH connection and process | Same SSH channel | New mutual TLS connection to a running service | Same TLS connection |
| --- | ---: | ---: | ---: | ---: |
| [Initial comparison](https://github.com/Kit3713/AgentMeter/actions/runs/52645521015/job/162917684390) | 214.451 ms | 0.248 ms | 1.603 ms | 0.093 ms |
| [Release package job](https://github.com/Kit3713/AgentMeter/actions/runs/52651181697/job/162936561722) | 189.445 ms | 0.167 ms | 1.187 ms | 0.063 ms |

The running service was quicker to respond to a new connection. Both open connections returned the fixed response in under a millisecond at the median. These timings exclude report computation and physical network latency. They measure different process lifetimes as well as different protocols. The separate authenticated sessions above tested the actual AgentMeter request path.

For a small fleet with periodic polling, 0.8.1 keeps the existing SSH transport. A live request still launches an SSH process. Compatible recent local readings can eliminate a sampling delay, and the controller can show a permitted cached report immediately. The original capture time remains visible. The comparison did not add an app listener, certificate issuer or new access to existing machines.

## Storage and SSD evidence

- **Compiler activity.** [An isolated week](../Tests/benchmark.md#081-storage-and-fleet) included 10,080 machine readings and 168 compiler runs. Direct and child activity reconciled with the total. Physical Windows and Linux worker tests credited the observed build and compiler to the parent and excluded an unrelated compiler. Ordinary Windows per-process counters include transfers to other devices and the network.
- **Linux group counters.** The [isolated cgroup v2 test](https://github.com/Kit3713/AgentMeter/actions/runs/52651181697/job/162936561245) measured 1,835,008 bytes in 2,001 ms with partial coverage. These are submissions charged to the group. The result cannot establish every write from that process tree or the amount written to flash.
- **Occupied space.** [Inventory tests](../Tests/Portable/StorageBuildEvidenceTests.swift) covered cleanup followed by growth, interrupted enumeration, shared links, changes during resumption, stale results, empty measurements and schedules. [Native metadata tests](../Tests/StorageFoldersEvidence.c) checked sparse files and OS-specific behavior. Apple’s [file metadata adapter](https://github.com/apple-oss-distributions/xnu/blob/main/bsd/vfs/vfs_attrlist.c#L575) maps `ATTR_CMNEXT_PRIVATESIZE` to [the filesystem’s estimate of immediately reclaimable bytes for that file](https://github.com/apple-oss-distributions/xnu/blob/main/bsd/sys/vnode.h#L718). This value can change as files are cloned or removed. A hard link can remain outside the scanned directory. The sum for a directory cannot guarantee what deleting that directory would free.
- **Matching the interval.** [Writer replay tests](../Tests/Portable/StorageQueryTests.swift) left the sample ending on the opening scan and a sample crossing that scan outside the comparison. The closing reading was included. Host bytes, direct and child bytes, observation seconds and coverage matched the drilldown. The full window remains the denominator. Unknown values remain distinct from measured zero.
- **Capacity.** [Volume tests](../Tests/Portable/StorageCapacityTests.swift) covered quota-limited Windows fallback counters and a change of volume or capacity with missing information in between. Previously saved readings can lack scope metadata.
- **Drive health.** [Drive tests](../Tests/Portable/StorageDeviceEvidenceTests.swift) checked the first comparable observation, unchanged percentages, counter resets, clock skew, saturation, missing data and rounding bounds. The sample history is device-wide. It cannot show a particular user's or agent's share of SSD wear.

The hardware checks used existing access. The [Mac](storage-evidence-macos.md), [Windows](storage-evidence-windows.md), [Linux](storage-evidence-linux.md) and [drive](storage-evidence-drives.md) notes document their different evidence. Short-lived children can disappear between polls. Disk caches and shared filesystems can separate a process's activity from physical media writes. Headless hosts need a running collector for continuous history. An absent sensor or required local consent remains visible as a limitation.

## Release and upgrade

- The native Swift suite passed 565 tests. The local Qt build passed all eleven CTest groups. The signed native helper and Qt client agreed on the 54-measurement workload and 17 analytics comparisons. A fixed six-record replay produced the same four model summaries and 160 tokens across operating systems.
- Isolated profiles exercised 0.8.0 → 0.8.1 → 0.8.0 on the three desktop operating systems. The duplicate Claude event counted once. The offline archive, saved analytics filter, write warning and registered build folder survived. A 4,096-byte addition was measured on the candidate and remained readable on the previous client. Hosted upgrade fixtures also exercised 0.6.1 and 0.7.0.
- Apple accepted the Developer ID signed app and installer. Both tickets were stapled and validated, Gatekeeper accepted the app and package, and the ZIP matched the installer payload. The signed build came from [5a91217](https://github.com/Kit3713/AgentMeter/commit/5a91217b2da5e1ab4014d0dfb213ebfb3a671ce6). The [only subsequent change before the tag](https://github.com/Kit3713/AgentMeter/compare/5a91217...v0.8.1) was to the Qt test fixture for font and display scaling.
- Windows Setup and the standalone Windows CLI are unsigned. Linux ships an AppImage and standalone CLI. Compare the [SHA-256 checksums](https://github.com/Kit3713/AgentMeter/releases/download/v0.8.1/SHA256SUMS) with the downloaded files. Installation and package tests do not update enrolled computers.

## Reproduce with disposable data

Run these from a source checkout on a Mac with the supported build tools. For the Qt test matrix, follow the [desktop build guide](../Desktop/README.md).

```sh
swift test
bash Tests/dashboard.sh
swift build -c release --product agentmeter
python3 -B Tests/fleet_dashboard.py .build/release/agentmeter --stress
python3 -B Tests/fleet_coverage.py .build/release/agentmeter
python3 -B Tests/storage.py .build/release/agentmeter
python3 -B Tests/storage_devices.py .build/release/agentmeter
python3 -B Tests/storage_benchmark.py .build/release/agentmeter
```

The [SSH fixture](../Tests/fleet_ssh.sh) runs only on the opted-in disposable GitHub-hosted runner. It does not need a contributor’s existing SSH profile or any live device.
