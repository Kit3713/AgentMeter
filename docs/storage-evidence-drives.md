# How to interpret drive writes and SSD health

Run `agentmeter storage health --json` on the reporter or `agentmeter manage inspect studio storage health --source cached --json` on a controller. Use the enrolled alias in place of `studio`. Check the machine, drive label, source, scope and capture time first. A saved report can describe an earlier interval. See the [operating guide](storage-health.md) for an explicit check, import or managed refresh.

## What one drive check tells you

| Question | Evidence | Limit |
| --- | --- | --- |
| How much did the host send to this device? | NVMe SMART log 02h, bytes 48–63, `hostBytesWritten` | All workloads in the controller's scope. The firmware rounds this value up. |
| How many write commands completed? | Bytes 80–95, `hostWriteCommands` | Commands have variable sizes. A command count cannot be converted into bytes. |
| Has the drive seen a power interruption? | Bytes 112–127, `powerCycles`, and 144–159, `unsafeShutdowns` | A power cycle can be routine. An unexpected loss of power is counted separately. |
| Has the controller detected unrecovered integrity errors? | Bytes 160–175, `mediaErrors` | The next field counts error log entries, which can have other causes. A lifetime total alone cannot date an error. |
| How much endurance does the vendor estimate has been used? | Byte 5, `percentUsed` | This estimate updates once per powered hour outside sleep. At 100 the rated estimate is consumed. The drive may continue to work. A reading of 255 means at least 255%. |
| How close is the spare reserve to its threshold? | Bytes 3 and 4, `spareMarginPoints` | Subtract the device threshold from available spare. A negative margin is below threshold. Filesystem free space has a different meaning. |

