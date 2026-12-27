# Indexed history

The Swift engine keeps per-profile usage and machine observations in the local `activity.sqlite` database. The native Mac collector follows file changes. The portable importer also works with no desktop running. A historical query reads the archive without contacting a provider or another computer.

## Start or resume an import

```sh
agentmeter index status --json
agentmeter index preview --json
agentmeter index update --budget-ms 5000 --json
agentmeter query --since 7d --by account-model --details --json
```

A new installation reports `exists: false` until the first write. Preview reads the current schema, required migration, observed date range, retention policy and available backups. An update scans enabled local folders, imports completed records and commits progress in batches. On a Mac with the native collector running, use cached queries or quit the collector before an explicit update.

The default update budget is 1,000 ms. Choose one through 600,000 ms. It is a work budget checked between files and chunks, so opening or migrating the database, traversing a directory, completing a large line and committing a transaction can extend elapsed time. If `budgetExhausted` is true, run update again to resume. A new file inserted earlier than the saved traversal position is discovered on the next complete pass.

Each bounded pass resumes at a saved directory entry. If one growing log consumes the budget, later files and profiles get a turn before the reader returns to its unfinished cursor. Coverage stays partial while work remains. When this cycle lasts a minute or more, the next pass after reaching the end starts at the front so earlier appends can be found.

| Field | Interpretation |
|---|---|
| `events` | New usage rows inserted after source-scoped deduplication. Quota updates and runtime restarts can arrive without a usage row. |
| `bytes` | JSONL bytes consumed by this pass, including skipped lines. This excludes file metadata, checkpoint probes, database reads and physical device I/O. |
| `files` | Candidate log files examined during this pass, including unchanged files. |
| `partial` | The writer was busy, a budget expired, a source was offline or unreadable, or a record was incomplete or oversized. |
| `unfinished` | Files with a trailing record still waiting for its newline. An update after completion picks up the record. |
| `oversized` | Records over 16 MiB skipped through their newline, including when the record spans two updates. |
| `unreadable` | Local sources whose permissions, file type, read operation or database prevented ingestion. |
| `offline` | Previously indexed sources whose configured folder is unavailable. Their committed events remain visible. |
| `generation` | Archive change counter for local caches. Use it only with the same archive and profile configuration. |

Coverage includes the first and last observed event among enabled profiles. An observed span can contain gaps. `lastIndexed` is the last recorded import change, so repeated unchanged polls can leave this timestamp alone. Unknown fields are null. A completed pass cannot prove that deleted or unavailable source files were ever logged. The importer observes configured sources and never reconstructs missing sessions from quotas or process activity.

For a short idle measurement, `agentmeter index watch --count 5 --interval 1 --json` samples immediately, waits one second between updates, then exits with one aggregate result. Count and interval are positive integers with a product capped at 3,600. The report includes `samples`, elapsed `durationMS`, cumulative counters and a partial flag if any update was incomplete.

## What persists

Each usage event is unique within its provider profile, independent of a display label. An absolute path and the same home-relative path resolve to the existing profile. Disabling a profile hides its events. Removing a log does not remove already committed observations. Each update reuses the previous byte position and a bounded tail fingerprint. Truncation, file replacement or a changed checkpoint can trigger replay. The same ID can contribute distinct tool-call evidence, but its usage is charged once. Changes outside the checkpoint with unchanged file identity, length and timestamp may go undetected.

The native Mac collector and portable importer use the same file reader, profile selection and cursor transaction. A nested profile owns files beneath its selected root. Explicit roots take precedence over implicit provider folders. The Mac collector schedules recent changes through FSEvents and rechecks active files in case notifications coalesce. It imports newer files first. Switching clients does not require replaying a completed log.

Historical Codex quota readings commit with their file positions, including valid older measurements found after a newer reading. They do not replace the current quota display. The importer holds up to 2,048 observations at a time. When storage is unavailable during a commit it preserves that batch for retry or resumes at the last committed line on restart.

The live Qt reader and the bounded watcher remember completed file metadata and directory listings. Each visit checks file identity, size and modification time. A mismatch drops the previous entry even when the new log is incomplete. File entries expire after a minute without revalidation. Directory listings refresh at least once a minute during continuous use. Empty directories are always checked, and Windows also rechecks directories with missing or coarse metadata or a recent change. An external generation change or a profile change invalidates the cache. Bounds are 16,384 file entries, 1,024 directory listings, 32,768 child names and 4 MiB for path and name text. Entries beyond these bounds are checked against SQLite directly. Incomplete and oversized records retain their coverage indicators.

The schema adds indexed model timings, quota samples, local runtime evidence and execution links to the established event format. Schema 2 records 64 recent change boundaries so a dashboard can refresh just the affected interval. It preserves missing counters and explicit zeros. Turn completion data requires a matching fingerprint on the final response. Conflicting helper evidence stays unattributed. A comparison can read multiple ranges in a single snapshot even while the collector appends.

