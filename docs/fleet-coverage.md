# Working with a managed machine

A managed report asks one enrolled machine the same question you can ask its local AgentMeter. Use **Fleet** to choose the host, then check its installation ID, report age and granted operations. The local collector keeps monitoring this computer while you inspect the selected machine. A cached result can outlive a network outage until its grant or cache expires.

Start with [ordinary Fleet setup](../FLEET.md) and [enrollment and permissions](fleet-management.md). A report shared by an aggregator or a private folder cannot grant control.

## Find a tool

Replace `studio` with a directly enrolled alias. The first three commands read local state. They do not contact that machine.

```sh
agentmeter manage list --host studio --json
agentmeter manage tools studio --json
agentmeter manage inspect studio storage writers --since 7d --by chain --json
```

The catalog returns `tools` for reads, `actions` for reviewed operations and `unsupported` for requirements you must satisfy on a particular device. A catalog entry describes a capability. Each request still needs authorization. A missing snapshot leaves the requested measurement unavailable.

Add `--source live` to explicitly request a fresh report. For scripts, pass the verified installation ID as `--expected-id MACHINE` to prevent using another machine under the same alias.

```sh
agentmeter manage inspect studio storage writers --since 7d --by chain --source live --json
agentmeter manage inspect studio storage writers --since 7d --by chain --source cached --json
agentmeter manage inspect studio storage writers --since START --until END --whole-samples --by chain --source cached --json
```

Check the target in `fleet.host`, `fleet.machineID` and `fleet.platform`. The report's `source`, `sampledAt` and `ageSeconds` describe retrieval. When present, `fleet.observedAt` and `fleet.observationAgeSeconds` describe the underlying reading. Check `fleet.stale` and `fleet.freshUntil` separately from the read permission and its `fleet.expiresAt` deadline. A fresh connection can return older readings or incomplete coverage.

The cache matches the exact selection and enrollment. A different period, grouping or row count can require a separate live request. **Write attribution** starts with 20 rows on both desktops and the CLI. To match a chart drill-down, select 100 rows and the same exact times, filter and grouping. Stale reports remain useful as history. Restore shortcuts require a fresh backup listing.

| Local question | Managed report names | Read grant |
|---|---|---|
| Which sessions and tools are busy? | `summary`, `brief`, `agents`, `tree`, `helpers` | `insights` |
| What was used and what changed? | `history`, `tokens`, `analytics`, `query`, `models`, `tps` | `insights` |
| Which [timers](watchdog-timers.md) need attention? | `timers` | `timers`, plus `insights` for measured conditions |
| What are the remaining limits? | `quotas`, `claude`, `resets`, `accounts` | `insights` |
| What is consuming machine resources and [power](power.md)? | `impact`, `impact live`, `disk`, `disk live` | `insights` |
| Which launches drove I/O, and what space remains allocated? | `storage`, `storage writers`, `storage health`, `storage footprint`, `storage folders`, `storage budget` | `storage` |
| What happened on the host? | [`doctor`](developer-system.md), `diagnose`, `incidents`, `alerts`, `index status`, `index preview`, `index verify` | `insights` |
| How did a local model perform? | `lab`, `lab compare`, `lab devices`, `local` | `insights` |
| How is the monitor configured? | `settings`, `sources` | `insights` |
| What did it cost? | `finance`, `finance settings`, `finance validate`, `finance backups`, `savings`, `prices`, `analytics costs`, `query costs`, `incidents costs` | `costs` |

The word `live` in `impact live` or `disk live` selects the latest process snapshot. Only `--source live` changes the transport. Add `--sample` to `diagnose`, `impact live` or `disk live` on a supported native macOS or Linux reporter to request a fresh measurement. This requires explicit live access on every use and leaves no cached sample. Windows uses the collector's latest snapshot, where process transfers can include network traffic. See [Storage](storage.md) for the separate measurements of disk I/O, retained space and endurance. A live `lab devices` read checks available device sensors without starting an inference workload.

