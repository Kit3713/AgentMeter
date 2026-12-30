# Development folder storage

Choose a working directory to see how much space it occupies and how that changes between scans. A build can grow because of a dependency install, a human edit, an agent or another process. Folder growth alone cannot identify the cause.

For an explicit inventory of known AI tool data, use `agentmeter storage footprint scan --json`. It has its own scope and history. Avoid adding its result to project totals, since the same storage can appear in both. Incomplete inventories report measured subtotals and leave `sharePct` unknown.

## What stayed on disk

In **Storage → AI tool folders → Details**, compare the latest complete scans. A Codex worktree can hold source files, build products and dependencies. Cursor's database and its supporting files can grow outside the project. Local model stores can hold weights, blobs, manifests and snapshots. A selected project can also contain large Git object packs and loose objects.

These groups describe where files reside. Shared files, repository history and material created by other tools can appear in the same folders. No total promises that many bytes of reclaimable space. A scan never removes history, caches or model files. Use **Explore writers** to compare the interval with observed process activity.

## Choose a folder and measure it

```sh
agentmeter storage folders add --path "$PWD" --alias Workspace --apply --json
agentmeter storage folders scan --alias Workspace --labels --json
agentmeter storage folders history --alias Workspace --json
agentmeter storage folders list --labels --json
```

Registration saves a selection without walking the folder. Scans are manual by default. The dashboard's **Add and scan** action explicitly requests both operations. Refreshing a report reads saved data.

- An absolute path must identify a directory below the volume root. Parent references and overlapping selections are rejected. AgentMeter's data directory and its parents cannot be selected.
- Track up to eight folders. Use a unique alias of up to 48 characters and 120 UTF-8 bytes. Avoid controls, slashes and colons. When omitted, the alias is a suitable folder name or a generated label.
- Select a saved folder using `--id` with the opaque ID from registration, or `--alias` with its case-insensitive name. To measure every registered folder in one pass, run `agentmeter storage folders scan --all --budget-ms 10000 --json`.
- Omit `--apply` on add, schedule or remove for a preview. Manual scans run as soon as explicitly requested.

## Optional scan schedule

Enable a schedule separately for each project. Choose six or 24 hours. The first automatic measurement becomes due one interval after activation. A manual measurement restarts this interval. The following commands enable six-hour checks, show the next due time, then return the project to manual scans.

```sh
agentmeter storage folders schedule --alias Workspace --every-hours 6 --apply --json
agentmeter storage folders list --labels --json
agentmeter storage folders schedule --alias Workspace --every-hours off --apply --json
```

The desktop resource collector checks for due measurements in the background about every five minutes. On macOS, keep **Measure AI processes and system load** enabled. On a headless host use `agentmeter fleet watch --history`. After an accepted local history sample, the watcher finishes the due check before returning, including with `--once`. A skipped or duplicate minute does not start a scan.

