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
| Output tokens/J | Sum eligible output tokens and divide by 3,600 times the Wh attributed to those same requests. The denominator includes only positive, request-specific measurements. |

New dedicated records preserve sub-millisecond timing for native prefill,
decode, queue, time to first token, load and total duration. The archive
keeps the rounded ms field plus an optional sub-ms remainder in ns.
A remainder at least 500,000 means the
ms field rounded up. Subtract 1,000,000 ns from that remainder before
adding it to the rounded duration. Older records keep their original
precision. The general usage summary retains whole-ms counters. The Lab
uses the remainder for ranks, comparisons and mean latency per timeline
bin. Inspect the accompanying sample counts for missing evidence.

## Second audit of saved requests

The [decimal replay](../Tests/lab_accuracy.py) writes synthetic JSONL in
a disposable test profile, checks the profile before importing, indexes
twice and queries the public CLI in new processes. The second import must
read zero bytes and insert zero events. The oracle uses decimal arithmetic
on the input quantities, independently of the Swift calculation. To repeat
the check, run `python3 Tests/lab_accuracy.py /path/to/agentmeter`. Add
`--baseline` to print discrepancies from an earlier build.

| Synthetic quantity | Before the second pass | Corrected result |
|---|---:|---:|
| Eight delays from 0.125 to 1 ms in steps of 0.125, each tested as queue, first token, load and total duration | 28 of 32 changed | 0 of 32 changed |
| Mean absolute error across those 32 observations | 0.25 ms | 0 ms |
| Maximum absolute error across those 32 observations | 0.50 ms | 0 ms |
| Ollama load and total at 375,000 and 1,625,000 ns | 0 and 2 ms | 0.375 and 1.625 ms |
| vLLM queue time of 12.375 ms | 12 ms | 12.375 ms |
| LM Studio stream with three cumulative progress events and one final response replayed twice | 4 completions | 1 completion |
| Per-stream decode samples inferred from a two-prompt envelope | 1 | 0 |
| Matched medians of 200.49 and 249.51 ms | Slower | No signal |
| 10 decode intervals taking 33 and 41.25 ms | No signal | Slower |
| Queue median rising from 0 to 60 ms | Slower | Insufficient baseline |
| Eligible local tokens in two feed records and one marked remote request | 200,209 | 110 |
| Long prompts in the same local price comparison | 1 | 0 |
| Coverage of request-attributed energy | 1 of 3 | 1 of 2 |

These are exact outcomes on the listed fixtures. The 0.5 ms rounding
error at 0.5 ms doubled that measurement. Rounding 0.125 ms to zero lost
the whole duration. On the near-threshold comparison, 200 and 250 ms
appeared to meet both criteria. The actual increase was 49.02 ms or
24.4501%. Eight measurements per version with full coverage yielded
the same corrected medians after reopening the archive.

An independent rate check uses 137 requests with unequal token counts
and durations. Thirteen omit duration. Both builds selected 124 samples
(90.51% coverage), 8,582 timed tokens and 66,985,598 ns. The exact ratio
is about 128,117.091677 tok/s. Both returned 128,117 after rounding.
Across nearest-rank P25, P50, P75, P90, P95 and P99, the largest relative
difference between the JSON result and the decimal oracle was below
`1 × 10⁻¹⁶` on the tested Mac. This measures numerical agreement on
fixed input, without placing any limit on the accuracy of the source timer.

Two distinct limits matter when comparing results.

- **Recorded precision.** Ollama integer ns survive exactly in the split
  counters. Floating-point seconds or ms are converted to nearest ns,
  so the quantization error against the converted value is at most
  0.5 ns before floating-point display error. The source can have far
  coarser resolution. At fixed token count, a duration error bounded by
  `e` gives a relative rate error no larger than `e / (T − e)` for
  `T > e`, from the ratio `T / (T ± e)`. With T = 0.4 ms and e = 0.5 ns
  the bound is about 0.0001251%. A duration rounded to zero supplies no
  rate. Older archive rows lacking remainders cannot recover the
  original fraction.
