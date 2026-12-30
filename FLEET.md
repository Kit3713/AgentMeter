# Fleet setup

Start with [diagnostics and polling controls](FLEET-DIAGNOSTICS.md). Open **Fleet → Machines** for connections and live readings. Use [Fleet → Management](docs/fleet-management.md) for host identity, tags, history sync, access grants, approvals and recovery. Monitoring a machine does not enroll it for control.

To work on a specific computer, choose its name from the [desktop machine selector](docs/fleet-tools-ui.md). For a headless reporter, use [managed reports and saved views](docs/fleet-coverage.md). The controller can ask the reporter about its own resource use, storage, usage, accounts, limits, local models, costs or diagnostics. Each report shows its origin, age and permission. The reporter keeps its private files and performs the calculations locally.

Choose one always-on machine as your aggregator. A Mac, Windows desktop or Linux server can collect its own readings plus reports from trusted SSH peers and a shared folder. The desktop and CLI share settings for the same user. The phone reads one private HTTPS feed. If a laptop sleeps, its row ages out and the server keeps collecting other machines.

## Set up from any desktop

In **Fleet → Machines**, open **Connections…** on Mac or **Connections and details** in Qt. If the reporter already has AgentMeter, go straight to **Add computer or server…** on Mac or **Add via SSH…** in Qt. Otherwise, **Remote setup…** can verify the installation and take you to **Set up viewing…** in one visit. Only the OS carries over. Choose a trusted reporting alias that reaches the profile running the collector. An alias for a different user can lead to an empty history on the same computer. Model names start turned off in this handoff. Closing the form leaves existing access unchanged.

Use a restricted reporting key for routine viewing where possible. A login that can install software may also have broad shell permissions. The setup flow never grants access to extra reports or changes the server's SSH key policy. For full dashboard details, the selected installation must have a separate [scoped enrollment](docs/fleet-management.md#connect-an-authorized-controller). See [connection measurements and tradeoffs](docs/fleet-transport-research.md).

1. Open the connections window. Choose **Remote setup…** on Mac or **More… → Remote setup…** in Qt. Choose a computer you administer using its existing SSH alias. Select the target OS. Review the plan before applying. Repeat only for specific machines you want to administer.
2. For a fresh installation, select **Install matching release**. The target downloads the published version matching the controller, checks SHA256SUMS over HTTPS and installs for the SSH user. This requires GitHub access from the target. Existing installations are preserved. For upgrades, use the normal installer or replace a stopped CLI manually.
3. For an optional aggregator, give it a unique name. Choose phone summary, SSH export or both. Saving phone settings generates a new private address. Use a neutral alias because names appear in reports.
4. Enter a peer alias **as configured on the target**. The target must already be able to run SSH without a password prompt and trust the peer's host key. Choose reporter for a single host or linked aggregator for a whole fleet. Enable Windows for a Windows peer. Repeat for additional peers, leaving installation, role and login task unchecked to keep the existing settings.
5. Run the dashboard there or select **Start watcher at user login** once for a background collector. The first watcher owns automatic polling. A second dashboard reads the shared cache. Do not run two watchers under different users.
6. On your laptop, open the connections window under **Fleet → Machines**. Choose **Add computer or server…** on Mac or **Add via SSH…** in Qt. Select the aggregator option and give this computer's name on the aggregator under Exclude. Once verified, disconnect any redundant direct polls from the laptop. The aggregator will still collect them. The desktop shows local data separately from remote totals.

For local sharing, open **Fleet → Machines**. Choose **Connections → Fleet aggregator** on Mac or **Connections and details → More… → Aggregator…** in Qt. Turning off the role stops the phone endpoint and SSH export. It leaves existing direct Fleet connections intact.

## Set up from any CLI

Use your own aliases. These examples assume the controller already trusts the server, the server trusts a Mac called laptop and a Windows machine called office, and all run as users with access to their own AI tools.

```sh
# Preview without making an SSH connection
agentmeter fleet setup server --os linux --install --hub central --phone --share --add laptop --start

# Run the reviewed plan on this one machine
agentmeter fleet setup server --os linux --install --hub central --phone --share --add laptop --start --apply
agentmeter fleet setup server --os linux --add office --windows --apply

# Observe everything from the laptop using one cached link
agentmeter fleet add server --hub --exclude laptop
agentmeter fleet refresh server
agentmeter fleet --json
agentmeter fleet --by agents --limit 5 --details --json
agentmeter fleet --by quotas --host office --json
agentmeter savings --fleet --json
```

Use `--os macos` or `--os windows` for other targets. The separate `--windows` flag describes the peer being added. A target can be reached via an SSH alias with ProxyJump. AgentMeter never forwards credentials, scans a network or asks one server to install software on its neighbors. An aggregator can add a monitoring link to another aggregator with `agentmeter fleet setup server --os linux --link family --apply`. Configure the remote peer's own SSH access separately.

## Manual configuration

Install a desktop or the matching headless package on each machine. A reporter only needs the CLI on the remote user's PATH. On Linux, symlink the launcher inside the extracted AgentMeter-CLI directory into ~/.local/bin. On Windows, the default installation directory under LocalAppData also works.

