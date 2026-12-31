# Portability and the measurement contract

[AgentMeter](../README.md) · [Guides](../README.md#guides) · [How we measure](measurement-audit.md)

See [CPU, RAM and storage counters](audit-performance.md), [GPU measurements](gpu.md), [power sources](power.md) and [the native adapter checks](../Tests/resource_reference.py).

Windows and Linux ship the [C++/Qt desktop and CLI](../Desktop/README.md). macOS ships the native SwiftUI app and Swift CLI. The Swift package builds the command-line reader separately. Run `swift test` and `swift run agentmeter help --json` for a portable smoke test. Linux uses the system SQLite headers (`libsqlite3-dev`). Linux supports the process reporter and machine-report reader. The Qt desktop also builds on macOS from source.

Port the sampler first. Follow [the synthetic counter test](../Tests/Portable/CounterTests.swift) and feed [ProcessTracker](../src/Impact.swift) one dictionary keyed by PID per sample. Supply each same-user process’s PID, parent PID, process start identity, executable name, cumulative user plus system CPU seconds, current footprint bytes and cumulative read/write bytes. Use a monotonic sample interval and a Unix timestamp in seconds. Keep unknown counters absent. A new PID, changed identity, wake or counter reset needs a new baseline. Use each process once and exclude the monitor tree. Supply system busy percent, logical processor count and physical memory separately.

For the cross-platform comparison, see [the OS counter table](measurement-audit.md#comparing-the-three-platforms). The Linux adapter reads [procfs](../src/LinuxProbe.swift). The current macOS adapters are [MacProbe](../src/MacProbe.swift) and [Drive](../src/Drive.swift). Other platforms should document different memory and I/O semantics, implement their own change notifications and keep platform APIs out of the report and attribution code. The macOS interface uses SwiftUI.

## Reading impact JSON

`agentmeter impact --json` returns global `load`, all filtered totals in `matched`, ranked `rows`, `ageSeconds`, `returnedCount` and diagnostic `notes`. With `--by provider`, use the `clients` array. The limit only applies to returned rows. The live provider identifies a client executable family, which may host multiple accounts. Use `query --by account` for token traffic.

- `cpuPercent` = 100 × CPU seconds / (sample seconds × logical cores). `cpuCores` = CPU seconds / sample seconds. Legacy `cpu`, `monitorCPU`, `directCPU` and `childCPU` use 100 per core. Use `directCPUPercent` and `childCPUPercent` for normalized shares.
- `memory` is the sum of measured process memory. The input is footprint on macOS, working set on Windows or RSS on Linux. Shared pages can appear more than once. `read` and `written` are bytes for the interval. Divide by `seconds` to get rates. Missing counters are unknown. `measuredCPU` counts usable deltas.
- `--scope direct`, `--scope children`, `--scope local`, and `--pid N` filter live processes. `--since` queries aggregate machine history without retaining process identities.
