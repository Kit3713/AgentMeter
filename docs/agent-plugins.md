# Use AgentMeter in Claude Code and Codex

The 0.9.6 plugin packages the same eight tools for both clients. It runs the local `agentmeter mcp` process over standard input and output. It has no background network listener and requires no extra model key. A plugin does not give either agent additional access to a remote machine. [Private alerts](private-alerts.md) can only be opened in the desktop viewer after you verify your identity.

## Install the MCP bundle

For clients that import MCP bundles, download [AgentMeter 0.9.6 MCPB](https://github.com/Kit3713/AgentMeter/releases/download/v0.9.6/AgentMeter-0.9.6.mcpb) and check its [SHA-256](https://github.com/Kit3713/AgentMeter/releases/download/v0.9.6/AgentMeter-0.9.6.mcpb.sha256) before importing it. It includes the CLI for Apple silicon macOS, x64 Windows and x86-64 Linux. Your client needs to support platform overrides. The bundle itself is unsigned. The Mac executable retains its Developer ID signature. Platform security policies may limit installation.

The server runs on the computer where your MCP client launches it. It uses local history and existing Fleet permissions. Two tools can set or change local watchdogs. Review the [tool list](#try-it) before connecting. Choose one installation method per client to avoid duplicate tools. The bundle has its own version, so updating the desktop app does not update it.

## Install from GitHub

Install [AgentMeter](installation.md) first. Make sure `agentmeter --version --json` runs in the same environment as the agent. Choose the full plugin **or** the [MCP-only connection](#just-the-mcp-server) in each client. The full plugin includes a skill with instructions and the local MCP tools.

### Claude Code from GitHub

```sh
claude plugin marketplace add Kit3713/AgentMeter#v0.9.6
claude plugin install agentmeter@agentmeter-plugins
claude mcp get plugin:agentmeter:agentmeter
```

### Codex from GitHub

```sh
codex plugin marketplace add Kit3713/AgentMeter --ref v0.9.6
codex plugin add agentmeter@agentmeter-plugins
codex mcp get agentmeter
```

These commands use the release tag to get a specific version. They add a user-configured marketplace. They do not imply that the plugin has been reviewed or listed in either client’s official catalog. Restart the session or reload plugins if an open session does not pick up the new tools.

## Install from the download instead

1. Install [AgentMeter 0.9.0 or later](https://github.com/Kit3713/AgentMeter/releases/latest). Run `agentmeter --version --json` in the same environment as your agent. If the command is missing, add the installed CLI directory to the agent’s PATH and restart the client. On Windows and Linux, keep all files in the extracted CLI bundle together.
2. Extract **AgentMeter-0.9.6-Agent-Plugins.zip** from the release. Keep the extracted **AgentMeter-Plugins** folder. Open a terminal in the folder that contains it. For example, if you see **Downloads/AgentMeter-Plugins**, start in **Downloads**. If you use a source checkout, substitute its full path for `./AgentMeter-Plugins` below.
3. Choose your client below. Review the install prompt. Restart the session or reload plugins if necessary.

### Claude Code

```sh
claude plugin marketplace add ./AgentMeter-Plugins
claude plugin install agentmeter@agentmeter-plugins
claude mcp list
```

Use `/agentmeter:agentmeter` or ask Claude to use AgentMeter. The server should appear as `plugin:agentmeter:agentmeter`. See [Claude Code plugins](https://code.claude.com/docs/en/plugins-reference) and [local marketplaces](https://code.claude.com/docs/en/plugin-marketplaces).

### Codex

```sh
codex plugin marketplace add ./AgentMeter-Plugins
codex plugin add agentmeter@agentmeter-plugins
codex mcp list
```

Ask Codex to use `$agentmeter`. The server name is `agentmeter`. The plugin includes a local skill and an MCP server. Availability depends on the host’s plugin and workspace policy. See [Codex plugin packaging](https://developers.openai.com/plugins/build/plugins).

## Just the MCP server

This option exposes the eight tools without the plugin’s skill. Use it only when that client does not already have the AgentMeter plugin or another server named `agentmeter`. The Claude Code example uses the current user’s settings.

```sh
# Claude Code
claude mcp add --transport stdio --scope user agentmeter -- agentmeter mcp

# Codex
codex mcp add agentmeter -- agentmeter mcp
```

Check the registration with `claude mcp get agentmeter` or `codex mcp get agentmeter`. To undo this option, run `claude mcp remove --scope user agentmeter` or `codex mcp remove agentmeter`. The plugin removal instructions below apply only to a full plugin installation.

[Claude Code MCP setup](https://code.claude.com/docs/en/mcp) · [Codex MCP setup](https://developers.openai.com/codex/mcp)

## Try it

- “Check both Codex windows. Tell me which one might stop this build first, and compare recent pace with my usual week.”
- “Show the last 28 days of use, then compare Mondays and Tuesdays. Keep dates with no reading separate.”
- “Compare power on this computer and my Fleet. Explain any missing GPU attribution.”
- “Set a watchdog when Claude reaches 80% of the weekly allowance. Keep the ID and alert me when it fires.”

| Tool | What it returns |
|---|---|
| `plans` | Per-account windows, current pace, a supported personal forecast and optional local evidence. A selected host supplies its own shared windows. |
| `activity_days` | Calendar dates and weekday summaries for this computer, one cached machine or Fleet. |
| `resources` | System and linked CPU, memory and I/O, service measurements and verified waits. |
| `power` | System watts, estimated AI shares and covered energy where available. |
| `developer_checks` | Current local installation observations or an authorized cached report, with previously checked release versions. |
| `watchdogs` | Local rules, one timer by ID or aggregate counts from saved machine reports. |
| `set_watchdog` | A new local ID for a countdown, heartbeat or metric threshold. |
| `change_watchdog` | An explicit check-in, cancellation or acknowledgment for one local ID. |

The agent tools omit local timer names and private session titles. The client can send the returned numbers, host aliases and version information to the model you're using. Check your client’s tool permissions before sharing results. The installed plugin does not authorize installs, billable work, remote actions or approval of waiting agents.

## How far the tools can go

Since 0.9.3, `power` includes the basis for a live system reading. The AI share is an estimate. `resources` separates host writes from process activity and includes a child-process rate when known. For a detailed build chain or [request-level energy comparison](laboratory.md#compare-output-per-joule), use the CLI below with the user's permission to run local commands. These queries are separate from the eight MCP tools. Prefer summaries, and avoid sharing private process labels or other machine details with an agent unnecessarily.

```sh
agentmeter storage writers --since 7d --by chain --json
agentmeter lab --since 24h --details --json
agentmeter manage inspect studio storage writers --since 7d --by chain --source cached --json
agentmeter manage inspect studio lab --since 7d --details --source cached --json
```

Replace `studio` with the selected machine. Cached results require an existing authorized report. Verify source, age and coverage before acting. The agent's developer checks cannot install updates. A managed update requires the [separate review and grant](verified-updates.md#start-a-tool-update).

## Wait without polling the conversation

A rule lives in the local AgentMeter profile. Have the agent run `agentmeter timer wait ID --json` as a background command, using the ID returned by `set_watchdog`. The command prints one JSON line when it finishes. A script can also set and wait in one step.

```sh
agentmeter timer set --watch quota-used --provider claude --window 7d --at-least 80 --wait --json
```

Claude Code’s [Monitor tool](https://code.claude.com/docs/en/tools-reference#monitor-tool) can relay the line to an active conversation. Its own timeout can end before AgentMeter’s. Reattach to the same timer on timeout. In Codex, use the available task runner or ask to check the timer ID later. The integration does not inject input into another process, start an agent or guarantee a closed session will reopen. A desktop collector can also notify you after you enable notifications. See the [watchdog guide](watchdog-timers.md) for exit codes, measurement gaps and authorized Fleet operations.

## Remove

```sh
claude plugin uninstall agentmeter@agentmeter-plugins
claude plugin marketplace remove agentmeter-plugins
codex plugin remove agentmeter@agentmeter-plugins
codex plugin marketplace remove agentmeter-plugins
```

Run only the commands for clients where you installed it. Removing a plugin leaves AgentMeter’s archive and existing rules in place. Use `agentmeter timer list` to review them.
