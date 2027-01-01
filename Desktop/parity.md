# AgentMeter platform coverage

AgentMeter uses the [shared Swift engine](../docs/engine.md) and SQLite archive on every desktop and in the headless clients. Check the installed version with `agentmeter --version`. Older reporters can send fewer fields. A dash means the measurement is missing.

| Task | macOS native | Windows x64 | Linux x86-64 |
|---|---|---|---|
| [Plan forecasts](../docs/plan-forecasts.md) and [day history](../docs/day-history.md) | Local, selected machine and Fleet comparisons | Same | Same |
| [Watchdogs](../docs/watchdog-timers.md) | Desktop, CLI and scoped management | Same | Same |
| [Claude Code and Codex plugins](../docs/agent-plugins.md) | CLI on PATH and a supported client | Same | Same |
| [Power](../docs/power.md) | Battery or estimated system watts | Battery or estimated system watts | Battery or estimated system watts, optional CPU package and service readings |
| [System & drivers](../docs/developer-system.md) | OS build and Metal evidence | Display drivers and OS evidence | Kernel and GPU driver evidence |
| [Privacy & permissions](../docs/ai-privacy.md) | Saved preferences, recorded requests, TCP snapshot, app declarations and Settings | Same activity review, supported MSIX declarations and Win32 metadata | Same activity review, supported Flatpak declarations and service evidence |
| [Update Center](../docs/verified-updates.md) | Signed app or installer review | Unsigned Setup or CLI review | Unsigned AppImage or CLI review |
| [Updates](../docs/verified-updates.md) | Signed installer or app ZIP | Unsigned Setup or CLI ZIP | Unsigned AppImage or CLI archive |
| [Accessibility settings](../ACCESSIBILITY.md) | Five preferences on the viewing computer | Same | Same |
| [Claude and Codex profiles](../docs/installation.md#multiple-accounts) | Separate folders, limits, helper filters, Fleet links | Same | Same |
| Local model API comparison | Local AI, Fleet, desktop panel, CLI | Local AI, Fleet, widget, CLI | Local AI, Fleet, widget, CLI |
| Local comparison periods | Today, 7 days, all recorded | Same | Same |
| Widget periods for this computer | Today, week, month, all | Same | Same |
| Remote API comparison | Fleet, CLI, desktop panel | Fleet, CLI | Fleet, CLI |
| Connect machines | SSH, private folder | Same | Same |
| [Discover names](../docs/discovery.md) on request | Bonjour | Windows DNS-SD | Optional Avahi |
| [Dashboard](../docs/desktop-guide.md#dashboard-and-command-line) | Eight sections and sixteen views | Same | Same |
| [Scoped management](../docs/fleet-management.md) | Controller and approved targets | Same | Same, plus activation of approved headless packages |
| [Fleet tool reports](../docs/fleet-coverage.md) | Selected machine, cached and live, saved views and CSV | Same | Same |
| [Managed diagnostic sample](../docs/fleet-tools.md) | Native CLI | Latest collector reading only | Native CLI |
| [Fleet aggregator and private phone summary](../FLEET.md) | Desktop, CLI | Desktop, CLI | Desktop, CLI |
| Remote setup and hub links | Desktop, CLI | Desktop, CLI | Desktop, CLI |
| Optional watcher | LaunchAgent | Login task | systemd user unit |
| Original Python phone relay sender | Settings, CLI | — | — |
| AI process impact | Direct and child processes | Direct and child processes | Direct and child processes |
| Machine disk counters | disk0 | PhysicalDisk total | Whole device-backed block devices |
| [Space in AI tool folders and build directories](../docs/storage.md) | Local metadata scans | Same | Same |
| [SSD health](../docs/storage-health.md) | IOKit NVMe | Local NVMe devices or reliability counters | NVMe, smartd or temperature only |
| [Foreground disk check](../docs/storage-audit.md) | Process, disk0 and NVMe counters | Completed disk requests where permitted | Eligible cgroup v2 charges and host disk counters |
| Per-process I/O | macOS storage counters | File, network and device transfers | Per-thread storage charges |
| [Writer history](../docs/storage.md#trace-a-write-spike) | Chains, runs, tools, categories, providers, folders, sessions and jobs | Same groups, with unavailable links shown separately | Same |
| [Working directory links](../docs/storage-work-folder.md) | Opt-in per registered folder | Unavailable | Opt-in per registered folder |
| Memory basis | Physical footprint | Working set | RSS |
| [Device readings](../docs/laboratory.md#hardware-coverage) | Supported Apple accelerators | NVIDIA NVML | NVIDIA NVML and AMDGPU |
| Worker GPU readings | Process GPU time where exposed | NVML compute memory if available, often absent on WDDM | NVML compute memory if available |
| [Claude quota data](../docs/quotas.md) | Status line and optional terminal check | Status line, compatible native CLI and pseudoconsole | Status line and optional terminal check |
| Usage history | Indexed SQLite archive | Same | Same |
| Headless client | App's CLI helper | Standalone ZIP | Standalone tarball |
| Menu and widgets | Menu bar and desktop panel | Tray and floating widget | Tray when supported and floating widget |

## Verify an estimate

Connect a dedicated usage folder for a local runtime. A running server alone provides no token counts. Each completed record needs a timestamp, usage and a stable ID. Open **Local AI → Overview** to compare the workload with Claude API list prices. In **Fleet → Machines**, inspect a machine or the remote total. The current machine stays separate. In Qt, choose **Compare local AI savings by machine**. On the Mac expand the savings section. Use the widget for calendar periods, where the week starts on Monday and the month starts on the first.

```sh
agentmeter savings --json
agentmeter savings --fleet --json
agentmeter fleet --by hosts --host studio --details --json
```

The first command uses this machine. The second uses only fresh remote reports with comparison data. Compare `reporting` with `hosts` to check coverage. The third retrieves one cached host including available savings, I/O and usage. Those queries require no model calls.

For each period, `total` counts fresh input, cache reads and output once. `records` counts completed requests. The `longInput`, `longCached`, `longOutput` and `longPrompts` fields are subsets. Apply any high-input multiplier only to records above the threshold. An input of 90,000 new and 10,000 cached tokens stays at the ordinary rate. One more cached token moves that request into the higher tier for Haiku 5.5.

Use `components` to see USD for input, cache reads and output. Their sum gives `cost` for a single model. Each model is a separate alternative for the same tokens. Adding the three estimates would triple-count the workload. Values use the dated built-in catalog in `ratesPerMillion`. Paid-provider estimates use the effective catalog including any overrides. Subscriptions, power, hardware and model quality affect actual savings.

Detailed reporters can include three numeric usage summaries, including an all-recorded bucket. The receiving machine calculates the dollar amounts. No prompt text or API keys are required. The all-recorded period depends on the retained archive or logs. Each host uses its own calendar. Use the same host ID for SSH and a shared folder. A fresh SSH report wins. A fresh folder report takes over when SSH is stale. Distinct host IDs or copied logs may double count usage.

## Diagnose a busy machine

Open **Storage → Live I/O** to compare reads and writes. Use [Storage → Overview](../docs/storage.md) to inspect writer history, allocated space and drive health. Compare direct AI writes and linked child writes with the independent host counters. A compiler can dominate writes even while the launching assistant is waiting. Process counters and device counters have different scopes. Dividing them cannot establish an exact share of SSD writes or drive wear.

In Qt use **Diagnostics → Overview** to check thresholds, missing counters, unreadable logs, agent warnings and stale quotas. Review the largest measured contributor and click a finding to inspect it. A rate needs two samples. A gap, reset or new process can leave a reading unavailable. Shared memory may be counted more than once.

```sh
agentmeter storage --since 7d --json
agentmeter storage writers --since 7d --by chain --labels --json
agentmeter disk --json
agentmeter impact --by provider --sort write --json
agentmeter diagnose --json
```

Use the [shared commands](../docs/engine.md#build-and-inspect) for automation. Legacy Qt flags and platform setup commands can still differ. See [Qt setup](README.md) and the [native CLI guide](../README.md). For a reproducible issue, include the OS, app version, reporter version and a synthetic example. Remove private hostnames, paths, session IDs and logs.
