# Desktop measurement parity

[measurement_parity.py](measurement_parity.py) tests one or more built AgentMeter CLIs. It uses only the Python standard library and the public executable boundary. Each host gets a new temporary home and an empty `.agentmeter-test` marker. The script requires `index status --json` to confirm a fresh test profile before writing synthetic logs. It imports twice, checks for duplicates and removes the profile when the test ends.

## Run the checks

Use Python 3.9 or later with assertions enabled. Run from the repository root. Choose the executable paths for the builds under test. Multiple hosts import their own copies of the same records, so a successful first import cannot mask a reader difference in a second host.

```sh
python3 Tests/measurement_parity.py .build/release/agentmeter
python3 Tests/measurement_parity.py .build/release/agentmeter build-desktop/agentmeter
```

On Windows, pass the console executable with its installed runtime files alongside it.

```powershell
python Tests/measurement_parity.py build-desktop/Release/agentmeter.exe
```

The last line gives a `measurement-sha256` digest. To compare runners on different operating systems, pass the same expected digest to each invocation. The reference below was produced by the native Swift CLI on macOS.

```sh
python3 Tests/measurement_parity.py --expect-digest e948d45b766f4bd0869f1f4846492f224f89a2e1927b7568597780a655d964c6 build-desktop/agentmeter
```

The digest includes selected values, reporting counts, coverage states, prior values, changes, heatmap cells, minute series, histogram bins, lab measurements, incident evidence and cost totals. It sorts keys and normalizes whole-number JSON values. Import clocks, temporary paths, human-readable dates, localized formatting and process IDs stay out of the digest. Each run checks the display values and exported files separately. Investigate an unexpected change against the fixture and [measurement definitions](../METRICS.md) before updating the reference.

## What the fixture proves

The fixture supplies 60 unique records and a duplicate helper response across Claude Code, Codex and local usage formats. It includes an explicitly free model, a custom price schedule, unknown pricing, reported zeros, missing counters, a mixed-model session and two prompts on opposite sides of the long-input threshold. The selected period begins at 12:47:11 UTC on January 14, 2025 and ends just before 13:02:11. A record at the lower bound counts. A record at the upper bound and an in-range model outside the filter do not. The eight matching models contribute **28 records and 254,522 tokens**. The preceding 15 minutes contribute **30,707 tokens**. Each interval includes one Gemini response with nine additional tool-result input tokens.

| Surface | Checks |
|---|---|
| Analytics | All 54 local measurements, including the 53 published by `help --json` and observed span. The independent Python ledger calculates the expected value, denominator, coverage state and signed change for the overall result, each model and both weekday/hour cells. Changing the supported metric list requires a corresponding expectation. |
| Desktop display and export | The exact `analytics workspace` data used by SwiftUI and Qt, including displayed cards, rows, reporting counts, partial markers, missing values and timing ranges. The chart’s replay arguments reproduce its masked JSON and CSV. The test checks filter boundaries, per-row columns and private identifier removal. |
| Queries and model profiles | Every canonical query metric by model and minute, 13 model distribution dimensions, P50/P90/P95/P99 containing bins, token volume, complete-minute output rates and eight comparison measures with separate sample counts. Observed span comes from the first and last timestamps. |
| Model lab | The 15 measurements in the desktop guide, exact nearest-rank percentiles, measured counts, timed tokens and durations, weighted rates and sparse timeline values. The workload includes two requests sharing a bin, zero queue and load times, fractional LM Studio rates and vLLM’s intervals after the first output token. |
| Incidents | Six replayed findings for repeated failures, repeated blocks, higher token volume, cache decline, estimated cost growth and matched decode slowdown. The test checks sample sizes, confidence text, displayed observations, earlier readings and bar fractions. Replay must expose no mutation action. |
| Costs | The closed January ledger reconciles with a query over the same month. The test checks priced, unpriced and local record counts, price components, model rows, entered charges, monthly fees and the separate lower bound for partially measured local costs. |

## Evidence boundaries

This is a black-box test of CLI responses and the shared data behind desktop views. It uses fixed historical periods. The today-only `models` shortcut cannot select this interval, so the test uses `query --by model --details`. It never samples hardware, runs inference, opens a window, contacts a Fleet peer or calls a provider.

Rendered widgets, layout, focus and pointer behavior need separate checks such as [Qt panel tests](PanelTests.cpp), [SwiftUI previews](PanelPreviews.swift) and [Windows desktop verification](../Desktop/windows-verification.md). [Analytics drill-down tests](analytics_parity.py) exercise row navigation. [Fleet detail tests](Portable/AnalyticsFleetTests.swift) cover authorization and reconnection. A matching digest does not establish live quota freshness, physical counter accuracy, package signatures or installation behavior.
