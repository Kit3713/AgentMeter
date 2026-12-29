# Manage costs, local history and incident polling

Fleet can change a budget or electricity rate, run one import, make one local archive backup or poll local incidents on a selected computer. The same controls work on a headless reporter. Start with [Fleet enrollment](fleet-management.md#connect-an-authorized-controller). Confirm the installation ID and use a fresh direct report. A cached inspection, linked hub or folder report cannot authorize a change.

## Give a controller the minimum access

The target owner grants access to a specific controller. Use an operator or administrator role on both ends. An observer can inspect permitted reports but cannot apply changes.

| Operation | Required target permissions | What changes |
|---|---|---|
| `api-budget USD` or `api-budget off` | `costs,costs-control` | The monthly API-equivalent budget across projects. Other budgets stay intact. |
| `power-rate USD` or `power-rate off` | `costs,costs-control` | The local cost model's USD per kWh. Metered energy and hardware settings stay intact. |
| `update-index` | `insights,index-control` | One incremental import from local sources, with a 1,000 ms work budget. |
| `backup-index` | `insights,index-control` | One verified backup of the local archive. This consumes space on the target. |
| `poll-incidents` | `insights,incident-control` | One local poll using the standard one-hour cooldown. This can consume due and recovered notices. |

For example, to grant cost controls for one hour, substitute the controller's installation ID for `CONTROLLER_ID` on the target. Review each grant before applying it. A grant replaces the existing grant for that controller.

```sh
agentmeter manage grant CONTROLLER_ID --role operator --allow costs,costs-control --hours 1
agentmeter manage grant CONTROLLER_ID --role operator --allow costs,costs-control --hours 1 --apply
```

For an operation on the same computer, grant `self` and select `@local` in place of the host name. Both paths use the same checks. Ordinary [local finance commands](finance.md) remain available to the owner.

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
agentmeter manage preview studio poll-incidents
```

An import observes the same writer lock as the desktop collector. It does not query providers. The budget is checked between chunks and files. Opening or migrating the archive can take additional time. A verified update means one pass completed. Use `agentmeter manage inspect studio index status --source live` to check coverage and whether work remains.

Before creating a backup, review the current index size rounded up to the next MiB. The estimate covers database pages, including committed SQLite changes. Filesystem allocation and temporary work can require additional space. If the rounded size changes before the operation, review a new preview. A backup checks and copies the archive on the target. It can take longer than an import pass. No archive data travels back with the ticket.

To read findings without consuming notices, use `agentmeter manage inspect studio incidents --source live`. The separate poll action advances local notification state and leaves existing acknowledgements intact. An empty result can reflect incomplete coverage.

These one-time operations have no remote inverse. The controller cannot supply a source path, request archive restoration, modify retention, fetch backup files or start a recurring monitor through this interface. If a request becomes uncertain, check its status and the target's audit before requesting another operation.

[Isolated tests](../Tests/Portable/FleetFinanceActionTests.swift) cover both local management and the typed controller-to-reporter exchange without opening a network connection.
