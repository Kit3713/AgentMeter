# Review a managed archive

Use **Fleet → Management** or the CLI for one enrolled machine. The reporter
keeps its archive and every backup locally. No SQLite files, backup filenames,
paths, source logs or event content are copied to the controller.

## Permissions and prerequisites

An insights grant can read **Index status**. The reporter also requires an
explicit administrator grant for retention or restore. An existing operator
grant for import and backup cannot authorize these actions. The controller's
enrollment must permit the administrator role.

On the reporting machine, review this grant with the actual controller ID.
A grant replaces the controller's earlier permissions. Retain only the scopes
you intend to grant. Repeat the reviewed grant with `--apply` to approve it.

```sh
agentmeter manage grant CONTROLLER_ID --role administrator --allow insights,index-control,archive-control --hours 1
```

Use a fresh, complete direct report and the configured restricted SSH channel.
The reporting machine must have a healthy current-schema archive. Let an
active import finish. A running native Mac collector owns the writer lock even
between samples. Quit it normally before managed changes, then reopen it
afterward. For retention while the Mac collector is running, use its
[local retention review](analytics.md#review-retention). Busy requests do
not retry automatically.

## Back up and change retention

Run on the controller, substituting the enrolled alias for `studio`.

```sh
agentmeter manage inspect studio index status --source live --json
agentmeter manage preview studio index-retention 30 --json
agentmeter manage apply studio REQUEST_ID --apply --json
agentmeter manage status studio REQUEST_ID --json
```

Review the machine, generation, archive counts, resulting policy, affected
usage records and machine samples, and space for the recovery copy. Use
the request ID from that preview. Each approval is single-use and expires
within two minutes. New data or a changed grant can require a fresh review.

Choose 1 through 36,500 calendar days including today in the reporter's time
zone, or `all`. The cutoff applies across **all profiles**, including
disabled ones. It also expires related execution detail, telemetry, quota
and lab history. File cursors remain. Extending the policy cannot recover
expired records. Source logs, exports, existing backups and observations
previously synced to controllers have separate lifetimes.

The guarded transaction verifies a recovery snapshot before pruning. Check
available space first. SQLite can reuse freed pages without shrinking the
archive file, and the recovery copy itself consumes space. Retention is not
a way to clean up build directories.

## Restore a snapshot on the reporter

```sh
agentmeter manage inspect studio index status --source live --json
agentmeter manage preview studio restore-index BACKUP_ID --json
agentmeter manage apply studio REQUEST_ID --apply --json
agentmeter manage status studio REQUEST_ID --json
```

Use the `id` of a backup in the live status response. It lists the newest
12 candidates with kind, Unix creation time and byte size. `backupCount`
and `backupsTruncated` indicate older copies. A successful archive change
also returns `archiveReceipt.recoveryID` for a separate, reviewed restore.
IDs are scoped to this controller and grant. Request a new list following
a regrant. Older reporters can omit this list.

Review the backup timestamp and resulting counts. Restore replaces the whole
index, including cursors and its saved retention policy. Newer measurements
can disappear. A restored finite policy can prune older rows when the next
writer runs. The target verifies the selected snapshot and rechecks its
contents and the live generation before applying. Allow room for another
verified recovery copy, the staged snapshot and SQLite journal growth.

If an outcome is uncertain, check the same request's status and the target
audit before taking any further action. Never repeat an uncertain apply.
For a missing or damaged archive, a backup over 32 GiB, or a copy that
cannot finish within the bounded management request, use the reporter's
[local recovery procedure](history.md#upgrade-and-recovery).
