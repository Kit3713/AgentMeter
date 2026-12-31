# Understanding a reading

[Measurement audit and error tables](docs/measurement-audit.md) · [Platform differences](docs/measurement-audit.md#comparing-the-three-platforms) · [Reproduce the calculations](docs/measurement-audit.md#reproduce-and-challenge-a-result)

AgentMeter sums recorded usage events. A record may represent multiple calls. Coverage varies by client, version and source. No subscription percentage is inferred from token volume.

| Measure | Meaning |
|---|---|
| Total | Fresh input including any cache creation, plus cache reads and output |
| Excluding reads | Fresh input plus output |
| Cache hit | Recorded cache reads divided by all input tokens. An asterisk marks partial reporting. No cache observations or no input yields an unknown percentage |
| Active minutes | Distinct clock minutes with at least one recorded event |
| Peak minute | Largest total in a clock minute. Combined peaks are calculated after combining events |
| Gap | Elapsed seconds between two consecutive events. A long gap can include work that produced no recorded usage |
| Long input | Sum of input, including reads, in individual events over 100,000 input tokens |
| Thinking and writes | Provider-reported subsets. Never add them again. A zero is different from an absent field |
| Thinking share and write share | Reasoning over output, or writes over fresh input, restricted to records reporting that subset |
| First token and turn ms | Arithmetic mean on matched Codex turn completions. Assigned once to the last observed response of the same turn. A multi-model turn can include time spent on other models |
| 5m and 1h writes | Tokens written with each Claude or Bedrock cache lifetime. These are unrelated to subscription windows |
| Searches and fetches | Server-side requests recorded by Claude, excluding unrelated local tools |
| Prefill, decode, load and total ms | Ollama timing fields converted from nanoseconds. Durations can overlap |
| Busy and recent | Busy needs a start signal or confirmed Claude status. Recent means activity within two minutes. No CPU-based inference |
| Agent activity | Direct Codex turns and matching Claude processes. Recent usage from other tools can appear without a busy signal. The 15-minute comparison uses adjacent rolling 900-second windows |

The shared Swift engine keeps optional numeric event fields in a separate table so existing indexes stay readable. Both desktop clients can query retained usage when source logs are offline. Older records do not retroactively acquire information that was never indexed. Restarting mid-turn can leave a timing unpaired. No session timestamps are used to guess time to first token.

An explicit zero cache count is an observation. An omitted field or a legacy zero without reporting evidence is unknown. With mixed coverage the percentage remains recorded reads divided by all input, so it can understate the true hit rate. Check `cacheKnown` against `records` in detailed queries, or `known` against `requests` with `--metric cache-rate`. Cache-drop alerts require cache observations on every record in both comparison windows.

For an inclusive prompt with an impossible cache reading, such as 25 reads out of 10 input tokens, the Codex, Grok, Gemini and OpenAI-compatible readers preserve the 10 input tokens with no confirmed reads. The record contributes no cache observation or API price. Its input column holds the unsplit amount. A missing cache field alone leaves the usual estimate available. See the [usage audit](docs/audit-usage.md) for formulas and limitations of older indexes.

## Compare two models

In **Usage → History → Models**, select a model, then **Compare with**. Choose another model from the same time and source selection. Use all providers to compare across tools. Select a time bar before choosing a baseline to compare just that interval. On Qt select **No comparison** to restore the timeline.

For native macOS, copy two exact keys from `agentmeter models --json` and use `account-model`. To combine accounts by model name, use `model` instead. On Qt, use the full keys from the `models` object. Substitute your own keys in these examples.

~~~sh
agentmeter query --by model --left "model-a" --right "model-b" --since 1h --json
agentmeter.exe --json --by models --left "Claude Code · model-a" --right "Codex · model-b" --minutes 60 --scan
~~~

Each CLI returns `metrics` with `left`, `right`, `delta`, `leftSamples` and `rightSamples` per measure. The difference is left minus right in the displayed unit, or percentage points for percentages. Missing measurements have null values and no delta. A missing model returns exit code 2. Use `query --since 1h` on either client for a rolling hour. The older Qt `--minutes` option selects clock minutes including the current one, bounded by the selected period.

| Measure | How to read it |
|---|---|
| Records | Indexed usage events. One task may span multiple events. |
| Fresh input and output per record | Each total divided by the number of records. Fresh input includes reported cache creation. |
| Input cached | Total reported reads as a percentage of all input including reads. The sample count covers records with cache evidence. |
| USD per priced record | Estimated API equivalent divided by the number of records with a matching rate. Subscription fees are excluded. |
| First token and turn time | Average milliseconds over the records reporting that timing, including explicit zeros. |
| Limit stops | Percentage of reported finish reasons indicating a length, context or token limit. This measures response endings and says nothing about subscription quota. |

The sample count is the number of contributing records. Each row scales its two bars independently of other rows. The models may have received very different tasks. Compare similar workloads before drawing conclusions about performance or cost.

## Model profiles

In a provider’s **Models** view, expand a row on macOS or select a row in Qt. Under **Usage**, both **History** and **Quotas** offer model comparisons. Pick input including cache reads, output, tokens excluding reads, time to first token, turn, total, model load, prefill, decode or queue duration, or prefill, decode or reported speed. Select a time interval to narrow the records. Hover over a bin to see its share.

**Records** shows how often a size occurs. **Tokens** shows how much volume those records contributed to that measure. For instance, nineteen 1,000-token inputs and one 100,501-token input put just 5% of records above 100,000, yet that one record accounts for over 84% of input tokens. Median and P95 always describe the record distribution. They identify a range, while the minimum and maximum are exact.

### Tokens per second

- **Observed output** counts recorded output, including reported reasoning already in output, in complete clock minutes. The last minute, busiest minute and average include quiet time. All-time averages begin at each group’s first recorded minute. Gaps in logging can lower the average. Parallel work and responses recorded on completion can cause spikes. A zero means no recorded output during that interval. No complete minute means no rate.
- **Decode tok/s** divides timed output tokens by measured evaluation seconds. [vLLM](https://docs.vllm.ai/en/latest/features/per_request_metrics/) reports the span from the first to the last output token. Its numerator is the number of intervals, one fewer than the number of generated tokens. A single token cannot supply that rate. The separate vLLM overall speed includes prompt processing.
- **Prefill tok/s** uses only the prompt tokens processed during the measured prefill interval. [Ollama](https://docs.ollama.com/api/generate) reports cache reads inside the prompt total. Subtract them once. An older record with cached input and no explicit processed count retains its latency but contributes neither tokens nor time to prefill speed.
- Both timed speeds divide the sum of paired token counts by the sum of their durations. Newly imported Ollama and llama.cpp timings in API and local feeds, plus dedicated local vLLM timings, preserve fractional milliseconds. The [Model lab checks](docs/audit-lab.md) cover phase timings and stream eligibility. Older records retain millisecond precision. A recorded zero with no finer evidence supplies no rate. AgentMeter skips missing or nonpositive durations and rounds the final weighted rate to whole tok/s. Model histograms rank the individual rounded rates. **Mean reported speed** is the arithmetic mean of [LM Studio](https://lmstudio.ai/docs/developer/rest/chat) generation speeds. A runtime may report this rate without an evaluation duration.
- **First token**, **turn** and **total** timings can include network waits, tool calls and other delays. AgentMeter does not derive decode speed from them.

Use these from either CLI. The first command reads just one minute of the local index.

~~~sh
agentmeter tps --json
agentmeter models --json
agentmeter query --since 5h --by account-model --details --json
agentmeter query --since 7d --by model --metric decode-tps --json
~~~

Qt exposes the same profiles through `--json --by models`. For a narrow query use `--json --by models --filter NAME --minutes 15` with the dashboard running, or add `--scan`. This includes the current partial minute in totals. Observed rates use only complete minutes.

In model JSON, `observedOutput` has exclusive `until`, `from`, `lastMinuteTPS`, `peakMinuteTPS`, `averageTPS` and, when positive, `peakAt` in Unix seconds. `distributions` includes counts, token volume for size measures, reporting samples, units, exact extrema and upper-inclusive bin boundaries. Input ranges above 100k end at 128k, 200k, 256k, 512k and 1M. The final bin is open-ended. `p50Bin`, `p90Bin`, `p95Bin` and `p99Bin` use zero-based nearest-rank indices.

### Optional response metadata

Gemini counts tool results supplied back to the model as additional input. The `tool-prompt` field shows that portion of the total. Gemini thoughts contribute to output alongside candidate tokens. Grok Chat reasoning contributes separately only when the declared total confirms that split. In an OpenAI Responses record, output already includes reasoning and input already includes writes. Reads, writes, thinking, audio and prediction details are breakdowns of counted traffic. [Gemini token usage](https://ai.google.dev/api/generate-content) · [Grok Chat example](https://docs.grok.com/developers/advanced-api-usage/deferred-chat-completions) · [OpenAI prompt caching](https://developers.openai.com/api/docs/guides/prompt-caching).

Each reported stop reason counts once per usage record. The categories are normal completion, limit, tool handoff, safety stop, failure and other. For a multi-candidate response, the first choice or candidate supplies the outcome. Tool calls count explicit invocations across returned choices, excluding results. They measure requests, with no guarantee that the tool completed. Errors with no token record are outside this count. Tool counts, outcomes and timings add no tokens. Cost remains a text-rate estimate, excluding separate media and tool pricing.

For Claude Code, the first indexed usage for a message supplies the token charge. Later fragments with distinct tool IDs add calls to that message. Anonymous calls and conflicting usage updates may be incomplete. The native index stores numeric fingerprints for tool deduplication. Qt retains hashed IDs for the current scan period. They do not store tool arguments, response bodies, prompts or credentials. Coverage distinguishes explicit zero from missing data. Prior indexed records support size distributions and observed rates immediately. Fields absent from those records cannot be recovered from the index.

### Coverage and attribution

- The agent estimate combines running sessions, recent activity and nested CLI evidence. A child’s activity alone does not imply its parent is working too. Simultaneous updates in the same second can undercount quiet parents. A background command can be a job without being a separate agent.
- Both desktops attribute a recognized process to itself. With child tracking enabled, an unrecognized tool belongs to its nearest visible AI ancestor. The monitor and its helpers are excluded. A desktop opening a built-in runner can add CPU and memory without adding another estimated agent.
- **No AI detected** applies to a completed scan of supported processes for the reporting account. AgentMeter must find its own process and finish checking possible clients. Incomplete inventories, inaccessible candidates and uncertain process lifetimes leave the empty result unconfirmed. A different login or an unrecognized executable may still be doing work.
- Host available memory uses Linux `MemAvailable`, Windows available physical memory, or a macOS estimate of free plus inactive pages at the host page size. Mach already includes speculative pages in its free count. Some inactive pages need work before reuse, so the Mac estimate can exceed immediately usable memory. A failed reading or an estimate exceeding installed memory leaves the value unavailable.
- CPU and I/O deltas require matching executable names, PIDs and unrounded process starts. An inherited tool also needs the same owner and provider at both endpoints. A new process can supply memory before a second sample arrives. A missing or newer parent breaks the link. Raw starts use microseconds since the Unix epoch on macOS, clock ticks since boot on Linux and 100-nanosecond FILETIME units on Windows. Wall-clock comparisons use Unix seconds.
- Valid intervals span 0.1 through 95 seconds on the monotonic clock. A discrepancy over two seconds with wall time invalidates the interval. CPU is expressed as a share of machine capacity. If the sum exceeds 100% or exceeds measured system load by more than three percentage points, the local sample retains the measured value and sets `sampleSkew`. Check adjacent samples before interpreting that spike.
- Fleet totals use detailed tools once, falling back to provider totals on token-only hosts. They sum fresh hosts’ own local days. Overlapping mirrored logs on different machines can count twice. Partial hosts can have missing usage.
- Local runtime CPU seconds use measured intervals only. Older rollups without measured durations are excluded from this integral and flagged in the CLI.
- Log cursors check a bounded tail for changes on resume. Replacement records with new IDs enter history. Historical records remain in the index. Changes outside the checkpoint or with unchanged metadata may require a rescan.

## Investigating a spike

Both CLIs return `peakCPUSampleEnd` in `agentmeter impact --since 1h --json` when CPU was measured. Pass that Unix second to `agentmeter impact --at UNIX --json`. The selected rollup includes the peak, while the returned CPU percentage describes the interval mean. For a sample ending at second T and lasting N rounded seconds, the usage lookup spans [T+1−N, T+1). A gap produces an unavailable result. Records can arrive late or be written only at completion. Archived rollups omit process IDs. The [Storage report](docs/storage.md) retains a bounded ranking of writer groups for new samples.

`agentmeter impact --tree --pid 1234 --limit 50 --json` includes the selected process and visible descendants in parent-first order. Each row reports its own counters. The `matched` object totals the selected branch before the limit. Scope and provider filters apply before building the tree. A known AI ancestor can bridge an omitted wrapper. With child tracking off, only recognized processes appear. PID changes, missing permissions and short-lived jobs can leave gaps. See [live resource diagnostics](docs/diagnostics.md#live-resource-diagnostics) for coverage and output fields.

Fleet leaders compare fresh hosts only. CPU is a share of the individual host’s capacity. Memory accounting varies by OS, and Windows I/O includes transfers beyond disk. Zero is a measurement, but no host is named as a leader for a metric when all readings are zero or missing. Each reporting count shows how many fresh hosts supplied that metric. No additional network services or persistent process history are required.

### Storage and drive health

Open **Storage → Overview** or run `agentmeter storage --since 7d --json` for the previous 168 hours. **Storage → Live I/O** shows current rates. When an agent launches a shell that runs a compiler, the compiler can appear as a child writer. Child writes are already part of the AI total. Check the host and process coverage separately. Windows process transfers can include network traffic.

[Folder scans](docs/storage-folders.md) measure the space still allocated to files. [Drive health](docs/storage-health.md) reports available controller counters and device-wide endurance. The [foreground check](docs/storage-audit.md) compares a short workload against the strongest available OS evidence. No process ratio establishes a share of flash wear.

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
{"id":"g1","timestamp":"2026-12-23T15:00:02Z","model":"gemini","usageMetadata":{"promptTokenCount":41,"cachedContentTokenCount":30,"toolUsePromptTokenCount":9,"candidatesTokenCount":5,"thoughtsTokenCount":4,"totalTokenCount":59}}
~~~

Use final usage records. Omit streaming fragments and cumulative session totals. Each example has 20 fresh input tokens, 30 cache reads and 9 output tokens, for a total of 59. For Gemini, fresh input is `41 − 30 + 9 = 20` including tool results, and output is `5 + 4 = 9` including thoughts. OpenAI-compatible providers can expose distinct billing semantics. Confirm their usage schema before treating imported data as complete. Grok has a separate reader for local `updates.jsonl` turn completions. A supported coding client must emit usage logs for AgentMeter to count its responses.

## Provider research and limits

- [Claude status line](https://code.claude.com/docs/en/statusline), [cache durations](https://platform.claude.com/docs/en/build-with-claude/prompt-caching) and [optional telemetry](https://code.claude.com/docs/en/monitoring-usage). Context, turn timings, tool success and retries are useful separately. AgentMeter does not enable telemetry export or collect tool arguments.
- [Codex app-server](https://developers.openai.com/codex/app-server/) and [OpenAI accounting notes](https://github.com/openai/symphony/blob/main/elixir/docs/token_accounting.md). The reader uses response usage once, never sums overlapping thread or turn totals. Session context capacity is separate from token throughput.
- [Antigravity CLI](https://antigravity.google/docs/cli/commands/usage/) reports grouped quotas. Individual model token counts come from local metadata. A group percentage is not a model percentage. [Gemini API](https://ai.google.dev/api/generate-content) and [Gemini CLI telemetry](https://geminicli.com/docs/cli/telemetry/) are distinct sources.
- [Ollama](https://docs.ollama.com/api/generate), [DeepSeek](https://api-docs.deepseek.com/guides/kv_cache/), [Qwen](https://www.alibabacloud.com/help/en/model-studio/context-cache/) and [Grok](https://docs.x.ai/developers/rest-api-reference/inference/responses) describe distinct cache and generation fields. Do not infer costs or provider-wide account limits from a local log.

The dashboard and CLI label the previous 60 completed minutes as **Previous hour**. The JSON field keeps its original name `projectedHour` for compatibility. At time `n`, it sums recorded tokens in `[60 × floor(n/60) − 3,600, 60 × floor(n/60))`. It contains no prediction.

## Estimated active agents

For each tool, take the greater of two counts. One is busy sessions plus other sessions reporting within 60 seconds and subagents reporting within 60 seconds. The other is named AI commands launched by another recognized AI process, including launches through a shell. Add those per-tool estimates. This avoids adding a terminal twice just because it also produced a token log. Two-minute recent counts are shown separately. Stale busy signals, idle terminals, missed short jobs and multiple agents in one process can affect accuracy.

On Mac, direct child output descriptors tied to a live Claude session identify individual shell jobs. A shared output ID counts once. The bounded inspection reads no command arguments or output contents. Generic shells and compilers alone add no AI agents. Other platforms use session signals and executable ancestry. A sleeping CLI may count. Helpers and renderers are excluded from the nested command count. So are sessions the Claude desktop app opens itself, which stay running while idle.

## Estimated token cost

Select **API cost** to chart and rank, or **Cost** to see the components. The CLI includes `estimatedUSD`, `inputUSD`, `cachedUSD`, `writeUSD`, `outputUSD`, `pricedRecords` and `assumedRecords` in detailed queries. Use `agentmeter query --since month --by provider-model --metric api-microusd --details --json` to rank by price. The compact metric is in millionths of USD.

The [offline table](SharedCore/include/Pricing.h) uses standard text rates checked December 23, 2026 against [OpenAI](https://developers.openai.com/api/docs/pricing), [Anthropic](https://platform.claude.com/docs/en/about-claude/pricing), [Google](https://ai.google.dev/gemini-api/docs/pricing), [Grok](https://docs.x.ai/developers/models/grok-4.7) and [DeepSeek](https://api-docs.deepseek.com/quick_start/pricing). Prices follow the recorded event time. The engine checks [dated rate revisions](docs/finance.md#date-a-price-change) first, then undated local overrides, then the built-in catalog. An explicit unpriced revision leaves the estimate unknown. Where no historical rate was supplied, the built-in table and its dated schedules provide an estimate. The Claude 5.5 high-effort alias uses the base model rate.

Price the fresh input, cache reads, separately priced writes and output once each. Reported reasoning is already included in output. When reported, [OpenAI writes](https://developers.openai.com/api/docs/guides/prompt-caching) use the 30-minute or 12-hour rate and [Claude writes](https://platform.claude.com/docs/en/about-claude/pricing) use the five-minute or one-hour rate. Short retention is assumed for separately priced writes with missing duration. Explicitly conflicting cache counters leave the request unpriced. Long tiers use fresh plus cached input per record. DeepSeek uses the UTC weekday schedule without holiday adjustments. Records with retention or schedule assumptions increment assumedRecords. Combined requests can distort tiers. Unknown models and configured local runtimes have no price. A subtotal covers only priced records. An asterisk marks partial coverage. No priced records yields null. Prices exclude taxes, tools, storage, plan fees, discounts and routing premiums. API equivalents can differ substantially from bills. See the [cost equations and worked examples](docs/audit-costs.md).

### Override a rate

Use **Settings → API prices** on Mac or **Settings → Sources and pricing → API prices** in Qt. Enter USD per million tokens using a decimal point. Zero in Short write bills cache creation at the ordinary input rate. The long-input threshold counts cached and fresh input. Above that threshold the two multipliers apply to all input-side rates and output. Zero disables the tier. The −1 setting uses the DeepSeek schedule. For model-specific deals, use the model ID from a log. Custom rates apply on this machine across all accounts that report the same ID. No credentials are needed.

Both editors use `~/.agentmeter/prices.json` for undated overrides. Add effective dates in `~/.agentmeter/price-history.json`. Use `agentmeter prices --json` to inspect current rates, revision IDs and explicit exclusions. New CLI invocations load the updated files. Reopen long-running clients to reprice the current day and history together. The catalog covers 92 standard text-token entries including selected legacy models. Dated GPT and Claude snapshots inherit the base model rate when recognized. Gemini 3.6 and 3.8 Flash use the published promotion through December 31, 2026 UTC. Models without a distinct cache-read rate use the standard input price. Local edits override built-in schedules for the chosen ID. Prices for other modalities, region-specific services, tool calls, and nonstandard service tiers require other billing information and are excluded.

### Compare monthly costs and local alternatives

Open **Usage → Costs** or run `agentmeter finance --compact --json` to see monthly API equivalents, user-entered charges, recurring fees, projected usage cost and local operating estimates. These amounts can overlap. See [monthly costs](docs/finance.md) for coverage, allocations, alerts, forecasts, and electricity and hardware assumptions.

The [local AI comparison](Desktop/parity.md#verify-an-estimate) keeps three built-in Claude list prices independent of custom paid rates. `agentmeter savings --json` reports today, the last seven calendar days and all retained events. Each prompt above 100,000 input tokens including reads contributes to a separate long-prompt subset. The same Swift calculation supplies the desktop table, Fleet, phone and widget estimates. Use `savings --calendar --json` to query the widget periods. Widget weeks begin on Monday at local midnight and months on the first. Remote reporters apply their own local dates.

Without a fresh dashboard, the local command gives incremental import a one-second work budget. Inspect `partial`. Use `savings --scan` to finish a larger import or `savings --cached` for an archive-only query. `savings --fleet` reads cached remote reports without contacting peers. Only fresh hosts with complete local usage contribute to `reporting`. The `hosts` count includes all fresh remote hosts.

## Agent review

**Activity → Agents** defaults to busy or recently observed sessions (two minutes). Running requires a busy signal. Needs attention also includes recently quiet sessions. These stay outside active counts. Search by provider, model, session or child ID, or by job or PID where available. The native app also searches local session titles.

- A reported failure, block or length limit in the most recent 15 minutes qualifies. The count of reported stops indicates how much evidence is available. A missing stop gives no evidence of success.
- An ongoing busy signal for at least 15 minutes qualifies. A healthy build or a pending prompt can do this.
- Compare cache reads as a fraction of all input in adjacent 15-minute windows within a session. Require at least 10,000 input tokens in each, a decrease of at least 40 percentage points, and at least 10,000 more fresh input tokens. Model and workload changes can explain this. No cause is inferred.

Both desktops compare the last 900 seconds with the preceding 900 seconds, including observations from the previous day when the window crosses midnight. Filtering rows leaves machine estimates unchanged. Qt's older `--minutes` option restricts grouped token totals independently of review windows.

~~~sh
# Native
agentmeter agents --view attention --json
agentmeter agents --view running --filter codex
# Qt
agentmeter --json --by agents --view attention --compact
agentmeter --json --by agents --view running --filter codex
~~~

## Fleet history

The optional reporter flag `--history` includes a numeric series under `history` in each host's existing version 1 file. Full machine queries include it. Compact summaries exclude it. Each row holds Unix seconds, AI CPU in tenths of a percent, AI memory bytes, write bytes per second and local runtime CPU in tenths of a percent, in that order. A value of -1 means unavailable. The CPU denominator is that host's total logical processor capacity. Memory and I/O have the same platform limitations as the live report.

The sender keeps the latest sample per UTC minute from the current run, capped at 60 minutes. Reports remain limited to 16 KiB. Old samples drop first when space is tight. There is no backfill. Restarting the reporter clears the series. Stale reports can still show their last history. The series never contributes to the sum of live token usage.

## Additional usage formats

Use one dedicated JSONL feed per source. Each completed record needs a stable unique response ID, a model label and an ISO timestamp or Unix creation time. Add these in the exporter if the provider omits them. No browser, API key or provider account is needed to read the file.

- For [Cohere](https://docs.cohere.com/reference/chat), the reader counts `usage.tokens` and excludes `billed_units` from token volume.
- For [Amazon Bedrock](https://docs.aws.amazon.com/bedrock/latest/APIReference/API_runtime_TokenUsage.html), the reader accepts input, output and cache counters only when the reported total reconciles. Writes count within fresh input. Reads count once.
- For [llama.cpp](https://github.com/ggml-org/llama.cpp/blob/master/tools/server/README.md), add the final `timings` object to the usage response. Processed prompt tokens plus cache must agree with input. Predicted tokens must agree with output. Each speed uses the sum of timed tokens divided by the corresponding sum of durations, including fractional milliseconds where captured. Mismatched or absent timing does not supply a rate.

~~~json
{"id":"a","model":"command","created":1798000000,"usage":{"tokens":{"input_tokens":31,"output_tokens":3}}}
{"id":"b","model":"nova","created":1798000000,"usage":{"inputTokens":30,"outputTokens":5,"cacheReadInputTokens":20,"cacheWriteInputTokens":10,"totalTokens":65}}
{"id":"c","model":"local","created":1798000000,"usage":{"prompt_tokens":50,"completion_tokens":10},"timings":{"prompt_n":20,"cache_n":30,"prompt_ms":100,"predicted_n":10,"predicted_ms":200}}
~~~

The last example reports 60 total tokens, 200 processed prompt tokens per second and 50 generated tokens per second. The 30 cached tokens contribute zero to the prompt processing speed. If an explicit cache count disagrees with `timings.cache_n`, the conflicting timing cannot supply a prefill rate.

## Local AI laboratory

The **Local AI → Overview** speed table uses records newer than 900 seconds ago through the current sample. This rolling interval can cross midnight. Calendar-day totals still start at local midnight. `agentmeter tps` uses the last complete clock minute. For the same rolling selection as the table, use `agentmeter query --provider local --since 15m --by account-model --details --json` at the same time.

The [laboratory](docs/laboratory.md) supports exact per-request ranks, version comparisons and device sensors. `agentmeter lab --details --json` shows sample counts, sparse timeline bins and measured P50, P90, P95 and P99 values. A request with no measurement contributes no sample. An explicit zero contributes one. The lab separates failures, out-of-memory events and restarts from completed request timings. A device utilization reading, worker memory allocation or running process alone cannot establish inference.

## Power and energy

[Power measurement and coverage](docs/power.md) describes hardware sources, proportional attribution, the fallback curve and calibration. The reporting computer uses a qualifying system sensor or battery discharge where available. Otherwise system watts are modeled. Matched Mac CPU task energy replaces the corresponding modeled CPU portion when a direct host reading is available. See the [allocation proof](docs/audit-power.md) and [calculation errors](docs/audit-power-errors.md). AI-related watts always use an estimate of on-device work. The AI share includes local runtimes, other AI clients and linked child processes. Power on the provider’s servers is outside that scope. A watt-hour adds one watt for one hour of observed work. Historical energy excludes unobserved time.

[Plan forecasts](docs/plan-forecasts.md) use percentage changes in an account’s own allowance. [Activity day history](docs/day-history.md) uses recorded token counts. A provider can change an allowance without any token activity on this computer.
