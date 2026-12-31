# Diagnostics and privacy measurement audit

Diagnostics answers several separate questions. **Overview** combines the
latest activity findings with system checks. **Incidents** looks for sustained
or repeated signals. **Privacy & permissions** identifies evidence worth
reviewing on the selected computer. A warning or review marker is a reason
to investigate. A count alone cannot establish a problem's cause.

## How the counts work

| Figure | What contributes |
| --- | --- |
| Overview warnings | One per warning in the resource and activity report, plus one per system or driver warning. Distinct findings can have identical descriptions after Fleet removes the underlying labels. |
| System checks | Rows under System, Drivers and Collector. The health object reports `checks`, `measured`, `unknown` and `warnings`. Measured plus unknown equals checks. Warnings are a subset of measured checks. |
| Updates | Installed tool and AgentMeter version comparisons are separate from health totals. A recognized installation can lack a supported version. One cached OS update finding can cover many packages. |
| Agents to review | Distinct enabled sessions eligible for the Attention view. Reported waits and local inference are separate. A recent session can have several review reasons while contributing one session. |
| Incident counts | `assessed` counts eligible rule and scope pairs after filtering. `active` includes acknowledged and cooling-down findings. `suppressed` identifies those muted notices. `matches` precedes the display limit. A poll with no notices can still have active incidents. |
| Fleet coverage | Revoked hosts are excluded from the visible host count. A current report counts toward `freshResources` only if it contains a usable resource observation in the last 150 seconds. A fresh report can still lack enough history for a trend. |
| Privacy | `detected` counts distinct supported sources, including usage feeds and app families. The report's `reviewCount` counts sources with review markers. Each source counts its own marked rows. Several markers can refer to one app. |

An empty or unavailable collector snapshot cannot establish that the computer
is healthy. The system summary uses **Waiting for evidence** when every
system check lacks evidence. A generic reminder about macOS driver updates
with no recorded build adds no positive measurement. Historical reports
describe conditions at capture. Update suggestions and privacy review
markers do not increase the current activity warning count.

## Release checks and update outcomes

