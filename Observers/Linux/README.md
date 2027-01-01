# Linux read evidence prototype

This offline C11 fixture exercises the reduction step for a possible authorized Linux observer. It is outside the release targets. There is no kernel program, loader, live data source, installation step, Fleet endpoint or permission change. The fixture uses synthetic records in memory and opens no files.

## What the fixture can establish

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
