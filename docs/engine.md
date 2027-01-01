# AgentMeter shared engine

The macOS app, Qt desktops and standalone clients use one Swift implementation for usage accounting, archive queries and management policy. Platform adapters collect hardware and process readings. See [platform coverage](../Desktop/parity.md) and the [roadmap](../ROADMAP.md) for the boundaries of each measurement.

## Where to start

The [dashboard guide](../docs/desktop-guide.md#dashboard-and-command-line) maps eight sections to sixteen views and their CLI commands. Open a section with ⌘1 through ⌘8 on Mac or Ctrl+1 through Ctrl+8 in Qt. Move between its views with `⌘⇧[` and `⌘⇧]` on Mac or `Ctrl+Shift+[` and `Ctrl+Shift+]` in Qt. On small windows the tabs can collapse into a menu.

| Question | Shared implementation | Verification |
|---|---|---|
| What did we use? | [History and recovery](history.md) and [analytics](analytics.md) | Replay, restart, delayed write, rotation, DST, backup and export fixtures |
| What is running? | [Execution trees](execution.md) | Mixed providers and helper, process birth, reused PID and uncertain ownership fixtures |
| What filled the drive? | [Storage history, build folders and SSD health](storage.md) | Counter resets, missed samples, partial scans, sparse files and same-drive intervals |
| What changed? | [Incidents](diagnostics.md) and [model lab](laboratory.md) | Healthy and degraded replays, coverage gaps and matched workloads |
| What did it cost? | [Financial comparison](finance.md) | Priced and unpriced records, bills, subscriptions and power inputs |
| Which machines can I monitor? | [Private discovery](discovery.md), [Fleet](../FLEET.md) and [control permissions](fleet-management.md) | Offline name validation, cache replay, duplicate routes, denials and recovery |

### Current source and release evidence

See the [0.8.1 release checks](verification-0.8.1.md) for machine switching, storage and mixed-version inspection. See the [0.8.0 verification guide](verification-0.8.md) for the nine roadmap milestones, reproducible comparisons and platform limits.

Every local tool also needs a [managed route](fleet-coverage.md). The controller sends a typed selection to the enrolled reporter. That reporter runs the shared computation, checks the grant and returns a bounded result with labels masked. Changes go through a separate [review and approval](fleet-management.md) process. The [desktop machine selector](fleet-tools-ui.md) keeps local monitoring active while reading another machine.

Use the [measurement fixtures](../Tests/measurement_parity.py) to compare actual units, missing values, groupings and totals. The [execution and finance fixtures](../Tests/execution_parity.py) also exercise the native and Qt views. The [storage checks](../Tests/storage.py) follow repeated compiler launches from a weekly spike into specific tools. The [process fixture](../Tests/storage_processes.py) uses real OS counters on bounded synthetic workers, including an unrelated process with the same executable name.

### Published 0.7.0 baseline

The five [0.7.0 release jobs](https://github.com/Kit3713/AgentMeter/actions/runs/52045533732) passed. They cover migration from 0.6.1, clean installation and repair on Windows, Mac payload comparison, the Linux AppImage, standalone clients, desktop tests and a restricted SSH controller and reporter. The [public release](https://github.com/Kit3713/AgentMeter/releases/tag/v0.7.0) includes SHA256SUMS. The Mac application and installer were separately signed with Developer ID, notarized and verified with Gatekeeper.

On physical Mac, Windows and Linux machines, a fixed-time replay of [the engine fixture](../Tests/engine.py) produced six usage events, four models and 160 tokens per client. After source removal and restart, the normalized rows and totals matched byte for byte. All 17 [chart and export comparisons](../Tests/analytics_parity.py) also passed on each platform. See [Windows desktop tests](../Desktop/windows-verification.md) and [overhead measurements](../Tests/benchmark.md) for the builds and test conditions.

Three passive device samples per client reported accelerator utilization on the Mac and utilization, memory, temperature and power for the tested NVIDIA and AMD drivers on Windows and Linux respectively. The tests used recorded data for inference timing. They do not establish per-model GPU attribution or validate every driver.

One read-only controller combined three physical sources, suppressed a duplicate route, fell back to a fresh report and recovered after simulated clock skew and expiry. A [paired rehearsal](../Tests/fleet_pair.py) over an existing SSH connection used isolated profiles and changed only synthetic local settings. The separate [restricted SSH test](../Tests/fleet_ssh.sh) verified real control requests, denial, history sync, rollback and revocation on an isolated runner. Enabling management for a production host still requires its owner's explicit enrollment.

## Build and inspect

Build the Swift CLI with `swift build -c release`. For the Qt dashboard and console use the [open-source Qt kit instructions](../Desktop/README.md). Both builds need a Swift toolchain. Qt loads the SwiftPM library through [AgentMeterEngine.h](../SharedCore/include/AgentMeterEngine.h). The SwiftUI app and native helper compile the same engine sources through [Packaging/engine.sh](../Packaging/engine.sh).

The first import reads the configured local sources and writes an index in the per-user AgentMeter data directory. An existing v0.6.1 archive is backed up before a schema change. Use an isolated profile for tests. Preview the archive first. Stop a writer before applying retention or restoring a backup.

```sh
agentmeter index preview --json
agentmeter index update --budget-ms 1000 --json
agentmeter index verify --json
agentmeter query --since 7d --by account-model --details --limit 10 --json
agentmeter analytics --by day --since 7d --compare --heatmap --json
agentmeter tree --since 1h --limit 20 --json
agentmeter storage --since 7d --json
agentmeter incidents --details --json
agentmeter lab --since 7d --details --json
agentmeter finance --by provider --json
agentmeter manage list --json
```

Repeat an update if `budgetExhausted` is true. An incomplete final line can remain pending until its producer writes a newline. Queries read the archive. Removing the original logs does not discard indexed events. Inspect `coverage`, the selected time range and the latest recorded timestamp before interpreting quiet periods. A stale collector cannot establish current activity. The list command reads the local fleet cache.

Use `agentmeter COMMAND --help` for the options supported by this build. Successful queries exit 0. Invalid input exits 1 and missing or unavailable data exits 2. A quota wait can time out with exit 3. For a concise machine-readable answer prefer a narrow time interval, filter, and limit. Use `--details` for distributions and sample counts.

## Measurement contract

- Time ranges include the start and exclude the end. The complete-minute rate divides output by 60 even if several requests ran concurrently.
- Timed rates divide the sum of eligible token counts by the sum of **their** positive durations. Cached tokens are excluded from prefill. Older cached events without a trustworthy count still report their durations. A missing rate is unknown.
- The reported speed is the arithmetic mean of per-request speeds. Histograms rank the individually rounded measurements. Min and max describe observed values in the displayed unit. P50, P90, P95 and P99 indicate containing bins with inclusive upper bounds.
- Local inference measurements require a dedicated usage feed. Inspect a model with no timing reports to see missing values. An idle runtime is insufficient evidence of activity. API equivalents, subscription fees, observed charges and hypothetical alternatives have separate scopes.

## Validation

Run `swift test`, `bash test.sh`, `TZ=UTC bash test.sh`, `bash Tests/dashboard.sh`, `bash build.sh` and the [Qt tests](../Desktop/README.md). On a Mac with both clients built, exercise the same synthetic records in both.

```sh
python3 Tests/engine.py .build/release/agentmeter build-desktop/agentmeter
python3 Tests/accounts.py .build/release/agentmeter build-desktop/agentmeter
python3 Tests/aggregator.py .build/release/agentmeter build-desktop/agentmeter
bash Tests/fresh.sh .build/release/agentmeter build-desktop/agentmeter
```

The engine fixture creates a private temporary profile, refuses to use it without its marker, and removes only synthetic logs. It checks duplicate responses, independent accounts, quota samples, pending lines, unknown vs zero, replay after source deletion, and parity between fresh processes. The legacy Qt flags remain available during migration. A passing engine fixture alone does not validate an installed package, a real provider session, or a physical Windows tray.
