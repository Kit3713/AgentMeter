# Install AgentMeter and connect a provider

[AgentMeter](../README.md) · [Guides](../README.md#guides) · [How we measure](measurement-audit.md)

Choose the build for the computer that will collect the readings. Each installation starts with its own settings. For a server, see [one CLI-only reporter](machine-reports.md#basic-resource-only-reporting).

## Package managers

Choose one installation method. If you already run AgentMeter, review existing copies, login items and command paths before switching. A [Homebrew-managed installation](https://github.com/Kit3713/homebrew-tap) uses Homebrew for upgrades. The desktop app and headless server use different packages.

```sh
# macOS 14+, Apple silicon
brew install --cask kit3713/tap/agentmeter

# Linux x86-64 desktop with X11 or XWayland, Ubuntu 24.04 or compatible
brew install --formula kit3713/tap/agentmeter-desktop

# Linux x86-64 server without desktop libraries
brew install --formula kit3713/tap/agentmeter-cli
```

The Linux desktop formula unpacks the verified AppImage once and installs the app and CLI together. Run `agentmeter` to open the dashboard, or `agentmeter -q` for a terminal reading. The two Linux formulas both provide `agentmeter`. Keep only one installed.

On Windows x64, choose Setup below or install the desktop app and CLI together from PowerShell with [Scoop](../bucket/README.md).

```powershell
scoop install https://raw.githubusercontent.com/Kit3713/AgentMeter/main/bucket/agentmeter.json
```

Open **AgentMeter** from **Scoop Apps** in Start. The command `agentmeter --version --json` verifies the CLI on PATH. The [optional Windows CLI-only package](../bucket/README.md#cli-only) uses the distinct command `kit3713-agentmeter`.

## Windows, Linux and macOS downloads

See the [platform checklist](../Desktop/parity.md) and [Qt desktop guide](../Desktop/README.md) for system requirements and available measurements. The Windows and Linux downloads include the Swift and Qt runtimes. No developer tools are required.

| Platform | v0.9.7 download | Launch |
|---|---|---|
| Windows x64 | [Setup EXE](https://github.com/Kit3713/AgentMeter/releases/download/v0.9.7/AgentMeter-0.9.7-Windows-x64-Setup.exe) | Choose **Quit** from the AgentMeter tray icon, install for your account and open AgentMeter from Start. The EXE is unsigned. |
| Linux x86-64 | [AppImage](https://github.com/Kit3713/AgentMeter/releases/download/v0.9.7/AgentMeter-0.9.7-Linux-x86_64.AppImage) | The AppImage is unsigned. Mark executable and launch on X11 or XWayland. See [Linux requirements](../Desktop/README.md#run-a-packaged-build). |
| Apple silicon | [Installer](https://github.com/Kit3713/AgentMeter/releases/download/v0.9.7/AgentMeter-0.9.7-macOS-arm64.pkg) or [app ZIP](https://github.com/Kit3713/AgentMeter/releases/download/v0.9.7/AgentMeter-0.9.7-macOS-arm64.zip) | On macOS 14 or later, use the notarized installer or move the notarized app to Applications. |
| Headless servers | [Windows x64 ZIP](https://github.com/Kit3713/AgentMeter/releases/download/v0.9.7/AgentMeter-0.9.7-Windows-x64-CLI.zip) or [Linux x86-64 tarball](https://github.com/Kit3713/AgentMeter/releases/download/v0.9.7/AgentMeter-0.9.7-Linux-x86_64-CLI.tar.gz) | Extract the whole folder and put the launcher directory on your PATH. Run `agentmeter --help`. |
| Claude Code and Codex | [Agent plugins ZIP](https://github.com/Kit3713/AgentMeter/releases/download/v0.9.7/AgentMeter-0.9.7-Agent-Plugins.zip) | Install the CLI first. Follow the [plugin setup and removal guide](agent-plugins.md). |

Find [optional panels, editor tools and accessories](https://kit3713.github.io/AgentMeter/widgets/#downloads) and their separate [companion checksums](https://github.com/Kit3713/AgentMeter/releases/download/v0.9.7/Companion-SHA256SUMS).

Verify desktop and CLI downloads against [SHA256SUMS](https://github.com/Kit3713/AgentMeter/releases/download/v0.9.7/SHA256SUMS). See [release checks and limitations](../Desktop/README.md#release-checks) and [Windows fixes and retest steps](../Desktop/windows-verification.md).

### Connect Claude Code on Windows and Linux

Open **Usage → Quotas → Connect usage… → Connect Claude quotas**, then use your signed-in Claude Code terminal normally. AgentMeter preserves existing status lines and shows whether Claude has sent fresh limits. A token count from Claude Desktop alone does not confirm a subscription report. [Setup details](../Desktop/README.md)

## Try a reading without a background collector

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

## Get started on macOS

**Mac compatibility.** Versions 0.9.2 through 0.9.4 mistakenly required macOS 27.4. Version 0.9.5 targets macOS 14 and checks the deployment target in the app and CLI before signing.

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

The first import waits for this choice. Missing folders can mean the provider has never run. Run a task and reopen AgentMeter. For separate accounts, add a unique label and a separate log directory per account, then save and reopen. Accounts sharing logs cannot be separated. AgentMeter supports [per-profile Claude and Codex quotas](installation.md#multiple-accounts). Setup allows up to 32 sources including default entries. The menu shows up to five active sources. The sidebar shows all active sources. Use Settings to edit them.

Both desktops and the headless CLI recognize dedicated API feeds under `~/.agentmeter/feeds/ProviderName/`. Give each provider or account its own folder. Reopen the dashboard to pick up newly added folders. On Mac, choose **Cloud / other • usage JSONL** to configure a folder manually. A configured folder takes precedence, even when tracking is switched off. A previously indexed feed can still appear in history after its folder goes offline.

Write newline-terminated `.jsonl` records like the one below. Supply current ISO 8601 timestamps, a unique ID per event, a model name and integer token counts. Input excludes cache reads. Session is optional and shortened for display.

```json
{"timestamp":"2026-12-23T12:00:00Z","id":"r1","session":"example","model":"custom","input":22,"cached":100,"output":14}
```

## Local data and removal

AgentMeter reads local session files, which may contain sensitive content, to extract usage fields. It stores usage event timestamps and counts, source labels and paths, disk samples, aggregate counters, model names, shortened session identifiers, Claude Code session titles and quota samples under `~/Library/Application Support/AgentMeter`. The SQLite index retains recorded usage and minute summaries locally until removed. The latest impact snapshot contains AI-related process names and PIDs. Disabling a source hides its usage and stops new log collection. The optional Claude integration also stores a private settings backup there. Treat this directory as sensitive. Local monitoring keeps usage on the machine. The provider’s own CLI may contact its service for quotas. If you enable Fleet, shared reports or a phone feed, selected readings can leave this machine. Direct SSH snapshots may include model names. Linked exports omit them. Keep private feed URLs, cached reports and host labels out of public issues.

Before removing an aggregator, run `agentmeter fleet hub off`, turn off its private proxy route and [stop any configured watcher](../FLEET.md#per-user-installation-and-startup). Remove redundant connections on the machines that poll it.

To remove, quit the app, remove only the AgentMeter statusLine entry from your Claude settings if you enabled it, then remove the helper symlink and application. Keep the backup until you verify your settings. Deleting local snapshots is optional.
