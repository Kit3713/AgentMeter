# Storage capacity and drive health

**Drive health** answers two questions. What has this physical device reported over its lifetime? What changed between two checks of the same device? For [process writes and retained space](storage.md), use the writer history and folder inventory. Neither can measure an individual app's contribution to flash wear.

See [How to interpret drive writes and SSD health](storage-evidence-drives.md) for counter rounding examples, warning definitions and the evidence available on each platform.

## Do health checks wear out an SSD?

Reading the drive’s existing health counters should have negligible impact on endurance. AgentMeter asks for the controller’s health log or operating system metadata. It writes no test pattern and starts no drive self-test. Checks are manual by default and can wake an idle device. Opening the chart uses the saved result. A failed scheduled check waits for the next interval.

A refresh saves a small private history of the current readings and up to 128 earlier readings. If you need a regular baseline, a daily check is enough for a daily trend once there are three comparable readings. Choose manual checks to avoid scheduled wakeups.

AgentMeter also writes usage history and snapshots. To see the observed process total for the selected computer, open **Storage → Overview** and look for **AgentMeter**. In the CLI, use `agentmeter storage --since 24h --compact --json` and check `summary.monitorWriteBytes`. This includes more than drive checks. It cannot tell you how much the SSD wrote internally. See [how NVMe defines host writes and endurance](https://learn.microsoft.com/en-us/windows/win32/api/nvme/ns-nvme-nvme_health_info_log).

## Does 10% mean I used 10% since installing AgentMeter?

**No.** A reading of 10% means the drive estimates that it has used 10% of its rated endurance over its lifetime. This can include years of use before you installed AgentMeter. The first check gives you a baseline. It cannot tell you when that wear occurred or what share came from AI.

| Recorded NVMe readings | What the readings show |
| --- | --- |
| One reading at 10% | The lifetime estimate is 10%. Change is unknown. |
| 10% followed by 10% | The displayed estimate changed by zero percentage points. Writes and wear can occur without moving a whole percentage point. |
| 8%, then 9%, then 10% | The estimate increased two percentage points between the first and last check and one point since the immediately preceding check. |

Look for the earliest comparable reading and its date in Drive health or `agentmeter storage health`. In JSON, `enduranceWindow` gives the first and last capture times (`from`, `until`), their estimates (`firstPercentUsed`, `lastPercentUsed`), the number of readings (`samples`) and the difference (`changePoints`). Each endpoint must be a measured value below 255%. The window ends at the reading shown, including when that reading is historical.

The window starts at the oldest retained check in a continuous sequence for that drive and source. A missing wear estimate, ambiguous match, decrease in a lifetime counter or saturated value breaks the sequence. The field is absent until there are two comparable readings. The oldest retained date can change as history fills. An imported report can predate installation. Use the displayed dates for any comparison.

## Check this computer

```sh
agentmeter storage health --json
agentmeter storage health --refresh --json
```

The first command reads current filesystem space and saved observations. The second requests one local health check and saves a private snapshot. In **Storage → Overview → Drive health**, **Check now** performs the same request. **Details** shows the source, capture time and available counters. If a device can be matched, the first reading establishes a baseline. Check it again after a representative work period. An older device can already report years of lifetime activity on the first day you use AgentMeter.

Opening or refreshing a chart reads saved observations. The collector samples filesystem availability independently. SMART checks are manual by default. To check every six or 24 hours while the collector runs, open **Drive health → Details**, choose the interval and select **Save schedule**. These checks can wake a sleeping device. AgentMeter never requests elevated access, reads disk sectors, runs a drive test, changes drive settings or installs tools.

The following commands preview daily checks, save the preference, then return to manual checks.

```sh
agentmeter storage health schedule --every-hours 24 --json
agentmeter storage health schedule --every-hours 24 --apply --json
agentmeter storage health schedule --every-hours off --apply --json
```

Use `storage health --json` to check `schedule.state`, `everyHours`, `lastAttempt` and `nextAt`. The clock runs from the latest of activation, a native measurement and the previous scheduled attempt. A failed attempt also advances this clock. Importing a saved report does not. A background check needs the [desktop collector or a running headless history watcher](storage.md#optional-schedules-and-warning-threshold). A short foreground audit has its own temporary baseline.

## What each platform can report

| Platform | Evidence from an explicit check |
| --- | --- |
| macOS | IOKit discovers SMART-capable NVMe controllers and requests the health log through the system NVMe SMART interface. Hardware, sandbox and driver support vary. |
| Windows | The reader lists [present disk interfaces](https://learn.microsoft.com/en-us/windows/win32/api/cfgmgr32/nf-cfgmgr32-cm_get_device_interface_listw) and requests the [Windows NVMe health log](https://learn.microsoft.com/en-us/windows/win32/fileio/working-with-nvme-devices) through metadata-only handles. The native check covers up to 16 distinct local NVMe disks, including disks without a drive letter. |
| Linux | A [kernel metadata request](https://github.com/torvalds/linux/blob/master/drivers/nvme/host/ioctl.c) asks up to 16 local PCIe NVMe controllers for SMART log page 02h. It requires existing access and has a 1.25 second request timeout. If no controller reports, the reader checks existing [smartd NVMe attribute logs](https://github.com/smartmontools/smartmontools/blob/master/smartmontools/smartd.cpp#L832-L890), then the [NVMe composite temperature sensor](https://github.com/torvalds/linux/blob/master/drivers/nvme/host/hwmon.c). Temperature alone provides no wear estimate. |

The Windows reader checks at most 64 interfaces and skips other [bus types](https://learn.microsoft.com/en-us/windows/win32/api/winioctl/ne-winioctl-storage_bus_type), including SATA, virtual disks and NVMe over Fabrics. It uses the [disk number](https://learn.microsoft.com/en-us/windows/win32/api/winioctl/ni-winioctl-ioctl_storage_get_device_number) only for deduplication and verification during this check. The same private matching key preserves older system-drive history. If Windows cannot list interfaces, the reader tries the system drive alone and marks coverage incomplete. After 2.5 seconds it requests cancellation of its own pending I/O and keeps completed readings. Check `native.readings`, `denied`, `unavailable`, `truncated` and `timedOut` before interpreting a partial inventory. No counter from another drive is substituted for a missing one.

If a completed Windows inventory yields no native readings, one noninteractive PowerShell process can query up to 16 local SSD or NVMe devices through [Get-StorageReliabilityCounter](https://learn.microsoft.com/en-us/powershell/module/storage/get-storagereliabilitycounter). It runs the built-in Storage module from the Windows system directory without a profile. The wait is capped at five seconds. Only wear, temperature, powered hours and uncorrected read and write error counts are returned. Those anonymous rows cannot be matched safely to individual NVMe results, so AgentMeter never merges these sources in a single native check.

On Linux only root-owned, ordinary `attrlog.*.nvme.csv` files in `/var/lib/smartmontools`, `/var/lib/smartd` and `/usr/local/var/lib/smartmontools` are eligible. Neither the directory nor the file may be group or world writable. Only the last 4 KiB of up to 16 candidate logs is inspected. The last complete recognized record must have a unique local timestamp no more than one hour old. The app never enables logging.

## Import a local SMART report

When the provider cannot disclose wear, a trusted operator with existing access can supply one or more private smartctl JSON files. AgentMeter never launches smartctl or asks for administrator credentials.

For example, an operator already authorized to inspect these devices can export just the attributes from a Linux system. Use the correct controller paths for that computer. The following example creates a fresh private directory and leaves existing exports intact.

```sh
umask 077
reports="$(mktemp -d)" || exit 1
smartctl -A -j /dev/nvme0 > "$reports/drive-a.json"
smartctl -A -j /dev/nvme1 > "$reports/drive-b.json"
```

Provide only the intended reports through a private local handoff to the account running AgentMeter. Keep the device access settings unchanged. An operator who also wants same-device history can include `-i` with `-A -j`. The original exports can contain device identifiers and command lines. Keep them private. A report without a usable serial can still show measured wear and host writes.

Select the files together using **Import smartctl JSON** or run the following commands from their folder.

```sh
agentmeter storage health --import drive-a.json --import drive-b.json --json
agentmeter storage health --json
```

Each import replaces the displayed imported set in one operation. Up to 16 regular local files of at most 1 MiB each are accepted. A malformed file leaves the previous batch intact. Each report needs the smartctl 7+ JSON version 1 envelope, device protocol, valid capture time, exit status and at least one supported measurement. Future timestamps, failed opens, inconsistent counters and final symlinks are rejected. NVMe, ATA and SCSI reports can supply normalized fields. AgentMeter uses [smartctl's normalized endurance field](https://github.com/smartmontools/smartmontools/blob/master/smartmontools/ataprint.cpp) where available and does not guess the units of vendor-specific raw ATA attributes.

Choose **Forget imports** in drive details or use `agentmeter storage health --clear --json` to forget imported readings and their saved history. The original files, native snapshot and private matching key stay in place.

## Interpreting the readings

- **Endurance used** is the device or provider's estimate. The [NVMe specification fields](https://learn.microsoft.com/en-us/windows/win32/api/nvme/ns-nvme-nvme_health_info_log) allow readings beyond 100%. A value of 255 means at least 255%. Windows [Wear](https://learn.microsoft.com/en-us/windows-hardware/drivers/storage/msft-storagereliabilitycounter) is also a percentage used. A reading of 100% is an estimate of rated endurance consumed. It does not predict a failure date. AgentMeter never calculates a remaining-life percentage or attributes wear to individual apps.
- **Host writes and reads** use the [NVMe data unit definitions](https://github.com/linux-nvme/libnvme/blob/master/src/nvme/types.h#L3442-L3472). Each reported unit represents 1,000 × 512 bytes rounded up by the device. A zero data-unit field means unreported. A zero wear or media-error field can be a measured zero. Internal NAND writes, write amplification and device metadata are outside these host counters. For example, a change of 2,000,000 data units represents 1.024 decimal TB, with the rounding uncertainty of the endpoint counters.
- **Changes** refer to the actual interval between captures. Check `change.previousAt`, `sampledAt` and `change.seconds` before treating a difference as a week's writes. The history stops at a decreasing lifetime counter. Missing identity, replacement, resets or a future timestamp suppress numerical differences. Never add rows from different sources or scopes, which can describe the same drive.
- **Health** distinguishes an explicit SMART pass or failure, an active warning, a clear NVMe warning mask and unknown status. A clear mask is not a guarantee of future reliability. Available spare is the device's reserve percentage. It differs from free filesystem space. Critical warning bits, media errors, unsafe shutdowns and powered hours remain separate measurements.
- **Age** uses the source capture time. Direct readings are fresh for 15 minutes, smartd records for one hour and imports for 24 hours. After that, `health` becomes `unknown`. The last `observedHealth` remains visible with `state: stale`. A valid pair keeps its completed interval with `change.state` set to `historical` instead of `measured`. No writes are assumed after the second reading. Each batch reports missing, unavailable, denied, partial, timeout, stale or fresh evidence as applicable.
- **Alerts** count warnings and failures across all readings, including those beyond the two shown on the overview. `alerts.current` counts fresh alerts. `alerts.historical` counts alerts from stale readings. A single drive can have both native and imported readings. Open **Details** to check the source and timestamp.

### When a daily average appears

The first identified reading establishes a baseline. A second matching reading can already show the interval change. The daily average needs at least three consecutive matching write readings covering 24 hours or more within the last 30 days of the latest check. Their total increase must reach 100 data units (51.2 MB). At that point counter rounding introduces less than 1% uncertainty relative to the converted change. These thresholds are AgentMeter display choices.

For example, a baseline followed by six-hour checks can qualify after 24 hours. A baseline followed by daily checks can qualify after 48 hours. A missing write count interrupts the run. A reset, ambiguous identity or future timestamp also prevents an average across that boundary. The average includes idle time and sleep. `writeTrend.from`, `until`, `samples` and `averageHostWriteBytesPerDay` describe the completed interval. A historical average ends at the displayed capture time.

## Compare a drive with process history

For example, a scheduled check at 12:00 can measure 85 GB of drive writes since 06:00. At 14:00 that six-hour interval is still visible as historical. Check again for current health. The selected overview period does not change these two endpoints.

| Field | How to interpret it |
|---|---|
| `hostBytesWritten` on the device | Lifetime host bytes, if reported. |
| `change.hostBytesWritten` | Host bytes added between the two checks of this device. |
| `change.hostBytesWrittenLower` and `change.hostBytesWrittenUpper` | Range allowed by NVMe counter rounding. An unchanged positive counter can represent 0 to 511,488 B of writes. |
| `change.hostWriteCommands` and `change.powerCycles` | Completed write commands and power cycles since the prior reading. Commands can have different sizes. |
| `spareMarginPoints` | Device reserve minus its warning threshold in percentage points. A negative number is below threshold. |
| `criticalWarningReasons` | All reported warning bits decoded at capture time. A missing mask leaves the reasons unavailable. |
| `change.percentUsedPoints` | Movement in the vendor's endurance indicator in percentage points. A move from 8% to 9% is one point. A displayed change of zero can accompany extensive writes. |
| `change.observed.hostWriteBytes` | The operating system's host counter over covered samples in that interval. Its scope may differ from this controller. |
| `change.observed.aiWriteBytes` | Recognized AI activity on the whole machine. Check `ioKind` before comparing. Windows reports process transfers. |
| `change.observed.directWriteBytes` and `childWriteBytes` | The split between clients and tools where the collector could observe them. Use [writer history](storage.md#trace-a-write-spike) to investigate a spike. |
| `change.observed.coveragePct` and `observerCoveragePct` | The respective host and process time coverage. A short, well-observed sample does not account for the rest of the interval. |

An eligible native comparison starts within the previous 90 days. AgentMeter excludes a sample that crosses the baseline, includes samples ending at the second reading and never prorates their bytes. If a usable interval is unavailable, `observed` can be absent. The same whole-machine measurements can appear beside multiple drives. Never add those copies or allocate them to particular SSDs. Imported reports may come from other computers and never acquire local process totals.

The operating system's write counters, the controller's host data units, the filesystem's allocated space and the firmware's endurance estimate describe different things. A short audit cannot measure write amplification or internal NAND programming. A lifetime estimate of 10% used and a one-week process-to-host ratio of 50% cannot establish that AI consumed five percentage points of endurance.

The health result contains `volumes`, `devices`, `native` and `import`. The full storage overview nests this result at `devices`. Each device row includes `origin`, `source`, `scope`, `protocol` and `sampledAt`. Missing values are null. Decimal `…Exact` strings preserve the full reported count or byte conversion even when the numeric field exceeds the signed 64-bit range. The conversion preserves device rounding. `percentUsedAtLeast` marks saturated NVMe wear.

## Inspect or refresh a managed machine

In **Fleet → Management → Tools**, choose **Drive health** on a directly enrolled machine. Start with cached readings. **Review live read** retrieves that machine's latest saved device observations and current capacity without initiating a SMART check. Compare the individual `sampledAt` timestamps with the Fleet response time.

```sh
agentmeter manage inspect studio storage health --source cached --json
agentmeter manage inspect studio storage health --source live --expected-id MACHINE --json
agentmeter manage preview studio health-refresh --expected-id MACHINE --json
agentmeter manage preview studio health-schedule 24 --expected-id MACHINE --json
```

Replace `studio` and `MACHINE` with your enrolled alias and verified installation ID. The first two requests require a `storage` read grant. The last two commands are independent previews for an operator with `storage` and `storage-control`. Follow the [review and apply procedure](storage.md#review-a-managed-change) for only the intended operation. A refresh returns its measurement state. Inspect the updated report afterward to see the device readings. A schedule change can have a recovery preview. A completed measurement cannot be undone. Choosing files to import and changing device access settings remain local.

**Forgetting imports permanently removes the target's imported readings and their saved history.** Only an administrator with `storage`, `storage-control` and `storage-purge` can request this operation. The command below previews it. Check the machine identity and confirm the original files are available before considering an apply. The native snapshot and original files remain intact. There is no undo. Any replacement readings must be imported locally from the original files.

```sh
agentmeter manage preview studio health-clear --expected-id MACHINE --json
```

## Capacity and privacy

System and AgentMeter data volumes report total, free and caller-available bytes. An absent data directory uses its existing ancestor. POSIX uses filesystem allocation units. Windows uses [GetDiskSpaceInformationW](https://learn.microsoft.com/en-us/windows/win32/api/fileapi/ns-fileapi-disk_space_information) and labels the [quota-aware compatibility fallback](https://learn.microsoft.com/en-us/windows/win32/api/fileapi/nf-fileapi-getdiskfreespaceexw) with `callerQuotaBasis`. Shared pools, quotas and reserved blocks can make these numbers differ. Do not add capacities across volumes. Net changes in available bytes can include other applications, snapshots, temporary files and cleanup.

The profile's `StorageHealth` folder holds separate native and imported snapshots with up to 128 earlier measurements per source group. Only supported counters, source and timing metadata and a local matching tag are retained. When identity is available, a dedicated random key in `correlation.key` authenticates a local match using HMAC-SHA-256. The key is independent of Fleet. Device names, models, serials, paths, command lines and original reports are excluded from the cache. The matching tag and key are excluded from results. Device indexes, filenames and row order never identify a drive. Missing or duplicate identities and unavailable HMAC support disable correlation. Logs, temperature sensors and the Windows reliability fallback supply no persistent device identity.

When a reading has a verified device identity, **Drive** followed by eight characters is a short display label. The CLI exposes the longer `driveID`. Use the same source and ID to follow a disk when devices change order. The local label is separate from the private matching tag. Managed labels are specific to the controller, installation and grant. After a grant change, refresh the list and check each drive’s own history. An ordinal such as **Reading 2** identifies only a row of the current report. It cannot identify a drive on the next check.
