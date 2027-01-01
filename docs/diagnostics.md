# Diagnostics

Use **Overview** to find issues on the selected computer. The most important items link to the reading or setting that helps explain them. Open the remaining observations when you need more context. **Copy summary** uses a short description prepared on the viewing computer.

- [Security & Privacy](security-0.9.5.md) has its own sidebar destination. Overview also links to it. Choose an AI app to review observed activity, saved configuration and OS declarations. **Show review** takes you directly to a finding.
- [Update Center](verified-updates.md) keeps app updates, individual release checks and saved downloads together.
- [System & drivers](developer-system.md) explains hardware, operating-system and collector observations. **Recheck** requests the available inventory without checking public releases.
- **Incidents** compares recent readings with the machine’s measured baseline.

## Incident review

Open **Diagnostics → Incidents**, choose this machine or **Fleet**, then select a finding. The chart compares measured values for the same scope. It shows the observation, baseline, sample sizes, possible explanation and a suggested check. **Replay** inspects archived evidence at a chosen time. Job and agent status require a fresh live snapshot and cannot be replayed.

**Refresh** reads the local index and cached reports. It never starts a benchmark, invokes an AI service, contacts another machine, stops a job or changes a model. A finding is a reason to investigate. Confidence describes the strength of the observation. It says nothing about which explanation is correct.

```sh
agentmeter incidents
agentmeter incidents --severity warning --details --json
agentmeter incidents --rule decode-slowdown --json
agentmeter incidents --at 1798320000 --details --json
agentmeter incidents --fleet --details --json
agentmeter incidents --host demo --limit 5 --json
```

The default is the latest local reading. Each **15-minute** window includes its last second. At Unix second T, the returned interval is [T−899, T+1). Earlier comparison windows extend up to 24 hours before that interval. Records belong to their logged second and resource samples to their ending second. Times are Unix seconds even at a local clock change. JSON schema 1 includes the selected interval, assessed checks, active and suppressed counts, result count before the limit, rows, coverage and monitor overhead. Add `--details` for per-signal evidence, explanations and coverage. The optional `--display` flag adds formatted desktop labels. A missing numeric reading is null. The control state has no bearing on measurements.

An empty result can reflect missing observations. Check `coverage.gaps`, `coverage.archive`, `coverage.agents`, `coverage.processes` and the sample counts. Fleet resource checks use the [cached timeline](../FLEET.md) and separate hosts by installation ID when reported. Older reporters use their host alias. The original [short-window Fleet diagnostics](../FLEET-DIAGNOSTICS.md) remain available.

Choose **Fleet**, then a specific machine, or use `--host` to include provider traffic where minute history has been synchronized. A fresh report, stable machine ID and complete reporting are required. These rows cover 15 complete clock minutes ending at the last full minute. Each row states its own range. The comparison needs four earlier windows with all 15 minutes recorded, without partial readings, duplicate accounts or an overlapping provider total. Empty minutes remain unknown. The analysis uses only the selected machine’s local cache on the controller and never starts synchronization.

## Live resource diagnostics

**Diagnostics → Overview** and `agentmeter diagnose` use the same short-term checks. They look at the latest sample, including CPU and memory share, process writes, disk coverage, AgentMeter’s own measurements, source status, agent review signals and fresh quota windows. A low quota warning uses the rounded percentage remaining at or below 15% or a forecast before reset. The live token check compares fresh input plus output for a single session across adjacent 15-minute intervals. It requires three records in each, more than triple the earlier volume and an increase above 100,000 tokens. The summary contains only the number of affected sessions and the two counts for the largest change. A one-sample warning can disappear at the next reading. Historical incidents have separate evidence and recovery rules.

```sh
agentmeter diagnose --json
agentmeter impact --scope children --sort write --limit 10 --json
agentmeter disk --by provider --json
agentmeter storage --since 24h --bucket hour --json
agentmeter impact --since 1h --json
agentmeter impact --at 1798320000 --json
```

Use [Storage → Overview](storage.md) to inspect saved writer groups and disk coverage. **Storage → Live I/O** shows the most recent interval.

For live resource queries the native CLI uses the local cache. Qt first requests a reading from the open dashboard, then tries the cache. When neither provides a recent pair of readings, Qt can sample OS counters once without starting a background collector or importing logs. On either client `--sample` explicitly requests this pair. It can measure resource use without a usage snapshot. In that case `diagnose` marks the usage view partial. Resource samples older than 90 seconds or more than five seconds ahead are unavailable. A historical query reads the local archive even when the dashboard is closed.

The results distinguish three scopes. `load` and `impact` cover all linked processes, `matched` covers the selected processes before the limit, and `rows` contains the ranked process measurements. `--by provider` groups rows into `clients`. The Qt names `processes` and `providers` remain available. The default limit is five. Use `--compact` to omit the lists.

- `cpuPercent` and `cpuPctRaw` preserve measured machine share, `cpuCores` gives average logical cores in use, and `cpuPct` caps a gauge at 100. `sampleSkew` flags conflicting host and process readings. The historical CPU incident rules skip those observations.
- `read` and `written` are bytes for the sample. `readBps` and `writeBps` are bytes per second. A null rate is unknown. Check the individual sample counts in `impact`. Windows process transfers can include network and device I/O.
- Range queries use sample end times in [since, until). `observedSeconds` sums recorded durations. `coverage.measuredSeconds` counts distinct covered seconds within the selected interval. For `--since all`, gaps are counted from the first observed interval. A missing CPU value contributes no time to `cpuObservedSeconds` or the CPU average.

## When a finding appears

The baseline is the median of eligible earlier observations. The median absolute deviation (MAD) is the median distance from that baseline. A historical change must clear four MADs as well as the thresholds below. Thresholds are review heuristics. Missing intervals contribute no observations.

