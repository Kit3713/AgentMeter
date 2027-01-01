# Linux file-access evidence

This directory contains two Linux kernel capability tests and a separate offline reducer. All are development checks outside the release targets. They never install a watcher, change permissions, inspect credentials or publish incidents through the dashboard, CLI or Fleet.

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
