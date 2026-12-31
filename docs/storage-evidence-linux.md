# What Linux can attribute to an agent

Use [storage history and the foreground check](storage-linux.md) on the machine doing the work. On a controller, check the selected Linux reporter, source, sample age and interval before comparing readings. The same collector serves the desktop and headless reporter. A cached check describes its original window. A new poll cannot fill a gap in an earlier build.

## Three questions, three counters

| Question | Counter | Interpretation |
| --- | --- | --- |
| Which agent or child was charged for writing? | `/proc/<pid>/task/<tid>/io` → `write_bytes` | Gross task charges. A compiler keeps its own writes and the launching agent gets credit through the child breakdown. |
| What did Linux submit for an isolated group? | cgroup v2 `io.stat` → `wbytes` | Block submissions charged to that group on matched devices. This cannot split the charge between a client and its compiler. |
| How much did the observed disks complete? | `/sys/block/<disk>/stat` → field 7 × 512 | Completed writes from all workloads on the selected whole devices. Discard sectors and flush counts have separate fields. |

These totals overlap. Adding them counts some activity multiple times. A task charge can precede a block submission, which can precede completion in a later interval. See the kernel's [page accounting](https://github.com/torvalds/linux/blob/v6.12/mm/page-writeback.c#L2574-L2605), [direct I/O accounting](https://github.com/torvalds/linux/blob/v6.12/fs/iomap/direct-io.c#L387-L405), [block submission](https://github.com/torvalds/linux/blob/v6.12/block/blk-core.c#L661-L673), [cgroup byte counters](https://github.com/torvalds/linux/blob/v6.12/block/blk-cgroup.c#L2001-L2034) and [completed sectors](https://docs.kernel.org/block/stat.html).

## Why a completed child stays separate