Each opportunity attempts at most one scheduled check. A due drive check or AI tool inventory takes priority over a project scan. A scheduled project scan has a two-second work budget and a 50,000-entry limit. Missed intervals do not queue up. A partial or unavailable reading waits until the next interval. Run a longer manual scan if the automatic budget is too short. [AI tool inventory and drive schedules](storage.md#optional-schedules-and-warning-threshold) have independent controls.

To stop tracking a folder and forget its saved measurements, run the following command. This leaves its files in place.

```sh
agentmeter storage folders remove --alias Workspace --apply --json
```

## Interpret a reading

| Field | Meaning |
|---|---|
| `logicalBytes` | Combined length of distinct regular files. An empty, fully measured directory reports zero. |
| `allocatedBytes` | Space attributed to files by the filesystem, when available. Sparse allocation, compression and shared blocks can make this differ from logical size. |
| `growthBytes` | Signed change in logical bytes since the last complete scan of this same directory identity. |
| `allocatedGrowthBytes` | Signed change in allocation when both readings supplied it. |
| `freedBytes` and `allocatedFreedBytes` | Magnitude of a net decrease in the corresponding measure. They cannot establish how much free space the volume recovered. |
| `baselineAt` | Timestamp of the prior comparable full scan. The first reading and a replaced folder start a baseline. |
| `windowGrowthBytes` | Change between the first and latest comparable complete readings in the selected interval. A partial latest scan has no growth result. |
| `observedLogicalBytes` and `observedAllocatedBytes` | Measured subtotals when a scan stops early. Missing values are null. |
| `durationMs`, `entries`, `truncated`, `issues` | Time spent walking, directory entries examined, whether a limit stopped the scan and coverage notes. |

The categories include `.build`, `DerivedData`, `target`, `.git`, `node_modules`, `build`, `dist`, `Pods`, `.gradle`, `.venv` and `__pycache__`. The outermost matching directory owns a file, so nested caches do not increase the total twice. Files outside those groups appear in **Other**. Multiple hard links to one file contribute once per root. Links crossing categories appear in **Shared links**. Multiple roots can reference the same files, so the dashboard does not add separate folder measurements together.

The largest list ranks up to twelve immediate subdirectories by allocated bytes. Categories use the same order. A large sparse file can occupy very little space. Logical size breaks ties and orders entries without a known allocation after measured entries. Files directly at the root and hard links shared across different children stay outside child totals. A child's growth is unknown unless its same identity also appeared in the previous ranking. The ranking is omitted when there are more than 8,192 direct subdirectories. Earlier observations keep numeric history only.

## Investigate a rise in occupied space

Start in **Storage → Overview → Where space changed**. Compare the signed change in home space used with the change in known tool allocations over the same pair of complete inventories. The difference can reflect builds, other applications, snapshots or shared storage. A separate peak finds the largest positive difference while home usage was rising, even if an earlier cleanup left a net decrease. A known volume or capacity change blocks comparison. Older records without this identity check show the uncertainty.

Open **AI tool folders → Details → Explore writers** to see activity during the largest unexplained increase. The reporter matches the two inventory times to complete archive samples. Check both host and AI process coverage. A Windows transfer may include network or device traffic. Older Linux records can include completed children twice. When samples lack names the report still shows available totals.

In JSON, `balance.peak.observed` in the footprint report includes the writer query's `from` and `until`. The Storage overview places these fields under `footprint.balance.peak.observed`. If scans occurred at A and B, the interval includes readings ending after A through B. The CLI uses integer end timestamps, so the exact half-open query uses A + 1 through B + 1, end excluded. Use `--whole-samples` to exclude a reading whose duration reaches back across A. The coverage calculation still uses the full B − A interval. The overview uses its existing archive pass. Standalone footprints inspect at most one 90-day span. Without a usable reading this section is absent.

Register a relevant project root **on the machine that builds it**. Scan the registered folder and open its details. For example, a folder called `Workspace` can contain many independent checkout and build trees.

```sh
agentmeter storage --since 7d --json
agentmeter storage folders scan --alias Workspace --budget-ms 30000 --json
agentmeter storage folders list --json
agentmeter manage inspect studio storage folders --source live --json
```

An explicit scan prioritizes the largest unexplained rise between saved tool scans in the preceding week when it ends after the last complete project measurement. Otherwise the comparison begins at the previous complete folder scan, or 24 hours before the first scan. Check `analysis.from`, `until` (exclusive), `basis` and `startedAt`. Folder changes use `analysis.baselineAt` separately. The folder interval can differ from the dashboard's selected chart dates.

| Evidence | Meaning |
| --- | --- |
| `createdBytes` | Current allocation on surviving files with a recorded creation time in the interval. Copies may preserve older timestamps. |
| `unchangedBytes` | The subset whose recorded modification time predates the end of the interval. A copied or reset timestamp limits this inference. |
| `changedBytes` | Current allocation on pre-existing files with a modification time in the interval. This can include the full size of a file after a small edit. |
| `unknownCreatedBytes` and `coveragePct` | Observed allocation lacking creation times and the percentage with those times. Linux creation time requires filesystem support. |
| `privateBytes` and `createdPrivateBytes` | APFS-reported private allocation for all measured files and for those created in the interval. Cloned data and snapshots can keep blocks shared. Other platforms omit unsupported values. Hard links are distinct directory entries for the same file. |
| `rows` | Fixed build categories, ordered by current allocation of files created during the interval. A project-level `build` folder can contain Rust incremental objects, dependencies, Swift products and other separate buckets. |

Use the creation-time figures as leads. Files removed before the scan are invisible. Replacing, truncating, moving or repeatedly rewriting a file can produce very different write and space totals. A hard-linked file is counted once and credited to its first observed build category. Independent folder totals can overlap. A matching launch chain and [working directory](storage-work-folder.md) strengthen the evidence for an agent-driven build. Neither can establish exactly which retained files came from a particular prompt.

The adapters use [Apple file attributes](https://github.com/apple-oss-distributions/xnu/blob/main/bsd/man/man2/getattrlist.2), [Linux statx](https://man7.org/linux/man-pages/man2/statx.2.html), and [Windows directory metadata](https://learn.microsoft.com/en-us/windows/win32/api/winbase/ns-winbase-file_id_extd_dir_info) with [compressed allocation](https://learn.microsoft.com/en-us/windows/win32/api/winbase/ns-winbase-file_compression_info) where available. None assigns shared filesystem blocks, controller overhead or whole-drive wear to a process.

## Coverage and privacy

A manual scan shares its work budget across all selected folders. The default is 5,000 ms. Choose 1 through 30,000 ms. Each pass checks up to two million entries and 256 levels. Routine background scans keep the smaller 64-level limit. A slow filesystem call can extend the elapsed time. A permission gap, skipped placeholder, unreadable entry, nested volume or limit prevents a complete measurement. Partial scans preserve the last valid baseline. Readings older than a day are marked stale.

When the status is **Continue scan**, repeat the manual scan. On the desktop a continuation has a 30-second budget. Fleet suggests that budget in the editable review form. The CLI keeps its five-second default unless given `--budget-ms`. AgentMeter verifies the selected directory and the already visited portion of each active directory. It skips completed subtrees. An incompatible change invalidates progress. New entries skipped before a saved boundary leave the result partial. The walk spans time and cannot freeze a live filesystem. A managed continuation requires another reviewed `folder-scan` or `folders-scan` on the reporter. Ordinary reports and page changes never launch a scan.

Continuation is limited to 24 hours, 256 passes and 786,432 temporary shared-file records per folder. A paused scan keeps local, private `.amprogress` files containing numerical directory identities, sizes and a hard-link ledger. The app drops these when the scan finishes, is superseded or is forgotten. Inspection does not transmit this ledger, paths or user-selected aliases. A managed view can show the sizes of anonymous ranked subfolders. A device owner still chooses which directories can be scanned.

The walker checks directory metadata and regular-file lengths without reading file contents. Symbolic links, junctions, special files, cloud placeholders and nested mounts are excluded. The Unix adapter checks the operating system's mount table and opens directories relative to verified parents. Linux restricts the scan to recognized local filesystem types. Windows requires a fixed local NTFS or ReFS volume and uses [directory entry metadata](https://learn.microsoft.com/en-us/windows/win32/api/winbase/ns-winbase-file_id_extd_dir_info) and [recall attributes](https://learn.microsoft.com/en-us/windows/win32/fileio/file-attribute-constants). Unknown physical allocation remains unavailable.

Reports omit aliases and child names unless `--labels` is requested. Even labeled results omit root paths, full descendant paths and individual filenames. The private `storage-folders.json` under AgentMeter's application data stores selected paths and aliases, opt-in schedules, the current breakdown, comparison baselines and up to 64 numeric observations per folder. Its size is bounded at 512 KiB. Keep this local file out of shared reports.
