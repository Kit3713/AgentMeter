# Manage costs, local history and incident polling

Fleet can change a budget or electricity rate, run one import, make one local archive backup or poll local incidents on a selected computer. The same controls work on a headless reporter. Start with [Fleet enrollment](fleet-management.md#connect-an-authorized-controller). Confirm the installation ID and use a fresh direct report. A cached inspection, linked hub or folder report cannot authorize a change.

## Give a controller the minimum access

The target owner grants access to a specific controller. Use an operator or administrator role on both ends. An observer can inspect permitted reports but cannot apply changes.

| Operation | Required target permissions | What changes |
|---|---|---|
| `api-budget USD` or `api-budget off` | `costs,costs-control` | The monthly API-equivalent budget across projects. Other budgets stay intact. |
| `power-rate USD` or `power-rate off` | `costs,costs-control` | The local cost model's USD per kWh. Metered energy and hardware settings stay intact. |
| `kwh-budget KWH` or `kwh-budget off` | `costs,costs-control` | Monthly local AI energy goal in kWh. |
| `electricity-budget USD` or `electricity-budget off` | `costs,costs-control` | Monthly electricity budget for local AI. |
| `local-budget USD` or `local-budget off` | `costs,costs-control` | Monthly operating budget including electricity and allocated hardware. |
| `power-calibration IDLE_W LOAD_W` or `power-calibration off` | `costs,costs-control` | Paired idle and full CPU wattage for future runtime energy estimates. |
| `hardware-cost USD MONTHS YYYY-MM [PERCENT]` or `hardware-cost off` | `costs,costs-control` | Amount, amortization period, start month and share allocated to AI. Electricity and observed bills stay intact. |
| `update-index [MILLISECONDS]` | `insights,index-control` | One incremental import from local sources, with a 1,000 ms default work budget. |
| `backup-index` | `insights,index-control` | One verified backup of the local archive. This consumes space on the target. |
| `poll-incidents [SECONDS]` | `insights,incident-control` | One local poll of due and recovered notices. Cost notices additionally require `costs,costs-control`. |

For example, to grant cost controls for one hour, substitute the controller's installation ID for `CONTROLLER_ID` on the target. Review each grant before applying it. A grant replaces the existing grant for that controller.

```sh
agentmeter manage grant CONTROLLER_ID --role operator --allow costs,costs-control --hours 1
agentmeter manage grant CONTROLLER_ID --role operator --allow costs,costs-control --hours 1 --apply
```

For an operation on the same computer, grant `self` and select `@local` in place of the host name. Both paths use the same checks. Ordinary [local finance commands](finance.md) remain available to the owner.

For example, `agentmeter manage preview studio hardware-cost 1200 36 2026-12 60` allocates 60% of a $1,200 purchase over 36 months starting December 2026. This contributes $20 per full month during that period. Use a lifetime of 1–600 months and an allocation from 0 through 100 percent. Omitting the allocation uses 100 percent. Use `hardware-cost off` to remove that estimate. Both changes support recovery.

## Review local AI energy

Choose the reporting machine in **Usage → Costs**. Its monthly energy goal, electricity budget and operating budget are independent of provider quotas. An observer with `costs` can inspect these values. Changes require the operator or administrator role and both cost permissions. AgentMeter 0.9.0 or later is required for these new fields and controls.

```sh
agentmeter manage inspect studio finance settings --source live --json
agentmeter manage inspect studio finance --source live --json
agentmeter manage preview studio kwh-budget 30
agentmeter manage preview studio electricity-budget 5
agentmeter manage preview studio local-budget 25
agentmeter manage preview studio power-calibration 22.5 139
```

Each preview is independent. Review and apply one change before previewing the next. Enter both calibration values together, in watts from 0.1 to 100,000. Use a higher reading for full CPU load with the discrete GPU idle. Clear both with `power-calibration off`. The energy goal accepts 0.000001 to 1,000,000,000 kWh with up to six decimals. Monetary budgets accept $0.01 to $1,000,000,000 with up to two decimals. None stops jobs.

Check `local.energySource`, `local.energyBudget` and `fleet.sampledAt`. An entered monthly meter takes precedence. Recorded request energy comes next. When neither exists, complete modeled coverage can supply an estimated balance. Partial estimates show sampled time, without a projected crossing or an assumed balance. See [how the monthly energy budget works](finance.md#budget-local-ai-energy). A cached report retains its original observation time and may predate a settings edit.

## Inspect subscription quota windows

On either desktop, choose the managed computer, open **Usage → Costs**, select **Filters** and enable **Plan windows**. Review the live read. An observer can use this report with both `costs` and `insights` in the same active grant. A costs-only grant still covers the ordinary finance report and its plan details.

```sh
agentmeter manage inspect studio finance --plan-windows --source live --json
```

This request reads the same saved quota observations used by local Finance on macOS, Linux and Windows. It never starts a process sampler, contacts a provider or changes subscription settings. Configure plan membership on the reporting machine. The controller receives a masked plan ID, the covered account count and separate 5-hour and 7-day windows. Account names, plan names, tier labels and source paths stay private.

Inspect `subscriptions.plans[].windows` for `minutes`, `state`, `usedPct` and available observation, reset and expiration times in Unix seconds. The states have the same meaning as local Finance.

| State | Interpretation |
|---|---|
| `fresh` | The measured percentage is current. A measured zero is valid. |
| `uncapped` | A current weekly observation explicitly establishes that no 5-hour cap applies. Check the weekly window separately. |
| `unknown` | No usable observation exists for this window. |
| `conflict` | Current observations with the same time disagree. |
| `stale`, `reset passed`, `clock mismatch` | Check the age, reset time or clock before requesting new data. |
| `historical` | A past month has no current quota reading. |

Only fresh windows have a percentage. The others return `null`. Where both ends support pace, check `windows[].pace` and `planGuidance` for the estimate, the window that may run out first and any coverage gaps. Plans grouping unrelated accounts have no combined forecast. Older reporters that support plan windows continue to return percentages without pace.

The controller verifies `fleet.permissions` for both scopes. The reply expires within 150 seconds, or earlier if the grant, a current window or an estimate expires. No snapshot of this report is cached. A saved view remembers only the selection and requires fresh confirmation on each use. For scripts, include `--source live` on each `manage open-view` request. Older reporters that do not support the option must be updated.

## Review and apply a change

The controller in this example is enrolled with a computer named `studio`. A preview returns the installation ID, current and proposed settings, expiration and request ID. Check these before applying that specific request. A preview expires in at most two minutes.

```sh
agentmeter manage inspect studio finance --source live --json
agentmeter manage preview studio api-budget 150.00 --json
agentmeter manage apply studio REQUEST --apply
agentmeter manage status studio REQUEST
agentmeter manage audit --request REQUEST
```

Replace `REQUEST` with the preview ID. A verified cost change supports recovery. Recovery previews the previous value and requires a separate approval. Substitute its new request ID for `RECOVERY_REQUEST`.

```sh
agentmeter manage recover studio REQUEST
agentmeter manage apply studio RECOVERY_REQUEST --apply
```

The target checks a private revision of the entire finance file when it reviews the change and again under the local writer lock. Any intervening edit invalidates the preview, even when the selected number stayed the same. The target saves a local backup before publishing a replacement, then checks the saved bytes. The revision is an opaque value in the control ticket. No settings document, backup name, account name, project name or billing entry accompanies the change.

### Cost values

- Enter the global monthly budget in USD from `0.01` to `1000000000.00`. It tracks the [API-equivalent estimate](finance.md), independently of invoices and subscriptions. It does not stop workloads or change a provider plan.
- The budget preserves its current warning percentage. For example, `150.00@75` means a $150 limit with a warning at 75%. A recovery can carry that exact numeric pair to reinstate a budget removed with `off`. A controller can also submit this form manually when creating a budget. Use two decimal places for the amount and a percentage greater than zero and at most 100, without a percent sign or unnecessary trailing zeros. This syntax cannot change an existing warning.
- For electricity, `agentmeter manage preview studio power-rate 0.127` requests $0.127 per kWh. The valid range is zero to 10,000 USD per kWh. Zero is an explicit rate. `off` removes the rate and leaves the price unknown. The local equivalent is `agentmeter finance set --kwh-usd off` followed by `--apply` after review.

## One-time operations

The following examples are independent previews. Each needs its own permission, review and explicit apply step. Applying a different operation invalidates prior previews.

```sh
agentmeter manage preview studio update-index
agentmeter manage preview studio backup-index
agentmeter manage preview studio poll-incidents 900
```

An import observes the same writer lock as the desktop collector. It does not query providers. You can request 1–30,000 milliseconds of import work per approval. The budget is checked between chunks and files. Opening or migrating the archive can take additional time. A verified update means one pass completed. Use `agentmeter manage inspect studio index status --source live` to check coverage and whether work remains.

Before creating a backup, review the current index size rounded up to the next MiB. The estimate covers database pages, including committed SQLite changes. Filesystem allocation and temporary work can require additional space. If the rounded size changes before the operation, review a new preview. A backup checks and copies the archive on the target. It can take longer than an import pass. No archive data travels back with the ticket.

To read findings without consuming notices, use `agentmeter manage inspect studio incidents --source live`. Read cost findings separately with `agentmeter manage inspect studio incidents costs --source live` and the `costs` grant. An empty result can reflect incomplete coverage.

The example poll uses a 15-minute cooldown, equivalent to `agentmeter incidents poll --cooldown 900` on the target for the permitted findings. Supply whole seconds from `60` through `86400` without leading zeros, or omit the value for one hour. The interval applies only to active notices consumed by this poll. Existing cooldowns and acknowledgements stay in effect. Polling also dismisses measured recoveries in scope.

Cost notices stay pending unless the same controller also holds both `costs` and `costs-control` on the target. The poll receipt confirms the operation without listing findings, counts or amounts.

To mute one cost finding for 15 minutes, copy its managed ID from the live cost report and preview `agentmeter manage preview studio incident-ack INCIDENT_ID 900`. To resume notifications early, preview `agentmeter manage preview studio incident-unack INCIDENT_ID`. Each change needs a separate approval and the same four permissions. Refresh the report after a grant changes because the previous IDs expire.

These one-time operations have no remote inverse. An index-control grant cannot restore an archive, change retention or fetch backup files. If a request becomes uncertain, check its status and the target's audit before requesting another operation.

[Isolated tests](../Tests/Portable/FleetFinanceActionTests.swift) cover both local management and the typed controller-to-reporter exchange without opening a network connection.
