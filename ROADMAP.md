# AgentMeter roadmap · One engine for every desktop and server

**[0.9.7](https://github.com/Kit3713/AgentMeter/releases/tag/v0.9.7)** · Bring [personalized views](docs/widgets.md), [adaptive forecasts](docs/plan-forecasts.md), [background warnings](docs/security-0.9.7.md) and [optional request controls](docs/agent-access.md) to everyday use. The [verification record](docs/verification-0.9.7.md) separates synthetic checks, native host tests and outstanding release work. Keep plugin, host-registration and signing requirements visible in the gallery.

**[0.9.6](CHANGELOG.md)** · The Mac viewer distinguishes the system identity prompt from leaving the review. Keep testing local and Fleet review, dismissal, screen locking and accessibility under [issue 21](https://github.com/Kit3713/AgentMeter/issues/21).

**[0.9.5](https://github.com/Kit3713/AgentMeter/milestone/4)** · [Security & Privacy](https://github.com/Kit3713/AgentMeter/issues/33) gets its own tab, optional in-memory monitoring and checks for unpinned MCP package references. [Private alerts](docs/private-alerts.md) add human review for local and CLI-only computers via Fleet Connect. The [security project](https://github.com/users/Kit3713/projects/1) continues beyond this release. Live detection still needs separate proof for each platform.

**AI security and privacy** is an ongoing part of AgentMeter. The [security roadmap](TODO-0.9.4.md) and [project board](https://github.com/users/Kit3713/projects/1) track platform observation, private incident review and Fleet delivery across releases.

[Version 0.9.4](CHANGELOG.md) combines [Update Center improvements](docs/verified-updates.md) with [monitoring coverage](docs/behavior-monitoring.md) and an offline behavior test. Version 0.9.4 does not include private alerts or blocking.

[Version 0.9.3](CHANGELOG.md) audits [measurements and charts](docs/measurement-audit.md) across platforms, prefers suitable system power readings and adds [reviewed tool updates](docs/verified-updates.md). The [comparison with other trackers](docs/competitive-research.md) separates tested changes from possible next steps.

[Version 0.9.2](https://github.com/Kit3713/AgentMeter/releases/tag/v0.9.2) brings [Update Center](docs/verified-updates.md), a shorter Diagnostics overview, [AI privacy review](docs/ai-privacy.md) and a refreshed Performance tab. The [privacy research](docs/ai-privacy-research.md) separates observed activity from policy, lists platform limits and prioritizes work that requires new evidence or consent. See [release checks and platform limits](docs/verification-0.9.2.md).

[Version 0.9.1](https://github.com/Kit3713/AgentMeter/releases/tag/v0.9.1) keeps usable power samples during a slow refresh, shows why a reading is unavailable and separates pending measurements when a desktop profile changes. The [power verification report](docs/verification-0.9.1.md) covers the desktop clients, headless CLI and Fleet.

[Version 0.9.0](https://github.com/Kit3713/AgentMeter/releases/tag/v0.9.0) adds personal plan forecasts, quota explanations, daily comparisons, watchdogs, power estimates, developer checks and agent plugins. The [community review](docs/usage-research-0.9.md) explains the use cases. The [release report](docs/verification-0.9.0.md) covers forecast errors, live Fleet checks, accessibility and platform limits. Surprise provider resets remain a research question.

The nine milestones below define the original scope through 0.7.0. The first unified release introduced the shared engine. The 0.8.0 work closes gaps in Fleet drill-down, dashboard comparisons and hardware validation. The [verification guide](docs/verification-0.8.md) maps each exit criterion to its evidence and limitations. [Fleet coverage](docs/fleet-coverage.md) is a continuing requirement for every local feature.

The additional 0.8.0 work groups the dashboard into [seven sections](docs/desktop-guide.md#dashboard-and-command-line), separates [writes, retained space and endurance](docs/storage.md), follows launch chains through compilers, and restores [Claude quota readings](docs/quotas.md) across calendar years.

AgentMeter should answer five questions on one computer or a private fleet. What is running? What resources is it using? What does it cost? What changed or went wrong? What can I safely do about it?

**Priorities** are cross-platform parity, durable history and local inference performance. The 0.6.2 through 0.6.9 headings below describe engineering milestones grouped into [0.7.0](CHANGELOG.md), without separate public builds for each step. See [platform coverage](Desktop/parity.md) for current differences, [measurements](METRICS.md) for definitions and [Fleet](FLEET.md) for connection options.

Read the [implementation and validation notes](docs/engine.md), [Windows field checks](Desktop/windows-verification.md) and [overhead measurements](Tests/benchmark.md). Each milestone below keeps its own exit criteria. A supported adapter can still lack data on a particular machine.

## Architecture and migration

Use a portable Swift library for provider parsing, normalization, session attribution, storage, pricing, quotas, forecasting, diagnostics, queries and fleet policy. Keep proven shared C routines where useful. Each rule has one implementation. Expose a small, versioned C interface for Qt. Keep SwiftUI on macOS and Qt on Windows and Linux. Both render the same query results and command capabilities. Keep native phone companions on a compatible, privacy-limited feed.

OS adapters supply process and device counters, file notifications, trusted SSH execution, discovery, service startup, credentials and tray/widget integration. Describe every reading with units, source, interval, freshness and coverage. Make missing, unsupported, denied, expired, partial and zero distinct. Never add network transfers to physical disk writes, attribute a system GPU reading to a model, or infer a plan limit from a token count.

Migrate one feature end to end at a time. Capture existing behavior in synthetic fixtures, specify the correct result where clients disagree, then switch both clients and remove the old rule. Keep existing settings, archives, scripts and older reporters usable through tested migrations and compatibility adapters. No simultaneous collectors writing competing copies of the same history.

## Release sequence

### v0.6.2 · Establish a reliable baseline

- Verify [idle Codex helpers](https://github.com/Kit3713/AgentMeter/issues/7) and [tray relaunch](https://github.com/Kit3713/AgentMeter/issues/8) on a real Windows desktop. Check one GUI, one collector and a working CLI after relaunch. Verify a real job transitions from idle through busy to complete.
- Capture synthetic account, quota, process, history and local runtime records. Benchmark idle overhead, cold and warm launches, memory, bytes read/written and query latency on each OS. Keep identifiers, private paths and conversations out of fixtures.
- Introduce the portable Swift package and Qt bridge. Use local model timing distributions as the first feature across history, both dashboards and both CLIs.

**Exit** — clean install and upgrade checks pass, shared fixtures agree and remaining hardware limitations are documented. Record real hardware checks separately from CI.

### v0.6.3 · Parity and persistent history

- Move provider ingestion, deduplication, accounting and independent account/plan checks into Swift. Align rolling 15-minute windows, complete clock minutes, time zones, midnight and DST boundaries. Add independent Claude checks where supported and service discovery on supported private networks.
- Share one SQLite schema, incremental cursors and indexed query layer. Support cold starts, partial writes, rotation, offline restarts, retention and bounded backfill. Preview migrations, preserve originals and test recovery from an interrupted upgrade.
- Standardize CLI verbs, filters, JSON schema, units, null handling and exit codes. Retain working aliases. Move queries off the UI thread. Preserve headless use without a display server.

**Exit** — replay the same logs twice on all three desktops, restart, remove source logs in a fixture, then recover identical totals and time ranges from the archive without another full scan.

### v0.6.4 · Execution trees

- Correlate provider turns, sessions, helpers, terminal jobs and child processes with timestamps and process start identities. Preserve cross-provider ancestry and handle reused PIDs, idle helpers, interrupted turns and detached jobs.
- Show direct and inclusive usage, cost, resource load, elapsed and idle time, tools, failures, evidence and confidence. Separate busy, recent, waiting, finished and unknown. Avoid counting child usage twice.

**Exit** — a mixed-provider workload reconciles to its parent totals on every client. Ambiguous events remain visible and unassigned.

### v0.6.5 · Historical analytics

- Support custom time ranges, side-by-side comparisons, hourly and weekday heatmaps, project totals and agent lifetime statistics. Let a user drill from a spike to the machine, provider, account, model and session.
- Show median and tail latency, throughput, sample counts, gaps and coverage. Save filters and dashboards. Provide retention settings and privacy-conscious CSV and JSON exports.

**Exit** — charts, filtered exports and CLI queries agree on boundaries and totals. Explain incomplete periods and distinguish percentile buckets from exact values.

### v0.6.6 · Evidence-based diagnostics

- Extend [fleet diagnostics](FLEET-DIAGNOSTICS.md) with per-host historical baselines. Detect repeated failures, stalled subprocesses, anomalous token use and cache drops, model slowdowns, child-write spikes, memory pressure and unexpected costs.
- Present severity, observations, comparison window, confidence, plausible causes and a specific follow-up. Support acknowledgement, cooldowns and recovery. Compute locally with no model call.

**Exit** — replay known incidents and healthy workloads, measure false positives and suppress unsupported conclusions when evidence is insufficient.

### v0.6.7 · Local AI performance laboratory

- Expand Ollama, LM Studio, llama.cpp and vLLM support. Track runtime and model versions, quantization, context, concurrency, cold starts, queueing, prefill, time to first token, decode, failures, restarts and out-of-memory events where exposed.
- Implement OS and vendor adapters for GPU utilization, VRAM, temperature and power. Separate device, process and confirmed inference measurements. Include energy and operating-cost inputs.
- Compare performance around upgrades only for comparable models, settings and loads on the same host. Surface sample sizes and uncertainty. Require explicit approval for active benchmarks.

**Exit** — an idle model server never implies inference. Validate cold/warm runs, missing counters and a known slowdown, including a machine with no supported GPU.

### v0.6.8 · Financial intelligence

- Version historical price catalogs and overrides. Separate observed billing, API-equivalent estimates, subscriptions, cache effects and projected spend. Support project and task allocation, plan utilization, budgets and alerts.
- Compare providers and local alternatives using configurable electricity and hardware amortization. Disclose assumptions, unpriced records and differences in model capability.

**Exit** — component costs reconcile across all views. Missing rates never become free usage. Shared plans and alternative savings scenarios are counted once.

### v0.6.9 · Fleet reliability and permissions

- Unify local, SSH and shared-folder observations with stable machine IDs, tags, groups, version inventory and per-host timelines. Reconnect with backoff, synchronize missing history and deduplicate across federated routes.
- Support centralized configuration previews, individual device enrollment and revocation, scoped roles and an audit trail. Keep credentials local and separate read-only observers from operators.

**Exit** — test laptop sleep, outages, duplicate paths, clock skew, older reporters, access revocation and recovery. An offline host never looks healthy or contributes stale readings to live totals.

### v0.7.0 · Fully unified engine and controlled management

- Ship one Swift engine used by SwiftUI, Qt and the headless CLI on macOS, Windows and Linux. Remove duplicate parsers, query engines, history, quota and diagnostic policies. Keep platform collectors behind explicit capabilities.
- Deliver optional, narrowly scoped management for authorized machines. Preview configuration and update changes, show targets, require permission, record outcomes and support recovery. Runtime controls require explicit opt-in and supported operations. Observation stays the default.

**Release gate** — run identical workload, migration, query and fleet suites against all three installed packages. Demonstrate matching GUI and CLI results for every supported measurement. Test headless use without Qt GUI dependencies, offline operation, permission denials and a failed management action. Publish remaining OS limitations and overhead measurements. Hold the milestone if a second engine is still required.

## Engineering standards for every release

- Remain free, open source and local-first. Require no AgentMeter account, cloud service, inference call or prompt collection. Preserve standalone and headless operation.
- Split large views into testable features as they move. Version schemas and test backwards compatibility. Use isolated profiles, identical expected results, native screenshots at multiple scales and accessible keyboard controls.
- Compare startup, steady-state CPU, memory, disk traffic and query latency with the baseline on equivalent workloads. Run long-duration tests with large histories and intermittent hosts. Surface AgentMeter's own overhead in Diagnostics.
- Record platform, hardware, workload, sample count and missing measurements with results. Keep hardware-only verification distinct from fixtures. Document failures and regressions before promoting a release.

## Beyond v0.7.0

Use the same engine for larger deployments. Prioritize policy templates, staged updates, longer fleet incident timelines and additional provider adapters based on measured needs. Keep privileged control optional and maintain lightweight single-machine use.
