# Use desktop tools on another machine

In the Mac, Windows or Linux dashboard, select **This computer** in the sidebar and choose an enrolled machine. The report opens in the section you were viewing when a matching report exists. You can also start in **Fleet → Management**, select a machine and open **Tools**. The desktop collector and provider settings continue to belong to this computer.

For a headless machine, [enroll the reporter](fleet-management.md#connect-an-authorized-controller) and authorize the appropriate [report scopes](fleet-coverage.md) on that machine. A history grant alone does not enable these reports. A machine visible through a hub or shared folder still needs a direct enrollment and a verified installation ID.

## Read a report

1. Check the machine name and platform. Choose a dashboard section, report and period. **Filters** shows only options supported by that report.
2. **Read cache** looks for the same report and selection on this controller. A missing snapshot is different from a measured zero. Changing a chart interval, filter, grouping or time zone can cause a cache miss.
3. For a new report, choose **Review live read** (**Review live** on Windows and Linux). Check the machine, installation, scope and filters. Confirm **Read from…** to contact that one reporter. A failed live request leaves the error visible. There is no automatic retry against a different machine.
4. Check the source, age, partial coverage and access expiry above the results. Where available, age follows the underlying activity or process observation. Hover over the capture line for the observation time, report time and reporter version. A recent reply can contain older drive readings or folder measurements. Check their own timestamps.

An unexpired authorized snapshot can remain readable when the machine is offline. The controller periodically rechecks local access. New reads require the current enrollment and permission. **Refresh** rereads the local inventory. **Fleet access** (**Access** on Windows and Linux) returns to management with that machine selected. **This computer** returns to your local dashboard.

**Restricted** entries explain when a tool requires on-device consent, credentials, hardware or a local session. For example, the watched folder is chosen on the reporter. You can then inspect its measured allocation and, with a separate grant, schedule another scan.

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

Select **CSV** beside the capture time on **Storage → Overview**, **Write attribution**, **Historical analytics** or **Cost analytics**. Choose a destination on this computer. The export includes the machine alias, installation ID, timestamps, permission scope and available masked group IDs. Review it before sharing.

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
