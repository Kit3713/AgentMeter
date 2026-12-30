# Use AgentMeter in Claude Code and Codex

The 0.9.0 plugin packages the same eight tools for both clients. It runs the local `agentmeter mcp` process over standard input and output. It has no background network listener and requires no extra model key. A plugin does not give either agent additional access to a remote machine.

## Install

1. Install [AgentMeter 0.9.0 or later](https://github.com/Kit3713/AgentMeter/releases/latest). Run `agentmeter --version --json` in the same environment as your agent. If the command is missing, add the installed CLI directory to the agent’s PATH and restart the client. On Windows and Linux, keep all files in the extracted CLI bundle together.
2. Extract **AgentMeter-0.9.0-Agent-Plugins.zip** from the release. Keep the extracted **AgentMeter-Plugins** folder. Open a terminal in the folder that contains it. For example, if you see **Downloads/AgentMeter-Plugins**, start in **Downloads**. If you use a source checkout, substitute its full path for `./AgentMeter-Plugins` below.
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
