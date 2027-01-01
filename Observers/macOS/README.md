# macOS security observations

## Private review in the native app

Open **Security & Privacy → Private alerts**. Choose **Start private watch** for up to 30 minutes of local notifications while the dashboard stays visible on that page. Closing the review sheet hides its contents but leaves the local watch running. **Stop and clear**, leaving the page, switching computers or hiding the dashboard ends the watch. The separate **Watch changes** switch compares ordinary privacy snapshots. It grants no access to private notices.

For a selected managed installation, set up a human recipient on this Mac. The Keychain option requires a provisioned app. Session enrollment is a separate explicit choice. Restarting AgentMeter loses the session key and requires new approval on the reporter. Only the public recipient can be copied. Compare its fingerprint independently before approval. The [reporter setup guide](../../docs/private-alerts.md) describes the separate administrator approval and enabling the existing collector. The viewer makes a request only when the operator checks the selected computer.

Opening details requires fresh OS owner verification. The view clears on dismissal, loss of focus or expiry and lasts at most 45 seconds. It has no share, export or copy action. View protection cannot exclude a screen recorder, arbitrary code executing inside the app or an OS compromise. Never submit real private details in a bug report.

[PrivateReviewViewTests.swift](../../Tests/PrivateReviewViewTests.swift) exercises the presentation with invented responses and a fake verifier. It checks denial, focus loss, one-use remote review, late replies, mismatched fingerprints and expiry. It does not exercise a real OS prompt, Keychain protection, the production transport or a provisioned build.

## Local configuration notifications