The field definitions come from [NVMe Base 2.3, section 5.2.12.1.3 and Figure 210](https://nvmexpress.org/wp-content/uploads/NVM-Express-Base-Specification-Revision-2.3-2025.08.01-Ratified.pdf#page=237). The separate [Endurance Group log 09h](https://nvmexpress.org/wp-content/uploads/NVM-Express-Base-Specification-Revision-2.3-2025.08.01-Ratified.pdf#page=256) defines different units and a counter that includes controller writes. AgentMeter reads log 02h. Internal flash programming, write amplification and a process's share of wear remain unknown.

## How precise is the write counter?

In log 02h the controller counts groups of 1,000 units of 512 bytes, excluding metadata. A raw zero signifies that the byte count is unavailable. A nonzero count of one can represent 512 through 512,000 bytes. The group size stays the same on a drive with 4 KiB logical blocks. See [Microsoft's NVMe field definitions](https://learn.microsoft.com/en-us/windows/win32/api/nvme/ns-nvme-nvme_health_info_log) and [libnvme's unit examples](https://manpages.debian.org/unstable/libnvme-dev/nvme_smart_log.2.en.html).

For a positive reported count `u`, the converted total is `u × 512,000` bytes. Rounding can put that total up to `999 × 512 = 511,488` bytes above the represented writes. Subtracting two such readings leaves a possible error of 511,488 bytes in either direction. The lower bound stops at zero.

| First count | Last count | Converted change | Possible host writes from rounding alone |
| ---: | ---: | ---: | ---: |
| 80 | 80 | 0 B | 0 to 511,488 B |
| 80 | 81 | 512,000 B | 512 to 1,023,488 B |
| 80 | 180 | 51,200,000 B | 50,688,512 to 51,711,488 B |
| 80 | 0 | Unknown | No second measurement |
| 80 | 74 | Unknown | Counter decreased |

`hostBytesWrittenLower` and `hostBytesWrittenUpper` give these bounds for both the lifetime reading and `change`. Decimal strings ending in `Exact` preserve arithmetic on 128-bit fields. They provide no extra measurement precision. The bounds model rounding only. Firmware update delays, caching and I/O completed outside the sample can also affect a short comparison.

## Which device did I measure?

The native check is bounded to 16 readings. Check inventory status for denial, timeouts and omissions. A disk number, drive letter, filesystem, row number or first visible controller cannot establish a match. A private, keyed identity allows a comparison within one source. Missing and duplicate identities disable pairing. Fleet substitutes a display identifier specific to the grant.

| Platform | Health evidence | Why volume capacity is separate |
| --- | --- | --- |
| macOS | The IOKit NVMe SMART interface provides a controller log where the SDK, device and driver support it. The [smartmontools Darwin adapter](https://github.com/smartmontools/smartmontools/blob/master/smartmontools/os_darwin.cpp#L548-L576) also uses this interface. | [Disk Arbitration](https://developer.apple.com/documentation/diskarbitration/dadiskcopyiomedia(_:)) can resolve the media for a volume. [APFS volumes can share one pool](https://support.apple.com/guide/disk-utility/file-system-formats-dsku19ed921c/mac). A volume's available space cannot be assigned to a controller by enumeration order. |
| Windows | AgentMeter queries a [device or namespace](https://learn.microsoft.com/en-us/windows/win32/fileio/working-with-nvme-devices) through a metadata handle. A disk number deduplicates interfaces during that check. The [reliability provider](https://learn.microsoft.com/en-us/windows-hardware/drivers/storage/msft-storagereliabilitycounter) can report wear and uncorrected errors when native SMART yields no rows. Its anonymous results lack host bytes and a stable identity. | A [volume can span multiple disks](https://learn.microsoft.com/en-us/windows/win32/api/winioctl/ni-winioctl-ioctl_volume_get_volume_disk_extents). A system-volume fallback marks the inventory incomplete. |
| Linux | The native reader requests controller log 02h on local PCIe devices under [kernel access checks](https://github.com/torvalds/linux/blob/master/drivers/nvme/host/ioctl.c). Without a direct reading, existing [smartd attribute logs](https://github.com/smartmontools/smartmontools/blob/master/smartmontools/smartd.cpp#L832-L890) can supply counters at the log timestamp. [hwmon](https://github.com/torvalds/linux/blob/master/drivers/nvme/host/hwmon.c) supplies a temperature or alarm only. | [Multipath](https://docs.kernel.org/admin-guide/nvme-multipath.html) can expose multiple routes as one block device. [Kernel disk statistics](https://docs.kernel.org/admin-guide/iostats.html) can reset on boot or reattachment. They use a separate time base from the lifetime SMART log. |

NVMe 2.3 specifies the same standard SMART information for controller and namespace requests. [smartctl selects the request using controller capabilities](https://github.com/smartmontools/smartmontools/blob/master/smartmontools/nvmeprint.cpp#L759-L779). Its namespace field describes how it requested the log. Treat multiple routes and imports as potentially overlapping. Never sum their writes or infer a volume-to-drive mapping from them. Imported reports may describe another computer. AgentMeter never joins local process totals to imports.

## How to judge a change

Use `change.previousAt`, `sampledAt` and `change.seconds` to find the actual interval. A decrease in a comparable lifetime field, including command or power-cycle counts, breaks continuity even when the latest write counter increased. A power cycle alone does not reset SMART history. A missing field stays unknown. Wear at saturation cannot yield a numerical change in percentage points.

The lifetime estimate can include years of operation before installation. [An example with a 10% reading](storage-health.md#does-10-mean-i-used-10-since-installing-agentmeter) shows how to distinguish lifetime use from observed change. `enduranceWindow` uses all consecutive comparable NVMe percentages through the last capture. It requires a verified, unambiguous match and at least two observations with values from 0 through 254. The chart on a managed machine shows up to 32 earlier readings. Its summary can retain an older baseline from the reporter's bounded history. An unchanged whole percentage is compatible with substantial writes. Neither the displayed percentage nor its change establishes how much an individual agent contributed.

`writeTrend` reports the observed daily average over a continuous run of matching write readings. It takes the oldest and newest eligible counters within 30 days of the sample and divides their difference by actual elapsed days. This weights long and short gaps by elapsed time. The product requires at least three checks, at least 24 hours and a change of at least 100 reported units. At that threshold, rounding uncertainty is below 1% of the converted change. These are display rules, independent of the NVMe specification. Sleep and idle periods remain in the denominator. An expired reading can retain a historical trend through its capture time. No future writes or drive failure date are predicted.

For a workload investigation, compare the drive interval with the host and AI process coverage in `change.observed`. A build tool can account for observed child-process writes while the same machine also performs unrelated I/O. Cache eviction, deferred writes, multiple devices and gaps in process observation prevent a reliable per-agent SSD wear calculation. Retained folder growth measures occupied space between scans.

## Warning details

The controller reports a bit mask at capture time. `criticalWarningReasons` decodes all set bits using [NVMe Base 2.3, Figure 210](https://nvmexpress.org/wp-content/uploads/NVM-Express-Base-Specification-Revision-2.3-2025.08.01-Ratified.pdf#page=238). Bits 0 through 6 cover low spare capacity, a high or low temperature threshold, degraded reliability, read-only media, loss of volatile-memory backup, a read-only or unreliable persistent memory region, and an indeterminate configuration after a controller personality change. Bit 7 is reserved and remains unidentified. A zero mask means no active warning at that check. A missing mask gives no such assurance. Stale observations retain their age and historical status.

## Verification and limits

The [portable evidence tests](../Tests/Portable/StorageDeviceEvidenceTests.swift) cover the three native source types and imports, exact and rounded byte bounds, early schedules, missing values, resets, saturated wear, stale history, older Fleet responses and altered summaries. The [isolated CLI test](../Tests/storage_devices.py) checks imported device reordering and privacy without requesting a hardware reading.

In a separate synthetic CLI run, three daily readings of 10%, 10% and 11% produced an unknown initial change, then zero and one percentage point respectively. The write counter advanced 100,000 units per day and the observed average was 51.2 GB/day. A subsequent decrease to 8% stopped both comparisons. Synthetic page decoding also passed address and undefined-behavior sanitizer checks on macOS. These checks verify decoding and arithmetic. Real device access, firmware update cadence and vendor accuracy still depend on the host and driver.
