# Linux change notices and access evidence

## Opt-in configuration monitoring

The [production adapter](../../SharedCore/LiveGuardLinux.c) implements the [shared interface](../../SharedCore/include/LiveGuard.h) using Linux [inotify](https://man7.org/linux/man-pages/man7/inotify.7.html). One owner starts a handle for a subset of eleven categories, polls it serially, then stops it. The adapter runs under an ordinary user account and rejects root. It adds no process, service or privilege. Each result contains three category masks.

- **Active** means the adapter armed at least one selected directory mark for that category. A missing leaf can be created while its parent is armed. A missing parent has no coverage.
- **Changed** means one or more matching metadata notifications arrived since the previous poll. These include attribute changes, creates, writes, deletes and moves. Identical events can merge. A notice cannot establish which process acted, what value changed, whether a setting took effect, whether a file was read, or whether anyone sent data.
- **Lost** means a previously armed category no longer has reliable coverage. The adapter suppresses its change bits and keeps the gap visible until the controller starts a fresh handle. It cannot reconstruct missed events.

| Category | Local scope |
| --- | --- |
| Codex, Claude Code, Claude MCP, Gemini, Grok, Ollama | Exact home-relative entries `.codex/config.toml`, `.claude/settings.json`, `.claude.json`, `.gemini/settings.json`, `.grok/config.toml`, `.ollama/server.json` |
| AgentMeter | `fleet-policy.json` in its support directory |
| Hosts | `/etc/hosts` |
| Proxy-related | `/etc/environment` only. An edit may have nothing to do with proxies. Shell, desktop, application and container overrides can be invisible. |
| Startup | Direct `.desktop` entries under `~/.config/autostart`. Other XDG locations, systemd units and cron are outside this scope. |
| Local trust sources | Direct entries under `/etc/pki/ca-trust/source/anchors` and direct `.crt` entries under `/usr/local/share/ca-certificates`, where available. Either source can arm this category. There is no verification of installed certificate stores or effective trust. |

The kernel reports immediate child names for each watched directory, including unrelated names. The adapter compares these in a short-lived buffer, discards unrelated entries and exports no names. There is no directory enumeration, recursion, content read, file-access watch, PID collection or disk log in this adapter. A rename over a selected leaf under a stable parent remains observable. Atomic replacements of parent directories are different. A moved or invalidated mark, changed owner, lost directory access, or changed directory identity on recheck reports a gap. Path components must resolve without following symlinks. Exact targets that become symlinks, multiple hard links or nonregular objects also lose coverage.

The adapter rechecks identities at poll time. A rapid change and restoration above a watched directory can escape this check. It cannot cover changes before startup, while stopped, on every remote filesystem, or through every memory-mapped write. Metadata lookup can still cost time on slow filesystems. A silent interval cannot establish safety.

### Bounds and verification

One handle uses one nonblocking close-on-exec queue, a fixed table of 12 rules, two local path buffers and at most two temporary directory descriptors at a time. Resolution is capped at 64 components. The adapter decodes one 8 KiB buffer per poll. A second read can test for backlog when the first buffer is near capacity. Additional queued data, kernel overflow or an invalid event stream invalidates all active categories. The kernel queue itself is subject to the host's [inotify resource limits](https://man7.org/linux/man-pages/man7/inotify.7.html). Stop closes the descriptor, including all remaining marks. No marks are recycled in a handle.

Run the [integration test](../../Tests/LiveGuardLinux.c) from the repository root on Linux as an ordinary user. The compile-time fixture redirects system scopes to the same disposable profile as the user scopes. The test creates its own files and never changes real configuration. Never set `AM_LIVE_GUARD_TEST` for release builds.

```sh
work=$(mktemp -d)
cc -std=c11 -Wall -Wextra -Wconversion -Wshadow -Werror -pedantic -O2 \
  -DAM_LIVE_GUARD_TEST -I SharedCore/include \
  SharedCore/LiveGuardLinux.c Tests/LiveGuardLinux.c -o "$work/live-guard-linux"
"$work/live-guard-linux"
```

January 1, 2027 UTC, Linux 6.12 x86-64, Btrfs, GCC 14.4.1, ordinary user. Production compilation and three optimized fixture runs passed, plus a fourth run with undefined-behavior traps. The host lacked the AddressSanitizer runtime. All eleven categories delivered notices in the fixture. Controls covered atomic replacement, read-only activity, nested and unrelated names, invalid paths, symlinks, hard links, directory moves, denied access, a burst beyond the reader cap, stale state and repeated close/restart. The burst exercised the application limit without forcing kernel queue overflow.

| Optimized run | Startup, µs | Mean idle poll, µs wall | Mean idle poll, µs process CPU |
| --- | ---: | ---: | ---: |
| 1 | 428.1 | 234.3 | 233.6 |
| 2 | 415.1 | 230.2 | 229.6 |
| 3 | 413.2 | 231.7 | 231.1 |

Each idle time is elapsed clock time divided by 512 consecutive polls after one warmup poll. The measurements cover this adapter and fixture only. They exclude application rendering, controller scheduling, Fleet transport, actual workloads and downstream processing.

## Optional sensitive-location notices

The [file-access adapter](../../SharedCore/GuardAccessLinux.c) is a separate opt-in source. It observes only the following fixed names relative to the approved local home directory. It never enumerates user files, looks up alternate profiles or follows symlinks.

| Category | Exact candidate names |
| --- | --- |
| SSH | `.ssh/id_ed25519`, `.ssh/id_rsa` |
| Cloud | `.aws/credentials`, `.config/gcloud/application_default_credentials.json` |
| Environment | `.env` at the home root only |
| Browser | `.config/google-chrome/Default/Cookies`, `.config/chromium/Default/Cookies` |

Linux [O_PATH](https://man7.org/linux/man-pages/man2/open.2.html) descriptors pin object identities without opening a stream for content. Only user-owned, single-link regular files with owner read permission are eligible. The kernel also [checks access when arming each mark](https://man7.org/linux/man-pages/man2/inotify_add_watch.2.html). File contents and parent directory listings are never read. The adapter requires a non-root user with matching real and effective IDs. The application receives only the three category masks, in a separate namespace from configuration notices.

An [IN_ACCESS](https://man7.org/linux/man-pages/man7/inotify.7.html) notice means the kernel reported an access event for a watched inode. It cannot establish which process acted, how many bytes were read, whether an operation succeeded, whether the file contained sensitive data or whether information left the machine. Normal browser traffic, user actions, backups and indexing can cause these notices. Observation remains partial even when all four categories are active. Memory-mapped activity, remote filesystem updates, custom locations, system keyrings, other accounts and operations outside the observation window can be missed.

- **Active** means at least one file in that category was armed and verified. Initial absence of every candidate leaves the category inactive. The adapter never broadens to a directory watch to compensate.
- **Changed** is the shared field for an access notice. It does not indicate that a file was edited. Open-only and write-only operations do not count. Multiple events for one category collapse into one bit.
- **Lost** marks denied, unsafe, ambiguous or interrupted coverage. A category can show both active and lost if one file remains available and a sibling fails. Replacement, deletion, attribute or permission changes and changed identity retire the affected mark. An initially absent candidate appearing mid-window also reports a gap. A fresh handle is required to bind new inodes. Revalidation suppresses stale notices but cannot exclude every rapid change between checks.

One handle uses one nonblocking kernel queue, one pinned home, at most seven pinned files and at most two temporary descriptors during traversal. A 4 KiB buffer admits at most 256 unnamed events per poll. The adapter tests for a backlog after a full batch. Overflow, excess backlog or unexpected records discard the batch and retire the queue. There is no disk log. During an overlapping refresh, two handles can briefly coexist.

### Test with fabricated objects only

Run the [integration test](../../Tests/GuardAccessLinux.c) as an ordinary user. It creates its own disposable home. A separate child process reads only the one-byte placeholders created for this test. No external path, account, real profile or elevated privilege is needed.

```sh
work=$(mktemp -d)
cc -std=c11 -Wall -Wextra -Wconversion -Wshadow -Werror -pedantic -O2 \
  -DAM_LIVE_GUARD_TEST -I SharedCore/include \
  SharedCore/GuardAccessLinux.c Tests/GuardAccessLinux.c -o "$work/guard-access-linux"
"$work/guard-access-linux"
```

January 1, 2027 UTC, Linux 6.12 x86-64, Btrfs, GCC 14.4.1, ordinary account. Three optimized runs and one undefined-behavior trap run passed the seven synthetic targets. Controls included unrelated names, opening without reading, writing, absent and newly created targets, denied permission, symlink and hard-link refusal, FIFO refusal, file and home replacement, alternate-file coverage, the application queue cap and shutdown. The three optimized means over 512 idle polls each were 114.2, 114.8 and 114.0 µs of process CPU per call. This is a local microbenchmark. It excludes client work, periodic handle renewal and Fleet transport. No delivery rate or real agent detection rate follows from the fixture.

## Standalone kernel capability probes

The two tests in this directory and the offline reducer below are development checks outside the release targets. They never install a watcher, change permissions, inspect credentials or publish incidents through the dashboard, CLI or Fleet.

## Run the kernel check

Use an ordinary Linux account with Python 3, a C11 compiler, Linux fanotify headers and a temporary directory on a filesystem that supports file handles. Run from the repository root. The second command also needs Swift.

```sh
python3 -B Observers/Linux/check.py --require-live
python3 -B Observers/Linux/check.py --require-live --with-engine
```

The tests compile in a disposable directory. The read probe creates one private file, unlinks it, writes one synthetic byte and overwrites that byte in a negative control. All access observations target that one inode. There are no mount-wide marks or permission decisions. A restricted kernel, filesystem or container may refuse this source. Without `--require-live`, an unavailable fanotify source prints an explicit skip after the other checks. No fallback requests additional access.

## Configuration change notices

The separate [inotify adapter](ConfigNotice.c) watches one private disposable directory nonrecursively. It checks for one exact name, `.mcp.json`. The test writes two empty JSON objects, replaces the test configuration by rename and removes it. Only an aggregate notice state leaves the adapter. A 4 KiB batch limit, malformed record, watch loss or queue overflow makes the result partial. Revocation discards the batch. [Linux inotify](https://man7.org/linux/man-pages/man7/inotify.7.html) identifies neither the writer nor the new configuration. A notice can motivate a fresh settings check. It cannot prove a package changed or authorize a security finding.

## What the kernel check establishes

1. The [adapter](AccessProbe.c) accepts only an unlinked one-byte regular file owned by the effective user with no group or other access. It binds a [file handle](https://man7.org/linux/man-pages/man2/name_to_handle_at.2.html) and filesystem ID before arming an [inode mark](https://man7.org/linux/man-pages/man2/fanotify_mark.2.html). It requests notification-only `FAN_ACCESS` events with `FAN_REPORT_FID`.
2. The [single-threaded test helper](AccessProbeTests.c) reads its own synthetic byte. The independent byte count comes from the helper's actual `pread` result. A [fanotify access event](https://man7.org/linux/man-pages/man7/fanotify.7.html) supplies no byte count. Linux can merge events. Only this cooperative, isolated operation has a known read result.
3. A positive probe requires the correct file handle, filesystem ID, PID, matching [start ticks](../../SharedCore/LinuxStorageIO.c) and exactly one matching event in a fresh queue. A hidden PID, extra data, overflow or malformed notification makes the result inconclusive. The adapter performs at most two nonblocking reads into a 4 KiB buffer. An empty queue describes that instant only.
4. The accepted observation enters the reducer with an invented cloud-file label. With `--with-engine`, the [Swift bridge](FixtureSignal.swift) also checks the first-run high-priority rule, partial coverage, no capture by default and revocation. Identity and event data stay inside the helper.

Linux [limits unprivileged fanotify](https://man7.org/linux/man-pages/man2/fanotify_init.2.html) to reporting the listener's own PID. A second synthetic reader demonstrates why another process cannot be attributed to that listener. This test cannot identify a real AI agent's file access or a device survey. It cannot infer file contents, intent or transfer. Stronger attribution needs a separate authorized source with process-lifetime binding, completion and loss evidence. Keep OS events unavailable in the shipping app until that path is verified.

### Recorded development check

January 1, 2027 UTC, Linux 6.12 x86-64, Btrfs, GCC 14.4.1, ordinary account. Four C runs each accepted the positive self-read and rejected attribution for the other reader. Empty queue, EOF, write, mismatched process birth, unavailable inputs and ordinary classification passed. Offline controls also passed for suppressed PID, overflow, malformed lengths and file mismatch. Wall time for the positive sample from setup through queue close was 4.005, 0.111, 0.189 and 3.973 ms. These four observations exclude compilation and the wait for a closed wall-clock second. They cannot establish ongoing monitoring cost or a detection rate. The final run also passed the configuration notice test for creation, atomic replacement, unrelated name and revocation, with injected loss and truncation controls.

The tested Linux host had no Swift compiler. The C-to-Swift bridge was exercised separately with a synthetic input on macOS. Require the combined Linux command above to establish end-to-end rule execution on a target Linux build.

## What the offline fixture can establish

Each test supplies a grant for one synthetic root and one closed observation window. The root PID and nonzero 64-bit birth value must agree at both window boundaries and at the beginning and end of each read. Birth represents process start ticks after boot, consistent with the [Linux stat definition, field 22](https://man7.org/linux/man-pages/man5/proc_pid_stat.5.html) and [AgentMeter's existing reader](../../SharedCore/LinuxStorageIO.c). Matching only the PID or the low 32 bits is insufficient. The contract assumes one boot and one PID namespace.

Each synthetic file has a slot, a generation and a predefined class. The reducer accepts a matching read completion returning 1 through 2,147,479,552 bytes under the [Linux read contract](https://man7.org/linux/man-pages/man2/read.2.html). An open, write, error or zero-byte result gives no positive read signal. The most recent accepted completion for each class wins, independent of delivery order.

The four modeled signals are `sshRead`, `browserRead`, `cloudRead` and `environmentRead`. A synthetic completion from a file labeled “cloud” produces this local projection.

```json
{"at":1800000000,"signal":"cloudRead","pid":404,"birth":4294967303}
```

`at` uses Unix seconds. No path, command, file name, byte count or event identifier enters the signal. The record cannot tell which data someone accessed, whether a secret was present, intent or transmission. A future reporter must verify and resolve the lifetime locally before sharing any permitted aggregate. This fixture sends nothing.

## Coverage is separate

The source must supply a fresh epoch and a final count of attempts, including unsuccessful deliveries. The Linux [BPF ring buffer documentation](https://docs.kernel.org/bpf/ringbuf.html) describes reservations that can fail. Counting only received records would miss a lost final event.

| Result | Meaning |
| --- | --- |
| Unavailable | No authorized source, mismatched root, invalid window, expired grant or invalid input storage. Previously returned signals are cleared. |
| Partial | The producer reports loss, a sequence is missing or repeated, a binding fails, or an input is unverified. Valid independent positives survive. Conflicting copies are discarded together. A batch over 128 events is omitted entirely. |
| Complete | All expected records for this fixture arrived with unique sequence numbers and valid scope. This describes only the supplied files, window and direct root. An empty result cannot clear an app or a machine. |

The reducer trusts the synthetic authorization, clock, classification, loss reports and lifecycle bindings. It cannot prove them for a live host. No child attribution, memory-mapped access, other read mechanisms or network observations are covered. No evidence is modeled for `keychainRead`, `deviceIdentifier`, `securityHardware`, `securityProduct`, `startupChange`, `rootCertificateChange`, `proxyChange`, `hostsChange`, `agentPermissionChange`, `monitorTamper`, `mcpChange` or `newDestination`. These remain unknown.

## Reproduce the synthetic tests

From this directory, compile the two standalone sources with a C11 compiler.

```sh
work=$(mktemp -d)
clang -std=c11 -Wall -Wextra -Wconversion -Wshadow -pedantic -Werror -O2 \
  ReadEvidence.c ReadEvidenceTests.c -o "$work/read-fixture"
"$work/read-fixture"
```

The tests cover positive reads, empty and failed results, unrelated files, duplicate and out-of-order delivery, lost records at either end, expired or revoked authorization, stale file slots, PID reuse and capacity limits. To check memory and integer behavior, replace `-O2` with `-O1 -fsanitize=address,undefined -fno-omit-frame-pointer`.
