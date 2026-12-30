# Monthly costs

Open **Usage → Costs** and choose a month. Use **Breakdown** to find the largest API estimates, **Budgets** to check limits, **Plans** to inspect shared subscriptions and **Local AI** to compare the same recorded workload with alternative API prices. Select a row in Qt or expand it on the Mac to inspect its components.

The desktop and CLI read the same [local archive](history.md). No model calls, account lookups or external billing services are involved. Use the compact query for a quick monthly check.

```sh
agentmeter finance --compact --json
agentmeter finance --month 2026-12 --by provider --json
agentmeter finance --by project --limit 10 --json
agentmeter finance --by agent --json
agentmeter prices --json
```

## Read the amounts separately

| Amount | What it covers |
|---|---|
| `overall.estimatedUSD` | Recorded, priced text usage at each event’s effective API rate. Add input, cache reads, cache writes and output. Reasoning is already in output. |
| `observed.billedUSD` | Net signed entries you supplied for that month, including any credits. AgentMeter cannot verify an invoice or know whether you entered every charge. |
| `subscriptions.monthlyUSD` | Configured monthly fees, one per active plan. A bill may already include a plan fee. |
| `forecast.projectedUSD` | The current month’s projected API equivalent based on recent recorded activity. |
| `local.operatingUSD` | Estimated electricity plus the elapsed portion of the month’s hardware allocation. |
| `local.energyBudget` | Monthly kWh goal, coverage, recorded or estimated usage, remaining budget and any supported projection. |
| `local.modeledWh` | Estimated local runtime and helper energy over sampled intervals. It can overlap both request readings and an entered meter value. |
| `local.alternatives[].estimatedUSD` | A separate hypothetical API price per model for the same local tokens. The difference is that scenario’s estimate minus local operating cost. |

These amounts overlap. **Do not add the columns or scenarios together.** A dash or JSON `null` means no amount can be established. An explicit zero remains zero.

Each report covers a local Gregorian calendar month, through the current second for an open month. Unix `from` is inclusive and `until` exclusive. Group by `provider`, `account`, `model`, `project`, `task`, `session` or `agent`. The last separates linked helpers from the parent’s remaining usage. Conflicting helper attribution stays unassigned. Use [execution trees](execution.md) for process ancestry.

