# AgentMeter CLI for Scoop

This folder contains the project’s Windows x64 [Scoop manifest](kit3713-agentmeter.json). It uses the official [AgentMeter release](https://github.com/Kit3713/AgentMeter/releases/latest) and verifies the CLI ZIP by SHA-256. It installs no desktop app, service or scheduled job.

From PowerShell with [Scoop](https://scoop.sh/) installed, run the following.

```powershell
scoop bucket add kit3713-agentmeter https://github.com/Kit3713/AgentMeter.git
scoop install kit3713-agentmeter/kit3713-agentmeter
kit3713-agentmeter --version --json
kit3713-agentmeter power --sample
```

The command is named `kit3713-agentmeter` to avoid replacing another program named `agentmeter`. Substitute that command in [CLI examples](../docs/agent-cli.md). The [full plugins](../docs/agent-plugins.md) expect `agentmeter` on PATH. To register just the MCP server with a Scoop shim, use `codex mcp add agentmeter -- kit3713-agentmeter mcp` or `claude mcp add --transport stdio --scope user agentmeter -- kit3713-agentmeter mcp`. Choose one connection per client. Reopen the client if it started before the install.

Use `scoop update kit3713-agentmeter` to obtain a newer CLI. To remove it, stop your own AgentMeter commands, then use `scoop uninstall kit3713-agentmeter` and `scoop bucket rm kit3713-agentmeter`. Any AgentMeter history, connections and separately installed clients remain in place.

Prefer a one-off download? [Extract the full CLI archive](../docs/installation.md#windows-linux-and-macos-downloads) to keep the launcher and its runtime libraries together.
