# Switch machines in the dashboard

Open **This computer** in the sidebar and choose a machine. The dashboard keeps the section you were viewing. For example, open **Storage → Overview** on this computer, then choose a Linux builder. Check the machine name, source and observation age above the report. Return to **This computer** to see local measurements again.

**Fleet → Machines** gives an overview of all available computers. Select a machine to return to the last machine-specific page. **Management** contains enrollment, access and reviewed changes.

**Activity → Day history** covers the selected machine. **Fleet → Day history** compares all machines and includes the computer running the dashboard once. [Compare dates and weekdays](day-history.md).

For a server without a graphical session, review the [remote setup preview](../FLEET.md) and use a single CLI collector running `agentmeter fleet watch --history`. Connecting to an existing collector preserves its settings. A read-only connection cannot silently install software or add grants. The reporter can supply system CPU, available memory, disk traffic and [power](power.md) even when no AI processes are linked. Recognized Linux services in other accounts have a separate scope. A missing counter remains unknown.

## What a machine shares

- A [regular machine report](../docs/machine-reports.md) can arrive by direct SSH, shared folder or a linked hub. A headless CLI can produce one. The basic report includes measured resources. The [shared-folder examples](../docs/machine-reports.md#shared-folders-on-all-platforms) use `--details` for provider usage and costs. A direct `--snapshot` can also include anonymous session counters and current quota windows.
- A [directly enrolled reporter](fleet-management.md#connect-an-authorized-controller) can answer a detailed request from its own saved readings, settings and archive. The target checks the controller, installation and grant for each request. A regular report or a history sync grant alone cannot authorize these reads.
- **Live reports** can allow ordinary page reads during a visit of up to 15 minutes when the controller has yet to confirm access. A visit grants no permissions on the reporter. An already authorized read can refresh while its grant remains valid. A known denial or expiry blocks automatic requests. One-time probes and changes still require separate review.
- If a host is offline, an authorized matching cached result can remain available until expiry. The dashboard can also show the last shared observation as history. A report ages out of live totals after 150 seconds. Quota readings have separate freshness and reset checks. Missing values stay unknown. The controller never fills gaps with its own measurements.

A drive letter, folder label or SSH alias alone cannot verify an installation. The controller deduplicates identified machines and keeps the source of the chosen observation. Use distinct labels for older reporters without installation IDs. Replacing a machine or revoking an enrollment invalidates the selected managed view.

## Default report on each page

The second column lists what the regular report can supply when collected. The last two columns describe the initial detailed query for a selected, authorized reporter. See the [complete tool catalog](fleet-coverage.md) for additional choices and filters.

| Page | Shared observations | Detailed query | Grant |
| --- | --- | --- | --- |
| Activity → Agents | Agent estimates and recent activity | `agents --by recent --details` | `insights` |
| Activity → Execution tree | Process and child counts by tool | `tree --since 1h --details` | `insights` |
| Usage → History | Tokens since reporter midnight | `history --by 1d --details` | `insights` |
| Usage → Analytics | Provider and anonymous model totals | `analytics --since 7d --by provider --metric total --details` | `insights` |
| Usage → Quotas | Current shared limits and resets | `quotas --by all --latest` | `insights` |
| Usage → Costs | Estimated API cost and pricing coverage | `finance --by provider --details` | `costs` |
| Performance | CPU, memory, power and recent samples | `impact live --by process` | `insights` |
| Storage → Overview | Host, client and child I/O rates | `storage --since 7d` | `storage` |
| Storage → Live I/O | Measured process rates | `disk live --by process` | `insights` |
| Local AI → Overview | Runtime activity and local usage | `savings` | `costs` |
| Local AI → Model lab | Runtime activity | `lab --since 7d --details` | `insights` |
| Diagnostics → Overview | Coverage and changes in resource usage | `diagnose` | `insights` |
| [Security & Privacy](security-0.9.5.md) | Already shared activity, or detailed review on request | `doctor --machine HOST --privacy --inspect` | `insights,ai-privacy` for private detail |
| Diagnostics → Update Center | Installed versions and publisher checks on the viewer | `update --machine HOST --all` | `insights` for the tool inventory |
| Diagnostics → System & drivers | Host configuration and collector observations | `doctor --machine HOST --inspect` | `insights` |
| Diagnostics → Incidents | Resource warnings when available | `incidents --details` | `insights` |
| Settings | Platform, version and route | `settings` | `insights` |

The word `live` in a process report selects the latest saved sample. `--source live` requests a reply from the target. The default queries never start a one-time process capture, SMART check or folder scan. Windows process transfers can include network and device I/O. The [storage guide](storage.md) separates those rates from host disk counters, retained space and endurance.

Direct reads depend on the target's collector, archive and platform support. Private paths, account sign-in, prompt text and local appearance preferences remain on the owner’s computer. The dashboard uses anonymous labels for sensitive details. A detailed response is bounded to 256 KiB. Smaller ranges or fewer rows can help when a request exceeds that limit.

## Inspect from the CLI

The first command reads compact machine summaries. The second adds the selected machine’s page previews while keeping the other cards visible. The third filters the remote list to that machine. Replace `studio` with your registered alias and `MACHINE` with the verified installation ID. Only the final command below contacts the reporter.

```sh
agentmeter manage list --dashboard --json
agentmeter manage list --dashboard --selected studio --json
agentmeter manage list --dashboard --host studio --json
agentmeter manage tools studio --json
agentmeter manage inspect studio storage --since 7d --expected-id MACHINE --source cached --json
agentmeter manage inspect studio storage --since 7d --expected-id MACHINE --source live --json
```

In `dashboard`, `@local` selects the local app. Each remote card includes `mode`, `connection`, `timestamp`, `ageSeconds` and `fresh`. Only the selected remote row adds a sanitized `sharedReport` and `pages` keyed by section, such as `Storage/Overview`. The page’s `access` field describes the last known read permission. The `automatic` flag indicates whether the client may consider a live read after selection and any required approval. Each detailed reply includes its own capture and authorization times under `fleet`.

## Try synthetic machines without a connection

From a source checkout, point the test at a built native or Qt command-line executable. Replace the example path with your build. It creates a temporary profile, verifies isolation, shows two fresh reporters and one historical reporter, then removes the temporary profile. Add `--json` to inspect all 14 page previews.

```sh
python3 Tests/fleet_dashboard.py .build/debug/agentmeter
python3 Tests/fleet_dashboard.py .build/debug/agentmeter --stress
swift test --filter FleetDashboardTests
```

The optional `--stress` check prepares 64 synthetic reporters with 60 minute samples and 96 entries in each of five shared groups. It verifies that only the selected computer contributes page details. It measures the compact local JSON size and elapsed time including CLI startup and decoding. This test never contacts a reporter.

The [portable tests](../Tests/Portable/FleetDashboardTests.swift) use disposable controller and reporter profiles. The [Mac dashboard checks](../Tests/MachineDashboardPanels.swift) run with `bash Tests/dashboard.sh` on macOS. The [Qt switcher checks](../Tests/MachineSwitch.h) run in the desktop self-test. These fixtures exercise the interface and permission checks without creating a live enrollment.
