# Understanding a reading

AgentMeter sums recorded usage events. A record may represent multiple calls. Coverage varies by client, version and source. No subscription percentage is inferred from token volume.

| Measure | Meaning |
|---|---|
| Total | Fresh input including any cache creation, plus cache reads and output |
| Excluding reads | Fresh input plus output |
| Cache hit | Cached tokens divided by all input tokens |
| Active minutes | Distinct clock minutes with at least one recorded event |
| Peak minute | Largest total in a clock minute. Combined peaks are calculated after combining events |
| Gap | Elapsed seconds between two consecutive events. A long gap can include work that produced no recorded usage |
| Long input | Sum of input, including reads, in individual events over 100,000 input tokens |
| Thinking and writes | Provider-reported subsets. Never add them again. A zero is different from an absent field |
| Thinking share and write share | Reasoning over output, or writes over fresh input, restricted to records reporting that subset |
| First token and turn ms | Arithmetic mean on matched Codex turn completions. Assigned once to the last observed response of the same turn. A multi-model turn can include time spent on other models |
| 5m and 1h writes | Tokens written with each Claude cache lifetime. These are unrelated to subscription windows |
| Searches and fetches | Server-side requests recorded by Claude, excluding unrelated local tools |
| Prefill, decode, load and total ms | Ollama timing fields converted from nanoseconds. Durations can overlap |
| Busy and recent | Busy needs a start signal or confirmed Claude status. Recent means activity within two minutes. No CPU-based inference |
| Agents on Qt | Direct Codex turns and matching Claude processes. Recent usage from other tools can appear without a busy signal. The 15-minute comparison includes the current clock minute and previous 14. Mac uses rolling 900-second windows |

Swift keeps optional numeric event fields in a separate table so existing indexes stay readable. Older records do not retroactively acquire information that was never indexed. Restarting mid-turn can leave a timing unpaired. No session timestamps are used to guess time to first token. The Qt history reader reparses local files, so deleted logs cannot be reconstructed.

## Native CLI

~~~sh
agentmeter query --since 7d --by provider-model --details --json
agentmeter query --since 1h --by account-model --metric peak-minute --limit 5
agentmeter query --provider claude --by model --metric cache-1h --json
agentmeter query --provider codex --by session --metric ttft-ms --json
agentmeter query --exact-model deepseek-chat --by 15m --metric output --json
agentmeter agents --json
agentmeter help --json
~~~

The scoped output includes reporting counts for optional metrics. The --model filter matches substrings, while --exact-model selects the exact logged name. The models grouping combines identical names. Use provider-model or account-model for separate attribution. See [Qt CLI](Desktop/README.md) for the portable syntax.

## Compatible sources

Use Settings → Manage sources and accounts → Cloud / other on the Mac or the API usage folders in Qt. Give each account its own label and folder. Use JSONL with one completed, uniquely identified response per line. These examples are synthetic.

~~~json
{"id":"d1","timestamp":"2026-12-23T15:00:00Z","model":"deepseek-chat","usage":{"prompt_tokens":50,"prompt_cache_hit_tokens":30,"completion_tokens":9}}
{"id":"q1","timestamp":"2026-12-23T15:00:01Z","model":"qwen","usage":{"prompt_tokens":50,"prompt_tokens_details":{"cached_tokens":30},"completion_tokens":9,"completion_tokens_details":{"reasoning_tokens":4}}}
{"id":"g1","timestamp":"2026-12-23T15:00:02Z","model":"gemini","usageMetadata":{"promptTokenCount":50,"cachedContentTokenCount":30,"candidatesTokenCount":5,"thoughtsTokenCount":4}}
~~~

Use final usage records, not streaming fragments or cumulative session totals. Each example represents 59 tokens. The Gemini adapter includes thoughts in output and ignores unclassified fields such as tool-use prompt counts. OpenAI-compatible providers can expose distinct billing semantics. Confirm their usage schema before treating imported data as complete. Grok has a separate reader for local updates.jsonl turn completions. Compatible logs can come from any coding client, but the client must actually emit those logs. Merely installing a client is insufficient.

## Provider research and limits

- [Claude status line](https://code.claude.com/docs/en/statusline), [cache durations](https://platform.claude.com/docs/en/build-with-claude/prompt-caching) and [optional telemetry](https://code.claude.com/docs/en/monitoring-usage). Context, turn timings, tool success and retries are useful separately. AgentMeter does not enable telemetry export or collect tool arguments.
- [Codex app-server](https://developers.openai.com/codex/app-server/) and [OpenAI accounting notes](https://github.com/openai/symphony/blob/main/elixir/docs/token_accounting.md). The reader uses response usage once, never sums overlapping thread or turn totals. Session context capacity is separate from token throughput.
- [Antigravity CLI](https://antigravity.google/docs/cli/commands/usage/) reports grouped quotas. Individual model token counts come from local metadata. A group percentage is not a model percentage. [Gemini API](https://ai.google.dev/api/generate-content) and [Gemini CLI telemetry](https://geminicli.com/docs/cli/telemetry/) are distinct sources.
- [Ollama](https://docs.ollama.com/api/generate), [DeepSeek](https://api-docs.deepseek.com/guides/kv_cache/), [Qwen](https://www.alibabacloud.com/help/en/model-studio/context-cache/) and [Grok](https://docs.x.ai/developers/rest-api-reference/inference/responses) describe distinct cache and generation fields. Do not infer costs or provider-wide account limits from a local log.
