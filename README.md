# AgentMeter · Task manager for AI coding agents

[![AgentMeter demo showing token traffic, CPU and memory for Claude Code, Codex and Antigravity](docs/images/agentmeter.png)](https://kit3713.github.io/AgentMeter/)

**Which agent started the build filling my disk?** Follow the compiler back to the agent that launched it. See how much it wrote, how much space is still occupied and whether your plan is likely to run out before the build finishes.

AgentMeter is a free, MIT-licensed desktop app and CLI for **macOS, Windows and Linux**. It reads local records from tools including Claude Code, Codex and Antigravity. Compare token use, estimated costs, CPU, memory and power across coding agents and local LLMs. [Fleet](FLEET.md) lets you switch computers, including headless servers.

**[Download AgentMeter](#windows-linux-and-macos-downloads)** · [Trace a build](#trace-a-build) · [How we measure](docs/measurement-audit.md) · [Website](https://kit3713.github.io/AgentMeter/) · [Discussions](https://github.com/Kit3713/AgentMeter/discussions)

[![macOS, Windows and Linux checks](https://github.com/Kit3713/AgentMeter/actions/workflows/check.yml/badge.svg)](https://github.com/Kit3713/AgentMeter/actions/workflows/check.yml)
[![Latest release](https://img.shields.io/github/v/release/Kit3713/AgentMeter)](https://github.com/Kit3713/AgentMeter/releases/latest)
[![MIT license](https://img.shields.io/badge/license-MIT-4cd6c2)](LICENSE)

## Try one reading

With the [CLI on your PATH](#windows-linux-and-macos-downloads), run these on any supported OS. The first command ranks active AI-linked processes by writes. The second identifies the source of the system power reading and estimates the AI share. Neither command starts a background collector or calls a model.

```sh
agentmeter impact --sample --sort write --limit 5
agentmeter power --sample
```

To try the CLI from source on macOS or Linux, install a [Swift toolchain](https://www.swift.org/install/) and the SQLite development headers, then run the following.

```sh
git clone --depth 1 https://github.com/Kit3713/AgentMeter.git
cd AgentMeter
swift run agentmeter impact --sample --sort write --limit 5
```

**[New in 0.9.3](CHANGELOG.md)** · Read the [two-pass measurement audit](docs/measurement-audit.md), check [system watts and estimated AI shares](docs/power.md), and review supported local or managed tool updates in [Update Center](docs/verified-updates.md). See [what other trackers do well](docs/competitive-research.md) and which comparisons still need evidence.

**Get involved** · [Report an incorrect reading](https://github.com/Kit3713/AgentMeter/issues/new?template=measurement.md) · [Contribute](CONTRIBUTING.md) · [Roadmap](ROADMAP.md) · [Support](SUPPORT.md) · [Accessibility](ACCESSIBILITY.md) · [Community guidelines](CODE_OF_CONDUCT.md) · [Private reports](SECURITY.md)

Maintained by [@Kit3713](https://github.com/Kit3713) and [@abc3-Mac](https://github.com/abc3-Mac). See also [phone apps](#phone-apps), [private Fleet setup](FLEET.md), [platform coverage](Desktop/parity.md) and [website source](website/README.md).

## What to check before the next build

- **Will my plan last?** Choose a plan to compare [recent pace and your usual week](docs/plan-forecasts.md). See which window could interrupt the build first. Open **History & changes** to see which models and sessions were active between two readings.
- **What needs attention?** Look for verified Claude waits or create [watchdog timers](docs/watchdog-timers.md) in the app, CLI or [Claude Code and Codex plugins](docs/agent-plugins.md).
- **Where did the work happen?** Choose a machine in the sidebar. [Day history](docs/day-history.md) compares dates and weekdays on that computer or across Fleet. [Headless reporters](docs/fleet-dashboard.md) can show host load and supported AI services even when the reporting user has no active agent.
- **What did the build leave behind?** Compare [retained files](docs/storage-folders.md) with writes by compilers and other children. Check [estimated power](docs/power.md), covered energy and a [monthly energy budget](docs/finance.md).
- **What did an AI app do?** Open [Privacy & permissions](docs/ai-privacy.md) under Diagnostics. Compare recorded requests and child processes with saved settings and OS permissions. Read [what the evidence can tell you](docs/ai-privacy-research.md).
- **Is this environment current?** Check [System & drivers](docs/developer-system.md), compare installed versions in [Update Center](docs/verified-updates.md) and review the matching package.

Read the [community research behind 0.9.0](docs/usage-research-0.9.md), the [0.9.1 power checks on three platforms](docs/verification-0.9.1.md) and the [Fleet connection evaluation](docs/fleet-transport-research.md).

## Windows, Linux and macOS downloads

See the [platform checklist](Desktop/parity.md) and [Qt desktop guide](Desktop/README.md) for system requirements and available measurements. The Windows and Linux downloads include the Swift and Qt runtimes. No developer tools are required.

| Platform | v0.9.3 download | Launch |
|---|---|---|
| Windows x64 | [Setup EXE](https://github.com/Kit3713/AgentMeter/releases/download/v0.9.3/AgentMeter-0.9.3-Windows-x64-Setup.exe) | Choose **Quit** from the AgentMeter tray icon, install for your account and open AgentMeter from Start. The EXE is unsigned. |
| Linux x86-64 | [AppImage](https://github.com/Kit3713/AgentMeter/releases/download/v0.9.3/AgentMeter-0.9.3-Linux-x86_64.AppImage) | The AppImage is unsigned. Mark executable and launch on X11 or XWayland. See [Linux requirements](Desktop/README.md#run-a-packaged-build). |
| Apple silicon | [Installer](https://github.com/Kit3713/AgentMeter/releases/download/v0.9.3/AgentMeter-0.9.3-macOS-arm64.pkg) or [app ZIP](https://github.com/Kit3713/AgentMeter/releases/download/v0.9.3/AgentMeter-0.9.3-macOS-arm64.zip) | On macOS 14 or later, use the notarized installer or move the notarized app to Applications. |
| Headless servers | [Windows x64 ZIP](https://github.com/Kit3713/AgentMeter/releases/download/v0.9.3/AgentMeter-0.9.3-Windows-x64-CLI.zip) or [Linux x86-64 tarball](https://github.com/Kit3713/AgentMeter/releases/download/v0.9.3/AgentMeter-0.9.3-Linux-x86_64-CLI.tar.gz) | Extract the whole folder and put the launcher directory on your PATH. Run `agentmeter --help`. |
| Claude Code and Codex | [Agent plugins ZIP](https://github.com/Kit3713/AgentMeter/releases/download/v0.9.3/AgentMeter-0.9.3-Agent-Plugins.zip) | Install the CLI first. Follow the [plugin setup and removal guide](docs/agent-plugins.md). |

Verify downloads against [SHA256SUMS](https://github.com/Kit3713/AgentMeter/releases/download/v0.9.3/SHA256SUMS). See [release checks and limitations](Desktop/README.md#release-checks) and [Windows fixes and retest steps](Desktop/windows-verification.md).

![Windows Agents dashboard showing provider limits, activity charts and sessions](Desktop/screenshots/windows-agents.png)

*Windows dashboard with synthetic test data. Select a provider to inspect its models, sessions and daily usage.*

### Connect Claude Code on Windows and Linux

Open **Usage → Quotas → Connect usage… → Connect Claude quotas**, then use your signed-in Claude Code terminal normally. AgentMeter preserves existing status lines and shows whether Claude has sent fresh limits. A token count from Claude Desktop alone does not confirm a subscription report. [Setup details](Desktop/README.md)

## Trace a build

In the [synthetic build test](Tests/storage.py), a coding agent writes 24 GB and its compiler writes 1,176 GB across eight builds. The child accounts for 98% of the observed 1,200 GB. Only 24 minutes were observed that day. This cannot tell you how many files survived, how many bytes reached flash, or what happened during the missing hours.

To investigate a change in space, use **Storage → AI tool folders → Details → Explore writers**. This selects complete samples between the two inventory scans.

In **Storage → Overview**, select a spike, open **Explore** and group by **Process chain**. Choose **Show runs** to distinguish a single large build from repeated builds. Use **Build folders** to measure space before and after a build. Files that get overwritten can cause heavy writes with little change in disk usage.

```sh
agentmeter storage --since 7d --compact --json
agentmeter storage writers --since 7d --by chain --labels --json
agentmeter manage inspect studio storage writers --since 7d --by chain --source cached --json
```

Use `--labels` to see tool names privately on this computer. Omit it before sharing output. Replace `studio` with an enrolled alias. The last command reads a previously authorized report. [Request a live report](docs/storage.md#inspect-a-managed-machine) when you need current data. Check the report's coverage before comparing it with [disk activity](docs/storage-audit.md) or [drive health](docs/storage-health.md).

<details>
<summary>View a sample Storage report</summary>

![Sample report comparing host writes, tool folder growth, compiler activity and drive health](Desktop/screenshots/windows-storage.png)

*The same synthetic workload runs across clients. Windows process transfers can include network traffic. A short disk check can separately measure completed disk requests.*

</details>

## Explore a model

Select **Compare with** to see two models over the same interval. Check reporting counts for each measurement. [Compare models in the dashboard or CLI](METRICS.md#compare-two-models).

Open a provider in the sidebar and select **Models**. Choose a model to compare request sizes, cache reads, output and latency. Switch between record counts and token volume to spot costly long inputs. The [measurement guide](METRICS.md#model-profiles) explains how to interpret output per second, reporting coverage and local inference speed.

## Dashboard and command line

Use the same commands on all three platforms. With the dashboard closed, check `agentmeter index preview --json` and run `agentmeter index update --json` to import new records. See [archive migration, backups and recovery](docs/history.md) before changing retention.

Press ⌘1 through ⌘7 on Mac or Ctrl+1 through Ctrl+7 on Windows and Linux. Each shortcut opens the first view in that section. Move between views with `⌘⇧[` and `⌘⇧]` on Mac or `Ctrl+Shift+[` and `Ctrl+Shift+]` in Qt.

| Key | Section | Views | Terminal example |
|---|---|---|---|
| 1 | Activity | Agents, [Execution tree](docs/execution.md), [Day history](docs/day-history.md), [Timers](docs/watchdog-timers.md) | `agentmeter days --days 28 --json` |
| 2 | Usage | History, [Analytics](docs/analytics.md), [Quotas](docs/quotas.md), [Costs](docs/finance.md) | `agentmeter analytics --since 7d --by day --compare --heatmap --json` |
| 3 | Performance | Performance, [Power](docs/power.md) | `agentmeter power --since 1h --json` |
| 4 | [Storage](docs/storage.md) | Overview, Live I/O | `agentmeter storage --since 7d --json` |
| 5 | Local AI | Overview, [Model lab](docs/laboratory.md) | `agentmeter lab --since 24h --details --json` |
| 6 | Fleet | [All machines](docs/fleet-dashboard.md), [Connections](FLEET.md), [Management](docs/fleet-management.md) | `agentmeter manage list --dashboard --json` |
| 7 | Diagnostics | [Overview and incidents](docs/diagnostics.md), [Privacy](docs/ai-privacy.md), [Update Center](docs/verified-updates.md), [System & drivers](docs/developer-system.md) | `agentmeter doctor --privacy` |

The examples below use the native macOS app. For Qt, see [Windows and Linux CLI examples](Desktop/README.md#agent-queries) and [platform differences](Desktop/README.md#platform-differences).

| What are you trying to find? | Dashboard | Terminal |
|---|---|---|
| Which tool is slowing down my Mac? | Performance → Tools → Freeze | `agentmeter brief` |
| Which jobs are running beneath an AI client? | Performance → Tree → select a row | `agentmeter impact --tree --limit 30 --json` |
| What was happening at a CPU peak? | Performance → click a sample | `agentmeter impact --since 1h --json` then `agentmeter impact --at UNIX --json` |
| Which host has the highest AI write rate? | Fleet → Machines → Connections → Highest AI write rate | `agentmeter machines --compact` |
| Which session used the most new tokens? | Activity → Agents → 15m uncached | `agentmeter query --since 15m --by session --metric uncached --limit 3` |
| What is a local model server using? | Local AI → Overview | `agentmeter impact --scope local --by provider` |
| What would local tokens cost at API rates? | Local AI → Overview | `agentmeter savings` |
| What would paid usage cost at API rates? | Usage → History → Cost | `agentmeter query --by provider-model --details --json` |
| What is happening on my other machines? | Fleet → Machines | `agentmeter machines --json` |
| How much is billed or estimated? | Usage → Costs | `agentmeter finance --by provider --json` |

On macOS, click a point in **Performance** or **Storage → Live I/O** to inspect its measurements and the three models with the most recorded tokens during that interval. The latest 60 process snapshots received by the dashboard stay in memory. Older samples have aggregate data only. A matching time does not prove that a model caused a CPU or disk spike. [Read about attribution and CLI filters](METRICS.md#investigating-a-spike).

**Usage sources** include Codex, Claude Code, Antigravity, Grok and compatible JSONL records. **Runtime detection** is independent of provider quotas and token logs.

Open **Settings → Appearance** on any desktop. Pick four Agents metrics, choose which charts to show, change accent and spacing, and preview the widget in Grid, List or Compact layouts. Reset appearance leaves saved connections, prices and usage alone. On Windows and Linux, **Widget and tray** configures four readings per surface and a dial or live percentage icon. The available tray depends on the desktop.

**Activity → Agents** distinguishes busy sessions, terminal jobs and recent subagents. An estimate can include overlapping signals and is not a process count. **Usage → Quotas** combines usage, pace, forecast and API-equivalent cost. Choose a provider for its own numbers. Missing quota reports stay unknown. Both dashboards can include linked child processes in CPU, memory and I/O. A platform that cannot measure a counter can show a dash. Qt live traffic uses today’s index, so a full prior hour may be unavailable near midnight. The native Mac chart spans 24 hours.

On macOS, customize **Settings → Menu bar & widgets**. Select the providers, ring limit, two menu readings and four desktop readings. Right-click the menu bar for the full list. The collector keeps running when you hide a ring. Enable the desktop panel to see its widgets.

**Settings → API prices** lists offline text token rates. Choose a model to edit its input, cached input, output, cache-write rates and long-input thresholds. Add a custom model ID or restore its default. Reopen AgentMeter and any long-running reporters to recalculate. New CLI queries read changes immediately. Run `agentmeter prices --json` to inspect the catalog. Qt uses **Settings → Sources and pricing → API prices…** and `--prices`.

In **Usage → History**, choose the scope and model. Choose a measure in **Chart & rank**, hover for exact values and select a bar to inspect just that time interval. **Full range** returns to the original dates. Switch between Providers, Accounts, Models, Sessions and Days. Expand a row to see field coverage. **Pace** compares occupied clock minutes, busiest minutes and gaps. **Mix** compares input, output, reasoning and cache creation. The [measurement notes](METRICS.md) describe units and missing fields.

In **Activity → Agents**, select a session to see the evidence for its state, elapsed busy time if known, a 30-minute chart and model mix over the latest 15 minutes. A context capacity describes the model limit, not a measure of current occupancy. Process IDs are shown only when a matching Claude status supplied a live PID.

<a id="get-started"></a>

## Get started on macOS

The Mac app requires Apple silicon and macOS 14 or newer. [Open the latest release](https://github.com/Kit3713/AgentMeter/releases/latest) and read the signing status for that version. Quit any previous copy of AgentMeter before updating.

- **Installer** — The PKG puts AgentMeter.app in /Applications. Open the app once from Applications to review data sources.
- **Manual installation** — Expand the ZIP and move AgentMeter.app to ~/Applications. When updating, keep the same location so your CLI link still works.
- **Verify downloads** — Compare the file’s SHA-256 digest with SHA256SUMS. For a single downloaded file, run `shasum -a 256` followed by the filename. If macOS blocks an unnotarized build, use the reviewed source build below. Leave Gatekeeper enabled.

### Build from source

```sh
git clone --depth 1 https://github.com/Kit3713/AgentMeter.git
cd AgentMeter
bash test.sh
bash build.sh
mkdir -p ~/Applications
ditto AgentMeter.app ~/Applications/AgentMeter.app
open ~/Applications/AgentMeter.app
```

Use a recent Xcode or Swift command-line toolchain with the macOS SDK. No third-party packages. Quit AgentMeter before replacing an existing build. On startup it links its helper at `~/.local/bin/agentmeter` if the name is free. Put that folder on PATH or call the helper directly with `"$HOME/.local/bin/agentmeter" -q`. Diagnostics checks the link.

## Set up your sources

Every installation starts with the current user’s folders. No shared login, API key, usage database or maintainer configuration is included. Use the provider’s own app to sign in. If a source is missing, run it once, then reopen AgentMeter. On a new Mac, open **Diagnostics → Overview** for source status.

**Explore one provider.** Hover over a sidebar row to see fresh input, cache reads, output, busy sessions and subscription windows. Click anywhere on the row, including the ring, to open Models, Sessions, Daily or Live agents inside the dashboard. Use the model and date controls to narrow a chart, then click a bar or expand a row. The back arrow returns to your previous dashboard filters. The ring shows the lowest remaining percentage among fresh windows. A dash means unavailable.

### Multiple accounts

Use a dedicated Claude Code configuration directory or Codex home for each login. Register the existing logs in **Manage sources and accounts** on Mac or **Settings → Sources and pricing → Manage Claude and Codex accounts** on Qt. Reopen the dashboard after changes. AgentMeter reads the selected folders without signing in or switching accounts. If two logins share one folder, their usage appears together. Older records cannot be reliably assigned to individual logins in that folder.

The same setup works from a terminal. Replace the example folders with your own. The commands return stable local keys that also work in place of the labels below.

```sh
agentmeter accounts add claude Work "$HOME/.claude-work/projects"
agentmeter accounts add codex Studio "$HOME/.codex-studio/sessions"
agentmeter accounts --account Work --models --json
agentmeter accounts --provider claude --scan --json
agentmeter helpers --account Work --json
agentmeter wait --account Work --window 7d --below 50 --timeout 600 --json
```

The default query uses recent dashboard data and Claude receipts. Use `--scan` for a fresh read of today's logs on a headless machine. Missing limits stay unknown. A wait succeeds only on a fresh numeric **used** percentage strictly below the threshold. A timeout exits with code 3. Claude helper usage already counts toward the parent session.

On macOS, enable independent CLI checks in Settings. Qt reads Codex log windows and can check signed-in Codex homes. For Claude, connect each profile’s status line separately in the app. On Qt you can also run `agentmeter --claude-connection connect --account Work`. The manual status line command is `agentmeter statusline --account KEY`. Keep an existing custom status line intact. A profile needs an eligible Claude Code response to supply a receipt.

**One subscription on several computers**. Run `agentmeter accounts link Work` on one host and use its code with `agentmeter accounts link Work CODE` on the other. Link only profiles sharing the same subscription. Labels may differ. After reopening each reporter, use `agentmeter fleet --by accounts --json` for fresh remote totals, or filter Fleet model and usage queries with `--filter CODE`. Use `accounts unlink Work` to stop grouping or `accounts remove Work` to forget an extra source. Disconnect its status line first. Removing a profile leaves its logs intact.

Detailed SSH snapshots include opaque profile keys or link codes. They omit local account labels and login credentials. Link codes identify matching subscriptions and grant no access. Machines without a link stay separate. Usage totals add each host’s local day and may count mirrored transcripts twice. Each window uses the newest fresh numeric reading, with plan-only information as a fallback. Older reporters and folder summaries can lack account detail.

**Compare sources.** Open **Usage → Quotas** for separate subscription windows, combined token traffic and hourly and daily charts. Change the metric, time window and reference account to see each source’s share and signed difference. Choose Providers to group account families or Accounts to keep individual feeds and Antigravity pools separate. The five-hour token comparison uses 300 completed minutes. It does not estimate a provider’s reset or add subscription percentages.

**Add a card.** Use the plus button beside the sidebar heading or **Usage → Quotas → Add or manage sources**. Grok appears when the enabled sessions folder is readable at launch. For another account, select a format, give the folder a unique label and choose Save and reopen. An empty feed keeps its card. Check the folder if the source is missing.

- **Claude Code** runs its built-in `/usage` command in a separate terminal using safe mode with tools and MCP integrations disabled for that check. The reader accepts recognizable English session and all-models weekly reports with reset times. It ignores model-specific pools. The terminal CLI needs to be signed in to your subscription. If the CLI shows API billing or is signed out, use `claude auth login --claudeai` in Terminal once. The desktop login alone may be insufficient. A trust prompt or unsupported CLI screen will leave a gap. AgentMeter never approves prompts. The optional **Settings → Optional Claude status line** status line supplies numeric [Claude Code limits](https://code.claude.com/docs/en/statusline) during eligible interactive sessions and preserves custom status lines.
- **Codex** reads session reports and checks account limits through the local Codex app server. **Antigravity** runs `agy usage` for the Gemini and Claude/GPT pools. The Antigravity pool is separate from a Claude subscription.
- **Settings** controls the three automatic checks. Enabled CLIs can contact their providers. Choose a one-, three- or five-minute interval. The default is three minutes. Fresh local evidence for the applicable windows can suppress a redundant request. **Usage → Quotas → Refresh limits** requests an earlier check with a 15-second cooldown. The dashboard refreshes from local reports between checks. Observation times show when a percentage was obtained. Check times include unsuccessful attempts.
- **Grok**, additional profiles and local models have token reporting only. Missing or expired percentages are unknown. The CLI and GUI never infer a percentage from token volume.

### Live monitoring

Under **Settings → Monitoring**, choose **Start AgentMeter at login** and optionally start with the dashboard closed. Closing the window keeps the same collector running. Reopening it shows the latest sample. Quitting stops collection. Existing files catch up at the next launch, while missed process measurements remain unavailable.

**Activity → Agents** separates Codex turns and live Claude busy signals from sessions with only recent activity. Expand a session to see the signal and recent Claude subagents. Child activity is counted once in parent totals. A child that logged a response in the last two minutes may already have finished. A Codex start signal times out after 15 minutes without further session activity. Older sessions can lack a matching start event after a restart.

Use **Usage → Quotas** or `agentmeter quotas --json` to compare the same provider, window, observation time and reset. A single weekly report does not imply a five-hour allowance. Claude Desktop may record usage without running Claude Code’s terminal status line.

## Compare traffic across sources

Expand any breakdown row for its token mix, share and per-record statistics. Use **Usage → History → Scope** for all providers, one provider or one account. Pick a date range, then group by provider, account, model, session or day. The **Efficiency** view shows token share, cache reuse and average and peak uncached tokens per usage record. **Peaks** shows maximum input and output, records with reads, records over 100k input and the time of peak uncached traffic. Expand a row to see its first and last timestamps. **Coverage** counts records that include cache creation or reasoning. Partial totals have an asterisk. A record can represent multiple requests.

```sh
agentmeter claude --json
agentmeter impact --scope local --sort gpu --json
agentmeter query --by provider --details
agentmeter query --provider claude --by model --since 7d --details --json
agentmeter query --by session --metric peak-uncached --details --limit 5
```

The detailed query returns the matching total before limiting rows. Percentages use that full selection. Cache hit uses total input as its denominator. Counts of zero differ from missing values. Use `--compare` separately to measure changes.

### Profiles

1. Install the CLIs for the providers you use. In Terminal, sign in to Claude Code with `claude auth login --claudeai`, Codex with `codex login`, and Antigravity by opening `agy`. Use the same subscription accounts as your desktop apps.
2. Open AgentMeter. Choose the log folders and automatic checks you want, then choose **Done** or **Save and reopen**.
3. Open **Usage → Quotas** and check each provider. Select **Refresh limits** after signing in. **Settings → Connect subscription limits** shows detected tools, copyable commands, and connection status.

**Reading the 5h row.** A real session balance takes precedence. “Ultra · Unlimited” or “Pro Max · Unlimited” means no five-hour cap on the reported plan. Weekly and model-specific limits still apply. The app checks for Claude Ultra with weekly usage and no current session section, or a recognized Codex Pro tier with a weekly-only report. See [Anthropic’s verification rules](https://support.claude.com/en/articles/11647753-how-do-usage-and-length-limits-work) and [OpenAI’s weekly limits](https://help.openai.com/en/articles/20001516-managing-usage-with-gpt-6-astra-in-chatgpt-and-codex). Missing data alone never indicates unlimited usage. Antigravity pools retain their own reported windows.

**5h breakdown** opens **Usage → History** for the last 300 completed minutes of recorded tokens across providers. These local totals include cache reads and are independent of plan reset times. Use `agentmeter quotas --json` for the same snapshot or `agentmeter query --since 5h --by model` for a rolling query up to the current second.

The first import waits for this choice. Missing folders can mean the provider has never run. Run a task and reopen AgentMeter. For separate accounts, add a unique label and a separate log directory per account, then save and reopen. Accounts sharing logs cannot be separated. AgentMeter supports [per-profile Claude and Codex quotas](#multiple-accounts). Setup allows up to 32 sources including default entries. The menu shows up to five active sources. The sidebar shows all active sources. Use Settings to edit them.

Both desktops and the headless CLI recognize dedicated API feeds under `~/.agentmeter/feeds/ProviderName/`. Give each provider or account its own folder. Reopen the dashboard to pick up newly added folders. On Mac, choose **Cloud / other • usage JSONL** to configure a folder manually. A configured folder takes precedence, even when tracking is switched off. A previously indexed feed can still appear in history after its folder goes offline.

Write newline-terminated `.jsonl` records like the one below. Supply current ISO 8601 timestamps, a unique ID per event, a model name and integer token counts. Input excludes cache reads. Session is optional and shortened for display.

```json
{"timestamp":"2026-12-23T12:00:00Z","id":"r1","session":"example","model":"custom","input":22,"cached":100,"output":14}
```

## Local AI

Open **Local AI → Overview** for live CPU, memory and I/O charts. Select a runtime to inspect its processes. The detector recognizes specific executables in the Ollama, LM Studio, llama.cpp, MLX, vLLM, LocalAI, KoboldCpp and GPT4All families. Generic Python, Node and container processes can hide a runtime. A running app may be idle. The runtime subset is already included in AI totals. See GPU measurements below for supported Mac counters. VRAM is unavailable.

**Connect usage logs** imports a dedicated folder of newline-terminated JSONL summaries. It accepts the example above, completed Ollama-style rows with `model`, `created_at`, `done: true`, `prompt_eval_count` and `eval_count`, and compatible completion records with `id`, `created` in Unix seconds, `model` and `usage`. Provide an ID per request where possible. For Ollama rows without an ID the fallback is model plus completion time. Export numeric summaries, without generated content. Use one source per request. AgentMeter cannot deduplicate the same generation imported from two independent providers.

```json
{"id":"demo-001","model":"example-local","created":1798005600,"usage":{"prompt_tokens":120,"completion_tokens":30,"prompt_tokens_details":{"cached_tokens":40}}}
```

**Local AI savings** compares today's local traffic, the last seven calendar days and all recorded usage at [standard API prices](https://platform.claude.com/docs/en/about-claude/pricing). Expand the assumptions to check USD rates per million tokens. Use `agentmeter savings` or `agentmeter savings --json` for the same comparison, including input, cache reads and output. Only enabled Local AI logs count. An empty log produces no estimate.

Use **Fleet → Machines** to inspect each machine or compare all fresh remote reports. Use the same host label for both connections. A fresh SSH report takes priority, with automatic fallback to a fresh folder report. The dashboard keeps this computer separate from remote totals. The [savings guide](Desktop/parity.md#verify-an-estimate) explains windows and costs.

```sh
agentmeter savings --fleet --json
agentmeter fleet --by hosts --host studio --details --json
```

Each completed record counts as one prompt. Haiku 5.5 uses the higher rates when fresh plus cached input exceeds 100,000 tokens in that record. Aggregated records can skew that estimate. Cache writes are priced as normal input. The app uses a dated offline price list and makes no API calls. Actual savings depend on model quality, tokenization, subscriptions, electricity and hardware.

Use `agentmeter query --provider local --by model --since today` to inspect reported traffic. `agentmeter impact --since today --json` includes observed runtime CPU core-seconds and I/O from version 0.3 onward.

## Machine reports

### Use a tool on another machine

Select **This computer** in the sidebar and choose a directly enrolled machine. Keep the same question in view as you switch hosts. The source and age above the report tell you which machine answered and when. For the CLI, replace `studio` with the enrolled name.

```sh
agentmeter manage list --dashboard --selected studio --json
agentmeter manage tools studio --json
agentmeter manage inspect studio storage writers --since 7d --by chain --source live --json
agentmeter manage inspect studio storage writers --since 7d --by chain --csv
```

The last command exports the same selection from the controller’s cache. A live read needs the reporter’s permission. Changes have a separate approval step. See the [desktop guide](docs/fleet-tools-ui.md), [CLI reports and filters](docs/fleet-tools.md), [coverage and saved views](docs/fleet-coverage.md) and [access setup](docs/fleet-management.md). The same commands work with headless reporters.

### Direct connections in the Mac dashboard

1. Open **Fleet → Machines → Connections → Add computer or server**. Choose a saved SSH computer or enter its short hostname, IPv4 address or SSH alias.
2. Pick Windows or Mac/Linux. Check the model-sharing option and select **Connect**. When you continue from **Remote setup → Set up viewing**, the reporting alias is blank and model sharing starts off.
3. Choose the computer in the sidebar to open its dashboard. Return to **Connections** for the expanded report and connection controls. Run `agentmeter machines --json` locally to query the same saved samples. **Disconnect** stops collection and removes that local report.

Each host needs a trusted, noninteractive SSH login from this Mac. Tailscale can provide the route. AgentMeter leaves SSH configuration, keys and firewall rules unchanged. Windows uses the per-user AgentMeter Qt installation under LocalAppData. Mac and Linux servers need the native `agentmeter` CLI on PATH or in `~/.local/bin`. A server can run headless. An inference endpoint alone cannot expose the machine's process and resource counters.

The dashboard polls once a minute while running, including when its window is hidden. It keeps up to one hour of resource samples in Application Support. Each connection runs one aggregate report. Token totals require local logs on the remote host. Model names are optional. Snapshots include anonymous recent session counters. They exclude prompts, commands, paths, session identifiers and account credentials. An unavailable host ages out of live totals after 150 seconds. Refresh retries immediately. Reuse the same machine label across connection methods to avoid double counting.

### One local query for the fleet

On macOS, Windows and Linux the dashboard and CLI share the same connections for the current user. In **Fleet → Machines**, choose **Connections → Fleet aggregator** on Mac or **Connections and details → More… → Aggregator…** in Qt to share your local and direct readings. For a server, see [install and configure over SSH](FLEET.md). The first automatic watcher for a profile polls the registered hosts. Another open dashboard can read the cache. Replace `studio-pc` and `lab` below with your reporting aliases.

```sh
agentmeter fleet add studio-pc --windows
agentmeter fleet add lab --no-models
agentmeter fleet list --json
agentmeter fleet refresh studio-pc   # optional immediate pull
agentmeter fleet --json
agentmeter fleet --by agents --limit 3 --json
agentmeter fleet --by models --host studio-pc --filter Claude --details --json
agentmeter fleet --by quotas --json
agentmeter fleet --by processes --limit 5 --json
agentmeter fleet --by history --host lab --limit 60 --json
agentmeter fleet remove lab
```

The dashboard connects at startup and polls every minute, including when the window is hidden. CLI registrations are picked up at the next poll. Without a dashboard, run `agentmeter fleet watch` in the foreground on the hub. Within `fleet`, the commands `refresh`, `watch`, `address HOST` and `setup HOST … --apply` can contact a remote machine. A setup preview and ordinary cached queries work offline. Ask Claude to use `agentmeter fleet --json` first and query a single group when needed. The default summary covers connected and shared-folder machines. Use `agentmeter brief --json` for the Mac itself. Each row includes sample age. Detail queries skip stale machines, and quotas expire independently. Read `agentmeter machines --json` for all saved measurements including stale samples.

**Headless reporters.** Windows and Linux can use the Qt CLI-only archive. Keep the extracted directory together. Put the directory containing `agentmeter` or `agentmeter.exe` on the SSH user's PATH. On Linux you can also symlink the launcher into `~/.local/bin`. Build from source with `cmake -S Desktop -B build-cli -DAGENTMETER_CLI_ONLY=ON` and `cmake --build build-cli --config Release`. The reporter runs on demand without a desktop or listening port. To check it directly, use `agentmeter report --name lab --details --snapshot --models`. Older Windows v0.4.5 and v0.4.6 installations return aggregate reports only. Update both ends for detail.

Direct snapshots include available tool usage, costs, models, recent sessions, quota windows, process counters and hardware impact. Use **This computer** to view one reporter. The connections window also offers expandable machine summaries. Each group has a limit of 96 rows and SSH reports are limited to 512 KiB. Missing provider data, limited log access and unreported GPU or timing data can leave gaps. Session and process rows describe a single sample. Their order can change. Full remote logs and historical queries stay on the source host.

### Shared folders on all platforms

Open the connections window under **Fleet → Machines** and choose a private reports folder. AgentMeter picks up new host files automatically. Fleet shows this computer, trusted SSH connections and shared reports together. The optional speed monitor remains available on the Mac desktop panel. Set up a dedicated synced directory or mount a private share on each machine. For Tailscale, use an existing file share mounted via the server’s tailnet address. Give each host a different label. Tailscale alone does not transfer these files.

On a Mac or Linux runner, replace the folder with its local mount point.

~~~sh
agentmeter report --name studio --details --models --folder "/Volumes/AgentReports" --every 30
~~~

For the Qt runner on Windows, Linux or Mac, use the executable from the [desktop guide](Desktop/README.md).

~~~powershell
agentmeter.exe report --name workstation --details --models --folder "Z:\AgentReports" --every 30
~~~

The reporter runs until stopped. On macOS, add `--announce` to the Swift command to advertise the alias on the LAN via Bonjour. No metrics are served on the network. The Fleet page discovers nearby advertising names while open. Use folder discovery across networks. Model names are opt-in with `--models`. Omit that flag for sensitive deployments.

Add `--history` to the reporting command for a resource chart per host. The sender retains the last sample per minute for the current run, up to an hour. It writes these measurements inside the existing report. History is off by default and restarts empty. The [format guide](METRICS.md#fleet-history) describes the fields and limits.

Read **Fleet → Machines** or use `agentmeter machines --json` on any desktop platform. The `--name studio` filter selects that exact host for both the list and totals. Use `--compact` for totals only. Only fresh hosts contribute to the rollup. CPU is weighted by logical cores on reporting hosts. Each host counts tokens from its own midnight. Machines with copied logs can duplicate usage. Use one reporter per physical host with unique logs.

`report --name HOST` shares aggregate resource counters and runtime families. Add `--tokens` for provider totals or `--details` for tool-level impact, recent agent estimates and token costs. Detailed reports can include numeric local usage totals for today, seven days and all recorded time where history exists. `--models` and `--snapshot` imply details. Snapshots go to standard output only. Model identifiers require `--models`. The legacy Qt `--report HOST` form retains its detailed dashboard or indexed scan behavior.

### Basic resource-only reporting

The native Mac app remains a menu bar collector when its window closes. Settings can slow hidden sampling and open the app quietly on later launches. No additional daemon is needed on that Mac.

A second Mac or Linux machine can run just the headless reporter. Build with `swift build -c release` on the host (Linux needs Swift and SQLite development headers). Choose a dedicated private directory already shared or synchronized between your machines. Run this on the host, adjusting the folder and host label.

```sh
.build/release/agentmeter report --name lab-server --folder "$HOME/AgentReports" --every 30
```

Keep the reporter running in a terminal or a user-managed service. Ctrl-C stops it. Without `--every` it measures once. Without `--folder` it prints a one-second JSON sample to standard output. No service is installed automatically.

In the connections window under **Fleet → Machines**, select the local copy of that folder. The same reports are available with `agentmeter machines --json` or `agentmeter machines --folder DIR --name lab-server`. Each host replaces one small file named after its unique label. Use separate labels for each publisher. Basic reports contain aggregate counters and runtime families. They omit prompts, command arguments, process IDs, project names and model identifiers. Folder reporting does not start a listener. The separate phone option uses a loopback-only endpoint.

The dashboard reads up to 64 reports, each at most 16 KiB. Keep clocks synchronized. A report older than 150 seconds or more than 10 seconds in the future is marked stale. Reports are snapshots, separate from local history and token accounting. CPU uses each host’s logical processors. Linux reports summed RSS, which can include shared pages multiple times. [Linux I/O](docs/storage-linux.md) uses paired thread counters. Earlier reporters may count completed children again. Host CPU does not account for container quotas.

## Phone apps

Check on your AI machines when you are away from them. The [iPhone and Android companions](Phone/README.md) show:

- What is left of your Claude Code, Codex and other limits, and when each window starts again.
- Tokens today and the estimated number of active agents.
- CPU, memory and last-seen time for each machine.
- What local model usage would have cost at Claude API prices.
- Live tokens per second and graphics temperature for local models, with the original relay.

Each app has a Home Screen widget. The apps only read. They connect to your own address and nothing else, with no account and no analytics.

<table>
<tr>
<td><img src="Phone/docs/iphone-fleet.png" width="300" alt="iPhone screen with fleet totals, limits by machine and four machines, one of them asleep"></td>
<td><img src="Phone/docs/iphone-models.png" width="300" alt="iPhone screen with token and agent totals, limits, live local model speeds and savings"></td>
</tr>
<tr>
<td><b>Built-in aggregator.</b> Every machine in your fleet, with a sleeping laptop marked by when it was last seen.</td>
<td><b>Original relay.</b> Live speed and temperature for local models from an AI speed monitor.</td>
</tr>
</table>

*The iPhone app with made-up sample readings.*

**Try the mobile beta.** The [mobile downloads page](https://kit3713.github.io/AgentMeter/#mobile) links to the signed standalone Android APK, the Android tester group and the [TestFlight invitation](https://testflight.apple.com/join/r7gJ2RHW). Check availability on your device. Installing the APK does not enroll you in Google Play testing. You can also [build either app from source](Phone/README.md#build-the-apps).

**Connect it.** Both apps read one private HTTPS feed. On a Mac, Windows computer or Linux server, enable the [built-in aggregator](FLEET.md#private-phone-connection) for fleet totals, individual machines, limits and savings. The aggregator listens only on loopback. Configure a private HTTPS proxy to reach it from the phone. Keep the full address private.

The original relay supports dedicated local model speed readings. Use **Settings → Phone** on Mac or `agentmeter phone connect HOST` to send readings to that relay over SSH. This separate option leaves session titles out by default.

## Read the dashboard

Switch to AgentMeter with the Dock or ⌘Tab. Click the Dock icon to restore the dashboard. Press ⌘1 to open Activity or ⌘F to find a session. The menu bar rings also toggle the window. ⌘, opens Settings. Closing the window (⌘W) keeps monitoring active. Quit with ⌘Q or the sidebar power button.

- **Activity → Agents** compares each session’s last 15 minutes with the previous 15 minutes. Search by model, source or abbreviated session ID. Click a row to see the breakdown. Recent means activity in the last two minutes. Busy requires a provider signal.
- **Performance** ranks AI processes by CPU, physical footprint, read rate, write rate or GPU time. Select a client to inspect its processes. Freeze the display to inspect a changing list while collection continues. Click a process to see the observed parent chain and measured data. The headline, chart and rows all use total CPU capacity. Seven cores busy for a full sample on an 18-core machine is 38.9%. This measures CPU time, with each logical core weighted equally. The CPU bar splits direct clients, tools and an estimated remainder of system load. Filter by name or PID, or choose Direct or Tools to narrow the table. The selection summary covers matches. The charts cover the entire monitored set.
- **Storage → Overview** tracks [writes, folder growth and drive health](docs/storage.md). Select a spike to see which tools wrote during that interval. Check **Storage → Live I/O** for the current process tree. An agent can launch a shell that starts a compiler. Its writes count once under child processes. **Measure AI data** shows how much space known AI tool folders occupy. A project's growth and an SSD's wear cannot be assigned to a process from timing alone.
- **Diagnostics → Overview** flags resource thresholds, sustained busy signals without usage, large changes in token consumption, stale data and quota risks. The monitor reports its own load separately.
- **Usage → History** supports today, seven days, current calendar month, trailing 30 days, all indexed history and custom inclusive dates. Hover over a chart or switch the table between providers, accounts, models, sessions and days. Short ranges support minute-level detail.
- **Usage → Quotas** shows available five-hour and weekly windows. Gray means unknown. The menu uses the lowest fresh balance. Next-hour projections use the last 60 completed minutes. [Run-out estimates](docs/plan-forecasts.md) use changes in each window's own balance and adapt to observed resets.
- **Desktop panel** is an optional small view of limits, tokens, active agents, estimated API cost of local usage and machines. Turn it on in **Settings → Dashboard** or with **Window → Show or Hide Desktop Panel**. It sits under ordinary windows on every Space. Drag it to move it. It returns to that display after a restart and waits on the main display while that one is disconnected. Double-click it to open the dashboard and right-click it to choose sections or float it above windows. **Save PNG snapshot**, in the same menu and in the Window menu, writes the panel to `Pictures/AgentMeter`. The panel and its snapshots show session titles, which you can switch off there. To see live tokens per second, the model and the graphics temperature of local machines, enter the address of an [AI speed monitor](https://github.com/abc3-Mac/ai-speed-monitor) you run in **Settings → Dashboard**. AgentMeter then reads that address every few seconds while the panel is in view. It sends no usage data, and without an address it makes no such requests. The panel updates while AgentMeter runs.
- **Settings** lets you choose the startup page, live window (5–60 minutes), CPU chart and cores column. It adjusts sampling from 3 to 30 seconds, thresholds, source folders, menu rings, child attribution, additional executable names and Antigravity polling. Automatic monitoring is read-only. It never terminates your agents.

### What can be attributed

A local process and a model session are different identities. Multiple sessions can share one desktop app. AgentMeter matches same-user client executable names and follows live parent PIDs to the closest recognized client. This includes interface overhead and can include manually started terminals and builds. Turn off child attribution to isolate direct client counters. Short-lived jobs, detached processes, remote work, processes hidden by macOS and generic runtimes may be missed. Other user processes are reported as an aggregate only. The app does not read command arguments. No process is assigned to a session based on timing alone.

The first import reads available logs in background batches. Reports marked partial may change during indexing. The index saves event counters and file positions together, so restarts can resume. Machine history begins with monitoring and stores approximately one-minute summaries. Live charts cover up to an hour in the current run. Long gaps break live chart lines. In history the cards give peaks of observed samples, and charts show interval-average CPU and end-of-interval memory. Totals are observed values only.

## A small interface for agents

Give your coding assistant a short instruction. “Run `agentmeter -q` when deciding where to start work. Treat ? as unknown. If the snapshot is stale, report that instead of assuming capacity.”

| Command | Result |
|---|---|
| `agentmeter brief --json` | CPU, memory, write leaders and up to two notices from cached data |
| `agentmeter agents --view attention --json` | Review response issues, cache drops and long runs |
| `agentmeter agents --view running --filter codex` | Search busy sessions, jobs and child IDs |
| `agentmeter agents --json` | Busy and recent sessions, status evidence and recent subagents |
| `agentmeter quotas --json` | Used and remaining percentages, source, timestamps and missing windows |
| `agentmeter query --by model --metric peak-input --details --limit 5` | Five models ranked by largest recorded input, including cache reads |
| `agentmeter -q` | One line of remaining percentages in 5h/7d order, recent activity, total and pace |
| `agentmeter impact --sort write --limit 3` | Top AI-linked writers in the latest sampling interval |
| `agentmeter impact --provider Claude --sort ram --json` | Global totals, filtered Claude totals and rows in bytes, seconds, whole-machine CPU percent and cores |
| `agentmeter disk` | Device and classified process write deltas |
| `agentmeter diagnose` | Signals for troubleshooting |
| `agentmeter tokens` | Integer counts per provider and combined, including a total excluding cache reads |
| `agentmeter agents` | Recent session IDs, models, counts and last activity |
| `agentmeter models` | Today's usage by provider and model |
| `agentmeter history 5m` | Total and provider counts by interval. Also accepts 1m, 15m, 1h and 1d |
| `agentmeter alerts` | Low balances, forecast warnings and collector notices |
| `agentmeter resets` | Reported reset countdowns |
| `agentmeter --json` | Snapshot, source order, exact counts, timestamps and validLimits |

For narrow answers, use `agentmeter query --help` or `agentmeter help --json`. The following examples return a short ranking, a model breakdown or measured disk totals.

```sh
agentmeter query --since 15m --metric uncached --by session --compare --limit 5
agentmeter query --since 1h --provider claude --by model --metric output --json
agentmeter query --since today --by account --metric cache-rate
agentmeter impact --by provider --sort write --limit 3
agentmeter impact --scope children --sort cpu --limit 3
agentmeter impact --since today --json
agentmeter disk
```

Queries read local snapshots and never call an AI. A stale or absent snapshot returns exit code 2. Local log changes are collected in the background. The CLI snapshot normally refreshes every 15–30 seconds. The reduced-write setting extends this to about a minute. Time rows refresh once per minute. Use `agentmeter impact --help` for resource filters. CLI date ranges use an exclusive upper bound.

## How counting works

**Total = input excluding cache reads + cache reads + output.** Cache creation is part of input. Thinking is part of output when reported. These columns are subsets and may have partial coverage. This measures token traffic and does not estimate bills, context capacity or tokens left on a subscription.

| Source | Collection and limits |
|---|---|
| Codex | Local session JSONL response usage records, deduplicated by response ID. Reads quota windows by duration. Older logs without token_usage_record are unsupported. |
| Claude Code | Local project and subagent JSONL, deduplicated by message ID and grouped under the parent session. Automatic checks use /usage. For the additional terminal feed, choose **Settings → Optional Claude status line**. It backs up personal settings locally and adds the status-line helper only when no status line exists. Limits need a compatible Claude session and may first appear in your next session. |
| Antigravity | Reads the local CLI conversation databases using SQLite read-only mode and a version-dependent metadata decoder. Counts cache reads separately from input. Events use the first associated step time. Calls the installed `agy usage` about every three minutes for quota groups. |
| Grok | Local updates.jsonl turn completion records, with model usage when available. Experimental. No quota ring data. |
| Other | Dedicated JSONL folder as described above. No quota ring data. |

Tested against Codex CLI 0.177.1, Claude Code 2.1.311 and agy 1.6.3. Log formats can change. Unlogged sessions, unsupported formats, remote agents and delayed writes can leave gaps.

## Local data and removal

AgentMeter reads local session files, which may contain sensitive content, to extract usage fields. It stores usage event timestamps and counts, source labels and paths, disk samples, aggregate counters, model names, shortened session identifiers, Claude Code session titles and quota samples under `~/Library/Application Support/AgentMeter`. The SQLite index retains recorded usage and minute summaries locally until removed. The latest impact snapshot contains AI-related process names and PIDs. Disabling a source hides its usage and stops new log collection. The optional Claude integration also stores a private settings backup there. Treat this directory as sensitive. Local monitoring keeps usage on the machine. The provider’s own CLI may contact its service for quotas. If you enable Fleet, shared reports or a phone feed, selected readings can leave this machine. Direct SSH snapshots may include model names. Linked exports omit them. Keep private feed URLs, cached reports and host labels out of public issues.

Before removing an aggregator, run `agentmeter fleet hub off`, turn off its private proxy route and [stop any configured watcher](FLEET.md#per-user-installation-and-startup). Remove redundant connections on the machines that poll it.

To remove, quit the app, remove only the AgentMeter statusLine entry from your Claude settings if you enabled it, then remove the helper symlink and application. Keep the backup until you verify your settings. Deleting local snapshots is optional.

## Credits

MIT licensed. The provider marks are for identification and belong to their respective owners. SVG assets adapted from [Lobe Icons](https://github.com/lobehub/lobe-icons) are covered by [their license](Logos/LICENSE). Independent project, unaffiliated with any provider.


## Portability and measurement contract

Windows and Linux ship the [C++/Qt desktop and CLI](Desktop/README.md). macOS ships the native SwiftUI app and Swift CLI. The Swift package builds the command-line reader separately. Run `swift test` and `swift run agentmeter help --json` for a portable smoke test. Linux uses the system SQLite headers (`libsqlite3-dev`). Linux supports the process reporter and machine-report reader. The Qt desktop also builds on macOS from source.

Port the sampler first. Follow [the synthetic counter test](Tests/Portable/CounterTests.swift) and feed [ProcessTracker](src/Impact.swift) one dictionary keyed by PID per sample. Supply each same-user process’s PID, parent PID, process start identity, executable name, cumulative user plus system CPU seconds, current footprint bytes and cumulative read/write bytes. Use a monotonic sample interval and a Unix timestamp in seconds. Keep unknown counters absent. A new PID, changed identity, wake or counter reset needs a new baseline. Use each process once and exclude the monitor tree. Supply system busy percent, logical processor count and physical memory separately.

The Linux adapter reads [procfs](src/LinuxProbe.swift). The current macOS adapters are [MacProbe](src/MacProbe.swift) and [Drive](src/Drive.swift). Other platforms should document different memory and I/O semantics, implement their own change notifications and keep platform APIs out of the report and attribution code. The macOS interface uses SwiftUI.

### Reading impact JSON

`agentmeter impact --json` returns global `load`, all filtered totals in `matched`, ranked `rows`, `ageSeconds`, `returnedCount` and diagnostic `notes`. With `--by provider`, use the `clients` array. The limit only applies to returned rows. The live provider identifies a client executable family, which may host multiple accounts. Use `query --by account` for token traffic.

- `cpuPercent` = 100 × CPU seconds / (sample seconds × logical cores). `cpuCores` = CPU seconds / sample seconds. Legacy `cpu`, `monitorCPU`, `directCPU` and `childCPU` use 100 per core. Use `directCPUPercent` and `childCPUPercent` for normalized shares.
- `memory` is the sum of measured process footprints. `read` and `written` are bytes for the interval. Divide by `seconds` to get rates. Missing counters are unknown. `measuredCPU` counts usable deltas.
- `--scope direct`, `--scope children`, `--scope local`, and `--pid N` filter live processes. `--since` queries aggregate machine history without retaining process identities.


## Session titles and optional machine totals

Claude Code custom titles appear in **Activity → Agents**, **Usage → History → Sessions**, `agentmeter agents` and session queries when available. Search Agents by title. Titles may contain personal information. Keep CLI output private. Existing indexed subagent activity uses saved file metadata to group by parent without reimporting transcripts. Previously indexed titles might only appear after a rename.

Use `agentmeter report --name lab --tokens` to include Codex, Claude Code, Grok and configured Local AI totals since midnight on that host. This counts local JSONL logs with in-memory cursors and leaves the usage index unchanged. Detailed reports can use a fresh dashboard snapshot, including Antigravity. Explicit `--tokens` always selects the JSONL reader. A long first import can take several intervals in continuous mode. A partial label means the scan is incomplete. Shared reports omit titles, session IDs, account labels and paths. Only `--models` includes model identifiers. Remote totals stay separate from this Mac’s token history.

Thanks to [@abc3-Mac](https://github.com/abc3-Mac) for faster imports, parent session grouping, titles and optional machine token reports.

## GPU measurements

On supported Macs, Performance shows whole-device GPU busy percentage separately from linked application and tool time. Sorting by GPU reveals per-process milliseconds per second. Linked time includes desktop rendering. Local AI counts only exact named model workers, excluding runtime app UIs, unspecialized servers, child tools and general GPU activity. A worker can be idle. Processes with generic names can escape detection. A positive worker reading alone cannot establish that a model is generating tokens.

The shared sampler compares consecutive readings for the same driver client, PID lifetime and queue count. Queues can overlap, so 1,000 ms/s is not a ceiling. Missing counters and warmup appear as a dash. Linux and Windows do not report these Apple counters. No privileged helper is installed.

In impact JSON, `gpuScope` classifies each row. `aiGPUMsPerSecond` covers all measured linked processes, `workerProcesses` counts identified workers and `runtimeGPUProcesses` counts those with usable readings. `runtimeGPUMsPerSecond` is absent without worker evidence. It can be zero for idle workers. The local process scope still includes runtime UIs for CPU, RAM and I/O troubleshooting.
