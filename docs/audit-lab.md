# Local AI measurement audit

The [Model lab](laboratory.md) reads the selected computer’s indexed
Local AI responses and explicit lifecycle records. Managed queries run the
same calculation on the reporter and mask private labels. Each observation
belongs to its source, time and model. An exporter can describe another
machine, so use the recorded host alias when matching builds.

## What counts

The index deduplicates a response by source and response ID. A final stream
envelope uses its response’s ID in preference to an event ID. Ollama can
fall back to the model and a valid ISO timestamp. Independent responses
need unique IDs. Replayed rows, active stream deltas, inventories and
load-only notifications contribute no additional completions. Explicit
Ollama remote execution stays out of local performance measurements.
Unidentified runtimes in a dedicated source remain unattributed.

| Quantity | Calculation and evidence |
|---|---|
| Requests | Completions plus failed requests, including explicit failures without token usage. Out-of-memory events are a subset of failures. A restart adds one event and no request. |
| Known starts | Cold plus warm plus unknown equals completed. A positive LM Studio v1 request load indicates a cold load unless an explicit warm label conflicts. Server residency alone supplies no start label. |
| Latency | Queue wait, first output token, first visible content, model load, prefill, decode and elapsed time are measured separately in ms. Phases can overlap. A zero is retained. Missing values have no sample. |
| Weighted speed | Sum tokens over requests with matching positive phase durations, divide by their total seconds and round to nearest whole tok/s, ties up. A mismatched token count supplies no speed for that phase. Failed or multi-stream requests supply no successful decode rate. |
| Reported speed | An arithmetic mean of runtime-reported LM Studio generation rates. vLLM’s overall rate includes prefill and stays separate. |
| Energy | Sum only exporter-provided request Wh, including measured failures. Multiply by USD/kWh and divide by 1,000 for electricity cost. The energy sample count shows coverage. No whole-device readings are assigned to requests. |

New dedicated records preserve sub-millisecond timing for native prefill
and decode measurements. The archive keeps the rounded ms field plus an
optional sub-ms remainder in ns. A remainder at least 500,000 means the
ms field rounded up. Subtract 1,000,000 ns from that remainder before
adding it to the rounded duration. Older records keep their original
precision. Other latency counters can still be whole-ms readings.

## Reproducible calculations

- **Ollama** gives ns. With 50 prompt tokens, 30 cached and 100,000,000 ns
  prefill, the rate is (50 − 30) / 0.1 = 200 tok/s. Ten output tokens
  over 200,000,000 ns give 50 tok/s. The record contains 60 total tokens.
  [Generation fields](https://docs.ollama.com/api/generate) and
  [Ollama’s rate calculation](https://github.com/ollama/ollama/blob/main/api/types.go).
- **Fractional durations** of 0.4 ms for one token and 0.6 ms for two
  yield 2,500 and 3,333⅓ tok/s individually. Together they yield
  3 / 0.001 = 3,000 tok/s. Two prefill phases of 20 tokens each,
  0.500 and 0.625 ms, yield 40 / 0.001125 ≈ 35,556 tok/s.
- **llama.cpp** supplies processed and cached prompt counts and predicted
  output counts. Two 20-token prefill observations lasting 100 ms and
  0.2 ms give 40 / 0.1002 ≈ 399 tok/s. A zero decode duration contributes
  a latency sample only. [Server timings](https://github.com/ggml-org/llama.cpp/blob/master/tools/server/README.md).
- **vLLM** measures the first-to-last-token interval. Twenty-one tokens
  have 20 intervals. In 200 ms this gives 100 tok/s, or a 10 ms mean gap.
  One token has no gap. A TTFT of 80 ms with first content at 160.5 ms
  can include earlier reasoning tokens. Queue delay is separate.
  [Per-request metrics](https://docs.vllm.ai/en/latest/features/per_request_metrics/).
- **LM Studio** reports first token in seconds. 0.125 s gives 125 ms.
  A reported generation speed is usable without a decode duration.
  [Response statistics](https://lmstudio.ai/docs/developer/rest/chat)
  and [stream events](https://lmstudio.ai/docs/developer/rest/streaming-events).
- **Counts and cost** with two completions, one OOM and one restart give
  three requests, one failure and four events. If the only observed
  energies are 0.5 and 0.25 Wh, the covered subtotal is 0.75 Wh. At
  $0.20/kWh its estimated cost is $0.00015. The missing request stays
  outside both subtotals.

## Comparison and coverage

Each percentile uses the value at one-based rank `ceil(p × n / 100)` among
measured requests sorted ascending. With 1 through 10 ms, P50 is 5 ms
and P95 is 10 ms. Compare requires at least eight observations and 80%
coverage per metric on each build. It checks version order, host, runtime,
configuration, concurrency, start state and token bands. A partial index
blocks findings. Within-band median size changes over 10% suppress affected
elapsed-time and overall-rate assessments. A slower signal needs disjoint
middle halves plus a 20% median rate loss or a median delay increase of
both 25% and 50 ms. Eight observations at 40 tok/s followed by eight at
20 tok/s yield −50% with full coverage. Such a change warrants review.
It cannot isolate an update from background activity or throttling.

The recorded context is the configured capacity in tokens from the
request or a matching runtime entry. Duplicate instance IDs and
conflicting capacities leave it unknown. Neither the model’s advertised
maximum nor a later inventory establishes the context in use at request
time. [LM Studio instances](https://lmstudio.ai/docs/developer/rest/list)
and [Ollama running models](https://docs.ollama.com/api/ps).

## Hardware and offline evidence

The Devices query reads the selected machine’s hardware separately from
indexed requests. NVML board power of 92,500 mW gives 92.5 W. AMD’s
100,500,000 µW gives 100.5 W. The average and instantaneous AMD channels
have distinct labels. APU readings include CPU power. Temperature of
78,500 millidegrees gives 78.5 °C. Duplicate AMD channels, denied readings
and invalid counters stay unavailable. VRAM total and used are bytes.
8,192 total and 6,144 used leave a 2,048-byte arithmetic difference.
That difference cannot promise a model will fit. Memory allocation,
offloading, context, concurrent jobs and driver reservations can all
change the outcome. Unified memory has no separate VRAM total here.
[NVML device queries](https://docs.nvidia.com/deploy/nvml-api/620/api/group__nvmlDeviceQueries.html),
[AMDGPU sensors](https://docs.kernel.org/6.16/gpu/amdgpu/thermal.html) and
[AMDGPU memory](https://docs.kernel.org/gpu/amdgpu/driver-misc.html).

Runtime process counters come from a separate saved observation. Older
than 90 s or more than 5 s ahead suppresses current values. A valid
125% process reading on eight logical cores equals 1.25 cores or 15.625%
of the machine. Worker GPU time is measured ms per elapsed second.
Verified worker VRAM can overlap device usage. Busy processes, available
memory and running services cannot prove inference or its throughput.

## Evidence to rerun

[The C caller](../Tests/EngineABI.c) verifies signed duration corrections
against the shared library used by Qt. [Runtime tests](../Tests/Portable/LabRuntimeTests.swift) replay synthetic
JSONL twice through the index and verify SQLite, local summaries, weighted
rates, timelines and managed projection. [Lab tests](../Tests/Portable/LabTests.swift)
cover missing telemetry, failures, comparisons, simulated devices,
stale data and process identity. These fixtures validate formulas and
handling of incomplete evidence. They do not benchmark real model speed,
sensor calibration or memory capacity.
