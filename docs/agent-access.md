# Who can ask AgentMeter for data?

In **AgentMeter 0.9.7**, choose **This computer → Security & Privacy** on the desktop. You can keep command-line access, block assistant tools, or block both. Recording is a separate choice. On a fresh installation both interfaces are allowed and hourly recording is off, so an ordinary read creates no access history.

**If you want to keep an agent with terminal access from querying AgentMeter, choose Block MCP and CLI.** A shell command looks the same whether a person or an assistant launched it. Check that local system verification works before restricting access. Restoring access, turning off recording, reviewing counts and clearing history require verification on that computer.

| Setting | MCP tools | CLI data queries and subscriptions | Native dashboard and built-in panels |
| --- | --- | --- | --- |
| Allow both | Available | Available | Available |
| Block MCP | Blocked | Available | Available |
| Block MCP and CLI | Blocked | Blocked | Available |

## What changes when you restrict access?

- [Claude Code, Codex and other MCP clients](agent-plugins.md) can still negotiate the protocol and see the public catalog. AgentMeter checks every valid tool call on an open connection, including requests to create or change a watchdog. A blocked call returns a generic error without a reading.
- The stronger setting also blocks shell scripts, terminal widgets and desktop add-ons that invoke the CLI. It covers the Qt live-query socket and legacy reports. A running Glance or privacy stream checks again before the next reading. A waiting timer cannot return its result through a blocked CLI. Existing [watchdogs](watchdog-timers.md) continue to run. A change cannot retract previously delivered data or cancel work already underway.
- Help and version information remain available. Claude’s standard status-line callback can still submit counters and display the allowance it supplied. The background Fleet watcher can continue collecting while its normal data output is suppressed.
- The desktop’s own views, collectors, saved reports, mobile exports and existing Fleet grants are separate. This setting does not delete data, revoke sharing, lock an already visible screen or change provider permissions.

## How to read the counts

Turn on **Record hourly counts** to group interface decisions by hour, CLI or MCP, operation category, scope (local, one managed computer or Fleet) and outcome (allowed or blocked). A decision means the interface accepted or rejected the request. An allowed request can still fail because a reading is missing, stale or outside a grant. Invalid command attempts may be counted before argument validation. The totals cannot identify the person or agent responsible.

One subscription counts once. A later denial can add a blocked decision. Periodic successful checks on that stream, public handshake messages, internal refreshes and collector work are excluded. The Qt socket checks permission again on data reads without double-counting successful CLI requests. Direct file reads and other programs’ access to provider logs are invisible here. Treat gaps as unknown, especially if storage or the recording service was unavailable.

Each group stops at **60+** per UTC hour. The desktop shows the current hour and the previous 23 full hours. Slots are reused when the corresponding hour comes around again. Turning off recording stops new entries. Old slots can remain on disk until reused. **Clear history** removes all 24 slots, including entries outside the visible period. Filesystem snapshots and backups can outlive that action.

## Where the data lives

This feature adds an `AgentAccess` directory under the OS account’s AgentMeter support directory. It holds a small policy, an empty coordination file and up to 24 hourly files. Each slot contains its hour, schema version and 132 bounded integer counters. The counter array covers two interfaces, three scopes, eleven operation categories and two outcomes. Serialization is limited to 512 bytes per slot before encryption and 8 KiB per stored slot. A saturated group stops rewriting the file.

The journal does not store command arguments, prompts, paths, names, machine IDs, URLs, tool results or private alerts. The policy stays readable to the application so a background query never needs an unlock prompt. A missing policy inside an existing controls directory, unreadable policy or unsupported format blocks programmatic reads. A completely absent directory denotes a new installation.

| Platform | Protection of the new hourly files |
| --- | --- |
| macOS and Linux | The owner gets a private directory with mode `0700` and files with mode `0600`. These files are not individually encrypted by AgentMeter. |
| Windows | The directory inherits the local application-data folder’s permissions. New production slots use Windows account encryption through [DPAPI](https://learn.microsoft.com/en-us/windows/win32/api/dpapi/nf-dpapi-cryptprotectdata). A protection failure does not fall back to an unencrypted file. |

These safeguards limit ordinary access through AgentMeter. They do not turn an agent running under your OS account into a separate user. Such software may still read or change files, call application libraries, use previous binaries or access other applications’ records. Windows account encryption shares that account boundary. Existing archives, logs and caches are unchanged. For stronger isolation, run untrusted tools under a separate account or in an isolated environment without access to the monitored profile.

## Fleet and headless computers

A request for another computer is governed on the computer handling the request. For example, a plugin on your laptop asking for a server’s cached usage counts as an MCP request on the laptop with machine scope. Neither the server name nor the data returned goes into the journal.

The selected machine view derives support guidance from the reported version and freshness. Older reporters need an update. An unknown or stale version leaves support unconfirmed. No policy, recording status or request counts travel with the machine report. A controller cannot change these settings, clear history or verify on another computer’s behalf.

The [permissioned Fleet service](fleet-management.md) retains its existing enrollment and grant checks. Restrict or revoke those grants separately when needed. Legacy SSH reads that invoke the ordinary report command will stop under the strongest setting. A CLI-only collector can keep running. Changing its access controls requires a local desktop with system verification. There is no terminal unlock command.

[Private alerts](private-alerts.md) have a separate consent and review process. Enabling request history does not put private notices into a CLI response, MCP result or Fleet dashboard.

## Implementation and verification

The [policy](../src/Engine/AgentAccess.swift), [file checks](../src/Engine/AgentAccessFiles.swift), [hourly counters](../src/Engine/AgentAccessJournal.swift) and [platform protection](../src/Engine/AgentAccessProtection.swift) live in the shared engine. The [portable tests](../Tests/Portable/AgentAccessTests.swift) exercise isolated profiles, a connected client, mid-stream revocation, bounded storage, invalid policies and selected reporters. [Protection tests](../Tests/Portable/AgentAccessProtectionTests.swift) use disposable files. They do not verify a real Windows account’s keys.
