# AgentMeter for Windows with Scoop

## Desktop app and CLI

With [Scoop](https://scoop.sh/) installed, open PowerShell and check `Get-Command agentmeter -All -ErrorAction SilentlyContinue`. If it already resolves, check which copy you use before adding another. Choose either Windows Setup or Scoop to manage the app.

```powershell
scoop install https://raw.githubusercontent.com/Kit3713/AgentMeter/main/bucket/agentmeter.json
```

Launch **AgentMeter** from **Scoop Apps** in Start. Run `agentmeter --version --json` to check the CLI. The [desktop manifest](agentmeter.json) verifies the official unsigned Windows x64 Setup download against its SHA-256 digest. Scoop uses Inno Unpacker to extract the desktop, command line and libraries, then adds the shortcut and `agentmeter` command.

To update, quit the app from the tray and let active commands finish. Use `scoop update agentmeter`. To remove this copy, run `scoop uninstall agentmeter`. These instructions apply to a Scoop installation. Use Windows Settings to remove a copy installed by Setup.

## CLI only

On a Windows host without a desktop session, use the smaller [CLI manifest](kit3713-agentmeter.json). This downloads and verifies the x64 CLI ZIP. The command name is `kit3713-agentmeter`.

```powershell
scoop bucket add kit3713-agentmeter https://github.com/Kit3713/AgentMeter.git
scoop install kit3713-agentmeter/kit3713-agentmeter
kit3713-agentmeter --version --json
```

Substitute `kit3713-agentmeter` in [CLI examples](../docs/agent-cli.md). The [full plugins](../docs/agent-plugins.md) expect `agentmeter` on PATH. For MCP alone, use `codex mcp add agentmeter -- kit3713-agentmeter mcp` or `claude mcp add --transport stdio --scope user agentmeter -- kit3713-agentmeter mcp`. Use one connection per client.

Run `scoop update kit3713-agentmeter` to update the CLI-only package. To remove it, stop your own AgentMeter commands, then run `scoop uninstall kit3713-agentmeter`. Use `scoop bucket rm kit3713-agentmeter` if you no longer need that bucket.

Both packages leave history and settings in the user profile. Neither starts a background collector. See [manual downloads](../docs/installation.md#windows-linux-and-macos-downloads) and the [wiki](https://github.com/Kit3713/AgentMeter/wiki).
