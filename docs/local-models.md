# Monitor local models and estimate API equivalents

[AgentMeter](../README.md) · [Guides](../README.md#guides) · [How we measure](measurement-audit.md)

You can detect a running model server without a usage log. Token counts, request timings and [output tokens per joule](laboratory.md#compare-output-per-joule) need matching reported evidence.

Open **Local AI → Overview** for live CPU, memory and I/O charts. Select a runtime to inspect its processes. The detector recognizes specific executables in the Ollama, LM Studio, llama.cpp, MLX, vLLM, LocalAI, KoboldCpp and GPT4All families. Generic Python, Node and container processes can hide a runtime. A running app may be idle. The runtime subset is already included in AI totals. See [GPU measurements](gpu.md) for Mac counters and [device and memory reporting](audit-performance.md) for other platforms. A runtime process can be visible without a VRAM reading.

**Connect usage logs** imports a dedicated folder of newline-terminated JSONL summaries. It accepts the [dedicated feed format](installation.md#profiles), completed Ollama-style rows with `model`, `created_at`, `done: true`, `prompt_eval_count` and `eval_count`, and compatible completion records with `id`, `created` in Unix seconds, `model` and `usage`. Provide an ID per request where possible. For Ollama rows without an ID the fallback is model plus completion time. Export numeric summaries, without generated content. Use one source per request. The same generation imported through two independent providers can count twice.

```json
{"id":"demo-001","model":"example-local","created":1798005600,"usage":{"prompt_tokens":120,"completion_tokens":30,"prompt_tokens_details":{"cached_tokens":40}}}
```

**Local AI savings** compares today's local traffic, the last seven calendar days and all recorded usage at [standard API prices](https://platform.claude.com/docs/en/about-claude/pricing). Expand the assumptions to check USD rates per million tokens. Use `agentmeter savings` or `agentmeter savings --json` for the same comparison, including input, cache reads and output. Only enabled Local AI logs count. An empty log produces no estimate.

Use **Fleet → Machines** to inspect each machine or compare all fresh remote reports. Use the same host label for both connections. A fresh SSH report takes priority, with automatic fallback to a fresh folder report. The dashboard keeps this computer separate from remote totals. The [savings guide](../Desktop/parity.md#verify-an-estimate) explains windows and costs.

```sh
agentmeter savings --fleet --json
agentmeter fleet --by hosts --host studio --details --json
```

Each completed record counts as one prompt. Haiku 5.5 uses the higher rates when fresh plus cached input exceeds 100,000 tokens in that record. Aggregated records can skew that estimate. Cache writes are priced as normal input. The app uses a dated offline price list and makes no API calls. Actual savings depend on model quality, tokenization, subscriptions, electricity and hardware.

Use `agentmeter query --provider local --by model --since today` to inspect reported traffic. `agentmeter impact --since today --json` includes observed runtime CPU core-seconds and I/O from version 0.3 onward.
