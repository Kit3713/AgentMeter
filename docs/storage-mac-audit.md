# Mac disk comparison

From **Storage** choose the foreground disk check. Or start a short check from a terminal while an agent is building software.

```sh
agentmeter storage audit --seconds 10 --start --json
```

This action samples for 1 to 30 seconds, keeps the result in memory and leaves monitoring settings alone. It checks NVMe health metadata at both ends of the sample, which may wake a drive. It never reads disk sectors or starts a self-test. The current collector, an earlier reading in Drive health and the saved comparison baseline remain unchanged.

## What to compare

| Field | Measurement |
| --- | --- |
| `observedWriteBytes` | Change in the IOKit block storage statistics used by the disk0 host observer. All software writing to that disk can contribute. |
| `controllerWriteBytes` | Change in host data units for one uniquely matched NVMe controller, in bytes. The surrounding reads have a distinct interval in `controllerSeconds`. If more than one controller is present, a counter falls, or identity cannot be verified, this value stays unknown. |
| `aiWriteBytes` | Sum of available macOS process disk I/O deltas over roughly one-second polls. Process counters cover all volumes. |
| `directWriteBytes` and `childWriteBytes` | The recognized AI processes and the tools they launched. The same process contributes once per interval. A compiler under an agent is evidence of a relationship. The observer cannot establish who requested a particular build. |
| `sampledProcesses` and `unpairedProcesses` | Distinct lifetimes with at least one measurable delta or at least one missed delta. A process starting mid-check can belong to both groups. |

The adapter uses [Darwin task resource counters](https://github.com/apple-oss-distributions/xnu/blob/main/bsd/sys/resource.h) and checks owner, process lifetime, executable and AI ancestry around the sample. Counters can miss short-lived children, delayed writeback and attribution after reparenting. The host and controller counts can diverge from one another or from the process sum. In particular, NVMe units represent 512,000 host bytes with device rounding. No subtraction or wear percentage is derived from these three sources. See [drive health](storage-health.md) for the counter definitions.

A `partial` result keeps the available observations. An interrupted, cancelled or refused check returns no byte estimate. For sustained comparisons use [Storage history](storage.md) with a scheduled drive check instead of repeating short tests.
