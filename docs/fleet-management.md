# Fleet history and controlled management

Start with [ordinary Fleet setup](../FLEET.md) to read an existing computer, private shared folder or linked aggregator. **Observation is the default.** An existing Fleet link, phone URL, machine ID or tag grants no control rights.

Open **Fleet → Management**. **Machines** shows the local installation and cached computers. Select a row to inspect its route, version, age and AI CPU over the last hour. A dash marks a missing reading. A short colored bar can represent a measured zero. **Access** lists grants on this computer. **Audit** lists recent requests and outcomes. Refreshing this panel reads the local cache. Operations that contact a machine name that machine during review.

To use another machine’s tools, select the enrolled machine in the sidebar or choose **Tools** in Management. See [desktop navigation](fleet-tools-ui.md), [CLI reports and filters](fleet-tools.md) and [saved views and coverage](fleet-coverage.md). On a headless server, run [`agentmeter fleet watch --history`](#recover-missing-history) for continuous usage and resource history. Live agent counts, verified waits and terminal jobs need a current dashboard snapshot.

Remote action previews and manual synchronization from the desktop are pinned to the selected installation. If the reporter disappears or another installation replaces it, review the new identity and select the correct machine before proceeding. CLI scripts can supply `--expected-id MACHINE` on both `manage preview` and `manage sync`.

## Inspect the cache

~~~sh
agentmeter manage list --json
agentmeter manage list --group lab --tag gpu --json
agentmeter manage history studio --since 1d --limit 120 --json
agentmeter analytics --fleet --by machine --metric cpu-pct --since 7d --json
agentmeter manage grants --json
agentmeter manage audit --limit 20 --json
~~~

Use the host label shown in `manage list`. SSH aliases containing periods have hyphens in their report labels. Older reporters may have neither a version nor an installation ID. New reporters include the AgentMeter version and add the random 32-character installation ID after the owner enables it. This identifier is shared across reports from that user profile. Keep each installation’s profile separate.

- A direct, fresh SSH sample takes priority over a fresh folder sample, then a linked hub. With equal priority, the more recent sample wins. A stale direct connection can fall back to a fresh route. Older reports use a case-insensitive label. Matching installation IDs also collapse different aliases. Conflicting IDs at one label mark the result incomplete. The controller excludes its own known installation ID.
- After 150 seconds the report is stale. A clock more than 10 seconds ahead is out of range. Neither contributes to live totals. Closing a laptop can leave a historical trace and a stale row. An empty graph means there are no measured samples for that interval.
- Automatic polling defaults to 60 seconds. After a failure it backs off exponentially up to 15 minutes. A manual `fleet refresh studio` can test recovery immediately. A paused connection or revoked enrollment remains blocked. A successful poll resets the failure count. Cache freshness is independent of the configured cadence.
- The controller retains up to 30 days of received resource samples, one per installation and UTC minute. Each sample contains AI CPU and runtime CPU as percentages of host capacity, AI memory in bytes and process writes in bytes per second. Windows process transfers can include device and network traffic. Missing values are null in the history command. Current-day token totals never become synthetic events.
- Reads use inclusive starts and exclusive ends. A broad query can be truncated to a share of 262,144 samples across up to 64 hosts. Inspect `truncated` or select a narrower range. Analytics can read longer histories in chunks.

### How the control channel is verified

The [packaged Linux integration check](https://github.com/Kit3713/AgentMeter/actions/runs/52043043894/job/160916055475) ran separate controller and reporter accounts in a temporary container. A real OpenSSH server accepted only restricted commands over loopback. In 13 authenticated control sessions, the test verified a change from 60 to 120 seconds and back, repeated synchronization of one 35-token fixture without duplication, identity checks, denial after a grant was withdrawn and revocation of the device. An arbitrary network path or a separately configured SSH server needs its own validation.

## First try a reversible change locally

The local profile owner can enable identity. A separate, expiring grant is required even for local management. In the GUI, select **This computer**, enable identity, then grant this profile only the permissions needed. In the CLI, omit `--apply` to inspect a grant first.

~~~sh
agentmeter manage identity --apply
agentmeter manage grant self --role operator --allow configuration,maintenance --hours 1
agentmeter manage grant self --role operator --allow configuration,maintenance --hours 1 --apply
agentmeter manage preview @local interval 120 --json
~~~

Review the target ID, before and after values, required permission, expiration and recovery action. Replace `REQUEST` below with the returned ID. A preview expires in at most two minutes. It performs no requested change.

~~~sh
agentmeter manage apply @local REQUEST --apply
agentmeter manage status @local REQUEST
agentmeter manage recover @local REQUEST
agentmeter manage apply @local RECOVERY_REQUEST --apply
agentmeter manage deny self --apply
~~~

Recovery creates a **new** preview. It requires a fresh approval and a still-valid permission. If another operator changed the configuration, the old preview or recovery is rejected. A polling interval must be a multiple of 60 from 60 to 900 seconds. Above 150 seconds, readings can expire between polls. The `suspend` and `resume` operations affect automatic SSH collection on the selected controller. They leave running workloads, manual polls, shared folders and phone publication alone.

## Connect an authorized controller

Management requires both a regular **direct** reporting registration and a separate, restricted SSH channel to the same installation. Use only computers you administer. The controller and target must have compatible builds and synchronized clocks.

1. On both computers, run `agentmeter manage identity --apply`. Compare the two IDs independently. The target ID identifies the managed installation. The controller ID identifies the operator’s profile.
2. Have the target's SSH administrator bind a dedicated controller key to the forced command `agentmeter manage serve CONTROLLER_ID`, using the installed executable's absolute path and the actual controller ID as a fixed argument. Disable terminal access, forwarding and arbitrary shell commands for that key. Set up a distinct trusted alias for it, such as `studio-control`. This requires an SSH server that preserves `SSH_ORIGINAL_COMMAND` and `SSH_CONNECTION`. See the [OpenSSH authorized keys reference](https://man.openbsd.org/sshd.8#AUTHORIZED_KEYS_FILE_FORMAT).
3. On the target, approve explicit permissions using `manage grant CONTROLLER_ID`. The target checks both the SSH-bound controller and its current local grant for each operation. A grant does not limit the rights of someone who already has unrestricted shell access to this account.
4. On the controller, refresh the direct reporting registration. Review the target ID, restricted alias, role and optional history settings before adding `--apply` to the enrollment command. No keys are copied and no management listener is opened.

~~~sh
# Target
agentmeter manage grant CONTROLLER_ID --role operator --allow history,usage,configuration --hours 24 --apply

# Controller
agentmeter fleet refresh studio
agentmeter manage enroll studio --id TARGET_ID --channel studio-control --role operator --group lab --tags gpu,east --sync off
agentmeter manage enroll studio --id TARGET_ID --channel studio-control --role operator --group lab --tags gpu,east --sync off --apply
agentmeter manage preview studio interval 120
~~~

| Role ceiling | Possible permissions |
|---|---|
| `observer` | `history`, `usage` and `details` for synchronization. `insights`, `storage`, `timers` and `costs` for individual inspections. The optional `ai-privacy` extension requires `insights` |
| `operator` | Observer permissions plus `configuration` for polling, `maintenance` for suspension, `runtime` for model residency and separate `storage-control`, `costs-control`, `index-control`, `timer-control` and `incident-control` grants |
| `administrator` | Operator permissions plus `update` for approved CLI slots, `tool-updates` for supported tool updaters, `storage-purge` for imported drive records, `archive-control` for retention and archive recovery, and `finance-restore` for cost or price backups |

The local enrollment limits the controller. The target grant further narrows permissions and expires after 1–720 hours, default 24. Use `manage label studio --group lab --tags gpu,east --apply` to organize machines. A dash clears a group or tags. Groups can filter the view. They cannot broadcast a command. Each preview addresses exactly one installation.

The remote control request uses a fixed SSH command prefix and a bounded encoded data record. The forced command checks the actor, operation, request age and target. Unknown operations fail closed. No credentials, arbitrary shell commands, session titles or prompt data belong in these records. The requested model or version and opaque IDs may be visible in local process listings and SSH logs.

### Read a tool or approve an action

On the reporter, grant just the scopes required for the task. A new grant replaces the previous one. For example, `--allow storage` lets an observer inspect existing storage reports. An operator with `--allow storage,storage-control` can also request a check or schedule. The `actions` array in `manage tools HOST --json` lists each operation’s `requiresAll` permissions and any `requiresForCosts` additions. An eligible enrollment can still lack the target’s grant.

[Watchdog changes](watchdog-timers.md) require both `timers` and `timer-control`. Detailed readings and measured rules also require `insights`. A shared count of expired timers grants no control. A [developer check](developer-system.md) can report a version with `insights`. It cannot install a package on the reporter.

### Review a tool update on one managed computer

AgentMeter 0.9.3 or later can ask an installed tool's supported updater to
start on the selected computer. This can download and install software
using the reporting account. Each launch needs an administrator enrollment,
a separate grant on the reporter and a fresh review. Existing Insights and
AgentMeter CLI activation permissions grant no new rights.

On the **reporter**, preview the grant below. Each grant replaces that
controller's previous permissions. Preserve any other permissions you
intend to keep. Add `--apply` only after reviewing the scope and expiry.

```sh
agentmeter manage grant CONTROLLER_ID --role administrator --allow insights,tool-updates --hours 1
```

On the **controller**, use the registered direct alias and verified
installation ID. The following example requests a review of Claude Code.
The inventory and preview leave the installation unchanged.

```sh
agentmeter manage inspect studio doctor --source live --expected-id MACHINE_ID --json
agentmeter manage tools studio --json
agentmeter manage preview studio update-tool claude --expected-id MACHINE_ID --json
```

Check the machine, tool, installed version, updater method and expiry.
The `update-tool` entry under `manage tools` lists candidate `toolIDs`
from the authorized inventory. The reporter supplies only a fixed method
name for each candidate. It checks the installation again at preview and
launch. A detected app with an unknown version stays visible in Diagnostics
and is excluded from this list.

Only a current installation with a recognized version and supported
noninteractive update method can proceed. A paused route, partial report,
linked hub or shared folder cannot authorize a launch. The review expires
with the inventory or grant, at most 91 seconds after the inventory
observation. A changed grant, installation or updater requires a new review.

To approve that exact launch, use the returned request ID once.

```sh
agentmeter manage apply studio REQUEST --apply
agentmeter manage status studio REQUEST --json
```

The **Update Center** shortcut uses the same single-use review. Supply
either the direct alias or the exact installation ID. The first command
shows the selected updater. Use its review ID in the second command only
after checking the details.

```sh
agentmeter update --start claude --machine studio --json
agentmeter update --start claude --machine MACHINE_ID --review REVIEW_ID --apply
```

**Verified** means the reporter started the updater. The result includes
`launched` and leaves `installationVerified` false. After the updater
finishes, inspect the installed version again. If delivery is uncertain,
check request status and the reporter's audit before taking further action.
AgentMeter offers no automatic retry or rollback for an external updater.
No executable path, package name, command line or custom script can be
supplied in the request.

### Read-only AI privacy review

Detailed [AI app privacy](ai-privacy.md) adds selected saved settings, request counts, connection categories and package declarations. The reporter requires both `insights` and `ai-privacy` on 0.9.2 or newer. A shared report and a previous Insights grant remain usable for their original scopes. The extension is requested only when a user explicitly rechecks the selected computer’s Privacy view.

To preview a new grant on the reporter, use `agentmeter manage grant CONTROLLER_ID --role observer --allow insights,ai-privacy --hours 1`. Each grant replaces the previous list. Preserve every other intended permission before applying a reviewed grant. Use `agentmeter doctor --machine studio --privacy --inspect` on the controller. Omit `--inspect` for cached results. The detailed receipt is eligible for at most 15 minutes within the grant. A verified replacement or denial invalidates earlier receipts. An offline controller cannot learn of a change until contact resumes or its receipt expires.

Start with a short period and check the machine, coverage and observation time. Replace `studio` with your alias. For an unattended script, pin the reviewed installation with `--expected-id MACHINE` on inspection and preview.

~~~sh
agentmeter manage tools studio --json
agentmeter manage inspect studio storage --since 7d --source live --json
agentmeter manage inspect studio storage writers --by run --since 7d --source live --json
agentmeter manage inspect studio storage writers --by chain --since 7d --filter-by run --filter KEY --source live --json
agentmeter manage inspect studio storage health --source live --json
agentmeter manage inspect studio storage folders --source live --json
~~~

Copy `KEY` from one run in the preceding report. The selector identifies an observed process launch. An agent can launch several builds in a single conversation. A folder ID identifies one directory already approved by the reporting user. The controller never sends a path. Grant changes can invalidate old identifiers.

| Preview after `agentmeter manage preview studio` | What the target does on approval |
|---|---|
| `write-budget 1.25` or `write-budget off` | Set or remove the weekly write warning in decimal TB. No process is stopped. |
| `health-schedule 24`, `footprint-schedule 6` | Set a drive or known-tool scan interval. Use `6`, `24` or `off` for each. |
| `folder-schedule FOLDER_ID 24` | Set the same interval choices on one registered project. Working-directory matching requires local consent. |
| `health-refresh` | Read available health counters. A check can wake a drive and will use existing privileges. |
| `footprint-scan` | Measure known AI tool data using file metadata. |
| `folder-scan FOLDER_ID 5000`, `folders-scan 5000` | Measure one selection or all registered folders, sharing a budget of 1–30,000 ms. Default 5,000 ms. |
| `disk-audit 5` | Start a single 1–30 second check. Windows observes system disk events in memory. Linux needs isolated cgroup v2 accounting. Mac compares process, disk and NVMe counters. |

For example, review `agentmeter manage preview studio health-refresh --json`. Check the target, the effect, the required permissions and the expiry. To approve only that check, run `agentmeter manage apply studio REQUEST --apply` with the returned ID. Inspect `manage status studio REQUEST` for its receipt and read `manage inspect studio storage health --source live --json` again. A verified operation can return partial or unavailable evidence. A confirmed refresh and a supported wear reading are separate facts.

For a disk audit, inspect `measurement` in the receipt. Windows distinguishes completed request bytes, verified issuing threads, unmatched writes and lost events. Mac shows sampled and unpaired processes separately. Linux reports only the eligible groups and disks. `otherWriterBytes` covers linked bytes omitted from the ranking. `unassignedWriteBytes` describes requests without confirmed AI ownership. The check cannot measure how much flash wear belongs to an application. [Storage](storage.md) explains the scope of each counter.

Only an administrator with all three permissions `storage,storage-control,storage-purge` can preview `health-clear`. This operation permanently forgets the reporter’s imported readings, including older values. The preview is bound to that batch. A replacement invalidates the review. Native health observations, source reports and project files remain untouched. Re-import the original reports locally to restore those readings.

For costs, backups, indexing, alerts and acknowledgement intervals, see [managed finance and incidents](managed-finance.md). Cost incidents require both cost permissions in addition to `insights,incident-control`. A budget or incident read never consumes a pending notice.

For [archive retention and restore](managed-archive.md), grant `insights,index-control,archive-control` separately to an administrator. A preview shows the expected change in event and sample counts. The reporter checks its writer lock and creates a verified recovery copy before replacing records. If the collector is busy, let the writer finish or review the request on the target. The controller cannot stop the collector.

To [restore a cost or price backup](managed-finance-restore.md), an administrator needs `costs,costs-control,finance-restore`. The controller can select a verified backup on the reporter by its masked ID. File contents and names stay on the reporter. A price-history change may require restarting clients to use the updated prices.

### Retire a controller or machine

- On the target, `manage deny CONTROLLER_ID --apply` removes the grant. Have the administrator remove the dedicated SSH key as well. An in-flight operation may finish.
- On the controller, `manage revoke studio --apply` blocks monitoring and control for that enrollment, including alternate routes carrying the same ID. The controller withdraws access to detailed groups immediately. Resource and aggregate usage history stay on disk under their retention policy. Removing an enrolled Fleet registration also revokes the local enrollment.
- To remove a block, first disconnect with `fleet remove studio`, then run `manage forget studio --apply`. Folder and linked observations may become visible again. A fresh direct registration and explicit enrollment are required to resume control.
- To stop sharing the installation ID in new reports and withdraw all local grants and enrollments, review `manage disable` and add `--apply`. Older reports can retain the ID. Re-enabling identity reuses the existing ID without restoring grants.
- A revoked grant is separate from the owner's regular SSH login, SSH export and phone feed. Rotate or disable those separately if needed.

## Review private alerts from a headless computer

In 0.9.5 development builds the viewing surface is **Fleet Connect → select the reporter → Security & Privacy → Private alerts**. The CLI configures the single collector. It cannot open the event data. The operator separately approves one viewing key, a short lifetime and optional sources on the reporter. No existing grant gains access. Review [configuration, withdrawal and evidence limits](private-alerts.md) before starting a watch.

## Recover missing history

Keep the desktop collector running on the target, or run `agentmeter fleet watch --history` there for headless collection. This also polls configured Fleet registrations. For one cycle use `agentmeter fleet watch --history --once --json`. The first cycle warms up the platform sampler. The watcher records at most one resource sample per minute and updates the local usage index. It does not enable a hub, a phone feed or any new grant.

Inspect `localHistory.state` in the watch output. A successful write reports `recorded` with the sample timestamp. `collector`, `busy` and `already-sampled` indicate that the watcher yielded to the desktop, another writer or an existing reading. It checks again on the next cycle. `unavailable` means there was no valid reading or the archive could not be updated. Check storage, clock and permissions. `localHistory.partial` flags incomplete indexing or a skipped sample.

With a direct enrollment and the reporter’s `insights` grant, inspect the saved usage on the controller.

~~~sh
agentmeter manage inspect studio history --by 1h --details --source live --json
agentmeter manage inspect studio tokens --source live --json
agentmeter manage inspect studio summary --source live --json
~~~

Here `--source live` means the controller asks the reporter now. Check `sampleSource` to see where the reporter obtained the data. When the dashboard snapshot is missing, stale, from another profile or from the prior local day, these three inspections read the reporter’s existing archive. They never run a scan, start a collector, or contact a provider. The reporter’s current clock defines the selected intervals.

- `asOf` gives the latest recorded usage check. A quiet watcher can advance `coverage.lastSampledIndex` without changing `coverage.lastIndexed`, the time of the last index change. An older archive may have only a last event time. In that case the result stays stale and partial. A recent resource sample alone cannot establish fresh usage.
- Archive history omits intervals with no records. `coverage.emptyBuckets` counts those intervals before the row limit. Missing records can mean inactivity, interrupted collection or retention. An empty day has no token total. A missing, stale or incomplete rate window has no pace or projection.
- The archive summary includes recorded usage only. Live agent counts are unavailable and no plan windows are inferred. Use `manage inspect studio quotas` for separately timestamped quota observations. The `agents`, `brief`, `resets` and `claude` inspections require a fresh dashboard snapshot. A headless watcher alone does not publish one.

~~~sh
agentmeter manage sync studio --sync history
agentmeter manage sync studio --sync usage --since 12h
agentmeter analytics --fleet --machine studio --by provider --since 12h --json
~~~

Sync contacts only the selected, enrolled target. It reads that host’s own archive. A request for `usage` requires both history and usage permissions. It adds aggregate input, cached input, output and record counts by complete minute, provider and opaque account key when available. It excludes model and session names, prompts, tool arguments, filenames and linked machines.

The first sync starts with the previous day unless given a custom interval. Pages are limited to one day, 1,440 resource samples, 12,000 usage rows and a bounded SSH response. Large profiles can produce shorter pages. Check `hasMore` and use the returned `until` as the next Unix-second start if requesting a custom range. A normal sync resumes from its saved cursor with a short overlap to catch late events.

Compare `points`, `minutes` and `missingMinutes` for resource coverage. Sleep and offline intervals stay visible as gaps. A missing resource sample does not prevent the cursor advancing. `usagePartial` means the target’s usage index is incomplete and the cursor stays available for retry. Complete usage pages replace only the covered interval transactionally. If the target already removed an older interval, `availableFrom` identifies the retained start and the controller keeps its earlier observations. `partial` flags gaps, incomplete usage or a shortened retention window.

If a previously synchronized machine stays enrolled through an outage longer than 30 days, resource and usage catch-up resume at the oldest remaining controller minute. Each retry still needs a fresh direct report and permission from the reporter. Expired detail grants require separate renewal. Use [Fleet resource coverage](analytics.md#inspect-the-fleet-cache) to distinguish missing minutes from absent counters after reconnecting.

Automatic history sync is off by default. Enroll with `--sync history` or `--sync usage` to opt in to catch-up after automatic polls. Up-to-date peers are checked about every 15 minutes. After sleep, expired grants or a missing archive, verify the direct route, clock, source coverage and grant before retrying. The phone and federated exports never forward this history.

## Inspect a machine’s historical usage

Both owners must opt in. Existing usage grants and ordinary Fleet reports provide no detailed groups. In **Management** on the reporter, select **This computer → Grant read-only history**. Enter the verified controller ID, choose **Resources, usage and opaque IDs**, and set the shortest suitable duration. A grant replaces that controller’s previous permissions. On the controller, edit the direct machine’s enrollment and choose **Manual with opaque IDs**. Then choose **Synchronize history → Usage with opaque IDs**. For automatic catch-up instead, enroll with **Automatic with opaque IDs** (`--sync details`).

The following example uses a dedicated restricted alias from the setup above. Review the grant on the reporter and the enrollment on the controller first. Repeat each with `--apply` to accept it before synchronizing.

~~~sh
# Reporter
agentmeter manage grant CONTROLLER_ID --role observer --allow history,usage,details --hours 1

# Controller
agentmeter manage enroll studio --id TARGET_ID --channel studio-control --role observer --sync manual-details
agentmeter manage sync studio --sync details --since 12h --json
agentmeter analytics --fleet --machine studio --by model --since 12h --json
~~~

In Analytics, drill through machine, provider, account, model, session and helper. The CLI also accepts `--by session` or `--by helper`. `--labels` reveals the opaque Fleet IDs for filtering. The reporter keeps the original names, prompts, paths, session IDs and tool arguments private. Opaque IDs still let the recipient link activity over time. Treat timings, counts and IDs as private information.

The reporter derives each ID with HMAC-SHA-256 using a private, randomly generated key in `fleet-privacy.key`. Each 32-character ID is specific to the reporting installation, controller, source profile and type of group. A helper ID also belongs to one session. Changing the key breaks continuity. The implementation uses CommonCrypto on macOS, Windows CNG or a system OpenSSL 3 library on Linux. If a private key or supported provider is unavailable, detail export fails. Ordinary resource and usage sync remain available.

### Check coverage and access

- `detailCoverage` describes the breakdown of the available usage. Each page holds up to 4,096 detail rows. A busy page can end early at a full minute. Follow `hasMore`. A single minute above the limit keeps its aggregate only and increments `omittedDetailMinutes`. Check `usagePartial`, `availableFrom` and `missingMinutes` for separate source and resource gaps.
- If an older reporter returns only aggregates, coverage is `unsupported`. A partial index supplies no new groups. Analytics counts each provider and account minute once, using a complete breakdown when its counts match the aggregate. Otherwise it shows unassigned usage. Inspect `coverage.usage.detailRecords` and `aggregateOnlyRecords`. A later complete `--sync usage` replaces the overlapping breakdown with aggregate totals.
- `manage list --host studio --json` shows `detailAccess` and the last accepted grant’s `detailsUntil`. During an outage, previously authorized data stays available as history until that deadline, subject to the 30-day retention limit. Stale machines contribute nothing to live totals. The controller checks the enrollment and a matching local receipt on every detail read.
- A reporter’s `manage deny` blocks new requests immediately. An offline controller learns about a withdrawal on its next authenticated detail request or stops showing groups at expiry, whichever comes first. To block access on the controller immediately, revoke its enrollment there too. A changed enrollment or replacement grant requires a new sync. If the cache is busy, `detailCleanupPending` can indicate deferred deletion. Previously exported files are outside these controls.

## Controlled runtime changes

Only the LM Studio v1 loopback adapter is implemented. Other runtimes remain observation-only. The managed host must independently drain requests and prevent admission of new work. An idle process, the absence of recent tokens and a loaded model list cannot establish that condition.

The target’s trusted request broker must maintain `fleet-runtime.json` in the local AgentMeter support directory, readable only by the service owner. Give it mode 0600 on Unix. The broker must hold exclusive admission through completion and reconciliation and publish a fresh single-use lease for each operation. If a broker cannot enforce this, leave runtime access disabled. AgentMeter does not generate or certify a broker lease.

| Required field | Meaning |
|---|---|
| `schema`, `runtime`, `machineID`, `lease` | Schema 1, `lmstudio`, exact installation ID, unique 32-character lowercase hex lease ID |
| `issued`, `expires` | Unix seconds, at most 180 seconds apart, over 35 seconds left at preflight |
| `operation`, `model`, `instance`, `context` | `load` or `unload`, installed model key, exact instance ID for unload only, context in tokens |
| `admissionClosed`, `inFlight`, `queued`, `affected` | Admission closed, both counts zero, up to 16 neutral application aliases |
| `requiredBytes`, `availableBytes` | Broker estimates for memory and free capacity. The requirement must cover the model file. Loading requires enough available memory. |

Use `manage preview studio load MODEL` or `manage preview studio unload INSTANCE` and review the workload evidence. The adapter checks the [model inventory](https://lmstudio.ai/docs/developer/rest/list), calls the specific [load](https://lmstudio.ai/docs/developer/rest/load) or [unload](https://lmstudio.ai/docs/developer/rest/unload) operation only after approval, then reads back the exact instance and context. It refuses competing resident models. Recovery after unloading requests a new instance and requires a fresh broker lease. It does not restore a client's conversation or guarantee the same instance ID.

The fixed address is `127.0.0.1:1234`. This adapter supports a dedicated local service with no authentication challenge. Keep the service isolated and retain existing authentication requirements. If it needs credentials, redirects, a different address or another API version, this operation is unavailable. No provider credential is forwarded.

On Linux, the adapter loads the system `libcurl.so.4` only for an authorized LM Studio request. Builds require curl development headers with [thread-safe global initialization](https://curl.se/libcurl/c/curl_global_init.html) support to enable this capability. If the headers, thread-safe feature or runtime library are missing, the control operation is unavailable. Cached commands and Fleet observation remain usable. Requests use the fixed loopback address, disable [environment proxies](https://curl.se/libcurl/c/CURLOPT_PROXY.html), reject redirects and limit responses to 1 MiB. The offline transport fixture runs with `bash Tests/fleet_runtime_http.sh`.

## Approved Linux headless updates

Activation is limited to Linux x86-64 CLI packages installed side by side under `~/.local/opt/agentmeter-VERSION`. The existing `~/.local/bin/agentmeter` launcher must be an absolute symlink into the active slot. Each complete package needs a matching `release.json` with schema 1, product AgentMeter, platform `linux-x86_64`, exact version and control protocol 1. Use ordinary release and signature verification before staging. The manifest comparison detects local changes after approval. It cannot establish publisher identity.

1. On the target, review the current and candidate packages separately with `manage approve-update VERSION`. Verify the manifest of each. Repeat with `--manifest DIGEST --apply`. Up to eight locally approved slots are retained.
2. An administrator with a live `update` grant can request `manage preview studio activate VERSION`. Both slots must still match their receipts and reviewed file digests. No network download, shell script, service restart or elevated privilege is part of activation.
3. Approval atomically switches the managed symlink and verifies its destination. Existing processes keep running. Verify the active version on the next launch. Keep the prior slot installed and approved for recovery. `manage withdraw-update VERSION --apply` removes local approval without changing the launcher.

Windows, macOS, desktop bundles and older packages use their existing installer workflows. The control channel has no general software deployment or command execution API.

## Failure and recovery

A change records a durable intent before execution and a verified outcome after readback. An approval is single-use. For a timeout, interrupted process or unverified result, inspect `manage audit --request REQUEST` and `manage status HOST REQUEST`. Never automatically retry a change. A controller that missed a successful response can reconcile it against a verified target record. If the target only has an executing or uncertain record, inspect its settings, broker and active installation locally. Use a fresh preview once the actual state is known.

The profile stores `fleet-policy.json`, `fleet-history.sqlite` and `fleet-control.sqlite`. Local audit entries contain operation names, request IDs, opaque participants, timestamps and outcomes. Up to 4,096 audit events and 4,096 private request plans are retained. Old plans are pruned after 30 days on subsequent previews. A private plan may include approved model or instance IDs and the broker's numeric preconditions. Protect the profile as local operational data. The audit is an operator record under the local account’s control.

The portable tests cover isolated profiles, alias collisions, stale and missing data, transaction replay, revocation, interrupted acknowledgments, concurrent previews, explicit recovery and a simulated LM Studio broker. `Tests/fleet_management.py` exercises built CLIs in a disposable profile. [FleetSleepTests](../Tests/Portable/FleetSleepTests.swift) simulate an outage across multiple pages, interrupted indexing, late records and retries after retention. [The CLI wake test](../Tests/fleet_sleep.py) replays a synthetic gap with two isolated profiles. These tests use no physical sleep or SSH. Actual SSH key binding, deployed upgrade rollback and broker-enforced runtime changes require separate verification on the intended target.
