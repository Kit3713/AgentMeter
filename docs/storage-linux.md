# Linux disk writes from AI tools

Use `agentmeter storage --since 24h --labels` to find busy tools and time ranges. During a build, open Storage and start a foreground disk check, or run the same check from a terminal.

```sh
agentmeter storage audit --seconds 10 --start
agentmeter storage audit --seconds 10 --start --json
```

The check lasts 1 to 30 seconds and uses your current permissions. It reads existing Linux counters in memory. It never creates a cgroup, moves a process, configures the kernel, starts a trace or retains a list of processes, files or cgroup names. Cancelling the check discards all readings. The ordinary collector never starts a check.

## Read the result

| Field | Scope |
|---|---|
| `observedWriteBytes` | Whole-disk sectors written across the sampled disks, converted to bytes. `hostBracketBytes` is the same reading. |
| `groupWriteBytes` | Bytes Linux charged to eligible cgroups on those disks. These overlap host activity. Never add them to host writes or to the process counters from history. |
| `groupsMeasured`, `groupsExcluded` | Counts of eligible and excluded candidate groups. A shared terminal group containing unrelated programs is excluded. |
| `disksMeasured`, `processesUnavailable` | Number of whole disks sampled and count of recognized processes with missing identity or group information. |
| `aiWriteBytes`, `directWriteBytes`, `childWriteBytes`, `unassignedWriteBytes` | Always null for this check. Linux gives a group charge and cannot split that charge among the group’s processes. |

A measured zero means both counter readings were available and unchanged. An absent baseline or an unreliable comparison yields null. Look for `partial` and read `notes` before drawing conclusions. A `no-targets` result is common when all agents share a terminal cgroup or when the agent has already finished. If the computer already runs an AI service in a dedicated cgroup, sample while it is busy. A stable period is easiest to measure.

An isolated group can have working process counters and still lack block accounting. A local or managed check gives the same `groupIssue` code when this happens. With `io-stat-missing`, the kernel did not expose the file for a group. Check whether the I/O controller is available to the service. With `io-stat-empty`, the file was present but had no readings. Retry during a sustained write. If other groups qualified, their results remain visible with partial coverage. No group or filesystem paths travel to the controller.

## Why the numbers differ

Ordinary history now reads `/proc/<pid>/task/<tid>/io` for recognized tools, tracked children and AgentMeter itself. For each task the collector pairs the same thread ID and start time within a verified process lifetime. This includes the leader thread. If a compiler writes 1 GB and its parent later waits for it, that wait cannot count the 1 GB again. Older samples using `/proc/<pid>/io` may count a child's work again in the parent. See the kernel's [task and process readers](https://github.com/torvalds/linux/blob/master/fs/proc/base.c#L2977-L3035) and [accounting on child exit](https://github.com/torvalds/linux/blob/master/kernel/exit.c#L1196-L1197).

An existing process needs at least one stable thread pair. Starting with 0.8.1, AgentMeter can also count a new thread's initial writes when its start tick proves it began after the previous capture. The process and its owner must still match. A new process needs its own baseline. Equal start and capture ticks are ambiguous. An unavailable clock leaves only stable pairs eligible.

Sampling stops at 512 tasks per process and 4,096 tasks per poll. Thread changes, missing counters and reached limits flag partial coverage. A thread that exits before the next poll can leave writes unmeasured. A process that starts and finishes between polls can escape observation entirely. See [Linux counter evidence and calibration](storage-evidence-linux.md) for the exact timing checks and a worked example.

Linux can count writes when pages become dirty. Deleting a temporary file before writeback can leave those pages unwritten. Another process can cancel dirty pages, so subtracting `cancelled_write_bytes` from the original process would give misleading results. Compare these task counters with host writes before drawing conclusions. Host counters cover whole device-backed disks and require each disk to remain stable across both readings. A device reset or replacement invalidates that interval. See the [Linux I/O counters](https://docs.kernel.org/filesystems/proc.html) and [proc_pid_io(5)](https://man7.org/linux/man-pages/man5/proc_pid_io.5.html).

The foreground check uses `io.stat` and the surrounding whole-disk counters. It compares the actual block charges the kernel assigned to eligible groups with disk activity over a similar window. Linux assigns delayed writes by inode. Shared files can have multiple writers, some filesystems charge writeback to the root group, and a charge can arrive after its original writer is gone. A short-lived process can enter and leave between checks. Even a complete reading cannot prove exactly which process caused flash programming or estimate a share of SSD wear. See [cgroup v2 I/O and writeback](https://docs.kernel.org/admin-guide/cgroup-v2.html#io).

To investigate disk space, measure [folder allocation and growth](storage-folders.md). For endurance and hardware warnings, check [drive health](storage-health.md). Rewriting a file many times can produce high write volume with little change in used space.

## When a group qualifies

- AgentMeter starts with its recognized clients, local runtimes and tools owned by the current user. It uses the same process attribution rules as the dashboard. An eligible group includes at least one recognized client or runtime and no unrelated members.
- The group must be a non-root cgroup v2 domain with no live or dying child groups. Its process and thread lists must be readable. The thread count must match `pids.current`. A group with invisible members, a shared shell or missing evidence cannot qualify.
- The check revalidates group identity, member lists, process start times, parent IDs, executable names and group membership on both sides of each counter read, about twice a second. A group that changes or becomes unreadable is excluded for the rest of that check.
- When Linux supplies [`pids.peak`](https://docs.kernel.org/admin-guide/cgroup-v2.html#pid), a rising task count peak excludes the group even if the additional task exited between checks. Missing peak data or a higher historical peak makes the result partial.
- Only supported whole NVMe namespaces, SCSI or ATA disks and MMC data devices with a device entry, an empty lower-device list and a stable disk sequence can qualify. Hidden multipath routes, partitions and stacked device rows never increase the count. Block data comes from [whole-disk statistics](https://docs.kernel.org/block/stat.html) with [disk sequence numbers](https://www.kernel.org/doc/Documentation/ABI/stable/sysfs-block) guarding against device replacement.
- Counter decreases, ambiguous device changes and interrupted time windows prevent comparison. If total group charges exceed the surrounding disk change on any individual disk, the engine withholds the group total. That disagreement can happen when submission and completion cross the sample boundaries.
- The check accepts at most 512 initial AI processes and 32 groups. Each group is limited to 4,096 member IDs per list. Kernel reads are bounded. Unsupported configurations return an explicit unavailable or partial result. A denied reading never triggers elevation.

Synthetic [Linux group tests](../Tests/Portable/StorageLinuxTests.swift), [thread coverage tests](../Tests/Portable/StorageLinuxIOTests.swift) and [kernel file fixtures](../Tests/StorageLinuxIO.c) exercise these rules without inspecting or changing the host’s cgroups.
