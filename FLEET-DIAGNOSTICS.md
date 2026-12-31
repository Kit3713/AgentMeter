# Fleet diagnostics and polling controls

## Which machine changed?

A higher write rate can come from a build launched by an agent. Slower first output can come from model loading, a longer prompt or scheduling. A larger resident runtime can simply be a different model. Establish which host and metric changed before recommending an intervention.

| Source | Available evidence | Interpretation |
| --- | --- | --- |
| [LM Studio v1 chat](https://lmstudio.ai/docs/developer/rest/chat) | Model instance, input, total output, reasoning subset, generation tokens/s, time to first token and optional model load time | A reported speed is one request’s rate. Its arithmetic mean is distinct from total timed tokens divided by total evaluation time. The caller must timestamp the summary and supply a stable ID if response storage is off. |
| [LM Studio models](https://lmstudio.ai/docs/developer/rest/list) | Architecture, quantization and loaded instances | A model name alone cannot establish the runtime build, context settings or quantization. |
| [Ollama generate](https://docs.ollama.com/api/generate) | Generated tokens and evaluation duration in ns, prompt tokens including cache hits, uncached prompt evaluation duration | Divide generated tokens by evaluation seconds. Use uncached prompt tokens for prefill. A cache hit is not a token processed by prefill. |
| [vLLM request metrics](https://docs.vllm.ai/en/latest/features/per_request_metrics/) | Per-request timing where enabled | Keep queue, first token and generation measurements separate. Missing timings cannot be reconstructed from throughput. |
| [OpenTelemetry GenAI metrics](https://opentelemetry.io/docs/specs/semconv/gen-ai/gen-ai-metrics/) | Definitions and units for client and server measurements | Identify the measurement boundary and number of observations. Preserve unknowns. |

## First implementation

Use the existing one-hour cache for a host's AI CPU, AI memory, write rate and runtime CPU. This works with older reporters. No extra polling, model calls, privileged process access or raw prompt collection. Share calculation code across desktop and headless builds. Return the evidence and follow-up action in both dashboards and in the CLI. Include silent machines and incomplete reports so an outage cannot appear healthy.

## What would establish a runtime regression?

A version comparison needs independent evidence of both versions on that host. Match the same runtime, model build, quantization, context, input and output size bands, concurrent load and warm or cold state. Keep samples from different operating systems and machines separate. Show the number of matched observations, medians and tails before and after the change. With insufficient evidence, report the gap. A change near an update warrants investigation. Causation requires a controlled repeat, ideally using a separately approved comparison environment.

Use [Management](docs/fleet-management.md) for reporter versions and [the model lab](docs/laboratory.md) for matched local observations. The short-window Fleet diagnostics below never run benchmarks or roll back software.

## Reviewing the Fleet cache

Open Fleet and expand a remote computer's **Diagnostics**. A refresh button targets the registered SSH connection. For a host observed through another aggregator, refreshing fetches that aggregator's latest cached report. It does not force every machine behind it to run. Shared folders update when new reports arrive.

```sh
agentmeter fleet --by diagnostics --details --limit 20 --json
agentmeter fleet --by diagnostics --host studio --json
agentmeter fleet --by diagnostics --filter increase --json
agentmeter fleet list --json
agentmeter fleet pause office
agentmeter fleet resume office
agentmeter fleet refresh office
```

The diagnostic query is cache-only. Read the returned `refreshTarget` and `paused` state before requesting a refresh. `pause` and `resume` change the current controller's polling for one registered connection. Pausing a hub pauses that route for all the hosts behind it. The current request can finish. The cache remains visible and expires normally. A second route may continue to deliver fresh readings. Pause does not stop AI jobs, revoke an SSH login, disable a feed or change the remote machine. CLI resume takes effect at the next poll. Use refresh for an immediate check. Upgrade the watcher too, as older versions do not recognize pause markers.

### Interpreting a finding

Samples use the reporting machine's latest minute and the four before it. The comparison covers the preceding 15 minutes. Medians include genuine zeros. Missing values stay unknown. These initial review thresholds are heuristics for individual hosts, independent of local dashboard alert settings.

| State | Evidence | Follow-up |
|---|---|---|
| paused | This controller's polling for the registered connection is paused. The saved report stays visible, with `paused` set and `fresh` false, but its measurements are left out of live findings and totals, and the coverage row carries no medians and may omit `refreshTarget`. | Resume the registered route, then refresh it for an immediate check. See the example below. |
| missing, stale, clock-skew | No cached report for the registration, age over 150 seconds, or timestamp over 10 seconds ahead | Verify the route, clock and reporter. Exclude stale totals. |
| partial | Missing token coverage, incomplete import or truncated details | Check the permissions and coverage on the affected machine. |
| no-history, insufficient | No history or fewer than 4 recent and 10 earlier valid samples for comparison | Check collection intervals. Missing counters are common on older reporters. |
| high | AI or runtime CPU median at least 80% of host capacity across at least four recent measurements | Review running jobs. A busy host may be working as intended. |
| increase | Median CPU up by 20 percentage points, memory up by at least 512 MiB and 50%, or write rate up by at least 1 MiB/s and at least 3× | Compare providers, child processes and workload. Windows process transfers can include network and device I/O. |
| within-range | Enough measurements and no threshold reached | This says nothing about unmeasured application errors. |

The state with the highest priority appears first. Use `--details` to include sample counts and recommended checks. Older reports with no history remain usable for their original measurements. Minute samples can miss short bursts.

Paused is a property of the route, not of the host. In the synthetic example in the tests, the hub connection `family` is paused while it holds a saved report for `studio` with 80 tokens. That row still shows the 80 tokens, but `fresh` is false, so the live total counts only the other fresh host's 80 tokens, and the diagnostics query returns a single `paused` coverage row for `studio` — no medians, and no `refreshTarget`, because there is no active route to refresh. Resuming is done on the registered connection, not on the host behind it:

```sh
agentmeter fleet resume family
agentmeter fleet refresh family
```

After that, `studio` is read again through `family`, its findings carry `refreshTarget: family` with `paused` false, and its tokens count in the live total again. Pausing `family` says nothing about another connection to the same host: if a second, active route delivers a fresh report for `studio`, that fresh reading is the one that counts.

### Local inference timing

To import an LM Studio v1 response, provide the response's numeric stats, model instance and stable response ID in a dedicated usage JSONL folder. Supply an ISO timestamp or a Unix `created` value. If response storage is disabled, the exporter must supply its own stable `id`. Use one record per completed request. Omit the conversation, tool arguments and generated output.

```json
{"timestamp":"2026-12-24T18:10:33Z","response_id":"example-1","model_instance_id":"demo","stats":{"input_tokens":50,"total_output_tokens":20,"reasoning_output_tokens":7,"tokens_per_second":23.75,"time_to_first_token_seconds":0.125,"model_load_time_seconds":1.5}}
```

This example has 70 total tokens. Reasoning is included in output. The first token took 125 ms. Local model views round the mean reported speed to 24 tok/s. The rate is separate from weighted decode speed and from observed output over wall-clock time. The version 1 fleet report deliberately omits the new rate so older strict readers can keep receiving snapshots. Existing archived events retain their original measurements.

## Management direction for the 0.6 series

The implemented actions manage monitoring. Workload control is a separate proposed capability. The aim is a consistent operator workflow on one computer, through a headless controller or across a fleet.

1. **Identify the target.** Show the origin, transport, last successful sample, observed runtime version and supported actions. Verify the live target again before a change. Keep phone feeds and federated observations read-only.
2. **Authorize each operation.** Distinguish an observer from a local operator and from an administrator who can deploy software. Keep provider credentials on the machine that uses them. Scope each grant to an operation and a target. Require explicit opt-in for any new authority.
3. **Preview the effect.** Show the specific model instance, in-flight requests, affected applications, expected resources and how to recover. Block changes when workload safety cannot be established. Never initiate a workload change from a monitor threshold.
4. **Start with one machine.** [LM Studio load](https://lmstudio.ai/docs/developer/rest/load) returns an instance ID. [Unload](https://lmstudio.ai/docs/developer/rest/unload) targets that instance. [Ollama](https://docs.ollama.com/faq) uses different residency controls. Map these separately. Loading a model does not change which model a client requests. Commercial tools require their own supported interfaces and an account entitlement. Mark unsupported actions unavailable.
5. **Verify and record.** Give each change a request ID, bounded timeout, precondition and sanitized outcome. Verify the result by reading back the state. Do not blindly retry after an ambiguous timeout. Require a successful single-host check before proposing a staged rollout. Stop on first failure and document any partial changes.
6. **Test every client.** Exercise the same fixtures on Windows, Linux and macOS, with controller and reporter versions mixed. Include offline targets, denied access, stale inventory, concurrent operators, interrupted operations and a recovery drill before enabling a mutating action.
