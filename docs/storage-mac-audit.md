# Mac disk comparison

Use a short check while an agent is compiling, testing or installing dependencies. AgentMeter reads macOS process counters, the system disk counter and, when supported, the NVMe controller. This gives you three observations of the same workload. The controller covers every application writing to it.

## Start a check

Open **Storage → Overview → Check disk writes**. Choose 1–30 seconds, optionally select **Show local process names in this result**, allow the one-time check and choose **Start check**. Cancelling or closing the sheet discards an in-progress sample. Each new check requires a fresh choice.

For an anonymous ten-second check from the local CLI, use the first command. Use the second instead when you want to see local providers and executable names. Each command starts its own check.

```sh
agentmeter storage audit --seconds 10 --start --json
agentmeter storage audit --seconds 10 --start --labels --json
```

The foreground check uses existing permissions. It requests NVMe health metadata before and after sampling, which can wake a drive. It never reads disk sectors or starts a self-test. It samples child processes independently of the ordinary monitor's settings. It leaves those settings, the saved drive baseline and the minute archive unchanged. A separately running collector continues recording its own observations.

## What to compare

| Field | Measurement |
|---|---|
| `elapsedMs` and `samples` | Duration and number of measured intervals after the baseline. The check targets four polls per second and skips missed deadlines on a busy Mac. |
| `observedWriteBytes` | Change in the IOKit block storage statistics for `disk0`. All workloads on that disk can contribute. |
| `controllerWriteBytes` | Change in NVMe host data units, converted to bytes. The surrounding controller reads have their own interval in `controllerSeconds`. The value requires one uniquely matched NVMe controller and a complete inventory at both endpoints. |
| `aiWriteBytes` | Available process disk I/O deltas from recognized AI processes and their children across volumes. |
| `directWriteBytes` and `childWriteBytes` | Activity charged to the clients and to their descendant processes. A child compiler can account for most of the total. The observer cannot establish who requested the build. |
| `sampledProcesses` and `unpairedProcesses` | Distinct lifetimes with at least one measured or missed delta, respectively. A process that starts or disappears mid-check can appear in both counts. |
| `writers` | Up to 12 leading verified provider, process chain and role groups in descending byte order. Each row includes `chain`, `writeBytes` and `samples`. Local names stay masked unless requested. |
| `otherWriterBytes` and `writersTruncated` | AI process bytes outside the listed groups and whether the list leaves any out. A missing value differs from zero. |

A chain such as `codex → sh → cargo → rustc` identifies the parent relationship that led to a writer. The last process supplies that row's bytes. Its parents are context. Adding a child's bytes again at every parent would inflate the total. A group can combine several lifetimes with the same names. For individual build runs, inspect [historical writer groups](storage.md#trace-a-write-spike). The short check does not resolve project folders, inspect write destinations or retain command lines.

The adapter uses [Darwin resource counters](https://github.com/apple-oss-distributions/xnu/blob/main/bsd/sys/resource.h) and checks process ownership, lifetime, executable and ancestry. When macOS still holds a previously observed process's final counters, the check can measure its last interval once. A process that starts and exits entirely between polls can escape detection. Writeback can also occur after the check or on a different volume. A `partial` result keeps the readings that passed validation. Read `notes` for missing counters and timing differences. An interrupted, cancelled or unavailable sample gives no byte estimate. See [macOS measurement evidence](storage-evidence-macos.md) for the counter definitions and a controlled write test.

The controller reports [rounded units of 512,000 host bytes](https://learn.microsoft.com/en-us/windows/win32/api/nvme/ns-nvme-nvme_health_info_log). Even a close match between the three counters cannot establish which process caused individual flash writes. AgentMeter leaves `unassignedWriteBytes` unknown on Mac. For trends, compare [drive health](storage-health.md) checks over a longer period with [saved process activity](storage.md).

## Check an enrolled Mac

An ordinary Fleet storage report cannot start an audit. An operator with both `storage` and `storage-control` can preview one bounded check on a directly enrolled Mac.

```sh
agentmeter manage preview studio disk-audit 10 --expected-id MACHINE --json
```

Replace `studio` and `MACHINE` with the target alias and verified installation ID. Review the target and duration before following the [managed apply procedure](storage.md#review-a-managed-change). Allow time for the sample before the preview expires. Check `measurement.state` on the receipt even if the action itself completed. Compare the available controller, disk and process counters. Check `controllerSeconds`, `unpairedProcesses` and `otherWriterBytes` for limits on that comparison. Older receipts can omit these fields. Managed receipts expose sanitized chains and omit arbitrary local process names and private sampling context. The local **Cancel check** button applies only to a check in that application.
