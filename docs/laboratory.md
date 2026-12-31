# Local AI laboratory

Open **Local AI → Overview** for recent runtime activity and **Local AI → Model lab** for indexed requests from enabled local sources. One record is a completed request or an explicit lifecycle observation. A running server, allocated GPU memory or an active GPU cannot establish that a request was served. No command below calls a provider or starts a benchmark.

The [measurement audit](audit-lab.md) includes reproducible error bounds and a saved-request replay. Current clients keep requests explicitly marked as forwarded in feed totals and exclude them from local speed, energy coverage and hypothetical price comparisons. Their remote cost stays unpriced. Older reports and unmarked requests can include work that ran elsewhere.

## Inspect a workload

```sh
agentmeter lab --since 24h --json
agentmeter lab --model demo --runtime vllm --state warm --since 7d --details --json
agentmeter lab compare --vary runtime --before 1.0 --after 1.1 --since 30d --json
agentmeter lab compare --vary model --before rev-01 --after rev-02 --since 30d --json
agentmeter lab devices --json
```

The default interval covers today and the preceding six local calendar days. `--until` is exclusive. Use ISO timestamps for exact intervals and `--account KEY` to select one local source. Summary rows are ordered by last observation. The default limit is 20, with up to 100 available. Check `matches` for the total before limiting.

`--details` includes measurement definitions, exact nearest-rank P25, P50, P75, P90, P95 and P99, and a sparse timeline with up to 48 bins. The width is in `binSeconds`. Empty intervals and absent fields mean **no evidence**. A value of zero means an explicit observation or a rounded measurement. These request percentiles differ from the fixed histogram ranges used by model profiles. For example, P95 of 20 observations is the 19th in ascending order.

- **Weighted decode and prefill** use timed tokens divided by matching elapsed seconds. Each measured rate includes `samples`, `timedTokens`, `durationMS` and `weightedTPS`, including both sides of a comparison. Recompute the weighted result as `round(1000 × timedTokens / durationMS)`. A duration of zero is visible in latency data but cannot supply throughput. An older cached request without a known processed count contributes neither tokens nor time to prefill throughput.
- **Mean reported generation** averages speeds reported by the runtime. **Overall generation** includes prompt processing when reported by vLLM. **Observed output** in `agentmeter tps` divides output across all overlapping work by a full minute of wall time.
- **Requests** include failures. Out-of-memory errors form a subset of failures. Restarts add no requests or tokens. `cold`, `warm` and `unknownStart` cover completed requests. `multipleStreams` counts completions with ambiguous timing attribution. Their token usage remains visible and they supply no per-stream speeds. Failed requests supply no throughput samples. The sample count alongside each metric is its denominator.
- **Energy** sums explicit, request-attributed Wh on measured requests, including failures. `electricityUSD` multiplies this subtotal by the configured local USD per kWh rate divided by 1,000. Check the energy sample count before treating the subtotal as complete. Hardware amortization and monthly alternatives are in `agentmeter finance`.
- **Output tokens/J** pairs a successful request’s output with its own positive measured energy. Read `rows[].efficiency` for the eligible count, total requests, failures, output tokens, Wh, joules and unrounded `tokensPerJoule`. A missing ratio is unavailable. Machine power, GPU readings and power estimates never substitute for request energy.

### Compare output per joule

In **Local AI → Model lab**, select **Requests** for the build summary or **Compare builds** for matched completions. The same views follow the selected machine. An authorized headless reporter uses the existing insights grant.

```sh
agentmeter lab --since 7d --details --json
agentmeter manage inspect HOST lab --since 7d --details --source live --json
agentmeter manage inspect HOST lab compare --before 1.0 --after 1.1 --details --source live --json
```