History contains potentially sensitive paths, shortened session identifiers, local project labels, session titles, models, event IDs, timestamps and measurement metadata. Backups contain the same information. Keep the private data directory and backups out of support uploads. The engine does not need prompts, generated text, tool arguments or credentials in the archive.

## Upgrade and recovery

```sh
agentmeter index backup --json
agentmeter index verify --json
agentmeter index status --json
agentmeter index restore --backup "$name" --json
agentmeter index restore --backup "$name" --apply --json
```

Use a backup name from status as `$name`. Status, preview and verify leave the recorded data unchanged. On a writable Mac profile, SQLite can recreate missing WAL sidecars when it opens a checkpointed copy. Use the backup command to copy a running database safely. Verify checks the recognized schema and SQLite's quick integrity check. Before upgrading a version-zero native archive or the version-one development schema, the first writer takes a verified SQLite snapshot that includes committed WAL pages. It applies schema changes and the version marker in one transaction. A failed transaction can be retried without advancing a file cursor. A newer or unrelated database is rejected.

Snapshots are stored beside the database in `activity.sqlite.snapshots`. A completed snapshot has a unique name. Unfinished copies are ignored. Restore first previews the snapshot's event count. Applying a restore takes a recovery snapshot of the current archive, then copies the selected snapshot using SQLite's transactional backup API. Stop writers first and restart clients afterward. Restore won't overwrite an existing database that cannot be backed up. Preserve a damaged database and its sidecars separately before attempting recovery. Restore upgrades an older snapshot in a temporary copy before applying it. Allow disk space for this copy and the recovery backup.

## Retention

```sh
agentmeter index retention --days 30 --json
agentmeter index retention --days 30 --backup-first --revision "$revision" --apply --json
agentmeter index retention --days all --apply --json
```

Use the preview's `revision` value for `$revision`. A guarded apply first verifies that the policy, cutoff and affected records still match. A recent append can proceed when the change journal proves that it falls outside the removal period. If evidence is missing or the selection changed, run the preview again. The command creates and verifies a recovery snapshot before deleting any records. If the snapshot fails, retention stays unchanged. A bare `--apply` without `--backup-first` and `--revision` skips these safeguards.

The default is to keep all recorded history. A finite policy keeps 1 through 36,500 local calendar days including today. Preview shows the Unix cutoff and counts of affected usage and machine rows across all profiles. Apply expires older events and associated measurements. Subsequent writes advance the cutoff as the local day changes. File positions remain, so expiring history does not cause a full reimport. Extending the policy does not recover rows that have already expired.

Retention affects the live index. Source logs, settings, independently saved backups and exports follow their own lifetimes. SQLite can reuse freed pages, so database file size may stay constant. Keep only the backups you need.

All commands return exit 0 on a successful operation, 1 on an invalid request or 2 when the archive is unavailable, busy or incompatible. Check `partial` even after a successful update.

## Exercise the live Qt reader

After [configuring the Qt build](../Desktop/README.md), build the optional console test target. It is excluded from the installed app and ordinary builds.

```sh
cmake --build build-desktop --target index_reader_benchmark --config Release
python3 -B Tests/index_reader.py build-desktop/index_reader_benchmark --files 10000 --repeat 8
```

For a multi-configuration Windows build, pass `build-desktop/Release/index_reader_benchmark.exe` to Python. The helper first verifies quiet session titles, late helper attribution, conflicting evidence, profile changes and out-of-order updates against fresh projections. It then starts a different process with a fresh, isolated profile for timing. Each initial file holds one synthetic usage record.

The benchmark times the Qt reader, native OS counters, Swift import and display updates. It holds the previous snapshot during each scan as the dashboard does. Use `--append 12` to time twelve individual appends, or `--release-previous` to measure the same workload without a retained snapshot. The test also checks source disappearance, an offline process restart and reconnection. Only aggregate counters and timings are printed.

To separate the cost of updating one session from that of walking many files, replace `--files 10000` with `--feed-sessions 25000`. This writes a single synthetic API usage log with one initial record per session. Only the first session receives appends. Neither workload makes API calls.

The default warm samples run back to back. Add `--interval 3` to leave three seconds between samples or `--output report.json` to save a new report. When the collection time budget expires, the test records each partial attempt and resumes. It allows up to eight attempts per scheduled scan and 256 for backfill or reconnection. Other unexpected coverage gaps fail the test. Warm and offline scans must retain all committed records, including during retries.

Elapsed and CPU times exclude fixture creation, startup and time between samples. Each phase reports medians, p95 and totals for CPU and process I/O along with the first, last and highest observed resident sizes. A missing counter makes its total unavailable. Compare results only on matching hardware and workloads. A zero in process I/O does not establish a physical drive write count.
