# Use desktop tools on another machine

Open **This computer** in the sidebar and choose a machine. The sidebar stays in place. If you were in **Storage → Overview**, you now see that machine’s Storage page. Switch to **Live I/O** to see its writers or choose another computer to compare the same section. Select **This computer** again to return to local readings. The local collector continues running during the visit.

**Fleet → Machines** shows an overview of all computers. Choose a row to open the last machine-specific section. To set up a reporter, change a shared folder or inspect connection details, use **Connections** on Mac or **Connections and details** on Windows and Linux. **Fleet → Management** contains enrollment and reviewed changes. Its **Tools** button opens the full report catalog and saved views.

## Why the detail can differ

- A **shared report** shows the measurements the reporter already supplied. Direct peers, linked hubs, shared folders and headless servers can all appear in the picker. A report can include current process rates while omitting a week of measured writes, drive checks or folder scans.
- A **managed report** comes from the selected machine’s app or headless reporter. For full detail, [enroll the reporter](fleet-management.md#connect-an-authorized-controller) and grant the required [report scopes](fleet-coverage.md) there. A history grant alone does not authorize a detailed read. Private labels stay masked and operations that need local credentials or consent remain on the reporting machine.
- A **cached report** describes a previously authorized selection. A stale report can explain earlier activity. It contributes nothing to live totals. If an installation disappears or its identity changes, choose the machine again after verifying the new connection. The dashboard leaves missing readings unknown.

See the [dashboard page guide](fleet-dashboard.md#default-report-on-each-page) for the shared fields, default detailed query and access required on each of the 14 machine-specific pages.

## Read a report

1. Check the selected machine, platform and source. Opening a page or changing a filter can refresh ordinary reports from a directly connected machine with a current, authorized grant. The target verifies each request. The report picker offers other views of the same section.
2. If the controller has yet to confirm access, choose **Live reports** and check the installation ID. Approval lets the dashboard ask this machine for ordinary reports during a visit of up to 15 minutes. During a visit, the visible Performance or Live I/O page can refresh its current resource reading once a minute. Choose **End live visit**, switch computers or hide the dashboard to end this approval. It grants no new access on the reporter. An expired or denied permission stops automatic reads for that scope.
3. For one request, choose **Review one live read** in the Mac report options or **Review live** on Windows and Linux. Check the host, scope and filters before confirming. One-time samples, combined plan-window reads and changes require separate review.
4. Check the report age and coverage above the results. Hover over the capture line for the underlying observation time and access expiry. A new reply can contain older drive readings or folder measurements. Check their own timestamps.

An unexpired authorized snapshot can remain readable offline. Choose **Read saved report** in the Mac report options or **Read cache** in the full catalog. The snapshot must match the machine, grant and exact selection, including the interval, grouping, filters and time zone. The controller periodically rechecks access. If the detailed report is unavailable, the page can still show a separately labeled shared observation. A missing reading differs from a measured zero.

On Mac, use the **…** menu for refresh options, exports and access settings. **Use cached reports only** pauses automatic reads of previously authorized scopes for the selected machine. In **Storage → Overview**, the date buttons change the report period and **Reports** opens the other storage views.

**Restricted** entries explain when a tool requires on-device consent, credentials, hardware or a local session. For example, the watched folder is chosen on the reporter. You can then inspect its measured allocation and, with a separate grant, schedule another scan.

## Follow a task across computers

1. Choose **Usage → Quotas** on the selected machine. [Check the limiting window](plan-forecasts.md) and open **History & changes** for a supported plan. A shared report can give a balance without detailed session evidence.
2. In **Activity**, review verified Claude waits. Use [Timers](watchdog-timers.md) to review an active rule. An operator with the appropriate grant can preview a new rule or a change. A timer cannot answer a prompt.
3. Compare whole-machine memory and disk activity with linked processes under **Performance**. [Power](power.md) identifies its source and separates watts from covered watt-hours. A readable runtime service may include processes outside the reporting user’s account.
4. Open **Activity → Day history** to see this machine's calendar. Use **Fleet → Day history** to compare the same dates across computers.
5. In **Diagnostics**, use [Developer checks](developer-system.md) for the selected computer's OS and tools. Installation steps that require an interactive desktop stay on that computer. [Accessibility settings](../ACCESSIBILITY.md) apply on the viewing device.

## Investigate a week of disk activity

| Question | Where to look | What to check |
| --- | --- | --- |
| How much hit storage? | **Storage → Overview** | Review observed host bytes, the interval and measurement coverage. Machine-wide bytes include other workloads. |
| Which tools contributed? | **Write attribution** or **Explore** under Top writers | Start with a process chain. Select a run and group by tool to separate the agent from compilers, tests and helpers. Follow a chart interval to narrow the period. |
| What is still taking space? | **AI tool folders** and **Build folders** | Compare on-disk allocation between completed measurements. A project can include non-AI work. A build can write extensively and leave little behind. |
| What does the drive report? | **Drive health** | Check device identity, timestamp, wear indicators and counter changes for the same drive. Device wear covers all workloads. Missing telemetry leaves the wear estimate unknown. |

Choose **Filters → Custom period** to pin the same observation window on several machines. Enter times in this computer’s local time. The end is exclusive. Select the same time zone for the bucket boundaries. A custom period supports up to 90 days, or 31 days for hourly storage buckets. The previous-report button returns to the preceding selection after a drill-down. Drill-downs check the cache first.

A process transfer counter can include other I/O, particularly on Windows. See [how writes, retained space and health are measured](storage.md) before interpreting percentages.

**Live writers** and **Live resources** can narrow a process list by scope, provider or a masked process ID. On supported native macOS and Linux reporters, **Sample** asks for a one-time system reading after explicit live confirmation. This selection skips the cache. On Windows use the collector's most recent reading.

## Reuse a selection

Open **Saved views** (**Views** in a narrow window), enter a short lowercase name, choose **Review save** and confirm **Save view**. The controller keeps the selection and its installation binding. It never stores a copy of the response in the view.

- **Open cached** checks the saved revision and installation before reading the cache. **Select view** for a live-only entry leaves it idle until you confirm a fresh request.
- A relative period moves forward on each fresh request. An interval chosen from a chart keeps its original bounds.
- **Exit view** returns to the report's defaults so you can change filters or drill into a chart. To replace a shortcut, review its removal and then save the new selection.
- After a controller grant changes, an opaque ID can stop matching. Obtain it again from the same machine. Replacing a reporter under the same alias cannot redirect an existing saved view.

For usage reports, choose an ID from the current evidence or paste a 32-character masked ID from another report on the same machine. To compare two model groups, choose **Usage breakdown**, group by model, keep the default metric and select different left and right IDs. Writer drill-down keys use a separate 16-character format. See [report filters and examples](fleet-tools.md).

## Export the displayed report

Select **Export this report as CSV** in the Mac report options or **CSV** in the full catalog on **Storage → Overview**, **Write attribution**, **Historical analytics** or **Cost analytics**. Choose a destination on this computer. The export includes the machine alias, installation ID, timestamps, permission scope and available masked group IDs. Review it before sharing.

After you choose a file, AgentMeter rechecks the cached selection, observation time, grant and saved-view revision. It leaves the destination unchanged if the record differs or access expired. Read the cache again to see the current record. Export never requests a new sample or sends the destination path to the reporter.

## Request a check or change

A live storage read retrieves existing measurements. To request fresh work, open **Actions** and choose the required permission group, or use **Fleet access** to select a management action. An operator with `storage` and `storage-control` can check disk activity, refresh drive evidence, measure approved folders or set a weekly write warning. **Scan** and **Schedule** on a build-folder row open a form with its masked ID locked.

Check the target and proposed settings. **Review** contacts the selected reporter for a preview. Only **Apply** submits the prepared request. Check the outcome in Management and the audit log. Then request a fresh report to see the updated evidence. A scan can finish with incomplete coverage if its time budget expires.

Incident actions use the same review. Cost incidents require both the incident and cost grants. Hardware cost settings include a purchase price, useful lifetime, start month and AI share. Review the assumptions before using the estimate.

### Review a backup or retention setting

An administrator can choose **Restore archive** from a fresh **Diagnostics → Archive status** report or **Restore cost data** from a fresh **Usage → Cost backups** report. If the list is stale, request a live read first. The selected backup ID is locked to the reporting installation. Files stay on that machine.

| Choice | Required grants on the selected machine | Check in the preview |
| --- | --- | --- |
| Restore archive or change archive retention | `insights`, `index-control`, `archive-control` | Backup time, affected events and samples, retention boundary and recovery copy |
| Restore cost data | `costs`, `costs-control`, `finance-restore` | Whether this changes cost settings or price history, the selected backup and any restart instructions |

For retention, choose **Actions → archive-control → Change archive retention**. Enter a number of days or `all`. Read the target's preview before using the separately labeled confirmation. A shorter retention period can remove older measurements. **Cancel** leaves the data unchanged.

Management also shows a separate administrator warning for removing imported drive health evidence. See the [permission and recovery guide](fleet-coverage.md) for details.
