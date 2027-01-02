# What a security warning means in AgentMeter 0.9.7

[Set up private alerts](private-alerts.md) · [Platform coverage](security-coverage.md) · [Earlier snapshot checks](security-0.9.5.md)

**A warning means several observations occurred close together.** For example, imagine a hosts file notification followed 45 seconds later by a trust settings notification. A background watch can group these for review. Compare the time with installers, network changes and other work you approved. The observations may have different causes. AgentMeter cannot establish which tool made the changes, whether data left the machine or whether anyone acted maliciously. It does not stop activity.

## What can trigger a banner

[The same rules](../src/Engine/GuardIncidents.swift) run on each reporting computer. They group selected observations within two minutes. A single configuration edit, browser access or TCP sample stays quiet. A review can still show an individual notice.

| First observation | What else must be present in that window |
| --- | --- |
| Hosts, trust or user startup settings | A different system settings area among hosts, trust, startup and network configuration, or a Fleet policy change |
| Hosts, trust or user startup settings | An optional SSH or cloud file access notice, or an eligible TCP observation |
| An SSH or cloud file access notice | A different sensitive file category and an eligible TCP observation |
| A Fleet policy change | An SSH or cloud file access notice and an eligible TCP observation |

Order does not matter. TCP observations cover an AI-linked listener beyond loopback or a non-loopback connection by an AI-linked child. A persistent positive sample alone does not keep raising warnings. Related activity can merge. The watcher suppresses repeats composed entirely of the latest group’s categories for ten minutes. A polling gap over five seconds interrupts the comparison.

**No warning** can mean nothing matched, checks were incomplete, or the desktop could not receive a result. Check the time, coverage and connection before drawing a conclusion. A failed check is never a quiet confirmation.

## Coverage and time limits

The [native watcher](../src/Engine/GuardMonitor.swift) checks for OS notifications roughly once per second. The desktop checks its local watcher about every five seconds and selected reporters about every 30 seconds. Slow connections, sleep, unavailable sources and system notification settings can delay or suppress warnings.

The eleven standard areas cover selected settings for Codex, Claude Code, Claude, Gemini CLI, Grok and Ollama, plus Fleet policy, hosts, startup, network and trust settings. A covered area may have just one armed source. Some notices reflect directory entries, registry keys or file replacement. Many writes to the same area can count as one affected area. A known interruption or missing source can result in **Partial coverage**.

- [Linux](../Observers/Linux/README.md) can also monitor access notifications for selected SSH, cloud, home environment and browser files belonging to the current user. File replacement, absent targets, memory mapping and filesystem support can leave gaps.
- [Windows](../Observers/Windows/README.md) can use future matching Security event 4663 version 1 records for six fixed locations if auditing and access already permit it. Use of the ReadData or ListDirectory right cannot establish how many bytes were read. The watch does not change audit policy.
- [macOS](../Observers/macOS/README.md) can monitor selected changes and review remote access notices. It has no equivalent local file-access source here.
- [Optional TCP checks](../src/Engine/GuardOptions.swift) use a process sample up to 90 seconds old, recheck up to 128 eligible process lifetimes and run about every 30 seconds. They can miss short-lived work. A listener may be unreachable and a connection does not identify direction, traffic contents or an upload.

| Limit | Applies to |
| --- | --- |
| Up to 24 hours | Latest notice per area and up to five warning groups in the current background watcher’s memory. No backfill. An earlier stop, expiry or restart can erase observations. |
| 30 minutes, with 15 minutes of recent notices | Temporary local watch. Older private report readers also use a 15-minute reporting window. |
| 1–24 hours | Protected review approval, starting at preview and ending no later than the parent Fleet grant. Apply the preview within five minutes. |
| Current grant and reporting process | Warning-only sharing. It has no separate 24-hour approval. A desktop must opt in again after exit. A configured CLI launch can start a fresh watch while the grant remains valid. |
| Up to 90 seconds | One sealed report. An earlier permission or Fleet freshness cutoff can invalidate it. |
| Up to 45 seconds | A verified detail view. Leaving the foreground hides details. |
| Up to five minutes | Optional follow-up from the first report request. It can signal an individual new notice and stops at the first positive. It never opens details automatically. |

## What leaves the reporter

A desktop that has opted in can ask an authorized reporter for a [generic warning](../src/Engine/GuardNotice.swift). The reply includes a check time, expiry, partial-coverage flag, whether a private review route is offered and a random identifier when a warning is pending. The identifier lets the desktop suppress duplicates. It can reveal that a warning exists or changed. It contains no category, event count or file name. The viewer can request this signal without a human prompt. A reporter owner must explicitly enable the feed.

An [encrypted review](../src/Engine/GuardWire.swift) can include fixed categories and times, grouped warnings, monitored sources and gaps, and the time and counts behind a TCP check. No process names, commands, endpoints, account names, paths or file contents are included. The viewer must confirm the same live collector, approval and installation before showing the result. A restart, replacement grant or withdrawal can invalidate an unopened report. The extra [five-minute check](../src/Engine/GuardFollow.swift) uses a short-lived value from the first verified report. It cannot decrypt another report.

The reporter [seals each private report](../SharedCore/GuardSeal.c) to the approved RSA-3072 recipient with OAEP and SHA-256. The ciphertext is 384 bytes even when no activity was observed. The [reporter](../src/Engine/GuardReporter.swift) retains up to eight pending reports for one-time confirmation. The recipient’s private key stays on the viewing computer. Withdrawal cannot erase previously delivered copies from someone who already has the corresponding key.

There is **no durable private event log**. Desktop preferences, enrollment and approval information, keys, signed registrations and request audit records can persist. A [generic check](../src/Engine/GuardNoticeMailbox.swift) briefly stages a request and authenticated response. A private review briefly stages a request and encrypted reply. A crash may leave temporary files. Logs can reveal the timing of checks. The OS can retain banners. Dismissing a reminder does not erase information already seen or copied. A compromised computer, privileged user or screen capture can expose information outside the app’s protections.

## Verification

[Background fixtures](../Tests/Portable/GuardBackgroundTests.swift) cover quiet events, grouping, interrupted sampling, capacity and expiration. [Notice fixtures](../Tests/Portable/GuardNoticeTests.swift) cover missing grants, revoked access, conflicting owners, older reporters and mismatched replies. [Protected review tests](../Tests/Portable/GuardReviewTests.swift), [separate processes](../Tests/guard_processes.sh) and [independent sealing checks](../Tests/GuardSeal.py) exercise approval, scope, request binding and one-use confirmation in disposable profiles.

[Mac](../Tests/SecurityAlertsMac.swift) and [Qt](../Tests/PrivateReviewPanels.h) use synthetic UI inputs. The [Windows delivery fixture](../Tests/guard_delivery_windows.ps1) uses a separate test channel. These checks do not establish delivery from a particular Windows Security log, successful native prompts on a real desktop or a detection rate. Verify the current route, permissions and coverage on each intended machine before relying on the feature.
