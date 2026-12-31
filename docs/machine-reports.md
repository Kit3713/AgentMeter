# View another computer in AgentMeter

[AgentMeter](../README.md) · [Guides](../README.md#guides) · [How we measure](measurement-audit.md)

For the same dashboard on a different computer, use the machine selector. For a comparison use Fleet. Start with [the connection overview](fleet-dashboard.md), [shared folders](#shared-folders-on-all-platforms) or [a headless reporter](#basic-resource-only-reporting).

## Use a tool on another machine

Select **This computer** in the sidebar and choose a directly enrolled machine. Keep the same question in view as you switch hosts. The source and age above the report tell you which machine answered and when. For the CLI, replace `studio` with the enrolled name.

```sh
agentmeter manage list --dashboard --selected studio --json
agentmeter manage tools studio --json
agentmeter manage inspect studio storage writers --since 7d --by chain --source live --json
agentmeter manage inspect studio storage writers --since 7d --by chain --csv
```

The last command exports the same selection from the controller’s cache. A live read needs the reporter’s permission. Changes have a separate approval step. See the [desktop guide](fleet-tools-ui.md), [CLI reports and filters](fleet-tools.md), [coverage and saved views](fleet-coverage.md) and [access setup](fleet-management.md). The same commands work with headless reporters.

## Direct connections in the Mac dashboard

1. Open **Fleet → Machines → Connections → Add computer or server**. Choose a saved SSH computer or enter its short hostname, IPv4 address or SSH alias.
2. Pick Windows or Mac/Linux. Check the model-sharing option and select **Connect**. When you continue from **Remote setup → Set up viewing**, the reporting alias is blank and model sharing starts off.
3. Choose the computer in the sidebar to open its dashboard. Return to **Connections** for the expanded report and connection controls. Run `agentmeter machines --json` locally to query the same saved samples. **Disconnect** stops collection and removes that local report.

Each host needs a trusted, noninteractive SSH login from this Mac. Tailscale can provide the route. AgentMeter leaves SSH configuration, keys and firewall rules unchanged. Windows uses the per-user AgentMeter Qt installation under LocalAppData. Mac and Linux servers need the native `agentmeter` CLI on PATH or in `~/.local/bin`. A server can run headless. An inference endpoint alone cannot expose the machine's process and resource counters.

The dashboard polls once a minute while running, including when its window is hidden. It keeps up to one hour of resource samples in Application Support. Each connection runs one aggregate report. Token totals require local logs on the remote host. Model names are optional. Snapshots include anonymous recent session counters. They exclude prompts, commands, paths, session identifiers and account credentials. An unavailable host ages out of live totals after 150 seconds. Refresh retries immediately. Reuse the same machine label across connection methods to avoid double counting.

## One local query for the fleet

On macOS, Windows and Linux the dashboard and CLI share the same connections for the current user. In **Fleet → Machines**, choose **Connections → Fleet aggregator** on Mac or **Connections and details → More… → Aggregator…** in Qt to share your local and direct readings. For a server, see [install and configure over SSH](../FLEET.md). The first automatic watcher for a profile polls the registered hosts. Another open dashboard can read the cache. Replace `studio-pc` and `lab` below with your reporting aliases.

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

## Shared folders on all platforms

Open the connections window under **Fleet → Machines** and choose a private reports folder. AgentMeter picks up new host files automatically. Fleet shows this computer, trusted SSH connections and shared reports together. The optional speed monitor remains available on the Mac desktop panel. Set up a dedicated synced directory or mount a private share on each machine. For Tailscale, use an existing file share mounted via the server’s tailnet address. Give each host a different label. Tailscale alone does not transfer these files.

On a Mac or Linux runner, replace the folder with its local mount point.

~~~sh
agentmeter report --name studio --details --models --folder "/Volumes/AgentReports" --every 30
~~~

For the Qt runner on Windows, Linux or Mac, use the executable from the [desktop guide](../Desktop/README.md).

~~~powershell
agentmeter.exe report --name workstation --details --models --folder "Z:\AgentReports" --every 30
~~~

The reporter runs until stopped. On macOS, add `--announce` to the Swift command to advertise the alias on the LAN via Bonjour. No metrics are served on the network. The Fleet page discovers nearby advertising names while open. Use folder discovery across networks. Model names are opt-in with `--models`. Omit that flag for sensitive deployments.

Add `--history` to the reporting command for a resource chart per host. The sender retains the last sample per minute for the current run, up to an hour. It writes these measurements inside the existing report. History is off by default and restarts empty. The [format guide](../METRICS.md#fleet-history) describes the fields and limits.

Read **Fleet → Machines** or use `agentmeter machines --json` on any desktop platform. The `--name studio` filter selects that exact host for both the list and totals. Use `--compact` for totals only. Only fresh hosts contribute to the rollup. CPU is weighted by logical cores on reporting hosts. Each host counts tokens from its own midnight. Machines with copied logs can duplicate usage. Use one reporter per physical host with unique logs.

`report --name HOST` shares aggregate resource counters and runtime families. Add `--tokens` for provider totals or `--details` for tool-level impact, recent agent estimates and token costs. Detailed reports can include numeric local usage totals for today, seven days and all recorded time where history exists. `--models` and `--snapshot` imply details. Snapshots go to standard output only. Model identifiers require `--models`. The legacy Qt `--report HOST` form retains its detailed dashboard or indexed scan behavior.

## Basic resource-only reporting

The native Mac app remains a menu bar collector when its window closes. Settings can slow hidden sampling and open the app quietly on later launches. No additional daemon is needed on that Mac.

A second Mac or Linux machine can run just the headless reporter. Build with `swift build -c release` on the host (Linux needs Swift and SQLite development headers). Choose a dedicated private directory already shared or synchronized between your machines. Run this on the host, adjusting the folder and host label.

```sh
.build/release/agentmeter report --name lab-server --folder "$HOME/AgentReports" --every 30
```

Keep the reporter running in a terminal or a user-managed service. Ctrl-C stops it. Without `--every` it measures once. Without `--folder` it prints a one-second JSON sample to standard output. No service is installed automatically.

In the connections window under **Fleet → Machines**, select the local copy of that folder. The same reports are available with `agentmeter machines --json` or `agentmeter machines --folder DIR --name lab-server`. Each host replaces one small file named after its unique label. Use separate labels for each publisher. Basic reports contain aggregate counters and runtime families. They omit prompts, command arguments, process IDs, project names and model identifiers. Folder reporting does not start a listener. The separate phone option uses a loopback-only endpoint.

The dashboard reads up to 64 reports, each at most 16 KiB. Keep clocks synchronized. A report older than 150 seconds or more than 10 seconds in the future is marked stale. Reports are snapshots, separate from local history and token accounting. CPU uses each host’s logical processors. Linux reports summed RSS, which can include shared pages multiple times. [Linux I/O](storage-linux.md) uses paired thread counters. Earlier reporters may count completed children again. Host CPU does not account for container quotas.
