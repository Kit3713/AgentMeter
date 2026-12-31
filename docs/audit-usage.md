# Usage measurement audit for 0.9.3

AgentMeter counts tokens reported by supported clients. A row can cover several internal requests. A token total alone cannot establish a bill, a subscription balance, an upload or time spent working.

## Conservation checks

For each accepted event let `F` be input excluding confirmed reads, `R` recorded cache reads and `O` all reported output. Each quantity is a number of tokens. The reported input column holds `F`. Cache writes `W` are part of `F` and reported reasoning `H` is part of `O`.

* Total input is `P = F + R`. Total traffic is `T = P + O`. Excluding reads gives `T − R = F + O`.
* With known subsets, `T = (F − W) + W + R + (O − H) + H`. Every summand is nonnegative because the reader requires `0 ≤ W ≤ F` and `0 ≤ H ≤ O`. Adding either subset again would overstate traffic by exactly that amount.
* With at least one cache observation and positive total input, cache percentage is `100 × ΣR / ΣP`. For measured reads of 9 out of 10 and 1 out of 90 this gives 10%. Averaging the two individual percentages would give about 45.56%. The weighted rule counts each token equally.
* Writing and thinking percentages restrict both numerator and denominator to records reporting that subset. If 5 written tokens occur on 20 fresh tokens and another 80 fresh tokens have unknown writes, the measured write share is `100 × 5 / 20 = 25%`.

With mixed coverage, missing reads add no confirmed hits and input remains in the denominator. This yields a lower bound when input totals are complete. Each missing hit count lies between zero and that row’s input. Adding these unknown counts to the numerator can only increase the ratio. This argument does not bound missing **events** or a producer’s missing input totals.

An explicit zero counts as an observation. Missing and contradictory readings do not. An inclusive prompt reporting 25 reads out of 10 input tokens formerly contributed 10 apparent hits. With another prompt reporting zero reads out of 10, that produced 50%. Newly imported records give **0% with one of two records reporting**, preserving 20 input tokens. The impossible record has no API price. With no cache observations or no input, the percentage is unavailable.

Write share is `100 × ΣW / ΣF` on rows reporting writes. Thinking share is `100 × ΣH / ΣO` on rows reporting reasoning. Output share is `100 × ΣO / ΣT` on all rows. A zero denominator makes a ratio unavailable. The detailed query rounds percentages to two decimal places. The integer metric rounds the unrounded ratio to the nearest whole percent. Both reporting counts and token totals are needed to interpret these ratios.

## Source checks

