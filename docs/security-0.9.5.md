# Security & Privacy · 0.9.5

[Milestone](https://github.com/Kit3713/AgentMeter/milestone/4) · [Workspace issue](https://github.com/Kit3713/AgentMeter/issues/33) · [Ongoing security board](https://github.com/users/Kit3713/projects/1)

**Available in 0.9.5.** Open Security & Privacy from the sidebar. [Private alerts](private-alerts.md) require a separate opt-in. [Test results and limits](https://github.com/Kit3713/AgentMeter/wiki/Private-alerts-evidence) cover the desktop and CLI-only reporters.

![Windows reporter with synthetic saved settings, access expiry and selected scope](../website/static/security-preview.png)

## Review private notices

Use [Private alerts](private-alerts.md) to watch supported configuration changes. Open **Fleet → Machines** and choose the shield or **Security** beside a computer to open that computer’s Security & Privacy page. Select a CLI-only computer in Fleet Connect to open its encrypted report after human verification. A regular privacy review has no access to those notices. The private watch requires separate approval on the reporter and runs inside its single collector. After verification the viewer can check for new notices for five minutes. A fresh verification is required to open another report. Optional file-access notices and sampled AI connections require extra consent. Each has independent coverage. No rule infers an upload by joining them.

## Try a comparison

Open **Security & Privacy** with ⌘8 on macOS or Ctrl+8 in Qt. Select the computer where the tool ran. Check the report time, the permissions and **Monitoring coverage** before interpreting a missing reading. Review the current flags even if you just installed the app. The initial snapshot does not make a risky setting safe.

Turn on **Watch changes** to compare the selected computer with its first eligible reading. For example, change a harmless setting in a disposable test profile and wait for the next sample. Local review can compare saved preferences, reported app versions, app declarations, linked tool categories, process counts and TCP categories. A difference after an update cannot establish that the update caused it. An exact package reference cannot establish what code ran.

```sh
agentmeter privacy
agentmeter privacy --watch --samples 3 --json
agentmeter privacy --machine studio --watch --samples 3 --json
agentmeter privacy --machine studio --inspect --json
```

Replace `studio` with an existing machine. The CLI watch emits one line per check including the first. It waits 30 seconds between checks. Omit `--samples` to continue until interrupted. A single review also remains available via `doctor --privacy`. The CLI watch and desktop sessions are independent. Requesting an explicit inspection is a separate operation.

### Scope and gaps

- Watching a selected host reads permitted reports on the controller. It does not start remote polling. A basic report can compare already-shared process and child counts for supported providers. Absence of a provider or a count stays unknown. Detailed settings and connection checks require Insights and AI privacy permission. A **Recheck** can request a new authorized snapshot. The reporter supplies the evidence, including on a headless installation.
- Inactive, stale or inaccessible samples cannot report current differences. A scoped receipt expires after at most 15 minutes, or earlier when its grant ends. Selection, identity, scope and clock changes can start a new comparison. A repeated cached sample adds no independent evidence. Older reporters may lack some readings.
- The comparison is held in the viewer process. Leaving the workspace or stopping watch discards its baseline. The engine bounds comparisons to eight concurrent sessions and expires idle baselines after two minutes. There is no new on-disk watch history. The existing Fleet snapshot cache retains its existing lifetime. Redacted support text and the agent plugin omit this comparison. This comparison has no access to private notifications. It installs no privileged service, blocking rule or agent hook.

### What counts as a difference?

The [comparison engine](../src/Engine/PrivacyMonitor.swift) pairs observations for the same computer, evidence scope, tool and field. For baseline keys B and current keys C, the denominator is the number of keys in their intersection. The numerator counts pairs with unequal values. The comparison excludes instructions, ambiguous controls and unknown values. A current flag without an earlier value can be shown for review separately. No overlap produces an unavailable result. A setting changed and restored between two samples may never appear. A value that returns to baseline stops counting as a difference.

Process counters describe observed process populations. TCP comparisons require a complete eligible snapshot for that tool. A connection can be inbound or outbound. Non-loopback does not prove an internet connection, an upload or a particular destination. OS permissions and package declarations describe possible access. They cannot establish that an operation happened.

### First-use review

[Fixed rules](../src/Engine/PrivacyRuleTargets.swift) run on the first requested review and every later eligible review. They do not wait for the watcher to collect two samples. Starting a watch does not reset review status. Review is user-initiated. Installing the app does not silently scan a home directory.

For supported Claude Code and Gemini file rules, the reader looks at explicit allow entries. It can also classify Claude sandbox write exceptions and supported active Codex filesystem rules and writable roots. A small set of literal path components maps to SSH or cloud configuration, cookies, keychains, environment files, startup locations, trust settings, hosts, AI client settings or AgentMeter. A matching name can refer to unrelated or synthetic content. Selectors are not resolved or executed. A shell command, ask or deny entry cannot by itself generate this flag. Absence of a match never establishes safety. The check cannot see effective ACLs, all glob variants, undeclared access or actual file reads.

Two additional combinations prompt review when explicit fields coexist. One combines fewer approval prompts with broad sandbox scope. The other combines text logging with enabled telemetry or an exporter. Neither proves a runtime action. For local AI, a fresh non-loopback TCP observation suggests checking LAN clients, downloads and inference settings. It cannot establish an upload.

Only fixed categories and existing typed settings can reach a viewer with both grants. A new reporter requires an explicit category request before adding these fields. Legacy viewers get the earlier payload. A stale response carries historical evidence only. No new scope is granted. See the [threat coverage table](security-coverage.md).

### Package review

The configuration reader checks selected bare `npx` and `uvx` launch forms in Codex and Grok TOML, Gemini JSON and Claude Code user-level JSON. It prioritizes recognizable floating references, then unknown selectors, then exact versions. It never executes the command. It omits names, arguments and package details from the resulting category. Disabled configurations, arbitrary wrappers, remote services, Claude project definitions and unsupported files do not establish a pin. The optional field requires the existing privacy grant. Earlier reports without the field stay readable.

Claude's [user configuration](https://code.claude.com/docs/en/mcp#user-scope) uses a separate home-level file. For an explicit local review or an authorized negotiated request, the reader can read up to 256 KiB from `~/.claude.json`. It processes only the top-level MCP definitions, with a 128-server limit. It does not follow configuration references or open project files. The input file can contain unrelated personal data. No account fields, per-project definitions, launch arguments, server names, environment values or credentials enter the resulting summary. A missing, oversized, invalid or unreadable file cannot establish package safety. The independent Claude settings report remains usable.

## What is proven

Local preflight on January 1, 2027 UTC, using disposable profiles. These are development results. Hosted operating-system checks and release validation remain separate.

| Check | Evidence | Limit |
| --- | --- | --- |
| Shared engine | 1,068 Swift tests passed. A two-sample CLI check detected a change in approval behavior and a change from an exact to a floating fixture version. Both names were withheld. | A controlled example cannot provide a real-world detection rate. |
| Desktops | 36 native dashboard checks and 13 Qt checks passed on a Mac. The Qt desktop and panels also passed at 125% and 150% offscreen scaling. | Physical Windows DPI, native Linux desktop interaction and assistive technology still need verification. |
| [Linux](../Observers/Linux/README.md) | Linux 6.12, x86-64, btrfs. Four unprivileged controlled one-byte self-reads passed. A separate inotify check observed creation and atomic replacement of a disposable configuration. | Unprivileged fanotify masks other process IDs. inotify cannot identify the writer. |
| [Windows](../Observers/Windows/README.md) | Windows 10.0.26300, x64. Three controlled 37-byte reads were corroborated. None of nine idle, seek-only or EOF controls produced a positive read. Nine file-change trials passed. | The child cooperated. These tests do not attribute arbitrary file reads or identify the writer of a settings change. |
| [macOS](../Observers/macOS/README.md) | Three runs of a vnode notification check detected a write and replacement of a disposable file. Neighboring file writes were excluded. | A notification on an object has no reliable actor or file content. Endpoint Security live delivery remains untested. |

The original Linux and Windows test hosts lacked a Swift compiler. The [hosted Linux run](https://github.com/Kit3713/AgentMeter/actions/runs/53083568790/job/164378689161) verified eleven configuration areas and the separate seven-file access fixture. The [hosted Windows run](https://github.com/Kit3713/AgentMeter/actions/runs/53083568790/job/164378689109) verified disposable folder and volatile registry changes, handle cleanup and mocked audit events. A skip due to missing kernel support must never count as a successful observation.

The separate [live configuration watchers](private-alerts.md) use native notification APIs. The integrated Mac test detected a disposable settings replacement, decrypted the headless report using an independent recipient and refused repeat use, stale or paused routes, an older reporter, changed identity and revocation. This used isolated profiles, simulated UI authentication and the real request parser with in-process transport. A [separate packaged Linux test](https://github.com/Kit3713/AgentMeter/actions/runs/53089890822/job/164398755741) used two disposable accounts, restricted SSH over loopback and the actual desktop bridge. It verified one collector, an independent file reader, a quiet follow-up, a repeated notice and withdrawal between delivery and opening. The viewer used a test recipient. A person still needs to verify [native authentication, session locking and real enrolled desktops](https://github.com/Kit3713/AgentMeter/wiki/Private-review-checklist).

The [Windows channel test](https://github.com/Kit3713/AgentMeter/actions/runs/53089890822/job/164398755781) used the Windows Event Log service, a dedicated temporary publisher and six production filters with the test provider substituted. The receiver observed six matching events and excluded 18 controls. The test did not use the Security channel. A real 4663 audit, including the actual field representation and authorized subscription, remains unverified.

A separate Mac debug fixture ran the native watch, helper process and viewer against disposable data in three trials. The watch reported 2.37 to 2.47 milliseconds of process CPU over 5.21 seconds idle per trial. Launch to ready ranged from 53.7 to 331.6 milliseconds. Replacing a test setting and retrieving and independently decrypting the report took 736.0 to 749.4 milliseconds. An idle profile retained the same file sizes and modification timestamps in all three trials. A separate run verified that the pending notices were absent from `brief --scan`, `privacy`, `doctor --privacy` and the MCP developer checks. These short, sequential tests used a restricted set of fixture targets. They exclude real SSH round trips, hardware authentication, normal background workloads and ongoing optional TCP scans. File metadata is not a measurement of physical writes or SSD wear. Run `bash Tests/guard_processes.sh` to reproduce the check.

### Measuring an idle private watch

Run `bash Tests/guard_processes.sh --measure-cost` as an ordinary user on macOS or Linux. In one isolated process the test warms the counters, waits 65.2 seconds without a watch, arms the reporter and validates a first encrypted request. It then measures the next 65.2 seconds with no new requests. Each interval includes a test control message. The second interval spans two 30-second checks for missing targets. No production service is started. The test finally exercises a change, review, replay refusal and withdrawal.

- CPU share of one core is 100 × the change in process CPU seconds divided by monotonic elapsed seconds. For example, a test on macOS 27.4 used 64.706 ms over 65.210 s, about 0.099% of one core. Its preceding control used 0.035 ms in 65.204 s. These are individual debug-build trials. The control runs first and the test has no steady workload, so do not extrapolate to busy systems.
- The macOS sample uses the process footprint and the process disk-write counter. In that trial the watch footprint went from 4,145,632 to 4,440,544 bytes. The write counter did not advance during either idle interval. Linux samples resident memory and [process write accounting](https://man7.org/linux/man-pages/man5/proc_pid_io.5.html). Memory values are two endpoints, with different OS definitions.
- The hosted Windows check uses a separate native [eleven-area test](../Tests/LiveGuardWindows.c) with temporary directories and volatile registry keys. It compares 65 waits alone with 65 waits and polls. It uses process kernel plus user CPU time, working set and [I/O transfer bytes](https://learn.microsoft.com/en-us/windows/win32/api/winnt/ns-winnt-io_counters). Timer granularity can hide short CPU work. Windows transfer totals include other I/O.
- The Windows trial covers only the settings adapter. The Mac and Linux tests include the private reporter, a subset of settings and, on Linux, the access adapter. These are different workloads. They exclude desktop rendering, normal history capture, optional connection checks, user authentication and ongoing SSH traffic. The process counters omit some work by the OS and other processes. Zero change cannot prove zero SSD wear.

Three further Mac trials on January 1, 2027 UTC used the [per-area follow-up code](https://github.com/Kit3713/AgentMeter/blob/dac959fc8afd169036b874f76243bfbf6fa2265a/src/Engine/GuardFollow.swift). The same disposable process waited first without a watch and then with it, without live Fleet traffic. Each row represents a fresh invocation. Times other than CPU use the monotonic clock.

| Trial | Control duration and CPU | Watch duration and CPU | One core during watch | Watch footprint, start → end | Write counter delta, control and watch | Replacement to test decode |
| --- | --- | --- | --- | --- | --- | --- |
| 1 | 65.201 s, 0.070 ms | 65.210 s, 58.015 ms | 0.089% | 4,063,712 → 4,375,008 B | 0 B, 0 B | 821.6 ms |
| 2 | 65.209 s, 0.076 ms | 65.207 s, 49.916 ms | 0.077% | 4,145,608 → 4,374,984 B | 0 B, 0 B | 801.3 ms |
| 3 | 65.205 s, 0.076 ms | 65.210 s, 30.359 ms | 0.047% | 4,145,632 → 4,375,008 B | 0 B, 0 B | 756.6 ms |

The last column starts just before the replacement and ends after decrypting the first matching synthetic report. It includes the scheduling phase, test request, handoff and independent decoding. It excludes operator interaction, SSH and confirmation on reveal. Three trials cannot establish percentiles or a maximum delay. Timing digits reflect the recorded samples. They do not indicate the precision of OS event times.

The read-evidence probes are development tests. The synthetic [device survey replay](../Tests/ObserverScenarios.swift) tests classification given three signals. None of these results proves live visibility into security-chip queries, device identifiers or security product checks. Read the [remaining approval, event and operator requirements](../TODO-0.9.4.md) before extending coverage.
