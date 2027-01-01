# Windows security observations

## Opt-in Windows change notifications for 0.9.5

[LiveGuardWindows.c](../../SharedCore/LiveGuardWindows.c) watches selected configuration areas on the reporting machine. It publishes only the `active`, `changed` and `lost` bitmasks in [LiveGuard.h](../../SharedCore/include/LiveGuard.h). Each notification is a reason to review an area. It cannot identify an actor, recover the changed value, prove file access, or attribute a change to AI activity. Earlier releases do not carry this sensor.

| Category | Windows source | Limits |
| --- | --- | --- |
| AI client settings | Exact user-level Codex, Claude, Gemini, Grok and Ollama file names from the shared interface | Each ordinary parent directory is monitored directly. Project overrides, custom locations, aliases and alternate homes are outside the scope. |
| Claude MCP | Exact `.claude.json` in the home directory | Other home filenames can enter the transient Windows buffer and are discarded on processing. No subdirectory scans. |
| AgentMeter | `fleet-policy.json` in the reporter's application support directory | The change can be an expected administrative operation. |
| Hosts | `drivers\etc\hosts` under the Windows system directory | No lookup or network activity is inferred. |
| Startup | Current user's Startup folder and the current-user `Software\Microsoft\Windows\CurrentVersion\Run` key | Any matching folder file or Run value may have changed. When only one source works, both active and lost are set. Excludes RunOnce, other users and system-wide startup. |
| Proxy area | Current-user `Software\Microsoft\Windows\CurrentVersion\Internet Settings` | Any direct value can trigger the notice, including unrelated browser preferences. A specific proxy change is unconfirmed. |
| Trust area | Current-user `Software\Microsoft\SystemCertificates\Root\Certificates` | Direct subkey name changes only. No key material, certificate attributes, trust decision, nested value change or machine-wide store. |

**Access and cost.** An elevated or impersonated production caller is refused. Rechecking that condition at each poll clears pending subscriptions on denial. Closing the watch cancels outstanding reads, drains their completions and releases every handle. Each watch owns up to nine directory handles, nine event handles, three key handles and three registry event handles. A temporary key/event pair can overlap the old registration during rearm. There is one 4 KiB directory notification buffer per slot. The adapter never launches a process, opens a target file for content, enumerates a directory, reads a registry value, stores an event log or requests elevation.

