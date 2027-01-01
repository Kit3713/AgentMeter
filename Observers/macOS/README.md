# macOS Endpoint Security fixture

This is a standalone lab prototype for one preidentified test process. It has no app, CLI, Fleet or release build integration. Its four signal names describe **synthetic writes only**. Never use this report as evidence of a real settings change.

## Local check

Run `sh Observers/macOS/check.sh` from the repository root on a Mac with the macOS 14 or newer SDK. It compiles the adapter to an unlinked object and runs only the plain C fixture tests. No observer is signed, linked or started. The tests use in-memory events and create no canary files.

## Existing authorized test harnesses

Only an existing, authorized Endpoint Security lab harness can exercise the adapter. The traditional [ES client](https://developer.apple.com/documentation/endpointsecurity/monitoring-system-events-with-endpoint-security) requires the restricted entitlement, Full Disk Access and [root privileges](https://developer.apple.com/documentation/endpointsecurity/es_new_client_result_t). This prototype obtains none of these.

1. In the isolated test harness, compile `Observer.m` with ARC and blocks and use Foundation, EndpointSecurity and libbsm. Supply the kernel-authenticated audit token for the harness's already-running, non-root test process and its independently known PID and [birth](https://developer.apple.com/documentation/endpointsecurity/es_process_t/start_time) in Unix microseconds. No process discovery or launch is provided.
2. Call `am_es_observe_fixture(test, token)` once off the main thread. The five-second window selects that process alone and the four literal test paths in [Fixture.h](Fixture.h). Use only harness-owned, regular, single-link dummy files in an isolated private test directory. The observer creates, opens and modifies no files. It subscribes exclusively to [write notifications](https://developer.apple.com/documentation/endpointsecurity/es_event_write_t). Filter setup failures have no broader fallback.
3. Use the result only in a synthetic test. Rows contain Unix seconds `at`, a fixed `signal`, `pid` and `birth`. Map the last two to the test tree in memory. Discard them after the test. Keep tokens, rows and identities out of logs, reports and Fleet.

Failed setup or shutdown means unavailable. Sequence gaps count only [detectable losses](https://developer.apple.com/documentation/endpointsecurity/es_message_t/seq_num). A missing baseline, rejected events, an empty capture, limits or an unconfirmed drain mark coverage partial. Limits are 64 rows and 256 candidate messages. On macOS 27 with a matching SDK the [delivery barrier](https://developer.apple.com/documentation/endpointsecurity/es_sync_client(_:_:)) gets up to 500 ms. Earlier systems cannot confirm the tail. Even a continuous sequence cannot reveal a missing final event or events suppressed by the OS.

An [open](https://developer.apple.com/documentation/endpointsecurity/es_event_open_t) cannot establish a data read. An [IOKit open](https://developer.apple.com/documentation/endpointsecurity/es_event_iokit_open_t) cannot establish a device identifier query. The adapter makes no claims about either, file contents, atomic replacements, child processes, network activity or actual system state.

## Unprivileged configuration notice trial

The same check script runs [ConfigNotice.c](ConfigNotice.c) on a fresh synthetic file. It waits for a [Dispatch source](https://developer.apple.com/documentation/dispatch/dispatchsource/filesystemevent/write) to register on an event-only descriptor. A write to a neighboring file must not trigger it. It then verifies a direct write, rearms a source and tests replacement of the watched object. Each source is cancelled before cleanup. No real profiles, contents or identifiers are collected.

Three local runs passed on January 1, 2027 UTC. A vnode notification can coalesce events and a replacement requires reopening the new object. A notice identifies neither an actor nor the changed setting. This development check is independent of Endpoint Security and gives no evidence of reads or device profiling.