The Linux [process reader](https://github.com/torvalds/linux/blob/v6.12/fs/proc/base.c#L2856-L2922) combines live thread counters with the group's accumulated I/O. When a parent reaps a child, [the kernel adds the child's accounting](https://github.com/torvalds/linux/blob/v6.12/kernel/exit.c#L1146-L1157) to that accumulator. Counting both the child's live delta and the parent's later process delta can duplicate the same bytes.

AgentMeter reads the task file even for the process leader. A missing task pair never triggers a fallback to the inclusive process file. Older archives may contain inclusive readings. Narrow the range to paired-task samples before comparing the process and disk totals.

For a buffered write, Linux can charge a full page on dirtying. Overwrites of an already dirty page can produce fewer charges than bytes requested. Truncation before writeback can cancel the eventual disk write. The truncating task may differ from the original writer. Subtracting its `cancelled_write_bytes` can therefore erase legitimate writes or create a negative total. AgentMeter keeps the gross counter and leaves cancellations out of the arithmetic. See the [kernel procfs guidance, section 3.3](https://docs.kernel.org/filesystems/proc.html).

## First writes from a new thread

Linux [initializes task counters at creation](https://github.com/torvalds/linux/blob/v6.12/kernel/fork.c#L2155) by [zeroing the accounting structure](https://github.com/torvalds/linux/blob/v6.12/include/linux/task_io_accounting_ops.h#L41-L44). The kernel records [the task's birth on the boot clock](https://github.com/torvalds/linux/blob/v6.12/kernel/fork.c#L2337-L2351). Procfs [stat field 22](https://github.com/torvalds/linux/blob/v6.12/fs/proc/array.c#L554-L580) and [CLOCK_BOOTTIME](https://github.com/torvalds/linux/blob/v6.12/kernel/time/posix-timers.c#L180-L185) apply the reader's [time namespace offset](https://github.com/torvalds/linux/blob/v6.12/include/linux/time_namespace.h#L67-L79).

Starting with 0.8.1 the [shared Linux reader](../SharedCore/LinuxStorageIO.c) can use that zero baseline for a newly observed thread. It requires the following evidence.

1. The observer holds both captures in memory. A restart or reboot loses the baseline. The process lifetime, name and owning agent match. The reader checks the user, process start, parent and name around task enumeration. The proc directory inode must remain stable.
2. At least one thread matches at both ends by ID and start tick with nondecreasing counters. A reused ID never forms a pair with its former occupant. As of 0.9.3 a verified replacement can contribute its own initial charge under the same birth rules as another new worker.
3. Both captures have consistent timestamps in the same time namespace. The clock advances by at most 95 seconds. The tick rate must permit [exact integer conversion](https://github.com/torvalds/linux/blob/v6.12/kernel/time/time.c#L687-L706). Other clock configurations retain the ordinary paired deltas.
4. The new thread's start tick exceeds the previous capture's ending tick and falls at or before the new capture's end. An equal start and prior end tick cannot prove ordering.

For example, a compiler is present at ticks 100 and 200. A worker starts at tick 101 and has written 8,192 bytes when sampled at tick 200. The child total includes those 8,192 bytes. At tick 300 its counter is 8,448, so the next interval adds 256. A start at tick 100 would leave the first interval's worker bytes unknown. Thread churn keeps the partial flag set.

A new process still requires its own baseline. Exited tasks can lose their final writes, and workers that live entirely between polls can go unseen. The kernel's [taskstats interface](https://docs.kernel.org/accounting/taskstats.html) can report exits but its listener can overflow and [registration requires administrative permission](https://github.com/torvalds/linux/blob/v6.12/kernel/taskstats.c#L629-L637). The collector requests no extra privileges and subscribes to no system-wide trace.

## Comparing windows

Compare only common measurement intervals on one reporter. Check partial coverage, process selection and the number of paired seconds. A direct-only interval omits build children. Even when time coverage matches, a process-to-disk ratio compares different stages of I/O. A zero disk delta with positive task writes can reflect delayed writeback or discarded pages. A task total above disk completions is a reason to inspect the timing and scope. Neither value gives a process's share of SSD wear.

The foreground audit samples eligible groups inside a surrounding disk interval. It checks membership on both sides of each group read. A shared terminal, changed member, unverified identity or increasing task peak excludes a group. A previously higher or missing peak leaves uncertainty about brief entrants. Linux assigns delayed writeback by inode. Simultaneous writers in different groups can share the wrong charge. Filesystems without support charge the root group. See [cgroup v2 writeback](https://docs.kernel.org/admin-guide/cgroup-v2.html#writeback).

Compare group and disk deltas on each eligible device. A mismatch on one disk cannot be offset by traffic elsewhere. If group charges exceed the surrounding completed bytes on any matched disk, the audit withholds the group total. Partitions, stacked devices and [hidden multipath routes](https://www.kernel.org/doc/Documentation/ABI/stable/sysfs-block) cannot inflate that total. The normal collector also skips [individual NVMe controller paths](https://github.com/torvalds/linux/blob/v6.12/drivers/nvme/host/core.c#L3629-L3639) on older kernels. It checks the disk sequence around each read, with a sysfs inode fallback when the kernel lacks the sequence. The foreground audit requires the sequence.

## Calibration plan

These are acceptance checks. Record the host class, kernel, filesystem, reporter version, sample duration, measured bytes and coverage for each run. Use synthetic workers and a private, disk-backed test directory. Keep raw identities, paths and group names local.

| Exercise | Expected evidence |
| --- | --- |
| [Synthetic kernel files](../Tests/StorageLinuxIO.c) and [Swift intervals](../Tests/Portable/StorageLinuxIOTests.swift) | Reject duplicated fields, cross-lifetime pairs, ambiguous ticks, missing clocks, counter regressions and overflow. Include the first eligible thread charge exactly once. A large cancellation never changes gross writes. |
| [Native worker tree](../Tests/storage_processes.py) with CLI replay | Request 256 KiB directly, 512 KiB in a build, 1 MiB in its compiler and 1,280 KiB in an unrelated compiler. Verify measured direct + measured children = measured linked total. Exclude the independent writer. The [reap check](../Tests/StorageProcessProbe.cpp) allows at most 64 KiB of incidental child activity after the compiler exits. |
| Buffered overwrite, truncate before sync and delayed sync | Record task charges, file size, group submissions and whole-disk completions separately. Repeat after writeback settles. Expect timing and page rounding differences. Never assign a cancellation to another task by subtraction. |
| [Group isolation](../Tests/Portable/StorageLinuxTests.swift) and [Linux fixture](../Tests/StorageLinuxCgroupProbe.swift) | Reject a missing member. A usable isolated group returns matched block charges with null direct and child fields. Record absent controllers, empty counters, denied access or inadequate writeback as gaps. |
| Same report on a headless host and controller | Compare source, measurement time, observation age, direct and child totals and partial status. Verify older reporters, denial, revocation and offline cached history independently. No stale reading may enter a live total. |

For [space retained between scans](storage-folders.md) and [drive endurance](storage-health.md), use the separate measurements and their own time windows.
