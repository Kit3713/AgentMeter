# Review AI app privacy

**[Security & Privacy in 0.9.5](security-0.9.5.md)** · [Monitoring coverage](behavior-monitoring.md) explains the source and age of each observation and which sensors are unavailable. The experimental behavior tests use synthetic records. They do not enable continuous surveillance.

Open **Security & Privacy**. In 0.9.4 use **Diagnostics → Overview → Privacy & permissions**. Select an app, then **Show review** to jump to a setting or observation that deserves a closer look. A review marker is a suggestion to check scope. It does not mean an app disclosed your data.

Choose **Observed activity** to start with behavior. For example, if you intended to run a local model, look for **Remote execution** in the Local AI feed. Then check the runtime’s cloud setting and the network observations. A server bound beyond loopback may be intentional on a shared machine. An established connection alone cannot tell you whether a model request left the computer.

| Section | What the result means | Next step |
|---|---|---|
| Observed activity | Linked processes, child tool categories, storage or transfer rates, a TCP snapshot, and recent usage counters when reported | Recheck during a task. Compare **Activity → Execution tree**, **Performance** and **Storage → Live I/O** on that machine. |
| Configuration | Explicit preferences found in a supported base file plus review guidance | Check the project, active profile, account policy and the settings of the actual service. A runtime option can override the file. |
| OS permissions | Supported package declarations and local instructions | Check actual grants in the system settings for the desktop app, terminal, editor or service account. |

## First-use checks

Read the [development coverage and limitations](security-0.9.5.md#first-use-review) before relying on a watch. Current settings review includes selected file-rule categories and package version checks, including Claude Code's user-scope MCP settings. A rule can warrant review without evidence of a file being read. [Private alerts in Fleet Connect](private-alerts.md) provide a separate, human-verified view for local and CLI-only machines. Existing privacy grants and reports have no access to those events.

## Read a specific computer

```sh
agentmeter doctor --privacy
agentmeter doctor --privacy --json
agentmeter doctor --machine studio --privacy --json
agentmeter doctor --machine studio --privacy --inspect --json
```

The first two commands review this computer. The third reads the selected computer’s existing report. The last asks the selected reporter for a current reading over the existing Fleet connection. It does not contact software publishers, execute an AI tool or grant access. **Copy summary** copies counts, platform, age and report scope. Normal CLI output and JSON are more detailed. Review them before sharing.

A shared connection can show activity already in its report. It cannot report private settings or supply a detailed connection check. Those require a current direct enrollment and explicit `insights` **and** `ai-privacy` permission on a 0.9.2 or newer reporter. The machine owner can review these in **Fleet → Management → Grant read-only tools**. A new grant replaces the previous grant, so retain any other permissions still required. Headless owners can use the same [grant preview and approval](fleet-management.md) with the CLI. Upgrading grants nothing automatically.

The controller checks the installation identity and receipt lifetime. A detailed report can be read from its cache for at most 15 minutes and never past the grant expiry. An offline controller cannot learn of a change until it receives an updated grant or a refusal. Expired readings are ineligible even if cache housekeeping has yet to remove them. A snapshot can become historical sooner. The controller never fills missing information from its own computer. Only the computer being reviewed can open its own OS settings.

## Reading a result

- **Web searches**, **Web page fetches** and **Tool calls** count reported requests. They can overlap. A tool request alone does not confirm a successful action or an upload.
- **Remote execution** counts records explicitly marked remote by a supported local usage feed. The marker may be absent from the feed even when another server did the work.
- **Audio tokens** describe reported input or output. A file or a recording can supply audio. The counter cannot prove microphone access.
- **Recorded context** shows input, cached tokens when available and output. It cannot tell you what text was shared or how many network bytes moved.
- **Child tools** are categories observed in the process tree. These can include a shell, browser, transfer client, archiver, build tool, script runtime or version-control client. Short tasks and delegated work can be missed.
- **Established TCP** distinguishes loopback from other connections. Non-loopback can include another address on the same machine, the LAN, a VPN or an internet service. A listener does not prove reachability. A connection does not establish direction, content, amount transferred or who started the task.
- **Storage activity** is process I/O. Windows transfer counters also include networking and device I/O. A process write does not measure an upload or SSD wear.

## Coverage by platform

| Host | What AgentMeter checks | Where to verify |
|---|---|---|
| Mac | Supported app bundle declarations, including Codex, Claude, ChatGPT, Cursor, Antigravity, Ollama, LM Studio, Windsurf and GPT4All | Open System Settings and check **Privacy & Security**. Include the app that launched the CLI. |
| Windows | Recognized Codex, ChatGPT and Claude packages and their declared capabilities when available. Supported Win32 installations supply product metadata only. | Open the relevant Windows privacy page. Check desktop application access and working-folder permissions as well. |
| Linux | Supported Alpaca and GPT4All Flatpak declarations in standard locations, plus known runtime services where observable | Review desktop permissions, portal grants, package overrides or the service account. A headless server has no settings window. |

Across all three platforms an explicit check can read a limited set of user preferences for Codex, Claude Code, Gemini CLI, Grok and Ollama. This check uses known default locations only. Multiple profiles, custom locations, managed policy and project overrides can change the active behavior. An app may have an installation record, a settings file, a process or indexed activity without all four. An app family may include both a CLI and a desktop app.

A network check is a one-time sample of up to 128 eligible processes belonging to the reporting user. It requires a matching process lifetime. Other users, isolated services, short-lived connections, UDP and local IPC can be missed. An incomplete check may still show a connection it observed. **Unverified** and **Inconclusive** mean there is insufficient evidence for a negative result.

Recent request counts use the latest 24 hours of indexed responses for enabled profiles. Each profile contributes at most 4,096 rows with a combined budget of 16,384 divided among the profiles. An incomplete sample is labelled. Each metric has its own reporting count. A zero applies only to records that included that counter. When a metric is absent the provider may have omitted it. No scan of conversation text starts when you open this view.

**Privacy of the review** · The report excludes prompts, responses, file contents, commands, private tool names, network endpoints, personal paths, model names and account identifiers. Settings and package metadata are interpreted on the selected computer. Review never changes an app's rules or an OS grant. See [research, evidence and limits](ai-privacy-research.md).

## CLI fields

Read `privacy.apps[].observations` on an explicit JSON review. Omitted observations are unknown. Compare the host, source, report time, `historical` and the individual timestamps before using a value.

- `requests` gives the UTC start and exclusive end, latest indexed response, sample limit flag, response count, per-metric totals in `counts` and reporting counts in `known`. The `remote-execution` marker is supplied only for explicitly remote responses.
- `tcp` gives the check time, eligible processes checked, partial coverage, categories seen and optional child categories. A missing category in a partial sample is inconclusive.
- `readBps` and `writeBps` are bytes per second with the stated `basis`. `tokens.hostDay` identifies a known reporting-day boundary. The day begins in the reporter’s time zone.