The [day comparison](day-history.md) runs on the controller. Use `agentmeter days --machine studio --json` or `agentmeter days --fleet --json` for received data. Use `agentmeter power --machine studio --json` or `agentmeter power --fleet --json` to compare the latest measurements. Use the reporter’s `impact` report for an authorized period of energy history. Only a new provider observation can refresh a [plan outlook](plan-forecasts.md).

### Narrow a report

Detailed identifiers are masked. In `manage tools --json`, each report's `filters` object lists permitted values. An empty list for an option means it needs a 32-character opaque ID from that dimension on the same reporter. The catalog also lists valueless `switches`, numeric `bounds` and whether the report accepts a `timeZone`. Use IDs from reports under your current grant. A new grant can change these IDs. Device paths, account sign-in details, prompts and command arguments stay on their machine.

- **Find the writes associated with a launch.** Start with `storage writers --by run`, then request `storage writers --by chain --filter-by run --filter KEY` for the same interval. This separate writer selector accepts the 16-character `key` of the run. It narrows the report to the observed launches and their descendants.
- **Compare two models.** Request `query --by model`. From the same grouping, take two different `rows[].key` values and request `query --by model --left FIRST --right SECOND`. Leave the default metric in place to receive the comparison. The other eligible groups are `provider-model` and `account-model`.
- **Compare local inference revisions.** Choose two `modelRevision` values from `lab`. Use `lab compare --vary model --before FIRST --after SECOND`. To compare runtime releases, use `--vary runtime` with two dotted version numbers instead. A comparison uses recorded observations.
- **Check API-equivalent costs.** The `api-microusd` metric requires `analytics costs` or `query costs` and a separate `costs` grant. Both support the same dimensions and filters as the corresponding usage reports. Use `incidents costs` for unusual costs. The ordinary incidents report omits cost spikes.
- **Review finance backups.** With a `costs` grant, request `finance backups --limit 20 --offset 0` for masked backup metadata. Increase the offset for later pages. The files remain on the reporter. Finance backup IDs are specific to finance restore.

See the [managed tool and filter reference](fleet-tools.md) for cross-report selectors, including `tree --root`, `tree --state` and the account, model and session IDs accepted by `agents`.

### Wait for fresh quota headroom

Request live `quotas` under `insights` and copy the masked account ID from that result. The controller can check whether the observed percentage used has dropped below a threshold.

```sh
agentmeter manage inspect studio quotas --source live --json
agentmeter manage wait studio ACCOUNT_ID --window 5h --below 70 --timeout 0 --source live --json
```

A zero timeout checks once. A positive timeout allows a recheck every 15 seconds. Every wait requires an explicit live source. Stale or missing measurements cannot satisfy the threshold. A successful check exits with status 0, unavailable data with 2 and a timeout with 3.

## Save the selection on this controller

A saved view remembers the enrolled machine and validated query options. It cannot store a live connection, a shell command, a response body or an action. Use a neutral name of 1–48 lowercase letters, digits, hyphens or underscores, starting with a letter. A controller can keep up to 64 selections. The name must be available. To replace an existing view, remove it and create the new one explicitly.

```sh
agentmeter manage save-view weekly-builds studio storage writers --since 7d --by chain --json
agentmeter manage save-view weekly-builds studio storage writers --since 7d --by chain --apply --json
agentmeter manage views --host studio --json
agentmeter manage open-view weekly-builds --json
agentmeter manage open-view weekly-builds --source live --json
agentmeter manage remove-view weekly-builds --json
agentmeter manage remove-view weekly-builds --apply --json
```

Saving, listing and removing views work locally. Save and remove preview the change until you include `--apply`. Opening reads the existing cache unless you explicitly select live access. An installation can have an available view with no usable snapshot. Selections marked `liveOnly` require `open-view NAME --source live` each time. Opening one without the flag stops before contacting the reporter. A saved selection cannot renew a grant or bypass a refusal. A relative period such as `7d` rolls forward on a fresh request. Cached results keep their original timestamps.