- **Summary precision.** Final weighted rates round to whole tok/s, with
  at most 0.5 tok/s absolute rounding error. The replay's exact prefill
  rate is 35,555 5/9 tok/s. Its displayed 35,556 differs by 4/9 tok/s,
  or 0.00125%. The 3,000 tok/s decode example below has zero rounding
  error. LM Studio rates are retained at 0.001 tok/s resolution, giving
  up to 0.0005 tok/s error per sample and up to 0.5005 tok/s after
  rounding the arithmetic mean. vLLM's separately reported overall
  rate in the replay is 74.625 tok/s, while 20 measured intervals over
  200 ms yield 100 tok/s decode. The two denominators have different
  meanings. [vLLM metric definitions](https://docs.vllm.ai/en/latest/features/per_request_metrics/).

The [comparison](../src/Engine/LabStatistics.swift) applies the 20% and
25% thresholds inclusively. It allows four representable floating-point
steps at the larger operand for conversion and arithmetic error. For
example, `200.008 × 1.25` can evaluate just above 250.010. Similarly,
`(10 / 0.033) × 0.8` can fall just below `10 / 0.04125`. Both qualify
at equality. The [boundary tests](../Tests/Portable/LabRuntimeTests.swift)
change the second measurement by one nanosecond toward a smaller
slowdown and verify that neither qualifies. Quartile separation remains
strict. A zero baseline has no defined relative change.

The [stream parser](../src/Engine/LabResponse.swift) treats progress
values of 0, 0.5 and 1 as 0%, 50% and 100% of a stage. Only the final
chat result closes the request. Repeated cumulative tokens on a progress
notification cannot add another completion. [LM Studio stream events](https://lmstudio.ai/docs/developer/rest/streaming-events).
A two-prompt wrapper with six output tokens and a 10 ms aggregate span
cannot establish a single stream's rate. The earlier 500 tok/s result
assumed five sequential intervals. The corrected record retains the four
input and six output tokens, with no per-stream speed.

### Local source and execution location

The separate location replay uses these three records.

| Record | Fresh input | Cached input | Output | Total |
|---|---:|---:|---:|---:|
| Native response with 0.5 Wh | 20 | 30 | 10 | 60 |
| Older response without location or energy evidence | 40 | 4 | 6 | 50 |
| Ollama forwarding marked by the runtime | 160,000 | 40,000 | 99 | 200,099 |

All three remain in source totals. The [rolling speed panel](../src/History.swift),
[price scenarios](../src/Archive.swift) and [monthly local estimates](../src/Engine/FinanceReport.swift)
now omit the explicit forwarding. The same two eligible records supply
both the cost numerator and the coverage denominator. The local scenario
has 60 fresh, 34 cached and 16 output tokens. A coverage count of 1/2
leaves the measured 0.5 Wh as a subtotal. The forwarded request is
unpriced because the local model alias cannot establish its remote bill.
The prior overcount was 200,099 tokens, entirely removed on this fixture.

An unmarked request remains eligible. Its location cannot be independently
confirmed. Older reporters may have retained only token totals. A
controller cannot retroactively separate forwarded work from such
aggregates. The [archive tests](../Tests/Portable/LabRuntimeTests.swift)
check both calendar and rolling summaries, cached intervals and the
permissioned Fleet projection. The [live window tests](../Tests/Portable/LabTests.swift)
repeat the count after restoring a saved observation.

These tests establish calculation and storage accuracy for supplied
counters. They provide no calibration for a runtime's timer, batching,
scheduler, tokenizer, electricity meter or underlying device. An omitted
or repeated request ID, partial export or unobserved parallel work can
change the real result by an unknown amount. The replay starts no
inference, measures no real model speed and supports no hardware ranking.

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

## Output per joule

The [shared calculation](../src/Engine/LabEfficiency.swift) uses the
output counter and energy recorded for each request. One watt-hour is
3,600 joules. [NIST conversion factors, Appendix B.8](https://www.nist.gov/pml/special-publication-811/nist-guide-si-appendix-b-conversion-factors/nist-guide-si-appendix-b8).

| Request | Reported output | Attributed energy | In the ratio |
|---|---:|---:|---|
| Completed | 100 | 0.01 Wh | Yes |
| Completed | 900 | 0.04 Wh | Yes |
| Failed after partial output | 10 | 0.01 Wh | No |
| Completed without an energy measurement | 100 | Unknown | No |

The ratio covers **2 of 4 requests**. Its numerator is 100 + 900 = 1,000
output tokens. Its denominator is (0.01 + 0.04) × 3,600 = 180 J.
The quotient is 5.555… output tokens/J, shown as **5.56**. The displayed
rounding error here is about 0.00444 tokens/J. The overall subtotal is
0.06 Wh across three measured requests, including the failure. Dividing
by that subtotal would give 4.63 tokens/J and mix two different sets
of requests.

The [index parser](../src/Engine/LabEvidence.swift) accepts a finite
exporter measurement of at most 1,000,000 Wh. Positive Wh and an observed
output count are required. An explicitly reported zero output contributes
energy with zero output. Legacy zero counters without that evidence
cannot establish eligibility. A zero Wh reading remains a measured value
in the subtotal and provides no denominator. Forwarded work, restarts,
ambiguous streams, conflicting timings, incomplete responses, failed
requests and explicit non-normal stops cannot supply the ratio.
An incompatible energy scope suppresses the result. Host power,
GPU power, modeled power and configured monthly electricity use supply
no values to this calculation.

Build summaries can contain requests of different sizes. Matched
comparisons keep the existing size bands. The 100 and 900 token examples
above belong to different output bands. A matched pair of 100-token
completions at 0.01 and 0.02 Wh yields **2.78 → 1.39 output tokens/J**.
Each side reports eligible counts within its matched completions.
Failures stay in the build summary. Incomplete history, interleaved
versions, workload shifts or a missing side suppress the comparison.
The ratio is descriptive and does not trigger a slowdown assessment.
Neither the meter boundary nor the exporter's allocation method can be
independently verified here. Compare only like recording setups and
tokenizers. Output count alone cannot establish usefulness or quality.

The [CLI replay](../Tests/lab_accuracy.py) checks both examples with
decimal arithmetic. [Portable tests](../Tests/Portable/LabEfficiencyTests.swift)
exercise the same computation across a synthetic authorized Fleet exchange,
including a missing grant, expiry, withdrawal, a historical cache and an
older reporter. Fleet carries only the matched sums, count, scope indicator
and already masked row identity beside the existing Lab report. The
controller checks the pairing and computes the rate locally from those
numbers. A receipt without this evidence displays **Unavailable**.

## Comparison and coverage

Each percentile uses the value at one-based rank `ceil(p × n / 100)` among
measured requests sorted ascending. With 1 through 10 ms, P50 is 5 ms
and P95 is 10 ms. Compare requires at least eight observations and 80%
coverage per metric on each build and a positive baseline median.
It checks version order, host, runtime, configuration, concurrency,
start state and token bands. A partial index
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
