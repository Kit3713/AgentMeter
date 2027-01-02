# AgentMeter · Task manager for AI coding agents

**Keep your agents in view without leaving the editor.** Monitor Claude Code, Codex, Antigravity and local AI from your menu bar, tray or desktop. Trace a busy compiler to its agent and compare tokens, plan limits, CPU, memory, disk writes and power.

[![Latest release](https://img.shields.io/github/v/release/Kit3713/AgentMeter)](https://github.com/Kit3713/AgentMeter/releases/latest)
[![macOS, Windows and Linux checks](https://github.com/Kit3713/AgentMeter/actions/workflows/check.yml/badge.svg)](https://github.com/Kit3713/AgentMeter/actions/workflows/check.yml)
[![MIT license](https://img.shields.io/badge/license-MIT-4cd6c2)](LICENSE)
[![Open good first issues](https://img.shields.io/github/issues/Kit3713/AgentMeter/good%20first%20issue?label=good%20first%20issues&color=59e5c2)](https://github.com/Kit3713/AgentMeter/issues?q=is%3Aissue%20is%3Aopen%20label%3A%22good%20first%20issue%22)

**[Try the interactive widget gallery](https://kit3713.github.io/AgentMeter/widgets/)** · [Download the current app](#install-the-app-and-cli) · [Check a plan with `agentmeter -q`](#before-the-next-build)

[![AgentMeter 0.9.7 Mac panel with sample data. The Mac menu bar shows four plan balances. The pinned panel shows four busy agents and one waiting.](website/static/widgets/share.png)](docs/widgets.md)

**[Download for macOS, Windows or Linux](docs/installation.md)** · [Wiki](https://github.com/Kit3713/AgentMeter/wiki) · [Try the dashboard](https://kit3713.github.io/AgentMeter/#dashboard-demo) · [How we measure](https://kit3713.github.io/AgentMeter/measurements/) · [Security and privacy](https://kit3713.github.io/AgentMeter/security/) · [Full audit](docs/measurement-audit.md) · [Icon credits](Logos/LICENSE)

## Install the app and CLI

Choose the command for your computer or use the [direct downloads](#direct-downloads). Already running AgentMeter? [Check for existing copies first](docs/installation.md#package-managers).

**macOS 14+ on Apple silicon** · Homebrew

```sh
brew install --cask kit3713/tap/agentmeter
```

**Windows x64** · Scoop in PowerShell

```powershell
scoop install https://raw.githubusercontent.com/Kit3713/AgentMeter/main/bucket/agentmeter.json
```

**Linux x86-64 desktop** · Homebrew

```sh
brew install --formula kit3713/tap/agentmeter-desktop
```

<details>
<summary>CLI only for a Linux server or Windows host</summary>

**Linux x86-64 server** · Homebrew

```sh
brew install --formula kit3713/tap/agentmeter-cli
```

For [Windows CLI only](bucket/README.md#cli-only), use the standalone package. Choose one package per machine.

</details>

[Homebrew tap](https://github.com/Kit3713/homebrew-tap) · [Scoop packages](bucket/README.md) · [Setup and removal](docs/installation.md#package-managers)

## Open the dashboard

Save a layout for builds, hide pinned readings in presentation mode or get an “Activity went quiet” notification. Check the job result separately. [Widget guide](docs/widgets.md) · [Get add-ons](https://kit3713.github.io/AgentMeter/widgets/#downloads) · [Terminal guide](docs/terminal-widgets.md) · [Design research](docs/desktop-widgets-research.md)

Open a computer to inspect its sessions, plan limits and resource use. [Desktop guide](docs/desktop-guide.md) · [Plan forecasts](docs/plan-forecasts.md)

[![The AgentMeter desktop showing a busy Codex session, Claude Code usage, plan limits, token traffic and CPU activity with demonstration data](docs/images/dashboard.png)](https://kit3713.github.io/AgentMeter/#dashboard-demo)

## Before the next build

Open AgentMeter, choose your usage sources and put the [CLI on your PATH](docs/installation.md). Check plan balances and recent activity in one line.

```sh
agentmeter -q
```

[![Five-second example of agentmeter -q with synthetic data. The Codex account has 50 percent of its five-hour allowance and 90 percent of its weekly allowance left.](docs/images/agentmeter-quick.gif)](docs/agent-plugins.md)

**What would that mean for a build?** The [MCP server](docs/agent-plugins.md) exposes a `plans` tool. In this synthetic example, half the five-hour allowance remains. At the recent pace it could run out **1 hour 25 minutes before reset**. The client chooses how to respond. AgentMeter does not stop the build.

Try asking your assistant:

> Before a heavy build, check my plan with AgentMeter. If it might run out before reset, ask me before starting. Flag stale readings and treat `?` as unknown.

Use the [Claude Code or Codex plugin](docs/agent-plugins.md) for plan forecasts, Fleet reports and watchdogs. For just the local MCP server, **choose one command for your client**. Skip it if the full plugin is already installed.

```sh
# Claude Code
claude mcp add --transport stdio --scope user agentmeter -- agentmeter mcp

# Codex
codex mcp add agentmeter -- agentmeter mcp
```

The client may share tool results with its model. [Review plugin permissions](docs/agent-plugins.md) or [restrict CLI and MCP access and review hourly counts](docs/agent-access.md).

<a id="windows-linux-and-macos-downloads"></a>
<a id="get-started"></a>
<a id="get-started-on-macos"></a>
<a id="build-from-source"></a>

**Help test the mobile beta** · [Android](https://github.com/Kit3713/AgentMeter/issues/25) · [Google Play enrollment](https://github.com/Kit3713/AgentMeter/issues/24) · [iPhone and iPad](https://github.com/Kit3713/AgentMeter/issues/26) · [Project boards](https://github.com/Kit3713/AgentMeter/projects)

<a id="direct-downloads"></a>

## Install 0.9.7

[What changed](CHANGELOG.md) · [Release checks and limits](docs/verification-0.9.7.md) · [Background warnings](docs/private-alerts.md)

[Apple silicon PKG](https://github.com/Kit3713/AgentMeter/releases/download/v0.9.7/AgentMeter-0.9.7-macOS-arm64.pkg) · [Windows x64 Setup](https://github.com/Kit3713/AgentMeter/releases/download/v0.9.7/AgentMeter-0.9.7-Windows-x64-Setup.exe) · [Linux x86-64 AppImage](https://github.com/Kit3713/AgentMeter/releases/download/v0.9.7/AgentMeter-0.9.7-Linux-x86_64.AppImage) · [Headless CLI, ZIP and checksums](https://github.com/Kit3713/AgentMeter/releases/tag/v0.9.7) · [Build from source](docs/installation.md#try-a-reading-without-a-background-collector)

The macOS 14+ app and installer are signed and notarized. Windows and Linux packages are unsigned. [Check system requirements and downloads](docs/installation.md#windows-linux-and-macos-downloads).

## Trace a build

In this [seven-day example](Tests/storage-panel.fixture), four runs of `clang` launched through `xcodebuild` account for **314 GB** of process writes under Claude. Coverage is partial. Compare those writes with [space still occupied](docs/storage-folders.md) and [drive-wide SSD health](docs/storage-health.md) before deciding what to clean up.

```sh
agentmeter impact --sample --sort write --limit 5
agentmeter storage writers --since 7d --by chain --json
```

<details>
<summary>See the compiler chain in the Mac app</summary>

![AgentMeter shows four compiler runs, 314 GB written and 81.5% process coverage](docs/images/compiler-writes.png)

Both screenshots show the real desktop clients with synthetic records. No private session data is published.

</details>

<a id="dashboard-and-command-line"></a>
<a id="a-small-interface-for-agents"></a>

## Guides

| I want to… | Start here |
|---|---|
| Know when my allowance recovers | [Remaining quota alerts](docs/watchdog-timers.md#let-me-know-when-quota-comes-back) · [Forecast accuracy](docs/audit-quotas.md) |
| Find a session or stuck child process | [Desktop and CLI](docs/desktop-guide.md) · [Execution tree](docs/execution.md) |
| Estimate when a plan will run out | [Plans](docs/plan-forecasts.md) · [Accounts](docs/installation.md#multiple-accounts) · [Costs](docs/finance.md) |
| Compare local models | [Ollama and other runtimes](docs/local-models.md) · [Model lab](docs/laboratory.md) · [Power](docs/power.md) |
| Ask an agent to watch a threshold | [CLI reference](docs/agent-cli.md) · [Watchdogs](docs/watchdog-timers.md) |
| Review private alerts locally or in Fleet Connect | [Background warning rules](docs/security-0.9.7.md) · [Private alerts for a headless server](docs/private-alerts.md) · [Project board](https://github.com/users/Kit3713/projects/1) |
| Review AI activity or update a tool | [Privacy](docs/ai-privacy.md) · [Update Center](docs/verified-updates.md) |
| Check a reading | [Counting](docs/counting.md) · [OS counters](docs/counters.md) · [GPU](docs/gpu.md) · [Audit and error bounds](docs/measurement-audit.md) |

<a id="multiple-accounts"></a>
<a id="local-ai"></a>
<a id="how-counting-works"></a>
<a id="portability-and-measurement-contract"></a>
<a id="gpu-measurements"></a>
<a id="local-data-and-removal"></a>

[Connect providers and accounts](docs/installation.md#set-up-your-sources) · [Local data and removal](docs/installation.md#local-data-and-removal) · [Platform differences](Desktop/parity.md)

<a id="shared-folders-on-all-platforms"></a>
<a id="one-local-query-for-the-fleet"></a>

## Machine reports

Select **This computer** to switch to a connected computer. Open **Fleet** to compare machines. Each computer collects its own data. The connection and permissions determine which details are available.

[Reporter setup](docs/machine-reports.md) · [Headless servers](docs/machine-reports.md#basic-resource-only-reporting) · [Shared folders](docs/machine-reports.md#shared-folders-on-all-platforms) · [Private aggregator](FLEET.md) · <a id="phone-apps"></a>[Mobile beta](docs/phone-apps.md)

## Contribute

[Report a reading](https://github.com/Kit3713/AgentMeter/issues/new?template=measurement.md) · [Discussions](https://github.com/Kit3713/AgentMeter/discussions) · [Good first issues](https://github.com/Kit3713/AgentMeter/issues?q=is%3Aissue%20is%3Aopen%20label%3A%22good%20first%20issue%22) · [Contributing](CONTRIBUTING.md) · [Roadmap](ROADMAP.md) · [Tracker comparison](docs/competitive-research.md) · [Release notes](CHANGELOG.md)

[Support](SUPPORT.md) · [Accessibility](ACCESSIBILITY.md) · [Community guidelines](CODE_OF_CONDUCT.md) · [Security](SECURITY.md) · [Website source](website/README.md)

Maintained by [@Kit3713](https://github.com/Kit3713) and [@abc3-Mac](https://github.com/abc3-Mac) under the [MIT license](LICENSE). Independent of the providers shown. Provider marks belong to their owners. Adapted [Lobe Icons](https://github.com/lobehub/lobe-icons) retain [their license](Logos/LICENSE).