For a reviewed save, carry the preview's `machineID` and `enrollmentRevision` into the apply operation as `--expected-id` and `--enrollment-revision`. To guard an open or removal against another local edit, pass the saved view's `revision` as `--revision`. The revision changes if a view is deleted and recreated.

Re-enrolling a target, even with the same installation ID, invalidates an earlier selection. Revoked or mismatched views are omitted from host-specific lists. The original controller can run `agentmeter manage views --json` without a host to see unavailable names and remove them. An invalidated entry does not expose the old selection. Reusing an alias never redirects a saved query. A changed controller identity gets an independent store. The private views file stores only selection metadata and enrollment references. Saved analytics filters on the reporter remain private.

## Export a report

Look for `csv` in the catalog. The controller exports `analytics`, `analytics costs`, `storage` and `storage writers` using the corresponding local table format. Choose `--csv` in place of `--json` when inspecting a report or opening a saved selection. The command writes the table to standard output. File paths stay on your computer.

```sh
agentmeter manage inspect studio storage --since 7d --source cached --csv
agentmeter manage open-view weekly-builds --source cached --csv
```

Each row carries the machine, installation ID, platform, read source, sample time, age, freshness, permission and expiration. Check `fleet.stale` and the time bounds before comparing machines. An explicit `--source live` requests a fresh reading. Choosing CSV alone never does so. Storage exports contain time buckets. Writer exports contain masked group keys and measurements. A Windows `transfer` stays a transfer even if you export it on another OS. Empty measurement cells mean unknown. A reported zero remains zero. Ordinary analytics excludes price columns. For price estimates, use `analytics costs --details` with the `costs` grant.

## Operations and limits

A read grant cannot change the monitoring schedule, start a disk audit, run a folder scan or edit a budget. Review the [management procedure](fleet-management.md) before a change. Check `requiresAll` on the action and `requiresForCosts` for cost incidents. Start with `manage preview HOST OPERATION`, verify the target and request, then explicitly apply or discard the preview. Audit the outcome. Some settings support a recovery preview. A completed measurement cannot be reversed.

