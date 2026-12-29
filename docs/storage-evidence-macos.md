# What macOS can attribute to an agent

A compiler can write the same output twice before macOS sends any of it to a disk. In a controlled test, two 2 MiB writes to the same range produced **zero process disk bytes before a flush** and **2 MiB after the flush**. The file later disappeared. The test below explains why the [Mac disk check](storage-mac-audit.md) keeps process activity, device counters and retained space separate.

## What the counters measure

AgentMeter reads `proc_pid_rusage` with `RUSAGE_INFO_V2`. Apple’s published XNU source gives the accounting rules. These details can change between kernel releases.

| Counter | Meaning and limits |
|---|---|
| `ri_diskio_byteswritten` | The task's total I/O bytes less disk reads. XNU updates the issuing thread and its task when it accounts for a disk request. The counter can include metadata or paging I/O. No volume, original writer or flash programming information accompanies the total. [Device I/O path](https://github.com/apple-oss-distributions/xnu/blob/main/bsd/miscfs/specfs/spec_vnops.c#L2476-L2510) · [Thread accounting](https://github.com/apple-oss-distributions/xnu/blob/main/osfmk/kern/thread.c#L2628-L2662) · [Task I/O result](https://github.com/apple-oss-distributions/xnu/blob/main/osfmk/kern/bsd_kern.c#L1229-L1243) |
| `ri_child_*` | These fields include CPU times, wakeups, page-ins and elapsed time. They provide no child disk byte total. AgentMeter measures each linked descendant separately. [XNU resource fields](https://github.com/apple-oss-distributions/xnu/blob/main/bsd/sys/resource.h#L412-L425) · [Resource collection](https://github.com/apple-oss-distributions/xnu/blob/main/bsd/kern/kern_resource.c#L3188-L3223) |
| `ri_logical_writes` | Version 4 exposes the balance of the internal-storage logical write ledger. Immediate writes and deferred writes, including dirty pages, can increase it. Invalidations can lower it. Summing only positive changes would discard those reversals. [Ledger selection](https://github.com/apple-oss-distributions/xnu/blob/main/osfmk/kern/bsd_kern.c#L1271-L1283) · [Dirty pages](https://github.com/apple-oss-distributions/xnu/blob/main/bsd/vfs/vfs_cluster.c#L6935-L6937) · [Credits and debits](https://github.com/apple-oss-distributions/xnu/blob/main/osfmk/kern/task.c#L7962-L7996) |
| `ri_phys_footprint` and `ri_lifetime_max_phys_footprint` | Current and peak process memory. They have no role in disk accounting. [XNU memory ledger](https://github.com/apple-oss-distributions/xnu/blob/main/osfmk/kern/task.c#L1211-L1216) · [Peak footprint](https://github.com/apple-oss-distributions/xnu/blob/main/bsd/kern/kern_resource.c#L3188-L3193) |

An application can dirty cached pages and another thread can issue the disk request later. Rewriting or truncating those pages can reduce what reaches the device. Even a successful `fsync` can leave data in a device cache. The process counter cannot prove durability, the amount of data retained, or the SSD wear caused by one application. [Apple’s storage and cache explanation](https://developer.apple.com/videos/play/wwdc2019/419/?time=605)

## How the check handles short builds

The ordinary collector keeps its existing cadence. Only an explicitly started 1–30 second audit uses the faster schedule. The reporter takes one baseline and targets four intervals per second, up to 120. It skips expired deadlines, avoids CPU, GPU, swap and thermal sampling, and keeps results in memory. It reads the controller only around the check.

1. The probe asks the kernel to list only processes with the observer's effective user ID. It checks process identity on both sides of each resource read. A truncated inventory cannot establish ancestry and the probe drops that poll. [Process enumeration](https://github.com/apple-oss-distributions/xnu/blob/main/bsd/kern/proc_info.c#L378-L451)
2. The shared process tracker pairs stable process and owner lifetimes. The first reading of a newly observed process supplies a baseline. The reporter adds only verified deltas. An executable chain requires stable parent links at both polls, including when the polls share the same whole-second timestamp. A compiler's bytes contribute once to its agent's child total. A detached build service with no observed AI ancestor stays outside that total.
3. macOS briefly retains resource counters after exit and before the parent reaps the child. For a previously observed process the audit accepts that final reading once, checking the PID, user, start, parent, executable and exit time against the polling interval. It never waits for or reaps a monitored process. [Exit record](https://github.com/apple-oss-distributions/xnu/blob/main/bsd/kern/kern_exit.c#L1892-L1909) · [Reading final counters](https://github.com/apple-oss-distributions/xnu/blob/main/bsd/kern/kern_resource.c#L3267-L3278) · [Access checks](https://github.com/apple-oss-distributions/xnu/blob/main/bsd/kern/proc_info.c#L3599-L3618)
4. A disappearance without a final reading counts as a missing interval, even when the process appeared only at baseline. A process may contribute measured bytes and also have a gap. A tool born and reaped entirely between polls remains invisible. Its missing bytes cannot be inferred from host activity.

A failed resource read or decreasing counter yields an unknown delta. A readable, unchanged pair yields zero. XNU itself can return zeroes when task I/O statistics are unavailable. The API supplies no way to separate that case from an idle task. The check reports partial coverage for observed gaps and leaves any difference between host and process totals unassigned.

Local and headless Fleet checks use the same Swift sampler, units and coverage fields. A managed check requires the existing storage grants, preview and approval. Receipts keep sanitized chains and totals. PIDs, launch stamps, command lines, file destinations and arbitrary executable names stay off the wire. [Managed Mac procedure](storage-mac-audit.md#check-an-enrolled-mac)

### Why the check uses existing permissions

Endpoint Security can report fork, exec and exit events. Its write notification identifies the file, and its exit notification carries the exit status. Neither supplies the task's disk byte total. The service requires a restricted entitlement, root privileges and Full Disk Access. The check does not request those privileges or collect a system event stream. [Apple's access requirements](https://developer.apple.com/videos/play/wwdc2020/10159/) · [Client errors](https://developer.apple.com/documentation/endpointsecurity/es_new_client_result_t) · [Write payload](https://developer.apple.com/documentation/endpointsecurity/es_event_write_t) · [Exit payload](https://developer.apple.com/documentation/endpointsecurity/es_event_exit_t)

## Controlled checks

On macOS 27.4 arm64, a private parent process used two pipes to pause its own child at each step. The child used a temporary file and issued 6 MiB of writes. The parent queried only that child with version 4 to compare the fields. These are the cumulative bytes observed in one run. Filesystem metadata, caching and flush timing can change the results.

| Child action | Task disk bytes | Logical balance |
|---|---:|---:|
| Open empty file | 0 | 0 |
| Write 2 MiB | 0 | 2,097,152 |
| Overwrite the same range | 0 | 4,194,304 |
| Flush with `fsync` | 2,097,152 | 4,210,688 |
| Append 2 MiB | 2,097,152 | 6,307,840 |
| Truncate to the earlier size | 2,097,152 | 4,210,688 |
| Remove file and exit, before reaping | 2,097,152 | 4,210,688 |

The peak memory footprint stayed at 3,359,056 bytes throughout. A second child wrote and flushed 1 MiB after its baseline. The parent used `waitid` with `WNOWAIT` to hold this fixture at exit, confirmed matching identity and an in-interval exit time, and read a 1,048,576-byte version 2 delta before reaping. This verifies the opportunity for a final measurement. The fixture deliberately held that opportunity open, so it cannot predict how often a real build leaves time to sample an exited child.

The [native worker tree](../Tests/storage_processes.py) passed twice on the Mac. The Qt test adapter queried only the four fixture PIDs. It measured 262,144 bytes from the synthetic agent, 524,288 from its build tool and 1,048,576 from the compiler. The linked total was 1,835,008 bytes, including 1,572,864 child bytes. The separate compiler wrote 1,310,720 bytes and contributed zero to the linked total. The second run replayed a sanitized snapshot through the Swift CLI in a private test profile and verified the process tree, child filter and totals.

The five synthetic tests in [StorageMacAuditTests.swift](../Tests/Portable/StorageMacAuditTests.swift) passed. They cover subsecond compiler attribution, final and missing endpoints, PID reuse, counter rollback, ownership changes, skipped deadlines, masking and Fleet receipt validation. They use no live process inventory.
