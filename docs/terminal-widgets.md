# AgentMeter in the terminal

Use a terminal status line to see when a coding agent needs input, follow an authorized build machine, or check the next plan limit. A terminal on your laptop can read a headless reporter through the same saved Fleet summaries as the app.

```text
● AM Local · cached 4s · 1 waiting · 2 busy
◐ AM builder · cached 9s · partial · 30 MB/s AI writes
AM Fleet · cached 6s · builder · Codex 5h 15% left · ≈20m left
```

These examples use synthetic data. The age is the age of the saved evidence at the time the segment was drawn. A prompt that already printed cannot update itself.

## Install the optional helper

This **macOS and Linux source kit** builds a small helper on your computer. You need [AgentMeter 0.9.7](https://github.com/Kit3713/AgentMeter/blob/v0.9.7/docs/installation.md) and Go 1.21 or later. The prebuilt CLI targets Apple silicon Macs and Linux x86-64. Check `agentmeter glance` and `go version` first. Go is only needed for the build, which uses the Go standard library without downloading packages.

The helper looks first for `~/.local/bin/agentmeter`, including the launcher's link created by the Mac app. It then checks standard folders on the host's PATH, limited to `/opt/homebrew/bin`, `/home/linuxbrew/.linuxbrew/bin`, `/usr/local/bin` and `/usr/bin`. The resolved executable and its immediate directory must be owned by the user or root and disallow group and public writes. Use a trusted installation. These checks cannot verify a publisher's signature.

1. Download [agentmeter-terminal.zip](https://github.com/Kit3713/AgentMeter/releases/download/v0.9.7/agentmeter-terminal.zip) and [verify its checksum](https://github.com/Kit3713/AgentMeter/blob/main/docs/widgets.md#verify-a-download) against `Companion-SHA256SUMS`.
2. In the download folder, run the following commands. If you already extracted the ZIP, start with `cd agentmeter-terminal`. The installer requires a new helper and sample folder. If you have an earlier copy, [save your changes and remove the old kit](#removal-and-testing) first.

```sh
unzip agentmeter-terminal.zip
cd agentmeter-terminal
sh install.sh "$HOME/.local"
"$HOME/.local/bin/agentmeter-terminal" --preset attention
```

3. Choose a [terminal integration](#integrations) and enable its sample. The installer leaves your shell startup files and terminal profiles alone.

From a repository checkout, run `sh Integrations/Terminal/install.sh "$HOME/.local"` instead of extracting a ZIP. The examples assume this prefix. If you choose another, update their fixed paths too.

## Choose what to show

```sh
"$HOME/.local/bin/agentmeter-terminal" --target builder --preset build
"$HOME/.local/bin/agentmeter-terminal" --target @fleet --preset attention --style icons
"$HOME/.local/bin/agentmeter-terminal" --preset quota --plan ag-claude --window 5h --forecast --reset
```

| Option | Choices |
| --- | --- |
| `--target` | `@local` (default), `@fleet` including this computer, or an enrolled nickname such as `builder`. A nickname is visible in the terminal and local process list. |
| `--preset` | `attention` (default), `quota`, `build`, `local` for local AI, or `fleet` for the reporting summary. Select `@fleet` to aggregate the machines. |
| `--plan` and `--window` | For quota use `first`, `codex`, `claude`, `antigravity` or `ag-claude`, and `first`, `5h` or `7d`. The first eligible row is the tightest current allowance in that selection. |
| `--forecast` and `--reset` | In quota view show the CLI's current forecast when present and the provider reset in the viewer's time zone. An estimate of time left can change before the reset. |
| `--hide-idle` | Suppress a fresh result only when wait reporting is complete and busy, waiting and expired counts are all zero. Partial or missing coverage stays visible. |
| `--style` | `plain` by default, `icons` for text symbols, `ansi` for a color-capable terminal or `status` for the state plus plain text. Use the supplied host-specific defaults in prompts. |

Use fixed options. Avoid passing pane titles, shell commands, environment text, project paths or remote session data into a status command. The helper rejects installation IDs, including 32 hexadecimal characters, and only accepts nicknames of 1–32 ASCII letters, numbers, underscores and hyphens beginning with a letter or number.

## Integrations

Choose one or several. Review and merge the relevant sample under `~/.local/share/agentmeter-terminal` before loading. Make a backup of any existing configuration.

### tmux

Add to your tmux configuration

```tmux
source-file ~/.local/share/agentmeter-terminal/tmux.conf
```

The sample appends one segment, preserves existing items and increases the right-side allowance to at least 100 characters. Edit its fixed arguments to select a computer or view. [tmux command substitution](https://man.openbsd.org/tmux.1#FORMATS) shows the preceding result until the next refresh. With an existing server ensure its global PATH can resolve the CLI.

### iTerm2

Use the [iTerm2 Python API](https://iterm2.com/python-api/examples/statusbar.html) in a trusted profile. The API is optional and requires iTerm2's own scripting setup. Copy `AgentMeter.py` into the scripts directory opened by iTerm2 and launch it through Scripts. In **Profiles → Session** enable the status bar, choose Configure Status Bar and drag **AgentMeter** into the active row. Configure its computer, view, plan, time window, forecast, reset, symbol and idle visibility there. Its [component](https://iterm2.com/python-api/statusbar.html) requests one segment every 15 seconds. No keystrokes, session contents or profile names are read.

### WezTerm

In your existing configuration, before `return config`, add

```lua
local agentmeter = dofile(wezterm.home_dir .. '/.local/share/agentmeter-terminal/wezterm.lua')
agentmeter(config, 'builder', 'quota')
```

Use `'@local'` for the computer running WezTerm. The sample owns the right status and sets the interval to 15 seconds. Merge the handler if you already use [update-status](https://wezterm.org/config/lua/window-events/update-status.html). The helper is invoked using [an argument list](https://wezterm.org/config/lua/wezterm/run_child_process.html). The active pane's remote destination never selects a host.

### SketchyBar

Add to `sketchybarrc`

```sh
. "$HOME/.local/share/agentmeter-terminal/sketchybar-item.sh"
```

The item refreshes every 15 seconds using [SketchyBar's scheduled updates](https://felixkratz.github.io/SketchyBar/config/events). Edit `sketchybar-refresh.sh` to change its fixed quota selection. Colors indicate current, attention, partial and missing results. The label retains the meaning without color.

### Starship

Merge `starship.toml` into the existing configuration. If you use a custom format, include `${custom.agentmeter}` in that format. This example hides verified idle results, and each new prompt requests a segment. Keep [Starship's output escaping](https://starship.rs/config/#custom-commands) enabled. A printed command history line is a snapshot.

## Overhead and limits

The first request starts a temporary helper for this account and temporary directory. A private Unix socket shares a single `agentmeter glance --json --watch --interval 15` stream per distinct computer and preset. Different plan filters and styles on that stream cost no additional collectors. Four simultaneous selections are supported. Further selections show unavailable until a slot opens. Subscriptions stop after about a minute without readers. To stop the relay now use `"$HOME/.local/bin/agentmeter-terminal" --stop`. The next active panel can start it again.

Only the socket and its private directory are created at runtime. Reports stay in memory. No network listener, telemetry, service registration, SSH, direct provider request, history indexing or timer acknowledgement is used. Same-account processes share access. Use a trusted CLI and helper. Readers reject mismatched scopes, expired observations and incomplete messages. Changes in Fleet permission take effect at the next saved read. A stalled stream is dropped after 38 seconds without output, and a report can expire sooner. A drawing may still remain on screen until the host next refreshes. A slow first read can briefly display **reading**. Missing commands, invalid profiles, blocked local sockets and unavailable reports yield no measurement.

## Removal and testing

Remove the configuration references and disable the component in iTerm2 before stopping the helper. Remove any copy of the iTerm2 script and then only the installed `~/.local/bin/agentmeter-terminal` file and `~/.local/share/agentmeter-terminal` sample folder. Preserve customizations before replacing a kit.

From a checkout, `python3 -IB Integrations/Terminal/package.py --output build/terminal-kit` creates a source ZIP and SHA-256 manifest in a new directory. Run `python3 -IB Integrations/Terminal/check.py` with Python 3.11+, Go 1.21+, tmux and Lua 5.4 for the isolated suite. It uses temporary profiles, a private tmux server, a synthetic CLI, and simulated host APIs. It does not launch a graphical terminal or modify your running shell. Native iTerm2, WezTerm, SketchyBar and Starship sessions still need separate checks.