`records` equals `pricedRecords + unpricedRecords + localRecords`. An estimate covers only priced records. Local inference stays separate even when a model name matches a paid model. `cacheEffectUSD` reprices the same covered records as ordinary fresh input. A positive difference means the observed mix was cheaper. Write premiums can make the difference negative. `assumedRecords` flags assumptions in [price calculations](../METRICS.md#estimated-token-cost).

`--limit` accepts 1 to 500 rows and defaults to 20. `overall` includes all rows. `other` holds omitted totals. To bound memory, up to 4,096 distinct groups with keys up to 256 UTF-8 bytes participate in ranking. Check `coverage.limitedGroups` for values combined before sorting. `coverage.archive` describes available history and retention. No events on a day can indicate missing logs or a quiet machine. The dashboard uses the same query with `--panel` for localized display and up to 100 groups. Detailed group keys and project aliases can reveal private information. Use [masked analytics exports](analytics.md#save-or-export) when sharing.

## Configure a budget and local costs

In **Usage → Costs**, choose **Edit budgets** on the Mac or **Energy budgets and calibration** in Qt. Review the selected machine and its current settings. The CLI accepts decimals with a period. These examples preview changes without applying them.

```sh
agentmeter finance set --api-budget 125.50
agentmeter finance set --api-budget off
agentmeter finance set --kwh-budget 30 --electricity-budget 5 --local-budget 25 --kwh-usd 0.15
agentmeter finance set --kwh-budget off --electricity-budget off --local-budget off
agentmeter finance set --idle-watts 22.5 --load-watts 139
agentmeter finance set --idle-watts off --load-watts off
agentmeter finance set --kwh-usd 0.15 --hardware-usd 1200 --months 36 --from 2026-12 --share 60
agentmeter finance set --hardware-usd off
```

Check the proposed change. Add `--apply --revision TAG` to the same command, substituting its preview revision. Applying always requires `--apply`. The optional revision check rejects a changed source or destination. The dashboard includes this check. A backup is saved before a replacement. For a first-time setup the backup represents empty settings.

```sh
agentmeter finance settings
agentmeter finance validate
agentmeter finance backups
agentmeter finance restore BACKUP
```

Preview a restore and apply it with the same options. Backups are local and may contain financial data and private aliases. Store money inputs only, never payment credentials or raw invoices.

## Budget local AI energy

Energy, electricity and operating budgets are independent monthly goals. **They never stop jobs or change a provider allowance.** A 30 kWh energy goal at $0.15 per kWh corresponds to $4.50 of electricity. An operating budget also includes the allocated hardware cost. Adding the electricity and operating amounts would count electricity twice.

Enter 0.000001 to 1,000,000,000 kWh with up to six decimal places. Enter a monetary budget of $0.01 to $1,000,000,000 with up to two decimals. A zero electricity rate is valid. Clearing a rate leaves energy readings available and the electricity expense unknown.

For optional calibration, measure the computer at idle and under full CPU load with the discrete GPU idle. Enter both readings together, in watts, from 0.1 to 100,000. Load must exceed idle. Calibration informs subsequent estimates. Earlier samples retain their original evidence. A meter reading for an entire computer includes unrelated work and idle power. Only enter monthly kWh that you separately attributed to local AI.

### Which energy counts

Finance chooses one source per month in the following order. Look at `local.energySource` before using any amount.

| Source | Interpretation |
|---|---|
| `configured-month` | Your entered monthly kWh takes precedence, including zero. One total cannot establish a recent rate. |
| `recorded-requests` | Every recorded local request, including failures, has energy and the archive reports no known gap in the month. |
| `partial-requests` | Some request energy is recorded but readings or history are incomplete. The known amount is a minimum. Other sources do not fill the gap. |
| `modeled-runtime` | With no entered or recorded request energy, complete local runtime coverage can supply an estimated balance. |
| `partial-runtime` | Only part of the interval has usable attribution. The sampled estimate stays separate. Remaining energy and a depletion date are unknown. |
| `unknown` | No usable energy amount was observed. |

The report preserves `recordedWh` and the recorded request count. Where runtime estimates exist, `modeledWh`, `modeledSource`, `modeledSeconds`, `modeledCoveragePct`, `modeledPartial` and `modeledAt` describe the local AI share of the sampled period. Whole-machine, device and service readings can overlap. These totals cannot establish the energy of an individual request. A sampled estimate and a measured minimum have different meanings.

### Read the forecast

`local.energyBudget.allowanceToDateKWh` shows how much of the goal an even pace would use through the report cutoff. `remainingKWh` and `dailyAllowanceKWh` show the known balance and the average available per remaining 24 hours. A partial measured total appears in `minimumKWh`. Partial runtime estimates use `sampledKWh` and `sampledPct` when a goal is set.

The forecast requires complete request energy and at least three consecutive previous days with readings, ending yesterday. It uses up to 14 days and their actual elapsed seconds, including daylight saving changes. `rateDays`, `rateSeconds` and `rateKWhPerDay` describe the evidence. The projection adds energy used so far to expected use through month end. A change in workload or unobserved activity within a day can change the outcome.

`exhaustsAt` is a Unix timestamp only when the recent rate projects a budget crossing by month end. Check `state` and `rateState` when it is absent. A closed month, incomplete history, missing price or unsupported rate leaves the corresponding projection unavailable. Monetary rows in `budgets` use the same energy forecast for electricity. The operating projection also includes the remainder of the monthly hardware allocation.

## Check subscription time remaining

Open **Plans** for the current month. The five-hour and seven-day percentages come from provider readings. Each window in `subscriptions.plans[].windows` can include `pace` and a human-readable `paceDisplay`. Check `pace.state` before interpreting `remainingSeconds`, which is anchored at `asOf`. The provider can reset first. Learning, idle and exhausted windows have no numeric duration. Discard a forecast at `validUntil` or when a newer reading replaces it.

`planGuidance` compares overlapping allowances for a single verified account and identifies the likely limiting window. Check `basis` to distinguish the recent pace from an estimate using your usual pattern. Coverage is partial if another applicable window lacks a supported estimate. Grouping unrelated accounts on a bill cannot establish a shared allowance. Check individual accounts under **Quotas** when a plan reports separate accounts or conflicting values. No fee, token count or energy budget affects a provider percentage. Past months have no live forecast.

Use a [managed Finance report](managed-finance.md) to inspect a selected computer, including a headless reporter. A cost grant covers ordinary budgets. Adding current provider windows requires both costs and insights and a live read.

```sh
agentmeter manage inspect studio finance --source live --json
agentmeter manage inspect studio finance settings --source live --json
agentmeter manage inspect studio finance --plan-windows --source live --json
```

## Add bills, shared plans and project assignments

The local settings file is `~/.agentmeter/finance.json`. Import a complete JSON document from the Finance menu, or run `agentmeter finance configure --file sample.json` to preview a replacement. The file below uses synthetic identifiers and **integer cents** for fees, invoices, budgets and purchase prices. All sections except `schema` are optional.

```json
{
  "schema": 1,
  "allocations": {
    "CC-demo": {"project": "Garden", "task": "Build"},
    "CC-demo/child": {"task": "Review"}
  },
  "plans": [
    {"id": "Team", "accounts": ["CC", "P01"], "monthlyCents": 2400, "from": "2026-12"}
  ],
  "bills": [
    {"id": "receipt-1", "month": "2026-12", "cents": 2645},
    {"id": "credit-1", "month": "2026-12", "cents": -150}
  ],
  "budgets": [
    {"basis": "api", "limitCents": 12550, "warnPct": 85},
    {"basis": "api", "project": "Garden", "limitCents": 5000},
    {"basis": "billing", "limitCents": 3000},
    {"basis": "electricity", "limitCents": 500},
    {"basis": "local", "limitCents": 2500}
  ],
  "local": {
    "usdPerKWh": 0.15,
    "monthlyKWhBudget": 30,
    "idleWatts": 22.5,
    "loadWatts": 139,
    "kWhByMonth": {"2026-12": 18},
    "hardware": {"purchaseCents": 120000, "months": 36, "from": "2026-12", "allocationPct": 60},
    "alternatives": ["gpt-6.3-astra", "claude-sonnet-5-6"]
  }
}
```

- Use actual profile keys from `agentmeter accounts --json` and shortened session or helper keys from local reports. An explicit helper assignment overrides the parent per field. The example assigns both to Garden but only the child to Review. Unmapped activity stays unassigned. [Historical analytics](analytics.md) uses the same assignments.
- Group every account on a single subscription under one plan ID. `from` includes the selected month and `until` excludes it. Omit either boundary for an open interval. Overlapping assignments of the same plan or account are rejected. Supply nonoverlapping periods for a fee change. The effective cost per record and per million recorded tokens divides the full monthly fee by usage so far.
- Current quota percentages require fresh provider observations. Each window uses its newest reading independently. Conflicting simultaneous readings remain unknown. A plan fee or token count never establishes a quota. Historical months have no live percentage.
- Dollar budgets can cover `api`, `billing`, `subscriptions`, `electricity` or `local`. Only an API budget can be scoped to one project. The default warning is 80%. The separate monthly kWh budget also warns at 80%. Alerts can flag a warning, a reached budget or a projected crossing. They trigger no external action.
- The forecast adds the remaining seconds of the month at the recorded rate over up to 14 consecutive prior calendar days ending yesterday. Only days with priced activity qualify. It requires at least three such days, no unpriced API records and no known incomplete import or retention cut through the month. It includes actual daylight saving changes. Missing activity within a day and workload changes can still distort the projection.
- Enter attributable kWh for a month or supply [request energy measurements](laboratory.md). A partial import or retention cutoff within the month prevents using the request sum as a monthly total. The measured subtotal remains in `recordedWh` with `energyRecords` and `energyObservations`. Check [which energy counts](#which-energy-counts) for the fallback when neither source is available.
- With incomplete local costs, a positive known subtotal appears as `minimumOperatingUSD`. Budget rows show `minimumUSD` and `minimumPct` while `usedUSD` remains unknown. A minimum that crosses the warning or limit still triggers the corresponding alert. Incomplete request history also suppresses the API-minus-local difference, even when a monthly meter gives a complete operating cost.
- The straight-line hardware allocation is purchase price divided by lifetime months, multiplied by the configured share and elapsed month fraction. Allocation defaults to 100%. Set a zero purchase price explicitly if relevant. A missing input remains unknown. No operating total is shown until both components are available.
- Without `alternatives`, the local comparison uses the same built-in Claude list scenarios as `savings`. Supply up to 12 model IDs to use the effective event-time catalog instead. Both assume ordinary input pricing for cache creation. A difference requires complete scenario pricing and a local operating estimate. Equal token counts say nothing about equivalent model capability or results.

## Date a price change

The existing API price editor writes undated overrides to `~/.agentmeter/prices.json`. Older queries use those overrides unless a dated revision applies. To preserve a history, put the initial explicit rates and subsequent changes in `~/.agentmeter/price-history.json`. Preview the replacement with `agentmeter finance configure --history --file rates.json`. Reopen long-running clients after changes.

```json
{
  "schema": 1,
  "revisions": [
    {"id": "baseline", "effective": 0, "rates": {"demo-model": [1, 0.1, 5, 1.25, 2, 100000, 2, 3]}},
    {"id": "december", "effective": 1796083200, "rates": {"demo-model": [0.8, 0.1, 4, 1, 1.6, 100000, 2, 3]}},
    {"id": "expired", "effective": 1798761600, "unpriced": ["demo-model"]}
  ]
}
```

Times are increasing UTC Unix seconds, effective inclusively. Each revision changes only listed IDs. `unpriced` explicitly removes pricing. `reset` clears the dated override for that ID. Exact snapshot IDs take priority over recognized family IDs within each layer. Dated changes precede undated overrides, then the built-in table. The built-in table applies published schedules where encoded. It cannot reconstruct earlier vendor prices from an event alone. Check `coverage.versionRecords` to see which source priced or rejected each record.

Rate arrays use the fields returned by `agentmeter prices --json`. The first five are USD per million tokens for fresh input, reads, output, short writes and long writes. Next are the input threshold and input/output multipliers. Tiers apply per record. Zero threshold disables the tier, and −1 selects the [existing time schedule](../METRICS.md#estimated-token-cost). A free rate must be explicit. The CLI lists the current catalog, dated revision IDs, model versions and any explicit exclusions.

Files must be regular, local JSON documents up to 1 MiB. Omit unused optional keys. Keep up to 512 price revisions with 512 model changes each, 512 undated overrides, 256 plan periods, 128 budgets, 8,192 allocations and 8,192 unique billing entries. Aliases begin with an ASCII letter or digit and contain up to 64 letters, digits, spaces, dots, hyphens or underscores. Reserve `unassigned` for missing attribution.
