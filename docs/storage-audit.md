# Checking disk writes during an AI job

Run a short check during a representative build, then another while the machine is idle. Compare the results alongside the longer-term `agentmeter storage --since 7d` report. A 10-second sample cannot establish the weekly rate. Use [folder scans](storage-folders.md) to measure space that remains allocated and [drive health](storage-health.md) to check device-wide endurance.

```sh
agentmeter help storage audit
agentmeter storage audit --seconds 10 --start --json
agentmeter storage audit --seconds 3 --start --labels --json
```

Each check requires explicit confirmation and a duration of 1–30 whole seconds. Omit `--json` for text. There is no scheduled audit. A local check returns its results to the caller and keeps the sample out of history. A [managed check](storage.md) requires a separate grant, preview and approval. Its bounded receipt returns to the requesting controller. Both checks use the existing permissions of the reporter. Isolated test profiles decline sampling.

| Platform | What one check measures |
| --- | --- |
| [macOS](storage-mac-audit.md) | Process disk I/O during the sample, changes on disk0 and available NVMe host writes. These counters can cover different volumes and intervals. |
| [Linux](storage-linux.md) | Block I/O charges to eligible groups of AI processes and whole-device writes. A shared or changing group can prevent attribution. |
| Windows | Completed disk requests observed during the interval, matched to an eligible issuing thread where possible. Ordinary process transfer counters can include network and other I/O, so the audit excludes them. |

Inspect `source`, `state`, `partial` and `notes` before using the byte counts. Unavailable values appear as JSON null. A valid command can report a denial or no eligible targets. Invalid arguments fail before starting a sample.

## Identify a build tool

Start the short check while the compiler is already running. On Windows its issuing thread and launch chain must survive the full window. Use a shorter sample when builds finish quickly. Each command starts a new check. There is no saved audit to relabel later.

On Windows and macOS the `writers` list ranks up to twelve verified combinations of provider, role and executable chain by `writeBytes`. Neutral labels such as `Provider 1` and `Tool 2` apply only to this result. Opt in with `--labels` to see local provider names and executable basenames. A synthetic Windows row might show `Codex · codex.exe → powershell.exe → rustc.exe · child · 8192 B · 2 writes`. The writing executable is the last item in `chain` and is also available as `name`. The ancestors give context. They receive no extra copy of those bytes.

On Windows `completedWrites` counts the matched disk requests. On macOS `samples` counts contributing measurements. Neither metric counts distinct files. A tool reached through a different provider or launcher can appear on a separate row. The check never reads the files being written or requests their paths.

For a measured total, add the displayed writer bytes and `otherWriterBytes` to reconcile with `aiWriteBytes`. A positive remainder sets `writersTruncated` and includes verified bytes outside the ranking or lacking a usable name. `unassignedWriteBytes` on Windows is separate. Those requests have no verified AI link. Uncertain matches disappear from the ranking even when the machine-wide counter is available.

## Windows disk events

The Windows check opens one short-lived [system trace session](https://learn.microsoft.com/en-us/windows/win32/etw/configuring-and-starting-a-systemtraceprovider-session) named `AgentMeter.DiskAudit`. It uses the existing access of this user. Windows may deny access even when normal disk and process monitoring works. AgentMeter never requests elevation, modifies permissions or takes over another session. A name conflict or unavailable session slot returns `busy`.

The check requests [disk I/O and initiation events](https://learn.microsoft.com/en-us/windows/win32/etw/diskio) across the computer. It filters to writes and reduces events in memory. AgentMeter requests no trace file, file naming events, command lines or stack traces. Executable basenames and process ancestry are checked locally against the same catalog as the regular monitor. Process, thread and request identifiers stay inside the check.

For a link, the [write start](https://learn.microsoft.com/en-us/windows/win32/etw/diskio-typegroup2) and [completion](https://learn.microsoft.com/en-us/windows/win32/etw/diskio-typegroup1) must fall within the window, share a request key and report the same issuing thread in their payloads. The eligible thread, its process, intermediate launchers and its AI owner must remain alive through verification. The monitor and its own children are excluded. A recognized process counts as direct even if it was launched by another agent. Other verified descendants, such as a compiler, count as children. No write enters both groups.

| Windows result | How to interpret it |
| --- | --- |
| `observedWriteBytes`, `completedWrites` | Sum and count of decoded, nonempty completed write requests across all disks. If no such events were verified, the byte total is unknown. |
| `directWriteBytes`, `childWriteBytes`, `aiWriteBytes` | Bytes matched to stable threads. The first two terms sum to the third. Zero matched bytes means no eligible matches were observed. |
| `unassignedWriteBytes` | Observed bytes without a usable link. This includes unrelated traffic and may include delayed system writes originally caused by AI tools. |
| `hostBracketBytes` | Independent change in the Windows PhysicalDisk total over a slightly wider interval. It can include setup and teardown. Never add this value to the event total. |
| `unmatchedWrites`, `invalidEvents`, `eventsLost`, `buffersLost` | Evidence about missing or unreliable matches. Any lost events or buffers, malformed write payloads or a smaller surrounding host total suppress all attribution. |

A partial sample can still contain verified matches. New or short-lived threads, write-back caching, inaccessible processes, incomplete requests and the check's limits can leave writes unassigned. The check considers up to 8,192 process entries, 131,072 thread entries and 4,096 candidate threads. The pending request table has 16,384 slots with four slots per hash bucket. Collisions can reduce coverage. Unsupported Windows event layouts do not produce attributed totals.

Use the dialog’s cancel button or Ctrl+C in the Windows console to request a clean stop. Cancellation discards the sample. The app [stops its own session by handle](https://learn.microsoft.com/en-us/windows/win32/api/evntrace/nf-evntrace-controltracew) on completion and handled failures. A forced process termination can leave a Windows session active. If a stop cannot be confirmed or the name stays busy, ask the system administrator to check for an orphaned AgentMeter session. Do not stop other logging sessions.

Disk requests can be cached, combined, redirected or sent to virtual devices. Their byte count cannot determine how many physical flash cells changed or which application caused a percentage point of SSD wear.