| Rule | Required evidence |
|---|---|
| `repeated-failures` or `repeated-blocks` | At least three matching provider stop categories within one account, model, session and helper scope. Different operations can return the same stop category. |
| `quiet-agent` | A fresh busy signal with at least ten minutes since the later of the busy start and latest recorded activity. Tasks waiting for input or a long computation may do this. |
| `quiet-job` | A verified job at least 15 minutes old and a quiet owner for ten minutes. The same process lifetime must be visible in a simultaneous sample with no visible descendants, under 0.005 logical cores and zero measured reads and writes. A single quiet sample gives low confidence. |
| `token-spike` | Fresh input plus output in 15 minutes rose by at least 100,000 tokens to at least three times the baseline. Reasoning and cache writes already count in their parent totals. |
| `cost-spike` | API-equivalent cost rose by at least USD 1 to at least three times the baseline. Requires price coverage for every record in each compared interval. Estimates may reflect dated rates or assumptions. Actual charges and subscriptions are separate. |
| `cache-drop` | Cache read share of all input fell by at least 40 percentage points while fresh input rose by at least 10,000 tokens. Each window needs at least 10,000 input tokens and cache evidence for every record. Legacy zero values without an explicit measurement remain unknown. |
| `decode-slowdown` | Median per-request generation speed fell by at least 30%. Requires 5 recent and 10 earlier observations for an exact [workload match](laboratory.md), including the same versions and input, output and cache size bands. Runtime-reported generation rates and timed decode rates stay separate. An idle server and total tokens over wall time supply no evidence here. |
| `runtime-failures` or `out-of-memory` | At least three runtime failures or one explicit out-of-memory event, grouped by source, host where available, runtime and model. These observations can exist without a token record. |
| `high-cpu`, `cpu-increase`, `runtime-cpu` | Median AI CPU at least 80% of machine capacity or AI or runtime CPU up at least 20 percentage points. Sustained saturation takes precedence over a rise for the same AI CPU reading. |
| `memory-increase` | AI process memory up at least 512 MiB to at least 1.5 times the baseline. Shared pages and platform accounting affect the sum. |
| `low-available-memory`, `swap-growth` | At most 10% of physical memory reported available, or at least 512 MiB more swap in use. Both apply to the entire machine. Process footprints alone cannot establish memory pressure. |
| `process-writes`, `child-writes` | Write rate up at least 1 MiB/s to at least three times the baseline. Child writes already count toward AI writes. Windows process transfers can include network and device I/O. Physical disk activity is measured separately. |
| `report-coverage` | A registered or previously observed host has a missing, stale, future-dated or partial report. Missing, stale, revoked and skewed hosts cannot establish a resource incident or its recovery. |

Token, cache and cost checks use the same model and account with three or more records per window and at least four eligible earlier windows. Partial imports suppress these comparisons and matched speed alerts. Previously observed failures remain evidence. Local queries cap usage analysis at 100,000 records, shortening history in whole windows first. If the current window alone exceeds that cap, usage checks are unavailable. Runtime events without token records have a separate 100,000-event cap. Exceeding it disables runtime failure and out-of-memory checks. Results disclose clipping. The active scope limits are 256 model groups, 1,024 stop scopes, 512 matched timing groups and 256 runtime event groups.

Resource checks require measurements in ten distinct recent minutes, the latest within 150 seconds. Change rules compare with at least two earlier 15-minute windows of ten measured minutes each. Each minute uses the latest available observation. High CPU and low available memory can be assessed independently of earlier windows. Only local samples support child, swap, available-memory and self-overhead checks. Local CPU evidence includes logical core equivalents when available. The overhead summary gives median monitor CPU share and logical cores, process memory and process write rate in the selected period, with independent counts and timestamps. Stale overhead is unavailable.

## Notification state and recovery

The UI and `incidents list` read existing state. To use the CLI in a local watcher, call `poll` explicitly. Each poll returns new and due findings plus verified recoveries. Replace ID with a row's 16-character `id` and use the same host or Fleet selector for its actions.

```sh
agentmeter incidents poll --cooldown 3600 --json
agentmeter incidents ack ID --for 3600 --json
agentmeter incidents unack ID --json
agentmeter incidents clear ID --json
```

- Acknowledging a finding mutes its notifications locally. The UI offers one hour and **Resume alerts**. The CLI accepts 60–604,800 seconds. Other hosts and rules continue independently.
- Poll cooldown defaults to 3,600 seconds and accepts 60–86,400. Findings hidden by a filter or result limit remain eligible for a later poll. An ordinary query still shows muted and cooling findings.
- A previously tracked finding becomes **Recovered** only when the same check has enough measurements and now falls within its threshold. Silence or missing data cannot clear an incident. Explicit polling consumes a returned recovery. **Dismiss recovery** or `clear` can dismiss one recovered row. Active incidents cannot be cleared this way.
- The local file `incident-state.json` stores opaque grouping keys and notification timestamps. A process-safe lock and atomic replacement protect updates. Up to 4,096 entries persist for seven days from their last change. Historical replay ignores this file and cannot change it. No incident actions are exported to a phone or peer.

## Verification

Run `swift test --filter Diagnostics` and `swift test --filter ResourceTests` to replay synthetic fixtures. The suite includes 48 varying healthy resource histories, duplicate and missing samples, a seven-signal resource incident, a restarted SQLite archive, partial imports, an explicit cache zero, matched and unmatched generation speeds, terminal PID reuse and acknowledgement, cooldown and recovery transitions. The 48 healthy histories produced zero triggered rules in the local macOS test. This sample does not estimate the false-positive rate for real workloads. Run the Qt `panels` CTest to exercise selection, mute, resume, replay and cached Fleet navigation in a disposable profile.