| Requested operation | Additional authority |
|---|---|
| Write budget, health or footprint schedule, approved folder schedule, health refresh, AI inventory, registered folder scans and bounded disk audit | Operator with `storage` and `storage-control` |
| Clear imported drive readings | Administrator with `storage`, `storage-control` and `storage-purge` |
| [Watchdog](watchdog-timers.md#check-another-machine) creation, check-in, cancellation or acknowledgment | Operator with `timers` and `timer-control`. Conditions also need `insights` |
| API, energy and electricity budgets, power calibration or hardware cost assumptions | Operator with `costs` and `costs-control` |
| Restore a selected finance or price history backup | Administrator with `costs`, `costs-control` and `finance-restore` |
| Bounded index update or a backup on the reporter | Operator with `insights` and `index-control` |
| [Reviewed tool updater](fleet-management.md#review-a-tool-update-on-one-managed-computer) | Administrator with `insights` and `tool-updates` on a fresh direct 0.9.3 or newer reporter. A verified launch still needs a version recheck. |
| Archive retention or restore of a selected backup | Administrator with `insights`, `index-control` and `archive-control` |
| Poll incidents, acknowledge, undo acknowledgement or clear a selected incident | Operator with `insights` and `incident-control`. Cost incidents also require `costs` and `costs-control` |
| Polling interval, pause or resume, eligible runtime changes and staged Linux updates | Existing configuration, maintenance, runtime or administrator update procedure |

Choose an opaque folder ID from the selected machine's `storage folders` report. Use `folder-scan ID [MILLISECONDS]` for one registered folder or `folders-scan [MILLISECONDS]` for all registered folders. Explicit work budgets must be 1–30,000 milliseconds. A budget can expire before a complete inventory. Check the coverage and timestamp in a fresh report. Scanning never removes files. The separate `health-clear` action removes imported drive samples only. It leaves measurements collected directly from the device intact.

For incident handling, `poll-incidents [SECONDS]` controls the notification cooldown from one minute to one day. Use `incident-ack ID [SECONDS]` to mute one finding from one minute to seven days. Both default to one hour. Use IDs from `incidents` or `incidents costs` under the appropriate grants. These commands require the same preview and review as other actions.

For a bounded import, `update-index [MILLISECONDS]` accepts 1–30,000 milliseconds. The default is one second. For hardware cost, review `hardware-cost USD MONTHS YYYY-MM [PERCENT]` with the purchase amount, amortization period, first month and optional allocated percentage. Use `hardware-cost off` to remove the assumption. Review the settings and costs on the selected machine after applying a change.

For [managed archive changes](managed-archive.md), request a fresh `index status` report and review the affected records. Where available, `backups` lists the 12 most recent entries with a masked ID, backup type, timestamp and size. Check `backupCount` and `backupsTruncated` for omitted entries. Use `index-retention DAYS|all` to preview retention or `restore-index BACKUP_ID` with an ID returned by that installation. Backups stay on the reporting machine. Review the target and recovery evidence before applying either change.

For [finance recovery](managed-finance-restore.md), use `restore-finance BACKUP_ID` with a current ID from the same machine's `finance backups` report. Verify the type, date and effect on the current settings in the preview. Selecting an arbitrary file for `finance configure --file` requires local access.

Choose project paths, authorize [working-directory matching](storage-work-folder.md), import local drive files, configure credentials and pair a phone at the device that owns the data. Discovery uses the controller's network, and a reporter cannot forward a new inspection to a third machine. Missing OS counters still show as unavailable. The controller cannot elevate the reporter's privileges.

## Maintaining coverage

Each local feature needs a managed route, a reviewed action or a specific capability requirement explained on the controller. See the [project rules](../AGENTS.md). Adding an unimplemented feature to a list of exceptions does not establish coverage.

- [Swift inventory tests](../Tests/Portable/FleetCoverageTests.swift) compare the public command schema and engine help with typed reports, measurement groups, grant scopes and preview requirements. They round-trip advertised filters through the saved selection format and check corresponding local and managed values, partial counts, previous windows and missing data. Lab summary and comparison use the same measurement guide.
- [Saved view tests](../Tests/Portable/FleetSavedToolsTests.swift) exercise controller replacement, revision checks, explicit live access, cache expiry and denial with disposable profiles and an in-process transport.
- [Filter tests](../Tests/Portable/FleetToolFilterTests.swift) use masked identifiers to narrow reports and check that each selector matches its intended dimension.
- [CSV tests](../Tests/Portable/FleetToolCSVTests.swift) cover explicit and cached reads, saved selections, permission filtering, reporter-specific I/O semantics and spreadsheet-safe text.
- [SwiftUI tests](../Tests/DashboardTests.swift) and [Qt panel tests](../Tests/PanelTests.cpp) compare actual navigation destinations with the managed catalog. Machines and Management are the controller itself. Settings is a separate window on Qt.
- [Installed CLI checks](../Tests/fleet_coverage.py) use marked temporary profiles with no enrolled machine. They compare switches from local help with the typed options on the same managed report, its reviewed changes and explicit device requirements. They also check subcommands, grants, preview requirements and refusal of every unavailable cache read. Run `python3 -B Tests/fleet_coverage.py CLI` with a built executable. Provide a second executable to compare the two catalogs in one run.

A passing inventory verifies that the named routes remain represented. New filters, measurement semantics, permissions, device-specific behavior and interaction flows still need their own local-versus-managed fixtures and appropriate hardware checks.