| Source | How the fields reconcile |
|---|---|
| Codex | Count one `token_usage_record` per account and response ID, including its `event_msg` form. Subtract reported cache reads from input. Cache writes and reasoning are subsets. Context windows, repeated last-usage summaries and cumulative turn or thread totals contribute no additional responses. Older logs with only cumulative summaries have no measured response totals. [Codex response schema](https://github.com/openai/codex/blob/main/codex-rs/protocol/src/protocol.rs#L2480-L2520) and [Codex input accounting](https://github.com/openai/codex/blob/main/codex-rs/protocol/src/protocol.rs#L2665-L2676). |
| OpenAI-compatible responses | For 120 input, 40 reads, 70 writes, 10 output and 4 reasoning, `F = 80`, ordinary input is `80 − 70 = 10` and `T = 130`. Nested 30-minute and 12-hour writes of 30 and 40 partition the 70. Conflicting write breakdowns make the estimate unavailable. [Prompt caching](https://developers.openai.com/api/docs/guides/prompt-caching) and [reasoning](https://developers.openai.com/api/docs/guides/reasoning). |
| Claude Code and Anthropic | The uncached input field excludes writes. With 3 ordinary input, 4 short writes, 3 long writes, 11 reads and 5 output, `F = 3 + 4 + 3 = 10` and `T = 26`. Use the reported aggregate once, or both explicit lifetime buckets when the aggregate is absent. [Anthropic cache accounting](https://platform.claude.com/docs/en/build-with-claude/prompt-caching). |
| Gemini GenerateContent | `promptTokenCount` includes reads. Tool-result tokens are additional input. Candidate tokens plus thoughts form output. With 40 prompt, 4 reads, 9 tool input, 8 candidates and 2 thoughts, `F = 40 − 4 + 9 = 45`, `O = 10` and `T = 59`. The earlier result of 50 omitted 9 tokens. A missing zero candidate count is recoverable when the declared total equals the other measured components. A conflicting declared total is rejected. [Google's total formula](https://docs.cloud.google.com/gemini-enterprise-agent-platform/reference/rest/v1/GenerateContentResponse#UsageMetadata) and [API usage metadata](https://ai.google.dev/api/generate-content). |
| Grok | The experimental local updates reader uses per-model turn usage when supplied, otherwise the turn aggregate. It treats cache reads as included in input. The distinct Grok Chat API format can report reasoning separately. Add it only when the model matches and `total_tokens = prompt_tokens + completion_tokens + reasoning_tokens`. For 100 + 8 + 40 = 148 this restores 40 output tokens. Grok Responses keeps the inclusive output convention. [Chat example](https://docs.grok.com/developers/advanced-api-usage/deferred-chat-completions) and [usage](https://docs.grok.com/developers/tools/tool-usage-details). |
| Antigravity | The version-dependent [SQLite reader](../src/Antigravity.swift) counts one generation per conversation ID and row index. It uses the first linked step time. Numeric fields 2, 3 and 5 supply fresh input, output and reads in the supported layout. An explicit field 5 of zero is measured. An omitted field remains unknown. A truncated counter block is skipped. The model name selects the built-in Gemini or other group. These field mappings are implementation assumptions. The publisher’s [usage command](https://antigravity.google/docs/cli/commands/usage/) describes grouped quotas and cannot establish per-generation token counts. |
| Bedrock | For declared total `T`, output `O`, reads `R`, writes `W` and exported input `I`, accept only `T = I + O` or `T = I + O + R + W`, with `T ≥ O + R + W`. Then `F = T − O − R` in either convention. With `I = 30`, `O = 2`, `R = 10`, `W = 5`, totals of 32 and 47 yield 20 and 35 fresh tokens respectively. [Bedrock fields](https://docs.aws.amazon.com/bedrock/latest/APIReference/API_runtime_TokenUsage.html). |
| Other API feeds | [Cohere](https://docs.cohere.com/reference/chat) separates measured `usage.tokens` from billed units. [DeepSeek](https://api-docs.deepseek.com/api/create-chat-completion/) exposes two aliases of the same cache count. Both must agree when present. Reported hits and misses must sum to prompt tokens. Otherwise the cache split and price remain unknown. AgentMeter's plain JSONL format accepts `input` already excluding reads, plus `cached` and `output`. |
| Local models | [Ollama](https://docs.ollama.com/api/generate) counts cached prompt tokens within input. [LM Studio](https://lmstudio.ai/docs/developer/rest/chat) reports total output including reasoning. For [llama.cpp](https://github.com/ggml-org/llama.cpp/blob/master/tools/server/server-context.cpp#L2476-L2481), use measured prompt and cache counters when they reconcile. The resulting context size can include newly generated tokens. [vLLM](https://docs.vllm.ai/en/v0.25.0/api/vllm/entrypoints/openai/chat_completion/serving/) reports prompt plus completion tokens. [Timing and rate denominators](../METRICS.md#tokens-per-second) are separate from token accounting. |

## Identity, activity and tools

The archive makes `(source profile, event ID)` unique. Profile identity uses source kind and configured folder, with home-relative and absolute aliases. Let `K` be the set of accepted keys and `A` the keys in one additional import. Only `A ∖ K` contributes new charges. Repeating that import adds nothing because `A ∖ (K ∪ A) = ∅`. Two distinct profiles reporting the same ID each contribute once. The synthetic two-account plus API example therefore gives `3 × 130 = 390` tokens after replay. Separate accounts, feeds or machines mirroring one log can still duplicate traffic.

The first accepted response owns the measured model, timestamp, session and charge. A later Claude fragment can add a new tool ID. Claude helper files use the parent session and can supply an additional helper label. Summing the parent total and helper breakdown would count the same response twice. A conflicting helper link stays unattributed. Short session labels can collide. Codex records without a response ID fall back to session plus timestamp. Ollama can use model plus precise creation time. Neither fallback guarantees uniqueness when the producer reuses timestamps.

Each **tool call** is an explicit model invocation in a supported response structure. Repeated call IDs in the same event are collapsed, including Claude fragments with stable IDs. Anonymous entries can only be counted where seen. Tool definitions, results, separate search or fetch counters and stop reasons do not increment this count. An explicit empty call array contributes a measured zero. Missing evidence stays unavailable. The first choice still supplies the finish reason. Invocation counts cover returned choices, with no claim of successful execution. [OpenAI function calls](https://developers.openai.com/api/docs/guides/function-calling), [Anthropic MCP blocks](https://platform.claude.com/docs/en/agents-and-tools/mcp-connector), [Ollama tools](https://docs.ollama.com/capabilities/tool-calling) and [Bedrock content blocks](https://docs.aws.amazon.com/bedrock/latest/APIReference/API_runtime_ContentBlock.html) define the relevant shapes.

Elapsed windows use Unix seconds on the reporting computer. Archive queries cover `[start, end)`. The live per-session 15-minute window covers `(now − 900, now]`. A response exactly 900 seconds old belongs to the previous comparison window. For `B = 60 × floor(now / 60)`, the aggregate pace and five-hour display use complete clock minutes in `[B − 900, B)` and `[B − 18,000, B)` respectively. A response at `B` can appear in live session activity before the pace changes.

Slightly future-dated records can be indexed early and stay out of live totals until their time. File cursors advance over complete lines. A missing file, a skipped oversized line, unsupported counters or a partial scan can leave gaps. Headless `--tokens` deliberately covers fewer source families than a detailed snapshot. Fleet reads the selected machine’s report under its existing grants. An older reporter retains its own measurement semantics.

## Independent ledger proof

The [small-domain conservation test](../Tests/Portable/ProviderNormalizationTests.swift) starts with a known answer `(F, R, O)`. Enumerate all integer values `0 ≤ F ≤ 3`, `0 ≤ R ≤ 2`, `1 ≤ O ≤ 3`, `0 ≤ A ≤ F`, `0 ≤ H ≤ O`. The extra input `A` is a cache write for OpenAI, Anthropic and Bedrock, and a tool result in the separate Gemini example. This gives `(1 + 2 + 3 + 4) × 3 × (2 + 3 + 4) = 270` tuples. Each tuple produces four synthetic events. The expected counters come from the tuple before creating the provider fields.

| Encoding | Input components | Output components |
|---|---|---|
| OpenAI | Inclusive `F + R`, of which `R` are reads and `A` are writes | Inclusive `O` with `H` reasoning |
| Anthropic | Ordinary `F − A`, plus `A` writes and `R` reads | `O` |
| Bedrock | Ordinary `F − A`, plus `A` writes and `R` reads, checked against `T` | `O` |
| Gemini | Prompt `F − A + R`, including `R` reads, plus `A` tool input | `O − H` candidates plus `H` thoughts |

All four constructions sum to `F + R + O` by cancellation. This algebra applies to any nonnegative integer counts with the stated subset bounds. The 1,080 code checks cover the finite grid, including empty input, fully cached prompts and output composed entirely of reasoning. They do not prove how any particular provider populates an absent field.

The [synthetic ledger](../Tests/measurement_parity.py) contains 60 unique events. The selected period covers 12:47:11 through 13:02:11 UTC on January 14, 2025, excluding the endpoint. Its comparison period is the preceding 900 seconds. Both require the `matrix-` model prefix. The following arithmetic uses the raw fixture values. Neither AgentMeter’s output nor a saved digest supplies the expected counts.

| Included source | Events | Fresh input | Recorded reads | Output | Cache observations |
|---|---:|---:|---:|---:|---:|
| Codex across two models | 3 | 3 × 40 | 0 | 3 × 12 | 1 |
| Ollama | 10 | 10 × (20 − 8) | 10 × 8 | 10 × 8 | 10 |
| LM Studio | 2 | 2 × 10 | 0 | 2 × 8 | 0 |
| vLLM | 1 | 50 | 0 | 21 | 0 |
| Audio response | 1 | 30 − 5 | 5 | 15 | 1 |
| Gemini | 1 | 40 − 4 + 9 | 4 | 8 + 2 | 1 |
| **Subtotal in either period** | **18** | **380** | **89** | **178** | **13** |
| Claude in the selected period | 10 | 150,000 + 100,000 + 7 × 500 + 100 + 20 + 5 | 50 | 10 × 20 | 10 |
| Claude in the preceding period | 3 | 3 × 1,000 | 3 × 9,000 | 3 × 20 | 3 |

Choose the common subtotal and exactly one Claude row. The selected period has 28 events, 23 cache observations and **254,005 + 139 + 378 = 254,522 tokens**. The previous period has 21 events, 16 cache observations and **3,380 + 27,089 + 238 = 30,707 tokens**. The change is **223,815 tokens**. The difference is unchanged by the Gemini correction because both periods gained nine tokens. The repeated helper contributes once. Nine older baseline events, one event on the exclusive upper boundary and one differently named model account for the other eleven events.

These identities also test the limits of aggregation. Only the 150,000-token prompt exceeds the strict 100,000-token threshold. The 100,000-token prompt counts toward traffic but contributes nothing to long input. The two LM Studio responses each report three reasoning tokens, Gemini reports two and one Codex event explicitly reports zero. Thinking share is `100 × (3 + 3 + 2 + 0) / (8 + 8 + 10 + 12) = 21.0526…%`. Reporting coverage is 4 of 28 in the selected period.

Run the [desktop parity check](../Tests/measurement-parity.md) to reproduce the ledger against either CLI. It verifies these hand totals before calculating the expected values for individual metrics. The [provider tests](../Tests/Portable/ProviderNormalizationTests.swift) exercise raw records, duplicate imports and archived queries. The [archive tests](../Tests/Portable/IndexArchiveTests.swift) check atomic progress and identity. The [Fleet cache tests](../Tests/Portable/FleetCacheTests.swift) check linked accounts, legacy reports and partial observations. These checks establish the behavior for their synthetic inputs. They cannot certify that an external provider logs every call or keeps an undocumented file format unchanged.

## Existing history and optional repair

The 0.9.3 changes apply to newly recorded events. They do not rewrite a user's index or source logs. An older Gemini event with archived `tool-prompt = K > 0` in an API or local feed omitted exactly `K` input tokens under the earlier formula. New Gemini rows carry `tool-prompt-included = 1`. Older cached reports can also lack cache-write detail, understate separate Grok reasoning, overstate malformed cache hits or omit tool calls. Missing evidence cannot be inferred from totals alone.

A possible **opt-in repair**, outside this change, would preview only validated legacy API and local Gemini rows carrying the positive tool-prompt counter and no inclusion marker. The correction is `ΣK` additional fresh tokens across that set. It would require a current backup, an unchanged index revision, the writer lease, bounded batches and atomic per-row updates of the count and marker. Updating both together makes the second pass add zero. Rebuild affected daily, price and dashboard caches and preserve all original event IDs. Unsupported, ambiguous or already marked rows would remain untouched.