```sh
# Run on the aggregator
agentmeter fleet add laptop --no-models
agentmeter fleet add office --windows --no-models
agentmeter fleet hub central --share --phone
agentmeter fleet hub
agentmeter fleet watch
```

Keep watch in the foreground or use your service manager. The GUI polls automatically when running. `fleet refresh` performs one explicit poll. `fleet list` lists connections. `fleet remove ALIAS` disconnects and removes that cached report or bundle. `fleet hub off` disables publication. A failure during remote setup may leave previous steps applied. Check the target before retrying.

### Per-user installation and startup

| Target | Installer target | Optional watcher |
|---|---|---|
| Linux x86-64 | CLI under ~/.local/opt with ~/.local/bin/agentmeter | systemd user service agentmeter-fleet.service |
| Windows x64 | CLI in %LOCALAPPDATA%/Programs/AgentMeter | Interactive logon task named AgentMeter Fleet followed by the username |
| Apple silicon | Gatekeeper-assessed app in ~/Applications with CLI symlink | LaunchAgent io.github.kit3713.AgentMeter.Fleet |

Startup is opt-in. Existing startup definitions are preserved. Linux requires a running systemd user manager and a working ~/.local/bin/agentmeter. For operation without any login, use a user manager already configured to persist after logout or have the server administrator supervise `agentmeter fleet watch`. macOS and Windows login tasks require the user's interactive login. For a server with no desktop session, use a service manager appropriate to the host. Windows needs PowerShell, macOS and Linux need curl. For other architectures or offline machines, build locally and configure without `--install`.

To remove a watcher, first stop its task and disable it in your OS. For Linux run `systemctl --user disable --now agentmeter-fleet.service`. For Windows use Task Scheduler. For Mac use `launchctl bootout gui/$(id -u) "$HOME/Library/LaunchAgents/io.github.kit3713.AgentMeter.Fleet.plist"`. Remove only the corresponding AgentMeter watcher definition after stopping it. Disabling publication leaves monitoring and its cached history intact.

## Private phone connection

The phone setting starts a read-only HTTP endpoint bound exclusively to **127.0.0.1:8098**. There is no public bind setting. A local HTTPS reverse proxy on the aggregator makes it reachable to your authorized private clients.

1. Choose a private hostname with a certificate your phone trusts. Forward HTTPS to `http://127.0.0.1:8098` on the same machine. Preserve the entire request path. Restrict the proxy to trusted LAN or VPN clients and disable request path logging. Never publish this feed through a public proxy or public port forward.
2. If you use Tailscale, a private Serve endpoint is an option. Check `tailscale serve status` for conflicts first. On a free port, for example, run `tailscale serve --bg --https=8443 http://127.0.0.1:8098`. Use its private HTTPS address including the port. Review [Serve documentation](https://tailscale.com/docs/reference/tailscale-cli/serve) and restrict access in your tailnet policy. Do not enable Funnel.
3. Copy the private path in Fleet settings or use `agentmeter fleet hub address` on the server. From another controller use `agentmeter fleet address server` (append `--windows` for a Windows server). Use a private terminal. Do not paste the result into issues, logs or agent conversations.
4. Append that path to the HTTPS address and paste the whole URL into the phone app. Anyone who knows this bearer URL and can reach the proxy can read the summary. Re-enable the phone role to rotate the path if shared inadvertently. Disable the proxy separately when retiring the service.

The phone uses host labels, last-seen times, AI CPU, memory, available write rates, tokens, estimated agents, provider windows and local savings. The original [phone relay](Phone/README.md) remains available for dedicated AI speed monitor data. The built-in feed does not infer live model speed from token volume. Use one feed per phone.

## Federation and data quality

- Each linked aggregator returns a single cached export of itself and its direct SSH and shared-folder reports. Explicitly link each fleet you want to observe. Imported fleets never enter the SSH export. This prevents loops even when two aggregators subscribe to each other. The private owner phone feed includes linked fleets.
- SSH export shares all direct machines with authorized callers. It omits model names, titles, paths, commands, prompts, session IDs and credentials. For another person, use a separately provisioned, restricted SSH key limited by the SSH server to the fixed command `agentmeter fleet export`, with forwarding and terminal access disabled. Never give another observer your ordinary login or private key. The export setting cannot restrict a user who already has full shell access.
- Only a controller with its own SSH administration access can install or configure a target. Linking a fleet grants no administrative access. Agents can read cached data without initiating SSH. Do not grant an AI unrestricted SSH access solely to read metrics.
- Use unique, consistent machine labels. The same label across routes counts once, with fresh direct data preferred. Machines using different aliases or synchronized copies of the same logs can still double count. A linked hub's name must be distinct from its direct hosts. A consumer may explicitly exclude its own label.
- Samples expire after 150 seconds. Stale machines retain their last observation time without increasing live totals. Quotas expire independently. A partial indicator means the source has incomplete coverage. Token counts use each machine's local day. Estimates are not invoices. Repeated subscriptions across machines should never be summed as independent capacity.
- Up to 16 connections, 64 visible machines and 4 MiB per linked bundle. Oversized or invalid bundles are rejected. Prior valid reports remain subject to their original expiry. When a peer cannot be reached, verify its SSH alias, trust, system type, version and clock, then refresh.
