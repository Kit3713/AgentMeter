# Storage capacity and drive health

Use `agentmeter storage --since 7d` for the preceding 168 hours of observed host and process I/O. Check its coverage before interpreting a small total. A drive's lifetime counters cover all workloads. They cannot identify which app caused wear.

## Check this computer

```sh
agentmeter storage health --json
agentmeter storage health --refresh --json
```

The first command reads current filesystem space and saved observations. The second requests one local health check and saves a private snapshot. In the desktop Storage view, **Check now** performs the same request. **Details** shows the source, capture time and available counters.

Opening or refreshing a chart reads saved observations. The collector samples filesystem availability independently. SMART checks are manual by default. To check every six or 24 hours while the collector runs, use **Drive health → Details → Drive checks** and save the schedule. These checks can wake a sleeping device. AgentMeter never requests elevated access, reads disk sectors, runs a drive test, changes drive settings or installs tools.

The following commands preview daily checks, save the preference, then return to manual checks.

```sh
agentmeter storage health schedule --every-hours 24 --json
agentmeter storage health schedule --every-hours 24 --apply --json
agentmeter storage health schedule --every-hours off --apply --json
```

| Platform | Evidence from an explicit check |
| --- | --- |
| macOS | IOKit discovers SMART-capable NVMe controllers and requests the health log through the system NVMe SMART interface. Hardware, sandbox and driver support vary. |
| Windows | A metadata-only handle for the system volume's device requests the [Windows NVMe health log](https://learn.microsoft.com/en-us/windows/win32/fileio/working-with-nvme-devices). If unavailable, one noninteractive Windows PowerShell process queries up to 16 local SSD or NVMe devices through [Get-StorageReliabilityCounter](https://learn.microsoft.com/en-us/powershell/module/storage/get-storagereliabilitycounter). It runs the built-in Storage module from the Windows system directory without a profile. The wait is capped at five seconds. Only wear, temperature, powered hours and uncorrected read and write error counts are returned. |
| Linux | A [kernel metadata request](https://github.com/torvalds/linux/blob/master/drivers/nvme/host/ioctl.c) asks up to 16 local PCIe NVMe controllers for SMART log page 02h. It requires existing access and has a 1.25 second request timeout. If no controller reports, the reader checks existing [smartd NVMe attribute logs](https://github.com/smartmontools/smartmontools/blob/master/smartmontools/smartd.cpp#L832-L890), then the [NVMe composite temperature sensor](https://github.com/torvalds/linux/blob/master/drivers/nvme/host/hwmon.c). Temperature alone provides no wear estimate. |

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

Use `agentmeter storage health --clear --json` to forget imported readings and their saved history. The original files, native snapshot and private matching key stay in place.

## Interpreting the readings

- **Endurance used** is the device or provider's estimate. The [NVMe specification fields](https://learn.microsoft.com/en-us/windows/win32/api/nvme/ns-nvme-nvme_health_info_log) allow readings beyond 100%. A value of 255 means at least 255%. Windows [Wear](https://learn.microsoft.com/en-us/windows-hardware/drivers/storage/msft-storagereliabilitycounter) is also a percentage used. A reading of 100% is an estimate of rated endurance consumed. It does not predict a failure date. AgentMeter never calculates a remaining-life percentage or attributes wear to individual apps.
- **Host writes and reads** use the [NVMe data unit definitions](https://github.com/linux-nvme/libnvme/blob/master/src/nvme/types.h#L3442-L3472). Each reported unit represents 1,000 × 512 bytes rounded up by the device. A zero data-unit field means unreported. A zero wear or media-error field can be a measured zero. Internal NAND writes, write amplification and device metadata are outside these host counters. For example, a change of 2,000,000 data units represents 1.024 decimal TB, with the rounding uncertainty of the endpoint counters.
- **Changes** refer to the actual interval between captures. Check `change.previousAt`, `sampledAt` and `change.seconds` before treating a difference as a week's writes. The history stops at a decreasing lifetime counter. Missing identity, replacement, resets or a future timestamp suppress numerical differences. Never add rows from different sources or scopes, which can describe the same drive.
- **Health** distinguishes an explicit SMART pass or failure, an active warning, a clear NVMe warning mask and unknown status. A clear mask is not a guarantee of future reliability. Available spare is the device's reserve percentage. It differs from free filesystem space. Critical warning bits, media errors, unsafe shutdowns and powered hours remain separate measurements.
- **Age** uses the source capture time. Direct readings are fresh for 15 minutes, smartd records for one hour and imports for 24 hours. After that, `health` becomes `unknown`. The last `observedHealth` remains visible with `state: stale`. A valid pair keeps its completed interval with `change.state` set to `historical` instead of `measured`. No writes are assumed after the second reading. Each batch reports missing, unavailable, denied, partial, timeout, stale or fresh evidence as applicable.
- **Alerts** count warnings and failures across all readings, including those beyond the two shown on the overview. `alerts.current` counts fresh alerts. `alerts.historical` counts alerts from stale readings. A single drive can have both native and imported readings. Open **Details** to check the source and timestamp.

For example, a scheduled check at 12:00 can measure 85 GB of drive writes since 06:00. At 14:00 that six-hour interval is still visible as historical. Check again for current health. For a native device, `change.observed` can show host and AI process counters from the same interval with separate coverage. These counters can span multiple drives. Imported reports may come from other computers and never acquire local process totals.

The health result contains `volumes`, `devices`, `native` and `import`. The full storage overview nests this result at `devices`. Each device row includes `origin`, `source`, `scope`, `protocol` and `sampledAt`. Missing values are null. Decimal `…Exact` strings preserve the full reported count or byte conversion even when the numeric field exceeds the signed 64-bit range. The conversion preserves device rounding. `percentUsedAtLeast` marks saturated NVMe wear.

## Capacity and privacy

System and AgentMeter data volumes report total, free and caller-available bytes. An absent data directory uses its existing ancestor. POSIX uses filesystem allocation units. Windows uses [GetDiskSpaceInformationW](https://learn.microsoft.com/en-us/windows/win32/api/fileapi/ns-fileapi-disk_space_information) and labels the [quota-aware compatibility fallback](https://learn.microsoft.com/en-us/windows/win32/api/fileapi/nf-fileapi-getdiskfreespaceexw) with `callerQuotaBasis`. Shared pools, quotas and reserved blocks can make these numbers differ. Do not add capacities across volumes. Net changes in available bytes can include other applications, snapshots, temporary files and cleanup.

The profile's `StorageHealth` folder holds separate native and imported snapshots with up to 128 earlier measurements per source group. Only supported counters, source and timing metadata and a local matching tag are retained. When identity is available, a dedicated random key in `correlation.key` authenticates a local match using HMAC-SHA-256. The key is independent of Fleet. Device names, models, serials, paths, command lines and original reports are excluded from the cache. The matching tag and key are excluded from results. Device indexes, filenames and row order never identify a drive. Missing or duplicate identities and unavailable HMAC support disable correlation. Logs, temperature sensors and the Windows reliability fallback supply no persistent device identity.