[LiveGuardApple.c](../../SharedCore/LiveGuardApple.c) uses [vnode notifications](https://github.com/apple-oss-distributions/xnu/blob/main/bsd/sys/event.h) without Endpoint Security. Each handle belongs to one ordinary user. It opens fixed targets with event-only, nonblocking, close-on-exec descriptors and [rejects symlinks in every component](https://github.com/apple-oss-distributions/xnu/blob/main/bsd/sys/fcntl.h). It checks file type, ownership and single-link status for regular files. It never enumerates a directory, opens a file for content, or writes evidence. Its output is three category masks.

| Scope | Target | Limit |
| --- | --- | --- |
| AI settings | User-level Codex, Claude Code, Claude MCP, Gemini, Grok and Ollama files specified by [LiveGuard.h](../../SharedCore/include/LiveGuard.h) | No project overrides, contents or secrets |
| Startup | User Library LaunchAgents directory | Directory changes may be unrelated. In-place edits to existing children can be missed. |
| Hosts | System hosts file under the physical private/etc directory | No change to name resolution can be inferred. |
| Network | SystemConfiguration preferences plist | Many unrelated network changes can affect this file. A proxy change is unconfirmed. |
| Trust | [Local Trust Settings directory](https://github.com/apple-oss-distributions/Security/blob/main/OSX/libsecurity_keychain/lib/TrustSettingsSchema.h) | Excludes other trust stores and nested files. No certificate or trust decision can be identified. |
| AgentMeter | Fleet policy file in application support | The operation and actor are unknown. |

The kernel coalesces events. A changed bit means at least one relevant notice or a verified pathname transition. There is no event count, process identity or exact event time. An absent target is inactive. On each nonblocking poll, an event-only reopen checks file identity and can arm a newly present object. Replacement, deletion, attribute or link changes and ambiguous delivery flag a coverage gap. A replacement can be armed again during the same poll. Creation and removal between polls, transient substitutions, and remote filesystem changes can escape detection. A quiet interval proves no absence of activity. Stop closes the queue and descriptors synchronously.

### Reproduce on a synthetic home

Use a regular user account. This build redirects system targets into the test directory. The test refuses to link against the production adapter. Run from the repository root.

```sh
scratch=$(mktemp -d)
clang -std=c11 -O2 -Wall -Wextra -Werror -DAM_LIVE_GUARD_TEST \
  -I SharedCore/include SharedCore/LiveGuardApple.c Tests/LiveGuardApple.c \
  -o "$scratch/liveguard-apple" && "$scratch/liveguard-apple"
```

Five normal runs and one AddressSanitizer/UndefinedBehaviorSanitizer run passed on macOS 27.4 with Apple clang 21 on January 1, 2027 UTC. The test covers all eleven categories, first launch without an application support directory, unrelated neighbors, a write burst, thread handoff, deletion, replacement, attribute and link changes, unsafe file types and 64 start/stop cycles. All eleven target descriptors were event-only and no descriptors remained after stop. One extra descriptor can exist briefly while checking a binding, in addition to the queue and eleven persistent descriptors. A separate 10,000-poll loop on these unchanged synthetic targets averaged 115 microseconds of elapsed time per call on this machine. That warm-cache result excludes startup, UI and agent workload. It cannot bound production latency or infer security detection rates.

## Endpoint Security fixture

This is a standalone lab prototype for one preidentified test process. It has no app, CLI, Fleet or release build integration. Its four signal names describe **synthetic writes only**. Never use this report as evidence of a real settings change.

### Local check

Run `sh Observers/macOS/check.sh` from the repository root on a Mac with the macOS 14 or newer SDK. It compiles the adapter to an unlinked object and runs only the plain C fixture tests. No observer is signed, linked or started. The tests use in-memory events and create no canary files.

### Existing authorized test harnesses

Only an existing, authorized Endpoint Security lab harness can exercise the adapter. The traditional [ES client](https://developer.apple.com/documentation/endpointsecurity/monitoring-system-events-with-endpoint-security) requires the restricted entitlement, Full Disk Access and [root privileges](https://developer.apple.com/documentation/endpointsecurity/es_new_client_result_t). This prototype obtains none of these.

1. In the isolated test harness, compile `Observer.m` with ARC and blocks and use Foundation, EndpointSecurity and libbsm. Supply the kernel-authenticated audit token for the harness's already-running, non-root test process and its independently known PID and [birth](https://developer.apple.com/documentation/endpointsecurity/es_process_t/start_time) in Unix microseconds. No process discovery or launch is provided.
2. Call `am_es_observe_fixture(test, token)` once off the main thread. The five-second window selects that process alone and the four literal test paths in [Fixture.h](Fixture.h). Use only harness-owned, regular, single-link dummy files in an isolated private test directory. The observer creates, opens and modifies no files. It subscribes exclusively to [write notifications](https://developer.apple.com/documentation/endpointsecurity/es_event_write_t). Filter setup failures have no broader fallback.
3. Use the result only in a synthetic test. Rows contain Unix seconds `at`, a fixed `signal`, `pid` and `birth`. Map the last two to the test tree in memory. Discard them after the test. Keep tokens, rows and identities out of logs, reports and Fleet.

Failed setup or shutdown means unavailable. Sequence gaps count only [detectable losses](https://developer.apple.com/documentation/endpointsecurity/es_message_t/seq_num). A missing baseline, rejected events, an empty capture, limits or an unconfirmed drain mark coverage partial. Limits are 64 rows and 256 candidate messages. On macOS 27 with a matching SDK the [delivery barrier](https://developer.apple.com/documentation/endpointsecurity/es_sync_client(_:_:)) gets up to 500 ms. Earlier systems cannot confirm the tail. Even a continuous sequence cannot reveal a missing final event or events suppressed by the OS.

An [open](https://developer.apple.com/documentation/endpointsecurity/es_event_open_t) cannot establish a data read. An [IOKit open](https://developer.apple.com/documentation/endpointsecurity/es_event_iokit_open_t) cannot establish a device identifier query. The adapter makes no claims about either, file contents, atomic replacements, child processes, network activity or actual system state.

### Unprivileged configuration notice trial

The same check script runs [ConfigNotice.c](ConfigNotice.c) on a fresh synthetic file. It waits for a [Dispatch source](https://developer.apple.com/documentation/dispatch/dispatchsource/filesystemevent/write) to register on an event-only descriptor. A write to a neighboring file must not trigger it. It then verifies a direct write, rearms a source and tests replacement of the watched object. Each source is cancelled before cleanup. No real profiles, contents or identifiers are collected.

Three local runs passed on January 1, 2027 UTC. A vnode notification can coalesce events and a replacement requires reopening the new object. A notice identifies neither an actor nor the changed setting. This development check is independent of Endpoint Security and gives no evidence of reads or device profiling.