**Evidence.** Each nonrecursive [ReadDirectoryChangesW](https://learn.microsoft.com/en-us/windows/win32/api/winbase/nf-winbase-readdirectorychangesw) request asks for file-name, size and last-write notices. A watched leaf matches by case-insensitive ordinal comparison. The directory must be on a fixed drive with no detected reparse or offline components. The adapter checks the resolved handle path and rechecks the volume and file identity at polling time. Renaming a file into or out of a selected name counts. An absent file can have an active parent watch. A missing parent, inaccessible filesystem or unsupported file identity can leave it inactive. A malformed batch, overflow, interrupted delivery or directory replacement marks a gap. Successfully arming a directory after a gap can set both active and lost. Cancellation cleanup may outlast the poll itself.

Registry subscriptions request `KEY_NOTIFY` only and use asynchronous [RegNotifyChangeKeyValue](https://learn.microsoft.com/en-us/windows/win32/api/winreg/nf-winreg-regnotifychangekeyvalue) with `REG_NOTIFY_THREAD_AGNOSTIC`. The next poll opens each fixed key afresh and arms its replacement before closing the old handle. A denied or missing key is unavailable. Registry notices are one-shot. Changes can coalesce, transient replacements can escape detection, and the same underlying edit may generate several notifications. Neither a quiet interval nor an active watch establishes that all activity was observed.

### Native adapter test

Run from a Windows developer shell in a checkout. This fixture requires the test-only build flag. It redirects the system paths to the disposable folder, excludes the real registry locations, and never touches an installed profile.

~~~powershell
clang -std=c11 -Wall -Wextra -Werror -DAM_LIVE_GUARD_TEST -ISharedCore/include Tests/LiveGuardWindows.c SharedCore/DeveloperTools.c -o "$env:TEMP\agentmeter-guard-test.exe" -lversion -ladvapi32 -lshell32 -lole32
& "$env:TEMP\agentmeter-guard-test.exe"
~~~

Only on disposable GitHub-hosted Windows runners, adding `-DAM_LIVE_GUARD_TEST_REGISTRY` also exercises registration and rearm on a unique **volatile** fixture subtree under the runner's current-user Software key. The test has a separate environment check for this case. Never enable this flag for a production build or an ordinary workstation.

On January 1, 2027 UTC the x64 adapter and both fixture variants compiled with Zig 0.15.2's Clang targeting x86_64-windows-gnu, treating warnings as errors. On Windows build 10.0.26300 the directory-only fixture passed nine synthetic targets, ignored an unrelated neighbor and nested file, detected a replacement and missing-root recovery, discarded a pending notice after simulated revocation and finished 32 open/close cycles with unchanged process handle count. No real profile or registry keys were tested. This result verifies the file adapter separately from Fleet and the UI. A separate [hosted Windows run](https://github.com/Kit3713/AgentMeter/actions/runs/53083568790/job/164378689109) passed the directory checks, temporary volatile-key notices, rearm, category isolation and cancellation. This did not exercise the Security audit channel.

## Optional Windows audit notices

[GuardAccessWindows.c](../../SharedCore/GuardAccessWindows.c) requires separate consent from its caller. It uses an existing Windows Security audit source under the non-elevated, non-impersonated caller. It does not request access rights, change auditing, inspect credentials, read documents, enumerate files or scan log history. If the account cannot already subscribe, the source is unavailable. A successful subscription remains **partial** because it cannot establish which objects the OS audits.

Each [future-only subscription](https://learn.microsoft.com/en-us/windows/win32/api/winevt/ne-winevt-evt_subscribe_flags) matches one exact full path in the current user's verified profile. There are no caller-selected paths. The six fixed targets represent the two default OpenSSH identity names, the AWS credentials location, the home-level environment file and the Chrome and Edge default profile Network cookie stores. Other profiles, locations, path aliases, casing differences and unconfigured audit scopes can be missed.

The service-side filter asks for version 1 of [Windows event 4663](https://learn.microsoft.com/en-us/windows/security/threat-protection/auditing/event-4663), the Windows Security Auditing provider, a File object, the fixed name and access mask bit 1. This is evidence that Windows reported use of the ReadData or ListDirectory right. It cannot establish that a file existed at a later time, that a read returned bytes, that any secret was exposed, that data left the machine, or that an AI tool acted.

Windows holds the filter while subscribed. The adapter clears its temporary profile and filter buffers, [renders only four numbers](https://learn.microsoft.com/en-us/windows/win32/wes/rendering-events) and immediately closes each event. It retains opaque subscription and signal handles, a render context and time bounds. Its only output is category masks. A changed bit can represent several matching notices. Active means subscribed. Lost stays set for all four categories to express unverified audit coverage.

Malformed evidence, unsupported profiles, rejected queries or partial setup never trigger a broader retry. A denied caller, invalid timestamps, interruption, reported delivery loss, a poll gap over 60 seconds or more than eight records for any one target in a poll discard that batch and disarm the watch. A new watch requires a fresh start. Stopping closes all subscriptions. Silence cannot rule out access.

### Reproduce the audit model without Security log access

The mock build excludes all Windows profile and log functions. It checks the generated selectors, category mapping, previous and future timestamps, unknown rights, access denial, failed setup, missing records, overload, revocation and cleanup. It accepts no input.

~~~sh
clang -std=c11 -Wall -Wextra -Werror -DAM_ACCESS_WATCH_TEST -ISharedCore/include Tests/GuardAccessWindows.c -o guard-access
./guard-access
~~~

On January 1, 2027 UTC the mock test passed on macOS and cross-compiled for x64 Windows. The production adapter linked against `wevtapi`, `advapi32` and `userenv` using Zig 0.15.2's Clang. No actual Security log or user profile was queried in those tests. The separate schema check below verifies syntax and published definitions. Actual rendered field types and native delivery on a consented, already-audited disposable Windows system remain unverified.

### Provider and query checks

The [hosted Windows schema check](../../Tests/GuardSchemaWindows.c) reads the installed event **definition** using [publisher metadata](https://learn.microsoft.com/en-us/windows/win32/api/winevt/nf-winevt-evtopenpublishermetadata). It looks for the expected event ID, version, named fields and numeric mask type. It also asks the native parser to compile the six production filters against fabricated paths on the Application channel. These future-only subscriptions close without fetching any event. The test does not open the Security channel, enable auditing or verify delivery, actual field rendering or event loss. The [January 1 hosted Windows step](https://github.com/Kit3713/AgentMeter/actions/runs/53086979190/job/164389533716) passed the provider, render context and six filter checks.

## File access research

The following development probes stay outside the shipping targets. They neither request elevation nor run a machine-wide trace. They never open actual AI profiles, act on a monitored program, publish incidents or grant Fleet permissions.

### Synthetic delivery on Windows

A separate [hosted test](../../Tests/guard_delivery_windows.ps1) builds a resource-only DLL from the [test manifest](../../Tests/GuardPublisher.man) and registers a temporary publisher on a disposable Windows VM. Its dedicated Operational channel carries only invented records. The [receiver](../../Tests/GuardDeliveryWindows.c) uses the shipping selectors with only the publisher name replaced, the same future-only subscription mode, and the production render and event-reading functions. It requires six distinct masks and timestamps. Eighteen controls exercise an unrelated name, another object type and write-only rights. The publisher is removed at the end of the run.

The [Windows Server 2022 run](https://github.com/Kit3713/AgentMeter/actions/runs/53089890822/job/164398755781) delivered all six matches and excluded all 18 controls. An earlier parser-only check passed while the delivery test still failed. The receiver now separates the three data predicates, starts with an initial drain and retries on timeout. The test uses the shipping numeric decoder.

This tests native event delivery for the declared schema. The fixture never opens the Security channel or any of the named objects. It cannot establish Security log access, the actual provider's runtime field representation, effective audit policy, successful file reads or process identity. The test publisher requires the hosted runner's existing registration rights. It is excluded from the shipping app.

### Windows user-space tests for 0.9.5

Run `python -I -B -S Observers/Windows/ScopedReadTest.py` on Windows. Add `--with-engine` in a checkout with Swift to test the scoped read through the shared rule. The runner takes no user paths or target PIDs. It creates and removes its own disposable files. `--controls` runs the portable decision and record-parsing checks without starting a helper.

### One cooperative reader

[ScopedReadTest.py](ScopedReadTest.py) gives one child a read-only handle to a 37-byte test object and four unnamed synchronization events. The parent retains the process handles and checks the PID, running state and full [creation FILETIME](https://learn.microsoft.com/en-us/windows/win32/api/processthreadsapi/nf-processthreadsapi-getprocesstimes) at both ends of a window under eight seconds. A missing grant, timeout, changed lifetime or unavailable observation cannot produce a positive signal.

[Inherited file handles](https://learn.microsoft.com/en-us/windows/win32/procthread/inheritance) refer to one object. The parent measures its [file position](https://learn.microsoft.com/en-us/windows/win32/api/fileapi/nf-fileapi-setfilepointerex) independently of the child's read result. It also samples the child's [process I/O counters](https://learn.microsoft.com/en-us/windows/win32/api/winnt/ns-winnt-io_counters). A positive fixture requires all three conditions in the same interval.

- The position advances from 0 to 37.
- The read operation count increases by exactly one.
- The read transfer count increases by exactly 37 bytes.

Only the cooperative fixture guarantees one serialized operation on the known object. Aggregate I/O can include other devices, a cursor can move independently of a read, and mapped or asynchronous operations may behave differently. The [Swift handoff](FixtureSignal.swift) maps this **invented file category** to `environmentRead` under partial coverage in the test only. A production observer cannot infer that category, intent, a physical disk read or a transfer from process totals.

### Directory change evidence

[ConfigNotice.py](ConfigNotice.py) arms one asynchronous, nonrecursive [ReadDirectoryChangesW](https://learn.microsoft.com/en-us/windows/win32/api/winbase/nf-winbase-readdirectorychangesw) operation on a dedicated temporary directory. The caller supplies an authorized, already open handle. The probe refuses reparse points and never reads file contents. Only exact UTF-16 `.mcp.json` matches in the single 4 KiB [notification batch](https://learn.microsoft.com/en-us/windows/win32/api/winnt/ns-winnt-file_notify_information) count. It discards names and returns a categorical result. No PID or read signal comes from this API.

`configNotice` means the watched name appeared in a name, size or last-write notification. `noMatch` describes only that batch. Missing consent or unsupported access is unavailable. A timeout, overflow, malformed batch or failed completion is partial. The runner drains a [cancelled operation](https://learn.microsoft.com/en-us/windows/win32/api/ioapiset/nf-ioapiset-cancelioex) before releasing its buffer. The wait limit excludes cancellation cleanup. No watch survives the call. The probe cannot prove a semantic change, identify an actor, distinguish an alias, or cover intervals between calls.

### Evidence and limits

On January 1, 2027 UTC, three consecutive runs under the existing Windows user on build 10.0.26300 with Python 3.13.17 produced three positive read witnesses. The nine idle, EOF and seek-only controls yielded no positive witness. All three seek-only cases reported partial. The timed read windows were 0.06, 0.06 and 0.08 ms, excluding helper startup, cleanup and any UI work. These are fixture observations only.

All nine create, rewrite and removal trials produced a configuration notice. Three neighboring `.mcp.json.bak` trials produced no match and three silent windows returned partial. Synthetic controls also cover changed birth, missing permission and malformed notifications. The Swift adapter passed separately on macOS using synthetic identities. The Windows CI invocation with `--with-engine` exercises both layers together. No general detection rate, live device survey, current user exposure assessment or production overhead follows from these tests.

## Offline ETW reducer

The isolated C11 reducer accepts only in-memory synthetic records. It has no trace controller, file reader, process lookup, privilege request, persistent storage or network interface.

Each fixture models explicit consent for at most 60 seconds and a single independently verified process-tree root with one retained issuing thread. The authorized, initial and final PID and birth must agree. Birth is the original Windows process creation identifier, kept as an opaque 64-bit integer. The input also requires verified thread lifetime, an observation epoch and known loss counters. These are fixture assertions. A real owner-side collector would have to establish them independently.

### Evidence

The decoder accepts only the documented classic [FileIo v2](https://learn.microsoft.com/windows/win32/etw/fileio) GUID and 64-bit little-endian fields. It checks both the issuing header and the payload thread identifier. A matching [Create](https://learn.microsoft.com/windows/win32/etw/fileio-create) and successful [OperationEnd](https://learn.microsoft.com/windows/win32/etw/fileio-opend) establish an open object. A [Read](https://learn.microsoft.com/windows/win32/etw/fileio-readwrite) must use that object. Its own matching operation end must have status zero and actual bytes in the range 1 through the requested size. The completing context may differ. [Cleanup or close](https://learn.microsoft.com/windows/win32/etw/fileio-simpleop) retires the object.

Only the latest positive witness per category survives, in completion order. Each contains `at` in Unix seconds, `pid`, `birth` and `signal`. The transient UTF-16 name is checked once during open. A direct child of a directory named `.ssh` yields `sshRead`. An exact `.env` basename elsewhere yields `environmentRead`. These labels describe path categories. They establish no file contents, key material, subsequent use or transfer. No name, object pointer, request ID, command or byte count leaves the reducer.

### Gaps

Only a complete fixture can report zero witnesses. Missing consent, changed identity and unsupported schemas are unavailable. Lost [events or buffers](https://learn.microsoft.com/windows/win32/api/evntrace/ns-evntrace-event_trace_properties), sequence gaps, unknown loss accounting, ambiguous pairs and capacity limits discard the batch with distinct reason flags. A lost close can make an old object identifier misleading. No state crosses batches.

The fixture supports 512 records, 32 simultaneous open objects and one outstanding operation. Earlier opens, mapped reads, concurrent requests, renames, aliases, other path forms and other signal classes have no coverage. Sequence numbers are assigned by the fixture before delivery. They are not a guarantee supplied by ETW. Windows provider layouts and loss accounting still need independent native validation before any production integration.

### Synthetic check

Run in an isolated build directory with the three source files. No traces or actual test documents are involved.

~~~sh
cc -std=c11 -Wall -Wextra -Werror ReadEvidence.c TestReadEvidence.c -o fixture
./fixture
~~~

For a Windows developer prompt, compile with `cl /std:c11 /W4 /WX ReadEvidence.c TestReadEvidence.c /Fe:fixture.exe`, then run `fixture.exe`.
