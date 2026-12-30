# How AgentMeter should connect machines

Engineering review for 0.8.1, December 30, 2026 UTC. Measurements cover the existing three-machine setup, local experiments and an isolated comparison with a service using mutual TLS. VPN and relay scenarios are design comparisons.

**Keep restricted OpenSSH for direct Fleet access.** Use the existing private network where possible. For machines behind different routers, run ordinary OpenSSH over a coordinated private VPN such as Tailscale. Keep one optional, always-on aggregator for shared summaries. Give each controller its own direct enrollment on every machine whose detailed views it needs.

Keep one **Install and connect** workflow with distinct permissions. A trusted administrator can install the package. The reporter owns the collector, archive and grants. A viewer has no reason to keep installation privileges to read a chart. Enrollment should still work if an owner or a device management system has already installed AgentMeter.

## What the existing connections cost

The 0.8.0 Mac controller opened a fresh OpenSSH process per request to each existing Windows and Linux peer. All runs used the existing trusted aliases and host keys. No forwarding, credential change or control enrollment was involved. Timings are wall-clock medians on one network. The summary and version calls exercised the installed CLIs. A separate fixed echo fixture sent synthetic data on the same network.

| Operation | Windows | Headless Linux | Repetitions per peer |
| --- | ---: | ---: | ---: |
| Full 0.8.0 Fleet refresh with model sharing off | 2,249 ms | 1,319 ms | 4 |
| New SSH connection and remote CLI version | 315 ms | 176 ms | 7 |
| First 4 KiB of a new connection including test process startup | 341 ms | 178 ms | 4 |
| 4 KiB through the same open fixture | 4.6 ms | 5.3 ms | 12 |
| 64 KiB through the open fixture | 6.7 ms | 7.1 ms | 16 |
| 256 KiB through the open fixture | 9.0 ms | 12.6 ms | 16 |

Reading the Mac's cached machine list took 22 ms across eight reads. The version check includes authentication, scheduling, remote shell and executable startup. The open-stream measurement excludes report computation and policy checks. These comparisons isolate opportunities for improvement. They cannot predict WAN performance or prove any protocol universally faster.

In 0.8.0 an ordinary one-shot report deliberately waits a second between two samples. The Windows path also starts PowerShell and checks the CLI version for backwards compatibility. In 0.8.1 a [reporter](../src/Machines.swift) can reuse a matched pair of local process and usage observations up to 30 seconds old and at most five seconds apart on the same day. It retains the observation time and sample duration. Missing, stale, future, incomplete or incompatible pairs take the fresh-sample path. Explicit token reads, continuous publication and history collection keep their own sampling semantics.

In a same-Mac experiment, the installed 0.8.0 CLI took a median 1,049 ms for a local one-shot snapshot. The development CLI took 36 ms for a comparable request when the running collector had a six-second-old observation. Each took five turns with model names disabled. This compares fresh measurement against reuse, with different builds and naturally changing workloads. It excludes the network and does not promise a six-second observation in every environment.

For the sidebar, the controller builds a small roster and expands one selected machine. A synthetic stress check with 64 hosts, each carrying 60 history points and five groups of 96 readings, produced 57,568 bytes for the local roster and 226,496 bytes with one expanded host. This traffic stays inside the controller. Reproduce it with `python3 Tests/fleet_dashboard.py /path/to/agentmeter --stress`.

**Decision.** The existing dedicated SSH routes are adequate for periodic collection on this fleet. Prefer fast local display followed by a targeted refresh for the selected machine. The open-stream results make connection reuse valuable for rapid interactive reads. Reuse must retain a dedicated, restricted identity, recheck each request and stop promptly after an access change. The current administrative session must never be reused by the app. Consider a continuously listening mTLS service if the product needs independent app identities where SSH is unavailable, or if measured concurrency outgrows the restricted connections. Start with a controlled comparison on the real target networks.

## Does an application service solve the delay?