Two completed requests produce 100 and 900 output tokens using 0.01 and 0.04 Wh. Together they yield 1,000 ÷ 180 = **5.56 output tokens/J**. A failure using 0.01 Wh raises the measured subtotal to 0.06 Wh. A fourth request with no energy measurement leaves coverage at two of four. Compare builds keeps the output bands separate and reports `efficiency.before` and `efficiency.after` for each matched group. Older reporters without paired evidence show **Unavailable**. See the [calculation and limits](audit-lab.md#output-per-joule).

## Supply comparable records

Connect a dedicated JSONL usage folder as described in the [local usage guide](../docs/local-models.md). Write a stable event ID and Unix `created` or ISO `timestamp` for each row. Omit prompts, response text, personal paths, URLs, machine names, device serials and error text. Existing logs remain usable. Older records without runtime evidence retain their measurements and an unknown runtime.

The optional `agentmeter` object below is an exporter convention. None of the runtimes needs to be modified. Include only information the exporter can verify for **that request**. A later inventory or the current default context cannot reconstruct past settings.

```json
{"created":1798323400,"id":"request-1","model":"demo","usage":{"prompt_tokens":200,"completion_tokens":21,"prompt_tokens_details":{"cached_tokens":20}},"metrics":{"time_to_first_token_ms":120.2,"generation_time_ms":500,"queue_time_ms":4.5,"tokens_per_second":31.25,"mean_itl_ms":25},"agentmeter":{"runtime":"vllm","runtime_version":"1.0","model_revision":"rev-01","host_id":"1234567890abcdef","platform":"linux","quantization":"FP8","context_tokens":4096,"concurrency":1,"queue_depth":0,"state":"warm","request_energy_wh":0.5}}
{"created":1798323410,"id":"failure-2","model":"demo","agentmeter":{"runtime":"vllm","event":"oom"}}
{"created":1798323420,"id":"restart-3","agentmeter":{"runtime":"vllm","event":"restart"}}
```

The first example contributes 221 tokens. Its measured decode rate is 40 tok/s because 20 inter-token intervals took half a second. The separate overall rate of 31.25 tok/s includes prefill. The second and third records add one failure and one restart. Neither invents a usage record. If a failed request also reports partial usage, AgentMeter counts that usage once.

| Field | Accepted evidence |
|---|---|
| `runtime` | `ollama`, `lmstudio`, `llama.cpp`, `vllm` or `mlx`. Distinctive final response shapes can identify the first four. Generic OpenAI-compatible usage alone leaves the runtime unknown. |
| `event` | `request` by default, `failed`, `oom` or `restart`. Runtime failures and restarts can omit the model. Keep IDs unique across all events in one source. Explicit error codes such as `out_of_memory` identify OOMs. Free-form error text is discarded. |
| `host_id`, `platform` | A stable, exporter-generated 16–64 digit lowercase hex alias per machine and `macos`, `windows` or `linux`. Use a different alias after a material hardware change. |
| `runtime_version`, `model_revision`, `quantization`, `backend` | Recorded build identifiers and quantization, including precision when unquantized. Use a stable model family name across revisions. A reported inference backend is an additional matching dimension. |
| `context_tokens`, `concurrency`, `queue_depth` | Configured context capacity, active request count including this request, and other requests waiting at admission. Queue depth and duration are independent. |
| `state`, `queue_ms` | Explicit `cold` or `warm` and measured scheduler wait. A warm start always requires evidence from the exporter. LM Studio v1 also exposes a request-specific cold load, described below. |
| `server`, `instance` | Optional runtime metadata captured by the exporter when the request ran. Include only the relevant version and the single matching model entry. The examples below show each supported shape. |
| `request_energy_wh` | A measured, allocated request energy value in Wh. Whole-device power alone cannot supply it. |
| `request_energy_scope` | Optional confirmation of `request` scope. The existing `request_energy_wh` field already implies that scope. A different explicit scope makes that energy ineligible and suppresses comparisons involving it. |

### Native responses

Write the final response once. When a stream puts the result in an envelope, the exporter can attach a timestamp and `agentmeter` metadata to the outer event. The response ID takes precedence over an event ID. Progress messages, standalone inventories and model-loading notifications supply no completions. Conflicting explicit and native settings leave the affected comparison dimension unknown. `timingConflicts` counts completed llama.cpp requests whose timing counts disagree with the usage counters. Their independently valid timings remain visible in summaries. Those requests are excluded from upgrade comparisons.

**Ollama.** [Final response counters](https://docs.ollama.com/api/generate) use nanoseconds. Subtract known cache reads from prompt input once. A positive `load_duration` alone cannot distinguish cold and warm requests. Preload and unload responses are ignored. Ollama can also [forward a request to a remote model](https://github.com/ollama/ollama/blob/main/server/routes.go). Rows with `remote_model` or `remote_host` retain their source token totals, contribute no local timing, and appear in `remoteExcluded` for unfiltered lab queries. For a local completion the exporter can attach [the running model entry](https://docs.ollama.com/api/ps) as `instance` and the captured server version as `server.version`. AgentMeter accepts the digest, precision and active context only for an exact model match.

```json
{"id":"local-1","created":1798323400,"model":"demo:latest","done":true,"eval_count":10,"eval_duration":200000000,"prompt_eval_count":50,"prompt_eval_cached_count":30,"prompt_eval_duration":100000000,"agentmeter":{"server":{"version":"0.16.1"},"instance":{"model":"demo:latest","digest":"aaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaa","details":{"quantization_level":"Q4_K_M"},"context_length":4096}}}
```

**LM Studio.** [REST v1](https://lmstudio.ai/docs/developer/rest/chat) and [streaming `chat.end.result`](https://lmstudio.ai/docs/developer/rest/streaming-events) supply input and total output counts, reasoning within output, TTFT and reported generation speed. A positive `model_load_time_seconds` means LM Studio loaded the model for this request. A missing or zero duration alone leaves the start unknown. An explicit warm label that conflicts with a measured load also leaves it unknown. The exporter can attach one [model entry](https://lmstudio.ai/docs/developer/rest/list) with `quantization.name` and `loaded_instances`. Only a unique matching instance ID supplies `config.context_length`. The architecture's maximum length is ignored.

```json
{"type":"chat.end","timestamp":1798323400,"result":{"model_instance_id":"demo","response_id":"resp_local","stats":{"input_tokens":50,"total_output_tokens":10,"tokens_per_second":40,"model_load_time_seconds":1.5}},"agentmeter":{"instance":{"quantization":{"name":"Q5_K_M"},"loaded_instances":[{"id":"demo","config":{"context_length":4096}}]}}}
```

[REST v0 completions](https://lmstudio.ai/docs/developer/rest/endpoints) expose the inference engine's `runtime.name` and `runtime.version`, `model_info.quant`, `model_info.context_length` and `stats`. That version identifies the backend. AgentMeter keeps reported speed separate from timed decode and converts the first-token time in seconds to milliseconds.

**llama.cpp.** Both [native final completions and OpenAI-compatible responses](https://github.com/ggml-org/llama.cpp/blob/master/tools/server/server-task.cpp) use the [server timings](https://github.com/ggml-org/llama.cpp/blob/master/tools/server/README.md). For native `/completion`, add a stable ID and timestamp to the final `stop: true` object. `tokens_evaluated` includes prompt cache hits. `timings.cache_n` counts those hits and survives a missing timer. `tokens_cached` describes the resulting context. Use `prompt_n` only when processed and cached tokens reconcile with input. Use `predicted_n` only when it agrees with output. `generation_settings.n_ctx` supplies context where available. A compatible response's `system_fingerprint` is accepted only in [llama.cpp build format](https://github.com/ggml-org/llama.cpp/blob/master/common/build-info.cpp.in).

**vLLM.** [Per-request metrics](https://docs.vllm.ai/en/latest/features/per_request_metrics/) may arrive in a final usage chunk or the nested response in `response.completed`. Queue time, time to first output and time to first visible content have separate fields. `first-content-ms` can exceed TTFT when reasoning or tools come first. `inter-token-ms` summarizes the reported mean interval per request. One output token supplies no inter-token or decode speed sample. Multi-stream requests and batches keep their usage without attributing per-stream timing. The exporter can attach the [server version](https://github.com/vllm-project/vllm/blob/v0.10.2/vllm/entrypoints/openai/api_server.py) and an [active model card](https://github.com/vllm-project/vllm/blob/main/vllm/entrypoints/openai/models/serving.py) under `agentmeter`, for example `"server":{"version":"0.18.2"},"instance":{"id":"demo","max_model_len":4096}`. Only an exact model ID supplies context. Omit local model paths.

## Investigate an update

Choose two exact versions. Requests must match source, host, platform, runtime, backend when present, model, the other build identifier, quantization, context, concurrency, start state and input, cache-read and output size bands. Positive token bands start at powers of two, so 32–63 is one band. Zero is distinct from unknown. Queue depths must agree when known. A missing required field excludes the request. Results report unmatched requests and keep separate workloads separate.

For each cohort the last earlier-version request must precede the first later-version request. Mixed versions, a partial index, or missing observations can prevent a finding. Each metric needs a positive baseline median, at least eight measurements and 80% coverage on both sides. A slowdown requires either a median rate drop of at least 20% or a median latency rise of at least 25% and 50 ms. The middle halves of the two distributions must also be disjoint in the same direction. These are investigation thresholds. Check simultaneous work, hardware changes and throttling before attributing a cause. A controlled repeat requires separate authorization.

Even within a size band, a median prompt or output size change over 10% suppresses conclusions about the corresponding elapsed times and the overall rate. For example, twice as many output tokens can take twice as long at unchanged decode speed. The response includes before and after median token counts, the number of assessed metrics, confidence and a suggested follow-up. Unknown cache coverage or queue depth limits confidence. The best available observational assessment is moderate.

Narrow the scope for more than 100,000 observations, 256 build groups or 1,024 comparison groups. An oversized query returns an error to avoid silently biasing exact ranks.

## Hardware coverage

Only the **Devices** query samples hardware directly. Each device reports its source, optional busy percent, VRAM in bytes, temperature in °C and power in W. Device indices identify a sample and can change across reboots. Missing drivers or unsupported fields stay unavailable. A separate cached process sample has its own timestamp, interval, normalized CPU, core equivalents, memory and measured worker GPU time when available.

| Adapter | Scope and limits |
|---|---|
| macOS IOKit | First supported accelerator's device utilization. Existing worker activity uses measured per-process GPU time. Unified memory has no separate VRAM reading here. |
| Windows and Linux [NVIDIA NVML](https://docs.nvidia.com/deploy/nvml-api/latest/api/group__nvmlDeviceQueries.html) | Queries a system-installed driver on demand. Reports utilization, memory, temperature and board power where available. Memory can include reserved allocations. Unsupported drivers or missing permissions can leave counters unavailable. |
| Linux [AMDGPU](https://docs.kernel.org/gpu/amdgpu/driver-misc.html) | Reads VRAM and busy counters from sysfs. [Hardware-monitor readings](https://docs.kernel.org/gpu/amdgpu/thermal.html) use millidegrees and microwatts. Power can include the CPU on an APU. |

On NVIDIA devices `workerMemory` is a separate subtotal of reported compute-context memory for recognized local model workers. AgentMeter checks the process lifetime before and after reading the driver. Duplicate or reused process IDs, stale snapshots, denied access and unavailable fields cannot supply a measurement. [NVIDIA documents unavailable per-process memory on Windows WDDM](https://github.com/NVIDIA/go-nvml/blob/main/pkg/nvml/nvml.h). The returned `measured` count tracks usable observations against `eligible` candidates. Never add this subtotal to device memory or assign it to a request. The on-demand query examines at most 32 NVIDIA devices and 256 candidates.

[Portable tests](../Tests/Portable/LabTests.swift) cover synthetic device readings, idle and missing data, request parsing, restart recovery and matched slowdowns. [Runtime fixtures](../Tests/Portable/LabRuntimeTests.swift) replay native JSONL through SQLite and the lab queries. The [CLI suite](../Tests/engine.py) checks the same four runtime families against packaged executables. Hardware readings require validation on each supported OS and driver family.

Run `python3 Tests/devices.py /path/to/agentmeter` for a passive hardware check. Supply multiple CLI paths to compare packages. Each gets its own empty test profile and three calls to `lab devices`. The check verifies counter ranges and missing values, and rejects device readings that appear as worker memory without a process sample. It prints only the platform, version, adapter states and counts of available readings. It never starts a model, loads a prompt or measures inference speed.
