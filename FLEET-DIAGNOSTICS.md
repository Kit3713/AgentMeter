# Fleet diagnostics research · 0.6.1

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

Automatic version inventory, matched request cohorts and before/after release comparisons are follow-up work. The first pass does not run benchmarks or roll back software.