The [isolated Linux run](https://github.com/Kit3713/AgentMeter/actions/runs/52645521015/job/162917684390) exercised the packaged controller and reporter over 31 authenticated control sessions. The test compared the selected machine's Storage page with the reporter's own counters, checked masked compiler chains, read the cache without opening a new connection, restored a warning threshold and tested revocation.

In the same network-isolated container, a [fixed reply comparison](../Tests/fleet_transport_benchmark.py) transferred a 65,536-byte response to a one-byte request. Each of eight rounds opened fresh connections, checked the response and measured four further reads on each connection. SSH started a forced Python command for each new connection. A running Python service authenticated the client and server using TLS 1.3 with test certificates and session resumption disabled.

| First or repeated read | Median | Observed range | Reads |
| --- | ---: | ---: | ---: |
| New OpenSSH connection and process | 214.451 ms | 213.882–214.929 ms | 8 |
| Reuse that SSH channel | 0.248 ms | 0.220–0.297 ms | 32 |
| New mutual TLS connection to a running service | 1.603 ms | 1.569–2.887 ms | 8 |
| Reuse that TLS connection | 0.093 ms | 0.074–0.129 ms | 32 |

The service had a real advantage on the first request. Its already running process is part of that advantage. For five immediate reads the measured medians imply about 1,072 ms with five fresh SSH invocations, 215 ms with one SSH channel and 2 ms with the running TLS service. These are illustrative arithmetic estimates on loopback. They exclude AgentMeter queries, grant checks, serialization, TLS service startup, certificate management, HTTP framing and physical network latency. The fixture has no product listener or user enrollment.

**For this fleet**, a 60-second polling cycle, a local cache, headless CLI access and occasional foreground inspections favor retaining native SSH. Installation and registration can be consecutive screens. The installed reporter owns the records and grants. On a busy dashboard, prefer reusing a recent valid observation before adding any network service. The shipping client still uses a separate SSH process per live request.

**For frequent interactive access**, first compare bounded, read-only exchanges on one dedicated SSH channel with the same typed requests handled by a running mutual TLS service. A persistent read channel needs prompt idle expiry, fresh grant checks per request and a verified way to stop on revocation. Check the full time to a usable page, including report computation and the cost of keeping each endpoint running. Prefer an application identity on mutual TLS when SSH accounts are unavailable, or when that comparison shows a material benefit after cache and collection costs. Require a separate decision before adding a listener or relay.

## What happens when someone switches machines

Suppose someone is looking at **Storage → Write attribution** on a laptop and selects a Linux build server. The server's AgentMeter owns its collector, history and calculations. Its Swift engine should answer the same question for the same interval, grouping, units and filters. Both desktop clients and the CLI should display the server's result, including missing measurements, evidence and coverage. The laptop keeps collecting its own activity.

1. Bind the view to the selected installation, controller and enrollment revision. Keep the current section and compatible filters. Clear identifiers from the previous reporter. Ignore late responses for an earlier selection.
2. Show the matching authorized cached report when available. Otherwise identify the missing report or permission. Follow the [live-read review](fleet-tools-ui.md#read-a-report) for a new inspection. A visit can permit ordinary reads for 15 minutes. Switching machines, closing the view or losing access ends the applicable approval.
3. For a live read, check the direct registration, recent machine report, installation ID and current reporter grant. Run the fixed report on that machine. Show reporter version, observation time, retrieval time, permission, source and staleness. Keep unavailable fields distinct from zero. Never substitute this computer's values.
4. Keep a scan, audit or setting change behind a separate preview and recorded approval. A selected folder travels as a reporter-issued ID. Its path, provider credentials, raw prompts and process arguments stay local.

The [shared report dispatcher](../src/Engine/FleetToolReports.swift), [storage projection](../src/Engine/FleetToolStorage.swift) and [inspection validator](../src/Engine/FleetInspection.swift) already support this separation. Complete parity still depends on each report exposing all permitted fields, filters, pages and drill-downs. A version with fewer fields should show the missing capability. For a headless reporter, [the history watcher](fleet-management.md#recover-missing-history) records local usage and resource evidence. Some current-session views still require a dashboard snapshot or on-device permission. A network connection cannot supply an absent counter or consent.

For a directly enrolled example machine named `build`, these [CLI reads](fleet-tools.md) use the same selection. The first reads the controller's cache. The second requests the reporter's own measurements and requires its `storage` grant. Pin the installation with `--expected-id` in scripts.

```sh
agentmeter manage inspect build storage writers --since 7d --by chain --source cached --json
agentmeter manage inspect build storage writers --since 7d --by chain --source live --json
```

## Transport options

| Option | Fit for AgentMeter | Cost and latency considerations |
| --- | --- | --- |
| **Native OpenSSH** on a private LAN, routed network or trusted jump host | Implemented. Good fit for a few directly enrolled machines, periodic snapshots, reviewed operations and headless servers. Each endpoint uses the installed CLI. | No AgentMeter relay or additional service subscription. Account for key administration, SSH server upkeep and process startup on every live exchange. A jump host adds a network dependency. |
| **Private mesh VPN plus native OpenSSH** | Compatible deployment option for roaming machines or separate sites. The VPN handles network reachability. The reporter's SSH server still authenticates each restricted key. | Adds the VPN client and coordination service. Direct routes usually have lower latency. Relay fallback can add delay and reduce throughput. |
| **Private AgentMeter service with mTLS and HTTP/2** | Future option for frequent interactive requests, centralized device enrollment or sites that disallow SSH. A running user service can reuse the collector and an authenticated connection. | Adds a listener, certificate enrollment, renewals, revocation, updates and idle resource use on each reporter. A private route is still required. Concurrent streams can share a connection, while reporter work remains bounded. |
| **Outbound application relay** | Future fallback where both ends can only dial out and a private VPN is unavailable. The relay pairs the endpoints for an online session. | Adds relay availability, a network hop, per-connection state, traffic charges and metadata exposure. Each reporter needs a running connector. Keep the application session encrypted between the two devices. |

### How to keep SSH narrowly scoped

The [current client](../src/FleetPeer.swift) starts the system SSH executable in batch mode, requires trusted host keys and disables terminal allocation, agent forwarding, configured forwards, local commands and connection sharing. A normal SSH alias can still have broad login rights. The server administrator must restrict the key itself. OpenSSH supports a forced command and the `restrict` key option. [OpenSSH authorized keys](https://man.openbsd.org/sshd.8#AUTHORIZED_KEYS_FILE_FORMAT)

Use a dedicated report key limited to the fixed snapshot command, a separate controller key bound to `agentmeter manage serve CONTROLLER_ID --json`, and a distinct export-only key for a shared hub. Keep installation and setup access separate. Verify the SSH host key and AgentMeter installation ID independently. Specify the intended identity for each alias with `IdentitiesOnly`. Keep private keys on the initiating device. Only public keys or trusted public signing material need distribution. [SSH client configuration](https://man.openbsd.org/ssh_config.5#IdentitiesOnly) · [AgentMeter enrollment](fleet-management.md#connect-an-authorized-controller)

The [server adapter](../src/Engine/FleetExchange.swift) obtains the controller identity from the forced command. It validates a bounded, typed request against that identity and the target. The [reporter](../src/Engine/FleetOperations.swift) rejects requests more than 30 seconds old or more than 10 seconds ahead. The installation ID alone grants no rights. Treat encoded request parameters as visible to local process and SSH logs. Omit secrets and personal labels. The [reporter's privacy key](../src/Engine/FleetPrivacy.swift) stays in its profile and produces opaque identifiers.

SSH supports multiple channels per connection. AgentMeter explicitly sets `ControlPath=none`. Keep this default so a report, an administrative session and a managed request cannot accidentally share an authenticated connection. In larger managed environments, an existing SSH certificate authority and key revocation lists can simplify rotation if each authenticated principal still maps to one fixed controller and command. Validate that mapping on each supported server build. [SSH channels](https://www.rfc-editor.org/rfc/rfc4254.html#section-5) · [Connection sharing](https://man.openbsd.org/ssh_config.5#ControlMaster) · [OpenSSH certificates and revocation](https://man.openbsd.org/ssh-keygen.1#CERTIFICATES)

Use the profile that owns the collector. macOS Remote Login has its own user and disk access settings. Windows OpenSSH uses a different authorized-key location for administrators. Linux servers need the SSH service for direct access and a supervised collector for continuous history. Verify forced-command binding, forwarding restrictions, the target profile and unattended startup on each OS. [Apple Remote Login](https://support.apple.com/guide/mac-help/allow-a-remote-computer-to-access-your-mac-mchlp1066/mac) · [Microsoft OpenSSH configuration](https://learn.microsoft.com/en-us/windows-server/administration/openssh/openssh-server-configuration#authorizedkeysfile) · [Ubuntu OpenSSH](https://ubuntu.com/server/docs/how-to/security/openssh-server/)

### When a mesh helps

Allow only the intended controller devices to reach the reporters' SSH port. Review broader existing rules as well. Keep the native SSH daemon serving that route. **Tailscale SSH** takes over incoming tailnet connections on port 22 and performs its own authentication. AgentMeter's existing controller binding depends on the native forced command. Treat any alternate SSH server as a separate integration requiring verification. [Network grants](https://tailscale.com/docs/features/access-control/grants) · [SSH over Tailscale](https://tailscale.com/docs/reference/ssh-over-tailscale)

Tailscale can connect peers directly or through a peer relay or DERP relay. Each path retains WireGuard encryption between devices. The coordinator handles public keys and network metadata. During a coordination outage, devices can continue using cached rules, so keep the reporter's grant check on every request. [Connection types](https://tailscale.com/docs/reference/connection-types) · [Coordination data](https://tailscale.com/security-policies/network-security) · [Outage behavior](https://tailscale.com/docs/reference/coordination-server-down)

At review time Tailscale lists Personal for noncommercial use at $0 for up to six users and Standard at $8 per seat each month. Check tagged-resource allowances, required policy features and current terms for the intended deployment. AgentMeter should keep this optional. [Tailscale pricing](https://tailscale.com/pricing)

### What a dedicated mTLS service would require

Use a maintained TLS 1.3 implementation. Require validated client certificates, verify the service name and trust chain, and bind each endpoint's authenticated identity to the independently approved AgentMeter profile. Derive the controller identity from this binding before handing a typed request to [FleetExchange.answer](../src/Engine/FleetExchange.swift). Each request still passes through [FleetOperator.receive](../src/Engine/FleetOperations.swift). A direct summary adapter would also be needed because enrollment currently requires a recent direct SSH report. [TLS client authentication](https://www.rfc-editor.org/rfc/rfc8446.html#section-4.3.2) · [Service identity](https://www.rfc-editor.org/rfc/rfc9525.html#section-6)

Generate a key on each endpoint. Keep the signing authority separate. Use local key storage appropriate to the service account, such as [Apple Keychain](https://developer.apple.com/documentation/security/keychain-services), [Windows CNG](https://learn.microsoft.com/en-us/windows/win32/seccng/key-storage-and-retrieval) or [Linux service credentials](https://systemd.io/CREDENTIALS/). Plan for first enrollment, bounded certificate lifetimes, renewal after sleep, issuer rotation, stolen-device removal and recovery when a key is unavailable. Reject new privileged requests when required trust information has expired. Invalidate active connections and resumed sessions on withdrawal. [Certificate status](https://www.rfc-editor.org/rfc/rfc5280.html#section-6.3) · [TLS resumption](https://www.rfc-editor.org/rfc/rfc8446.html#section-2.2)

Bind the service only to an approved private interface. Use bounded HTTP/2 streams, deadlines and flow control. Start with one ordered inspection per target to preserve refusal ordering. Disable TLS early data and automatic retries for changes. Keep the phone summary endpoint separate. [HTTP/2 streams](https://www.rfc-editor.org/rfc/rfc9113.html#section-5) · [Early data replay](https://www.rfc-editor.org/rfc/rfc8446.html#section-8) · [HTTP retry rules](https://www.rfc-editor.org/rfc/rfc9110.html#section-9.2.2)

### When an application relay earns its cost

An outbound connector can pair a controller and reporter behind restrictive firewalls. For example, [Azure Relay Hybrid Connections](https://learn.microsoft.com/en-us/azure/azure-relay/relay-hybrid-connections-protocol) provides a WebSocket rendezvous and binary stream. Require a separate end-to-end SSH or mTLS session inside that stream. The relay can route opaque bytes and observe timing, connection identifiers and traffic volume. Give it no Fleet grants or decryption keys. Authenticate both ends to the relay with individually revocable credentials. Never queue an apply request for a sleeping host.

This option adds a service dependency even when both devices are healthy. Microsoft's pricing uses listener time and transfer above a shared monthly allowance. Estimate cost from active listener hours, regional rates and measured bytes in both directions. Self-hosting costs include infrastructure, bandwidth, redundancy and operations. [Azure Hybrid Connection pricing](https://azure.microsoft.com/en-us/pricing/details/service-bus/)

## Who can see or change what

The controller's enrolled role sets a ceiling. The reporter independently checks its current expiring grant for every operation. A report key or linked summary provides no managed authority. The [policy](../src/Engine/FleetPolicy.swift) and [enrollment logic](../src/Engine/FleetAdministration.swift) define grants from 1 to 720 hours, with a 24-hour default.

| Role | Example of minimum authority on the selected machine |
| --- | --- |
| Observer | `storage` reads existing storage reports. `insights` and `costs` cover separate families. Detailed history sync requires `history`, `usage` and `details` plus an enrollment allowing it. |
| Operator | `storage` and `storage-control` cover an approved folder scan or disk audit. Other operations have their own scopes. |
| Administrator | Clearing imported drive readings additionally needs `storage-purge`. Archive and finance recovery have separate grants. |

Changes address one installation. A preview lasts at most two minutes. Preserve single-use approval, precondition checks, recorded intent, readback and the recovery preview where available. A lost response leaves an uncertain outcome. Reconcile by request ID with status and audit before deciding what to do. [Operation journal](../src/Engine/FleetJournal.swift) · [Failure and recovery](fleet-management.md#failure-and-recovery)

### Freshness and withdrawal

| Event | Required behavior across transports |
| --- | --- |
| Reporter goes offline | Exclude stale data from live totals. [Machine reports](../src/Machines.swift) age out after 150 seconds and reject clocks more than 10 seconds ahead. [Managed reports](../src/Engine/FleetInspection.swift) additionally check the underlying observation where provided, with a 90-second limit for current activity. Drive and folder readings retain their own dates. A configured polling interval above 150 seconds can leave gaps even on a healthy route. |
| Same selection reopened | The [tool cache](../src/Engine/FleetToolCache.swift) holds up to 128 entries across hosts. Check the exact query, controller, reporter, enrollment and grant. Reuse ends at grant expiry or 24 hours after capture, whichever comes first. Live-only reports skip storage. |
| Reporter withdraws a grant | New managed requests fail once the change takes effect. An in-flight operation may finish. A verified refusal removes the affected enrollment's prior tool snapshots. Detailed history has a [separate receipt](../src/Engine/FleetDetails.swift). A timeout conveys no authorization decision. |
| Controller is offline during withdrawal | Existing authorized history can remain readable until its deadline or the next authenticated refusal. Removing a network route alone can prevent delivery of that refusal. For sensitive data needing immediate control, require online authorization on every read and skip caching. Previously exported copies remain outside these controls. |
| Device is retired | Revoke the controller enrollment, deny its grants at the reporter, remove the relevant SSH keys or certificates, and withdraw network access. Review separate report, hub and phone access. Local revocation blocks the known installation across routes. Aggregate history follows [30-day retention](../src/Engine/FleetTimeline.swift). [Retirement procedure](fleet-management.md#retire-a-controller-or-machine) |

## Scaling beyond a pair of computers

- **Two machines.** A controller initiates one reporting relationship and uses its separate managed channel for detail. Reverse access is a second explicit enrollment. Neither direction implies trust in a third machine.
- **Several viewers.** Use one always-on collector per reporting profile and an aggregator for shared status. A linked [hub export](../src/Aggregator.swift) includes its own and directly collected reports, strips model names and omits imported hubs. Shared folders and the phone feed remain observational. Selecting a hub-only row should explain how to enroll that reporter directly.
- **Larger fleets.** [Current registrations](../src/FleetPeer.swift) are capped at 16 connections including hubs. [Inventory](../src/Machines.swift) and each linked bundle allow up to 64 machines, subject to a 4 MiB bundle limit. The policy allows 64 device records and 64 grants. The registration cap limits direct inspection to at most 16 machines, fewer when hubs occupy slots. To expand interactive access, separate the enrolled directory from the active polling set, bound concurrent work and validate the selected reporter directly on demand. Every transport would need that product change.

At the default 60-second cadence, one controller polling 16 responsive peers schedules 960 ordinary requests per hour. Ten machines each polling all nine others would schedule 90 per minute. A single aggregator polling nine reporters schedules nine per minute, plus each viewer's requests to the aggregator and any direct links. These are schedule calculations. Actual counts depend on sleep, manual reads, history pages and [retry backoff](../src/Engine/FleetPolicy.swift), which reaches 15 minutes.

## What to measure before changing protocols

1. **Separate collection from network time.** Check fresh and reused reports on both [Swift](../src/Machines.swift) and [Qt](../Desktop/cli.cpp). A [managed inspection](../src/Engine/FleetTools.swift) can use an already fresh registration. Preserve the observation timestamp and coverage.
2. **Reduce repeated work.** Combine duplicate requests for the same authorized selection. If a screen needs several reports, test a versioned, bounded read-only batch with per-item authorization and errors. Preserve per-target ordering so an older reply cannot reinstate data after a refusal. Keep live samples and changes separate. Older reporters should continue using existing single requests.
3. **Measure real payloads.** Current limits include 512 KiB per ordinary snapshot, 256 KiB per inspection before encoding and 4 MiB per managed transport response. [History sync](../src/Engine/FleetSync.swift) pages cover at most one day, with up to 4,096 detailed rows. Use bounded pagination for larger reports. Preserve stable observation times and grant bindings across pages. Byte limits are ceilings, unsuitable for estimating typical bandwidth.
4. **Compare like for like.** Use identical synthetic histories on macOS, Windows and headless Linux. Compare exact cache hits, existing direct reports, cold polls, repeated drill-downs and catch-up after sleep. Record median and 95th-percentile time to first usable view and fresh result, connection setup, reporter computation, bytes, process starts, CPU, memory, disk writes, missed samples and time to enforce withdrawal. Separate LAN, direct VPN, relayed VPN and application-relay paths.
5. **Verify outcomes.** Extend the [isolated OpenSSH fixture](../Tests/fleet_ssh.py), [tool tests](../Tests/Portable/FleetToolsTests.swift) and [sleep tests](../Tests/Portable/FleetSleepTests.swift). Include older reporters, missing grants, revocation during a read, replacement under the same alias, late replies after switching hosts and a lost approval response. Compare local and managed values, units, filters, omissions and coverage on both desktops and CLI.

Prioritize the measured bottleneck. If repeated authentication dominates after these changes, compare a bounded SSH session with an mTLS prototype. Choose an application relay only when network restrictions justify its ongoing cost.
