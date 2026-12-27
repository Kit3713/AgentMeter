# Local AI laboratory

The laboratory reads indexed records from enabled **Local AI** sources. One record is a completed request or an explicit lifecycle observation. A running server, allocated GPU memory or an active GPU cannot establish that a request was served. No command below calls a provider or starts a benchmark.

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

- **Weighted decode and prefill** use timed tokens divided by matching elapsed seconds. A duration of zero is visible in latency data but cannot supply throughput. An older cached request without a known processed count contributes neither tokens nor time to prefill throughput.
- **Mean reported generation** averages speeds reported by the runtime. **Overall generation** includes prompt processing when reported by vLLM. **Observed output** in `agentmeter tps` divides output across all overlapping work by a full minute of wall time.
- **Requests** include failures. Out-of-memory errors form a subset of failures. Restarts add no requests or tokens. Cold and warm counts cover labeled completions only. Latency and throughput ranks cover measured, nonfailed requests. The samples shown alongside each metric are its denominator.
- **Energy** sums explicit, request-attributed Wh on measured requests, including failures. `electricityUSD` multiplies this subtotal by the configured local USD per kWh rate divided by 1,000. Check the energy sample count before treating the subtotal as complete. Hardware amortization and monthly alternatives are in `agentmeter finance`.

## Supply comparable records

Connect a dedicated JSONL usage folder as described in the [local usage guide](../README.md#local-ai). Write a stable event ID and Unix `created` or ISO `timestamp` for each row. Omit prompts, response text, personal paths, URLs, machine names, device serials and error text. Existing logs remain usable. Older records without runtime evidence retain their measurements and an unknown runtime.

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
| `event` | `request` by default, `failed`, `oom` or `restart`. A restart can omit the model. Keep IDs unique across all events in one source. |
| `host_id`, `platform` | A stable, exporter-generated 16–64 digit lowercase hex alias per machine and `macos`, `windows` or `linux`. Use a different alias after a material hardware change. |
| `runtime_version`, `model_revision`, `quantization` | Recorded build identifiers and quantization, including precision when unquantized. Use a stable model family name across revisions. |
| `context_tokens`, `concurrency`, `queue_depth` | Configured context capacity, active request count including this request, and other requests waiting at admission. Queue depth and duration are independent. |
| `state`, `queue_ms` | Explicit `cold` or `warm` and measured scheduler wait. No state is inferred from a load duration. |
| `request_energy_wh` | A measured, allocated request energy value in Wh. Whole-device power alone cannot supply it. |

The engine uses [Ollama's final counters](https://docs.ollama.com/api/generate), [LM Studio's request stats](https://lmstudio.ai/docs/developer/rest/chat), [llama.cpp server timings](https://github.com/ggml-org/llama.cpp/blob/master/tools/server/README.md) and [vLLM per-request metrics](https://docs.vllm.ai/en/latest/features/per_request_metrics/). The vLLM adapter keeps queue wait apart from scheduled time to first output. A single output token has no inter-token interval. Multi-stream responses supply no vLLM timing attribution. [Ollama's active-model inventory](https://docs.ollama.com/api/ps) and [LM Studio's model descriptions](https://lmstudio.ai/docs/developer/rest/list) can help an exporter identify the actual loaded build or quantization.

## Investigate an update

Choose two exact versions. Requests must match source, host, platform, runtime, model, the other build identifier, quantization, context, concurrency, start state and input, cache-read and output size bands. Positive token bands start at powers of two, so 32–63 is one band. Zero is distinct from unknown. Queue depths must agree when known. A missing required field excludes the request. Results report unmatched requests and keep separate workloads separate.

For each cohort the last earlier-version request must precede the first later-version request. Mixed versions, a partial index, or missing observations can prevent a finding. For each metric require at least eight measurements and 80% coverage on both sides. A slowdown requires either a median rate drop of at least 20% or a median latency rise of at least 25% and 50 ms. The middle halves of the two distributions must also be disjoint in the same direction. These are investigation thresholds. Check simultaneous work, hardware changes and throttling before attributing a cause. A controlled repeat requires separate authorization.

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

[Portable tests](../Tests/Portable/LabTests.swift) cover synthetic device readings, idle and missing data, request parsing, restart recovery and matched slowdowns. Hardware readings require validation on each supported OS and driver family.

Run `python3 Tests/devices.py /path/to/agentmeter` for a passive hardware check. Supply multiple CLI paths to compare packages. Each gets its own empty test profile and three calls to `lab devices`. The check verifies counter ranges and missing values, and rejects device readings that appear as worker memory without a process sample. It prints only the platform, version, adapter states and counts of available readings. It never starts a model, loads a prompt or measures inference speed.