**Check all** requests 28 public feeds for 22 comparable product IDs. Twenty
have one feed, Grok CLI has three and Antigravity CLI has five. A single
installed product contributes at most one comparison. The feed count is
independent of the number of detected tools. For the released 0.9.3
implementation, see the [original 22 sources](https://github.com/Kit3713/AgentMeter/blob/v0.9.3/docs/developer-system.md).

Use the [selected machine’s release evidence](../src/Engine/ReleaseCatalog.swift)
to choose a channel. Missing version, unrecognized channel, missing target
architecture or a failed matching feed cannot establish that a newer release
exists. An unrelated success cannot clear that failure. A version comparison
can be correct even when the installed tool requires a manual update.

[Launch monitoring](../src/Engine/ToolUpdateLaunch.swift) checks for a reported
nonzero exit during a 250 ms wait. Scheduling delays and later failures limit
what it detects. No launch acknowledgment proves installation. Confirm the
installed version with a new inventory. Local and managed requests on a
reporter share a 120-second per-tool reservation. At exactly 120 seconds the
reservation expires. The reservation never stops a running updater.

[Channel tests](../Tests/Portable/ToolChannelTests.swift),
[Update Center tests](../Tests/Portable/UpdateCenterChannelTests.swift)
and [Fleet tests](../Tests/Portable/FleetToolUpgradeTests.swift) cover
channel choice, eligibility, retry timing and changes in authorization.

## Thresholds and clocks

| Scope | Numeric boundary |
| --- | --- |
| Saved process readings | Current through 90 seconds of age. A clock lead of up to 5 seconds is tolerated. The same freshness test applies to saved memory and swap. |
| Immediate resource warnings | Defaults are at least 60% AI CPU, 25% AI memory relative to physical capacity, or 25,000,000 written bytes/s. Use the configured thresholds attached to the sample. Skewed CPU is excluded. |
| System checks | Below 10% available disk space, below 5% available physical memory, below 5% of a nonempty Linux swap allocation free, or a soft file limit below 1,024. At exactly those boundaries there is no low-value warning. |
| OS updates and drivers | A cached update count greater than zero, an explicit restart request or a reported display-adapter problem qualifies for review. Supported update evidence must have been checked within the preceding 86,400 seconds. |
| Live session signals | Recent includes the 120-second boundary. Attention includes a flagged running session or a flagged session in the last 900 seconds, excluding the older boundary. A busy session with no activity for at least 300 seconds produces an informational prompt. |
| Live usage and quotas | A usage increase needs at least three records on each side, strictly more than triple the earlier volume and a rise above 100,000 fresh input plus output tokens. Quota review uses rounded remaining percentage at or below 15% or an eligible forecast before reset. |
| Quiet incidents | The owner's quiet interval must reach 600 seconds. A job also needs 900 seconds of age, a verified lifetime, no observed child, less than 0.005 cores and zero measured reads and writes. An explicitly incomplete process survey or partial task counters cannot establish that the job was quiet. |

Process I/O coverage counts complete pairs, including measured zeros. A
readable write counter does not establish that a process wrote anything.
Process memory can overlap and can include compressed memory. The
[performance audit](audit-performance.md) defines the platform-specific
units and explains the macOS available-memory estimate. Low free space and
swap occupancy are different signals from memory pressure.

The incident window ends at the selected second and spans the preceding
900 seconds. Each resource signal gets one observation per distinct UTC
minute. A median requires ten measured minutes, including a reading no more
than 150 seconds old. A change rule also needs two earlier 15-minute windows
with at least ten measured minutes each. Historical change tests use the
larger of the absolute threshold and four median absolute deviations.
For example, the current CPU warning at 60% and the sustained CPU incident
at 80% may legitimately disagree. The [incident rule table](diagnostics.md#when-a-finding-appears)
lists the remaining evidence requirements. The [short-window Fleet checks](../FLEET-DIAGNOSTICS.md)
use their own five recent and fifteen earlier minute buckets.

## What privacy evidence establishes

| Evidence | What can be said |
| --- | --- |
| Configuration | An allowlisted base setting was present. Workspace, account, administrator or session choices can override it. |
| Installed application | A supported installation or package supplied metadata. CLI and desktop variants can belong to one family. An installation, a saved policy and an active process each have separate evidence. |
| OS declaration | A supported app described a purpose or requested a capability. The current grant and actual use remain unverified. Review the app, terminal or launcher on the target. [Apple purpose descriptions](https://developer.apple.com/documentation/bundleresources/information-property-list/nsmicrophoneusagedescription), [Windows capabilities](https://learn.microsoft.com/en-us/windows/uwp/packaging/app-capability-declarations) and [Flatpak portals](https://docs.flatpak.org/en/latest/sandbox-permissions.html#portals) |
| Process activity | A recognized process or service was observed. Child counts are included in the process total. A child category alone establishes no command result, file access or upload. |
| Process I/O | Whole bytes per second over an accepted 0.1–95 second pair, rounded down. A displayed zero can include rates below 1 B/s. Windows counts files, devices and networking together. These rates cannot identify uploads, contents or recipients. |
| TCP snapshot | A matched process held an established connection or listener at the check. Loopback and other addresses are separate. A non-loopback peer can be on the same machine. A wildcard listener establishes no external reachability. [TCP states](https://www.rfc-editor.org/rfc/rfc9293.html#section-3.3.2) |
| Indexed response metadata | Counts can describe reported requests, tool calls, searches, page fetches or audio tokens. Counters can overlap. A request alone cannot establish execution, success or microphone use. Remote execution requires an explicit local-feed marker. |

The one-shot TCP check considers at most 128 eligible process lifetimes and
prefers directly linked clients before children. It never opens a connection.
If only part of the survey was checked, an observed connection remains useful,
but an empty result is **Inconclusive**. Permission errors, unsupported
adapters and a lost process lifetime can leave the result unverified.
Unobserved UDP, interprocess communication, transient connections and other
users' processes can escape this snapshot. Capture times for process,
connection and usage observations can differ.

Recent request aggregates cover `[cutoff − 86,399, cutoff + 1)` in Unix
seconds. The reader divides 16,384 rows among at most 128 enabled mapped
profiles, with an additional limit of 4,096 rows per profile. It reads each
profile newest first. `known` counts responses that actually reported each
field. Missing fields contribute neither zero nor a reporting record. A
supported count outside 0 through 1,000,000,000 is skipped and marks the
sample limited. The context summary omits a family cache total if reporting
coverage is incomplete, while a verified zero stays visible.

The ordinary shared route uses existing tool totals only. A group rate can
include only the processes with usable pairs. Shared reports omit those pair
counts, so a missing `partialIO` means unknown coverage. A value of `true`
marks a known gap. A detailed Fleet
review requires matching identity, current authorization and both
`insights` and `ai-privacy` scopes. No local permissions or connections
fill a gap for a selected computer. A fresh envelope cannot make an old
process reading current. The [privacy guide](ai-privacy.md) describes
the grant lifetime, copy-summary scope and data excluded from reports.

## Verification

`DiagnosticsAuditTests` uses fabricated counters, saved-report shapes,
injected TCP flags and isolated contexts. It covers exact threshold edges,
fresh envelopes around stale readings, missing counters, repeated session
IDs, anonymous app-family grouping, shared I/O coverage,
partial and confirmed-zero cache totals, and duplicate process identities.
All seven cases passed in a disposable profile. The existing Diagnostics,
Developer System, Fleet Doctor, Resource, Privacy Activity and Privacy
Integration suites also passed in the shared run. The standalone Mac
classification cases and the Windows portable reducer passed with
synthetic socket metadata. These checks made no connection or permission
change. The Qt developer-check fixture covers identical redacted warnings.
