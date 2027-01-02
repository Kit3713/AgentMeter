# Changelog

## 0.9.7 · Desktop widgets, adaptive forecasts and background alerts

- Follow this computer, a pinned reporter or the Fleet from the desktop panel, menu bar, tray and [optional integrations](docs/widgets.md). Choose between five presets, save up to eight layouts and hide readings for presentations. Provider icons drain clockwise. Percentages and forecast labels have separate display controls.
- Ask for a waiting alert or a notice after sustained activity goes quiet. [Watch for allowance to return](docs/watchdog-timers.md#let-me-know-when-quota-comes-back) using a fresh provider reading.
- See an hourly budget from the first balance, an early estimate with comparable activity, and [personalized forecasts](docs/plan-forecasts.md) as more evidence accumulates. Compare the next seven dates with historical errors.
- Enable [background warnings](docs/private-alerts.md) independently of protected review. A supported watch can keep up to 24 hours of recent categories and five related groups in memory while the collector runs. Existing grants stay unchanged.
- Choose which [CLI and MCP readers](docs/agent-access.md) may request data and optionally record hourly counts. No account names, answers or command text enter the journal.
- Handle time zone aliases that could crash reporting on Linux and keep terminal reads quiet when a Linux service supplies no locale.

[Build checks and remaining limits](docs/verification-0.9.7.md) · [Design research](docs/desktop-widgets-research.md)

## 0.9.6 · Mac identity checks in Private alerts

- Keep a pending owner check alive while the macOS authentication panel has focus. Require a successful check and the original foreground window before using the key. Switching apps, dismissing the panel or losing access still prevents review.
- Keep the selected computer and its authorization bound to the request. Visible details still hide immediately on focus loss. Mac viewers can continue to use 0.9.5 reporters.
- Show a specific, local message when verification fails. The session recipient lasts until AgentMeter quits. [Pairing and recovery](docs/private-alerts.md#desktop-verification) · [Ongoing security verification](https://github.com/Kit3713/AgentMeter/issues/21)

## 0.9.5 · Private alerts and Fleet Connect · January 1, 2027 UTC

- Open [Security & Privacy](docs/security-0.9.5.md) with ⌘8 or Ctrl+8. Compare authorized snapshots. Review broad tool permissions, sensitive logging settings and recognized unpinned MCP references on the first check.
- Opt into a private watch for supported configuration changes. Linux can also observe access at selected locations. Windows requires existing audit coverage and permission. Optional checks for AI-linked listeners and child TCP connections show sample coverage. These signals cannot establish who read a file or whether anything was uploaded.
- Use [Fleet Connect](docs/private-alerts.md) to check a CLI-only reporter. Verify the desktop, compare the two installation IDs and fingerprint, and authorize one recipient for up to 24 hours. Check permission again before opening. Ordinary CLI and plugin output exclude private notices.
- Keep the latest observation per area for up to 15 minutes in memory. A sealed result expires within 90 seconds. Revealed details hide within 45 seconds. Five-minute follow-up can prompt a fresh review.
- Restore the macOS 14 deployment target for the Mac app and CLI and check both before signing. Thanks to [abc3-Mac](https://github.com/Kit3713/AgentMeter/commit/0ab802a42589228d819cc7cad925c0881c53c42d).
- Clarify the difference between missing days and recorded zeroes in [weekday averages](docs/day-history.md). Thanks to [atharvmantri](https://github.com/Kit3713/AgentMeter/pull/34).

See [test results and platform limits](https://github.com/Kit3713/AgentMeter/wiki/Private-alerts-evidence). Monitoring is optional. No blocking or automatic telemetry. Live device profiling, general file attribution and privileged isolation remain on the [security roadmap](TODO-0.9.4.md).

## 0.9.4 · Monitoring coverage and tool updates · January 1, 2027 UTC

See the [security and privacy roadmap](TODO-0.9.4.md) for later milestones and live observation requirements.

- Show monitoring coverage for this computer and selected Fleet reporters, including headless and older installations. Explain when a measurement is a snapshot, unavailable or historical.
- Add [offline behavior tests](docs/behavior-monitoring.md) for device queries, sensitive reads, system changes and unexpected connections. These tests use invented events. Continuous monitoring is still in development.
- Compare Grok CLI against its installed release channel. Check Antigravity CLI for the selected computer’s OS and CPU. Keep the app, IDE and CLI separate.
- [Update Center](docs/verified-updates.md) now explains which tool can update directly and which needs its publisher’s installer. Explicit rechecks can read a signed Antigravity CLI version on a Mac. Windows recognizes supported standalone launchers even when their version is missing.
- Show prompt updater failures and the earliest retry time on this computer and authorized Fleet reporters. Recheck the installed version to see what changed.

## 0.9.3 · Measurement audit and tool updates · December 31, 2026 UTC

- Prefer a [system power reading](docs/power.md) when the OS exposes one. On supported Macs use the same Apple system channel as Stats. Use eligible kernel task energy for the CPU portion of an AI estimate. Keep measured system totals, estimated AI shares and missing time separate.
- Correct CPU denominators, memory labels, process lifetimes, write coverage, device resets and [energy at interval boundaries](docs/audit-power-errors.md). Align the pinned time, line and values on the power graph. Distinguish retained files, process I/O and device wear.
- Reconcile imported usage, rates, local inference timing and daily activity. Use exact quota thresholds and show how long before reset a plan may run out. Refine [personal forecast calculations](docs/audit-quotas.md) and report how they behave on unfamiliar schedules.
- Compare output tokens per joule in [Model lab](docs/laboratory.md) for requests that report both output and energy. See the eligible request count and limits of the comparison. Read the [tracker comparison](docs/competitive-research.md) behind these changes.
- Keep selected machines and time ranges consistent in Fleet. Exclude stale readings from live totals. See the [two-pass audit](docs/measurement-audit.md) for the formulas, independent checks, platform differences and historical limits.
- Detect more installed tools, including Antigravity and Grok, and review 22 public sources in [Update Center](docs/verified-updates.md). Expand the full row. Start supported updates locally or with separate managed permission. Use the publisher's installer for other channels. No existing grant changes.

## 0.9.2 · Diagnostics, app privacy and updates · December 31, 2026 UTC

- Find the most important issues in a shorter [Diagnostics overview](docs/diagnostics.md). Open the related reading, review a driver or copy a redacted summary.
- Check individual publishers or all nine sources in [Update Center](docs/verified-updates.md). Review versions, set aside a release for a day, and resume or remove a verified local download. Third-party tools use publisher guides.
- Open [Privacy & permissions](docs/ai-privacy.md) to compare reported requests, child tools and connections with saved AI settings and OS declarations. A detailed Fleet check requires separate AI privacy access. Existing grants remain unchanged.
- Refresh Performance and desktop navigation. The selected computer keeps its own measurements, trends, power estimates and coverage.
- Publish the Mac’s paired live readings before archive maintenance. Limit time spent polling Claude status files and mark incomplete passes.

## 0.9.1 · Power readings during busy builds · December 30, 2026

- Pair the clocks at the time of resource sampling so a slow activity refresh cannot spoil a valid interval. After a saved gap, publish the next usable power reading without waiting for the usual cache interval.
- Show a missing reading in the dashboard and preserve its age, source and explanation when available in Fleet and the CLI. An unpaired sample contributes neither watts nor energy.
- Reset pending resource windows before a desktop collector opens a different profile. A completed interval from the previous profile cannot enter the new archive or delay its first report.

## 0.9.0 · Plan ahead and follow the work · December 30, 2026 UTC

- See which five-hour or weekly allowance is likely to run out first. [Plan forecasts](docs/plan-forecasts.md) compare recent use with your observed weekdays and hours. The plan flags an earlier limit if you keep working at your current pace. A provider refill or changed reset starts a new estimate. Check the sessions and models active during a change, including gaps in local evidence.
- Compare [dates and weekdays](docs/day-history.md) on a plan, on a selected computer and across Fleet. A measured quiet hour and a missing reading have different meanings.
- Locate verified Claude waits. Run concurrent [watchdogs](docs/watchdog-timers.md) for deadlines, check-ins, inactivity, thresholds or sustained rates. Use desktop notifications or wait for one JSON result in the CLI. The optional [Claude Code and Codex plugins](docs/agent-plugins.md) include eight tools.
- Compare system [power and energy](docs/power.md) with estimates for local runtimes, other AI clients and their children. See the source and observed duration. Set [energy and electricity budgets](docs/finance.md) for local AI.
- See whole-machine memory, CPU and disk activity on a [headless computer](docs/fleet-dashboard.md), including supported Linux services outside the current user’s processes. Switch machines without reusing another computer's readings.
- Inspect [retained storage](docs/storage-folders.md) in Codex worktrees, Git objects, Cursor databases and model files. The inventory leaves files in place.
- Check [tool versions, system limits and driver evidence](docs/developer-system.md). Review an [AgentMeter update](docs/verified-updates.md) before downloading the matching package. Installing it is a separate decision.
- Customize [text size, contrast, motion, chart values and live refresh](ACCESSIBILITY.md) across local and Fleet views.

Read the [five community findings and the checks they inspired](docs/usage-research-0.9.md).

## 0.8.1 · Switch machines and investigate SSD activity · December 30, 2026 UTC

- Switch machines from the sidebar while keeping the current dashboard page. [Fleet](docs/fleet-dashboard.md) groups the machines in one overview. A selected machine supplies its own history, live readings and permissioned details. Offline views identify the last observation.
- Compare the drive's lifetime endurance estimate with its first comparable saved reading. See the range implied by counter rounding, observed daily writes once enough history exists, spare capacity and warning details. [Drive health](docs/storage-health.md) applies to the entire device.
- See where space grew even when a cleanup hid a later spike. [Build folders](docs/storage-folders.md) can continue large inventories and distinguish compiler caches, dependencies and products retained from the period. APFS can report private allocation separately.
- Open **AI tool folders → Details → Explore writers** to inspect the time between two scans. The new `storage writers --whole-samples` option leaves out readings crossing the opening scan. Coverage uses the full comparison window. Windows withholds home usage when capacity and free space refer to different scopes.
- Inspect missed process endpoints, improved short-lived Mac audit coverage, Linux thread accounting and Windows disk-event attribution. The [platform notes](docs/storage.md#compare-disk-and-process-bytes) explain the limits of each measurement.
- Reuse an eligible recent collector observation for direct one-shot Fleet reports. The original timestamp and coverage travel with it. Headless reporters without a matching pair can still take a new sample.
- Continue from remote setup to a separate viewing connection. The handoff carries the platform and leaves the reporting login for the user to choose. Managed previews verify the selected installation. Version 0.8.0 controllers and reporters retain their existing report formats.

## 0.8.0 · Storage, build activity and managed tools · December 29, 2026 UTC

- Follow an AI tool into a shell, build system and compiler in [Storage](docs/storage.md). Compare direct and child writes, inspect repeated launches, filter a spike by tool or run, and check the reporting coverage. Older archives retain the totals they recorded.
- Compare process activity with [disk checks](docs/storage-audit.md), changes in [allocated space](docs/storage-folders.md) and [SSD endurance](docs/storage-health.md). Windows distinguishes ordinary transfers from completed disk requests. Linux verifies eligible process groups. Drive wear applies to the entire device.
- See the largest increase between complete tool scans. Opt into project and cache measurements, scan schedules or a weekly write budget. Scans leave files in place.
- Move among seven [dashboard sections](docs/desktop-guide.md#dashboard-and-command-line) and use a [managed machine](docs/fleet-tools-ui.md) on SwiftUI or Qt. Inspect headless history, follow a model, session or helper, save views and export selected readings. See the [CLI catalog](docs/fleet-coverage.md) for access requirements.
- Review the target, permission and recovery options before [Fleet operations](docs/fleet-management.md). Remote sampling needs explicit consent. Sensitive reports and changes have separate grants. Older reporters remain usable for ordinary observations.
- Restore weekly [Claude](docs/quotas.md) limits when a reset includes a year. Include the [trusted folder fix](https://github.com/Kit3713/AgentMeter/commit/60095c6d5a5b1666303819da4e40c52ad3295a69) on macOS and Linux. Explicit profiles retain their own settings.
- Share session filtering between the desktops and add checks for cost components, slowdowns, missing devices, wake, interrupted updates and Fleet recovery. See the [roadmap verification guide](docs/verification-0.8.md).

## 0.7.0 · One engine across desktops and servers · December 27, 2026 UTC

- Open **Workspace** on Mac, Windows or Linux. The native SwiftUI app, Qt dashboard and headless clients use the [same Swift engine](docs/engine.md). Existing Qt command aliases remain available.
- Keep [indexed history](docs/history.md) across restarts and offline sources. Preview migrations, back up before schema changes and apply retention deliberately. The first import can take several passes.
- Follow a turn through [helpers and child processes](docs/execution.md). Compare periods, drill into a spike and export filtered [analytics](docs/analytics.md) as CSV or JSON. Check [incidents](docs/diagnostics.md) for evidence and next steps.
- Compare [local model performance](docs/laboratory.md) using matched workloads and sample counts. Unknown cached prefill stays unknown. Device counters and model timing have separate sources.
- Inspect [quota windows](docs/quotas.md) independently. Separate observed bills, estimates, subscriptions and local operating assumptions in [Finance](docs/finance.md).
- Review machine versions, routes, gaps and access in [Fleet management](docs/fleet-management.md). Observation is the default. Scoped changes need explicit grants, previews and approval. Runtime control and package activation have additional platform limits.
- Improve Windows idle helper detection and tray relaunch. See [physical checks](Desktop/windows-verification.md), [platform coverage](Desktop/parity.md) and [overhead measurements](Tests/benchmark.md).

### Maintenance and companion source changes since 0.6.1

- Explore a sample fleet offline on iOS and Android. No account or server is required for the preview.
- Prepare independent test builds without changing the original mobile app identities. The CI build produces unsigned Android files only.
- Release file handles after reading reports in the optional Python relay. Add a Windows process-tree regression check for idle Codex helpers.

## 0.6.1 · Multiple accounts and fleet diagnostics · December 26, 2026

- [Fleet diagnostics and management](FLEET-DIAGNOSTICS.md) flag changes in AI CPU, runtime CPU, memory and write rate. Inspect the two sample windows in Fleet or use `agentmeter fleet --by diagnostics --details --json`.
- Pause and resume polling for a registered connection while preserving its history. Refresh the relevant route from a finding. Separate folder controls from SSH actions on narrow Qt windows.
- Read timestamped LM Studio v1 summaries. Distinguish mean reported speed from timed decode and count only uncached input for newly imported Ollama prefill timings.
- Track Claude and Codex profiles independently in the native and Qt dashboards and CLIs. Include optional model breakdowns and separate quota windows. Link the same plan across hosts for one balance in Fleet and the phone feed.
- Inspect usage and estimated costs per Claude helper, distinguish Codex runs by their working folder and wait for fresh quota readings with `agentmeter wait`.
- Show the iPhone app and what the phone companions do in the README.
- Reopen the Mac desktop panel on the display where you left it. If that display is disconnected, show the panel on the main one and move it back when the display returns.

## 0.6.0 · Private fleet aggregation (included in 0.6.1)

- Configure a named desktop or headless aggregator from any desktop or CLI. Preview per-user setup over an existing trusted SSH connection.
- Link read-only fleets without re-exporting another aggregator’s machines. Count identical labels once and drop expired readings from totals.
- Connect a phone to one private HTTPS address. View machine activity, last-seen times, incomplete coverage and savings while a laptop sleeps.
- Add iPhone and Android companion apps in [Phone](Phone/README.md).
- Send the Mac's readings to a private phone feed from Settings or `agentmeter phone`. Off by default. Session titles are left out unless included.
- Leave idle sessions opened by the Claude desktop app on Mac out of the active agent estimate.

## 0.5.0 · Fleet, local AI savings and disk diagnostics

- Inspect the local machine, SSH peers and shared-folder reports in Fleet. Count one fresh report per host label and fall back to shared data if SSH expires.
- Compare local AI usage with Opus, Sonnet and Haiku API prices by machine and across fresh remote hosts. Inspect input, cache reads, output, requests, long prompts and dollar components. Compare today, seven days and all recorded traffic, with calendar week and month totals in local widgets.
- Inspect direct and child process I/O alongside host disk counters on Windows and Linux. Windows process transfers can include network and device traffic. Diagnose high CPU, memory and writes, missing measurements and agent warnings.
- Configure a Qt local log folder without a GUI. Query `savings --fleet --json`, `disk --json`, `impact --by provider --sort write --json` and `diagnose --json`. See [supported features and measurement limits](Desktop/parity.md).

## 0.4.9 · Custom dashboards and usage detail

- Choose the four Agents cards, chart visibility, accent and card density on macOS, Windows and Linux. Preview the desktop widget with a grid, list or compact layout.
- Set tray readings independently, select a live percentage or a dial in Qt, or use rings, the dial, pulse or text on the Mac.
- Keep both quota windows visible at narrow widths. Show usage and remaining percentages, optional-token coverage, the API estimate and pricing coverage in Qt. History cards follow the provider, time range and chart selection.
- Verify controls with isolated settings, synthetic usage and a reset test. Display choices do not change how tokens are collected.

## 0.4.8 · Dashboard reliability and Fleet

- Restore a running dashboard on relaunch. Keep one collector per login and bring the existing Mac window forward.
- Keep Codex visible even when no token logs have arrived. Exclude idle desktop helpers from the active estimate. Respect CODEX_HOME and CLAUDE_CONFIG_DIR. Inspect earlier activity under **All sessions today**.
- Use the same default Agents cards on both desktops. Show recognizable byte units, visible checkboxes, persistent navigation shortcuts, a Day heading and compact cards. Use the segmented activity dial across platforms.
- Poll SSH reporters from Windows and Linux, configure a headless Qt hub and filter its cached metrics. Windows compares process owners so SSH can observe the same user's desktop activity.
- The first seven Windows reports are tracked in GitHub issues #4 through #10.

## 0.4.7 · Direct Fleet connections

- Add a Windows computer, Mac or Linux inference server from the Mac Fleet page using an existing trusted SSH connection. Choose whether to share model names.
- Poll connected computers while the dashboard runs, keep an hour of local resource samples and show the same host reports in the CLI and desktop panel.
- Prefer the open Qt dashboard’s aggregate counters for one-shot Fleet reports. Fall back to local measurements when it is unavailable.

- Set up trusted connections from the native CLI. Filter cached usage, models, agents, quota windows and process measurements without making another SSH call.
- Run a headless Swift hub or deploy a standalone Qt reporter without a graphical session on Windows and Linux.

## 0.4.6 · Fleet history and local inference

- Configure Claude Code subscription reporting from Qt Settings or Quotas, preserve existing integrations and check fresh receipts with `--claude-connection status`.
- Adapt the Qt sidebar, cards and session name column to compact displays and capture native Windows screenshots at three display scales.

- Use `--history` with a reporter to include up to one hour of CPU, memory, write rate and runtime CPU samples. The option is off by default.
- See per-model prefill and decode rates for recent local usage with timing evidence.
- Import Cohere token records, reconcilable Amazon Bedrock counts and llama.cpp timing fields. See [accepted records](METRICS.md#additional-usage-formats).
- Capture synthetic Qt screenshots on Windows, Linux and Mac as separate test artifacts.

## 0.4.5 · Investigate active agents

- Open the Qt app directly on Agents. Select providers in the sidebar, see live CPU beside token traffic, and switch between focused column sets.
- Filter running and recent sessions or inspect flagged responses, long runs and sharp cache drops in both dashboards and CLIs.
- Keep quiet sessions with review signals separate from active estimates. Match Codex turn IDs before applying a delayed completion.
- See [agent review](METRICS.md#agent-review) for thresholds and caveats.

## 0.4.4 · Compare models side by side

- In Models, expand a row and use **Compare with** to compare two groups in the same interval. Both desktops and CLIs use the same calculation for each of eight measurements.
- Inspect reporting counts alongside cost, time to first token, turn duration and limit stops. Missing values stay unavailable.
- Inspect P90 and P99 ranges alongside the median, P95 and exact extremes.
- Reject ambiguous Antigravity quota rows and counts without an explicit percent sign.
- See the [comparison guide](METRICS.md#compare-two-models) for CLI examples and sample definitions.

## 0.4.3 · Investigate a resource spike

- Select a resource sample and inspect the associated processes. Recent snapshots stay in memory. The native app also shows model activity recorded during the interval.
- Explore AI process trees in both desktops and CLIs. Search macOS sessions by PID, job, tool or subagent.
- Compare the busiest reporting machines and see how many hosts supplied each counter. Request a compact fleet summary.
- Speed up native token and throughput queries by skipping historical session resolution when unnecessary. Add version checks, native helper diagnostics and compact Qt queries.

## 0.4.2 · Model insights and measurement accuracy

- Inspect per-model distributions of record sizes, token volume and timing in both dashboards and CLIs.
- Compare recorded output per second with measured local decode and prefill throughput.
- Count reported stop categories, tool calls, audio and prediction tokens, Gemini tool prompts and Anthropic feed cache usage.
- Split long inputs into finer ranges up to 1M tokens. Start all-time throughput at each model’s first recorded minute.
- Keep chart selections inside the chosen time interval and size the Qt Today chart to the local day.
- Merge Claude tool IDs across response fragments, detect replaced logs, and separate explicit API sessions in Qt.
- Reduce double counting of active children, completed turns and passive inference. Preserve measured CPU time when local samples have gaps.
- Count token-only hosts in Fleet, reject duplicate tools and filter unsupported Qt report fields.
- See [measurement definitions and coverage](METRICS.md#model-profiles) before interpreting the new readings.

## 0.4.1 · Downloadable Qt desktops

- Add a per-user Windows x64 installer with Start menu shortcut and CLI.
- Add a Linux x86-64 AppImage for X11 and XWayland, with headless CLI support.
- Run the packaged apps in CI and check Qt platform plugins, SQLite, IPC and command-line queries.
- Keep the native Apple silicon app and its CLI at the same release version.

## 0.4.0 · Fleet, provider dashboards and shared desktop metrics

- Edit the offline token price catalog, add model IDs and restore defaults from Mac Settings or Qt Customize.
- Compare standard API token costs and coverage for each provider, model, session and range.
- Estimate concurrent agents by tool, track nested CLI launches and separate verified Claude shell jobs on Mac.
- Aggregate detailed runner snapshots from private folders, including shares mounted over Tailscale. Add optional model reporting and Mac Bonjour discovery.
- Recover Claude Ultra after long startup output and allow additional time for limit checks on busy Macs.

- Open provider pages inside the dashboard. Compare models, sessions, daily trends and live agents. Quotas adds combined usage and comparisons against a selected reference.
- Show detected Grok and additional account cards even before the first token record.
- Share process roles, Apple GPU sampling, quota rules and metric calculations across Swift and Qt. Separate whole-device activity, linked graphics and named local workers.

- Add a Qt desktop target and CLI for Windows, Linux and macOS, with customizable tray and panel, historical queries, usage charts, agent status and machine counters.
- Add configurable Mac menu bar readings, model filters, interval selection, usage ranks, provider details and session trends.
- Include a cross-platform build matrix and shared provider fixture checks.


### Also included from the 0.3.2 development builds

- Optional desktop panel with limits, active agents, estimated API cost of local usage and machine reports. Off until enabled in Settings. It can save itself as a PNG.
- The panel can show live local model speeds from an optional AI speed monitor address, and prices local usage for today, this week, this month and all time.
- Antigravity usage now includes the desktop app as well as the `agy` CLI.

- Show plan-specific unlimited five-hour windows separately from missing readings. Check sign-in during setup and inspect the last five hours of local token usage.
- Read Claude Code, Codex and Antigravity limits automatically. Separate five-hour and weekly balances in the sidebar and keep an independent timestamp for each Claude window.
- Prevent overlapping collectors and recover recent open Codex turns at startup.
- Catch growth in recent JSONL logs even when file events are missed. Separate busy signals from recent activity and show recent Claude subagents under their parent.
- Inspect used and remaining quota by window, source, freshness and reset. Query `agentmeter quotas --json` and `agentmeter agents --json` from scripts.
- Compare peak input, output and uncached event times under History → Peaks. Optional start at login keeps monitoring available across sign-ins.

- Compare local tokens at Claude API rates in Local AI → This Mac or with `agentmeter savings --json`. Thanks to [@abc3-Mac](https://github.com/abc3-Mac) for [#3](https://github.com/Kit3713/AgentMeter/pull/3).
- Inspect pricing assumptions and token categories. Each completed record determines the Haiku prompt tier. Empty logs show a waiting state. One database query covers all three periods.

## 0.3.1 · Task Manager for AI

The consolidated Mac app and portable reporting tools continue the public release line.

- Faster import, Claude Code session titles and parent grouping for subagent records.
- Optional machine token totals with `report --tokens`. Thanks to [@abc3-Mac](https://github.com/abc3-Mac) for these contributions.

- Native Dock and menu bar integration, keyboard shortcuts and a primary dashboard window.
- Local usage history with provider, account, model, session and date filters. Compare token mix, efficiency, reporting coverage and peak records.
- Expandable token composition, Mac GPU charts and measured GPU time estimates for linked processes.
- Live process CPU, memory and disk activity with parent attribution, freeze controls and local runtime charts.
- Subscription connection guidance and a Claude Code status check independent of token usage.
- Filtered CLI reports, optional Mac and Linux machine summaries and a shared-folder view.
- Apple silicon installer and ZIP with a file allowlist, fresh-profile tests and SHA-256 checksums.
