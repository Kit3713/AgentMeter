# Cost and savings calculations

Reviewed for AgentMeter 0.9.3 on December 31, 2026. The examples use synthetic records. The calculations prove what follows from the recorded counts, configured prices and coverage. A provider invoice can also include discounts, taxes, nonstandard service tiers, media, storage and tool fees. Only the entered billing ledger represents charges supplied by the user.

## One request at a time

The [price catalog](../src/Engine/FinancePriceBook.swift) chooses the rate at the event timestamp. A dated revision for the exact model takes precedence over one for its recognized family. An explicit exclusion leaves the request unpriced. A reset exposes the next applicable rate. Undated overrides precede the [bundled table](../SharedCore/include/Pricing.h). The editors show the current built-in rates when no undated override exists. Dated revisions remain separate.

Use these quantities for one record.

| Symbol | Meaning |
| --- | --- |
| F | Fresh input, including cache writes |
| R | Cached input read |
| W | Total writes inside F |
| L | Writes with extended retention |
| S | Short-rate writes, W − L |
| O | Output, including any reasoning already counted |
| i, r, s, l, o | Ordinary input, read, short write, extended write and output rates in USD per million tokens |
| a, b | Input-side and output multipliers for this request |

The request must satisfy `0 ≤ L ≤ W ≤ F` and nonnegative counts. Reported short writes cannot exceed `W − L`. A zero short-write tariff means ordinary input pricing for all writes, so use `W = S = L = 0` in the price equation. Missing duration on separately priced writes uses the short rate and marks an assumption. Conflicting cache counts marked by the reader make the event unpriced. A missing counter on a legacy record retains its recorded split, with the usual coverage limitation.

1. Select a prompt tier using `F + R` before grouping requests. An input exactly at the threshold stays in the lower tier. When the selected model uses an hourly schedule, the event timestamp determines its tier instead.
2. Ordinary input, reads and the two write categories sum to `(F − W) + R + S + L = F + R`. Every input token receives exactly one price.
3. The API equivalent in USD is `[a × ((F − W)i + Rr + Ss + Ll) + b × Oo] / 1,000,000`.
4. An all-fresh comparison has the same input size and output. Its equivalent is `[a × (F + R)i + b × Oo] / 1,000,000`. Subtraction cancels ordinary input and output, leaving the **cache effect** `a × [R(i − r) + S(i − s) + L(i − l)] / 1,000,000`. A negative result means writing the cache cost more than reads saved. Computing this expression directly preserves a small effect even beside a large output charge.

### Independent example

A response reports 12,000 input tokens including 4,000 reads, 3,000 short writes and 4,000 extended writes. This leaves 1,000 ordinary input tokens. The 500 output tokens already include 200 reasoning tokens. At a synthetic tariff of 1, 0.10, 1.25, 2.50 and 4 dollars per million, the component prices are as follows.

| Component | Calculation in millionths of USD | USD |
| --- | ---: | ---: |
| Ordinary input | 1,000 × 1 | 0.001000 |
| Reads | 4,000 × 0.10 | 0.000400 |
| Short writes | 3,000 × 1.25 | 0.003750 |
| Extended writes | 4,000 × 2.50 | 0.010000 |
| Output | 500 × 4 | 0.002000 |
| Total | 17,150 | 0.017150 |
| All fresh | 12,000 × 1 + 500 × 4 | 0.014000 |
| Cache effect | 14,000 − 17,150 | −0.003150 |

At 272,001 total input tokens with the same reads, writes and output, doubling input-side rates and multiplying the output rate by 1.5 yields `[2 × (261001 + 400 + 3750 + 10000) + 1.5 × 500 × 4] / 1,000,000 = 0.553302` USD. Combining two small requests and applying the tier once to their sum could produce a different, incorrect result.

### Publisher checks

The bundled table is a December 23, 2026 snapshot. These targeted checks on December 31 cover the equations above and the scenarios below. They do not verify every historical alias or reconstruct previous vendor invoices.

- OpenAI separates billed reads, 30-minute writes and 12-hour writes. For GPT-6.3 Astra the example above costs `0.008 + 0.0016 + 0.030 + 0.080 + 0.020 = 0.1396` USD at the standard short tier. The all-fresh price is 0.116 USD, giving an effect of −0.0236 USD. [Prompt caching](https://developers.openai.com/api/docs/guides/prompt-caching) and [API rates and long-context thresholds](https://developers.openai.com/api/docs/pricing)
- For Claude Opus 5.6, the same two write quantities at five minutes and one hour cost `(3000 × 5 + 4000 × 8) / 1,000,000 = 0.047` USD. [Claude pricing](https://platform.claude.com/docs/en/about-claude/pricing)
- Gemini 3.6 and 3.8 Flash use standard text input, cached input and output rates of 0.75, 0.075 and 3.75 through December 31, then 1.50, 0.15 and 7.50 beginning January 1, 2027. AgentMeter uses midnight UTC, Unix second 1,798,761,600, for this date boundary. [Google AI Studio pricing](https://aistudio.google.com/docs/pricing)
- Grok 4.7 uses 2, 0.50 and 6 for input, cached input and output. [Grok 4.7](https://docs.grok.com/developers/models/grok-4.7)
- DeepSeek's weekday peak periods are 01:00–04:00 and 06:00–10:00 UTC, with each end excluded. The catalog doubles off-peak rates during those intervals. It lacks the Chinese public holiday calendar, so each scheduled quote is flagged as an assumption. [DeepSeek pricing](https://api-docs.deepseek.com/quick_start/pricing/)

## Monthly costs and subscriptions

The [monthly report](../src/Engine/FinanceReport.swift) uses the reporting computer’s calendar. The interval includes local month start and excludes the earlier of next month start and the second after the observation. A record belongs to one enabled profile and one group per selected breakdown. The sum of visible rows and `other` equals the overall counts and unrounded component sums. Local runtime records contribute tokens and records separately from paid API pricing, even with a matching cloud model name.

Pricing coverage is `100 × priced records / nonlocal records` when the denominator is positive. With no priced records, the estimate and cache effect are unknown. Unmatched models and records with contradictory evidence stay in the coverage counts. An API forecast requires complete pricing and no known archive gap.

| Quantity | Equation and interpretation |
| --- | --- |
| Entered charges | Sum signed ledger cents for the month and divide once by 100. A 1,400-cent charge and a 150-cent credit total 12.50 USD. |
| Subscription | Sum each applicable plan’s monthly fee once. Plans can cover several linked accounts. |
| Effective plan rate | Divide the full monthly fee by recorded requests, or multiply it by one million and divide by recorded tokens. A zero denominator yields an unknown rate. |
| API equivalent | Sum quoted records only. The count of priced requests shows whether this comparison covers the entire plan. |

For a 20 USD plan with two records and 13,000 tokens, the rates are 10 USD per record and approximately 1,538.461538462 USD per million tokens. If only the Astra example above has valid pricing, its 0.1396 USD is a partial API comparison. Adding that estimate, the 20 USD fee and the 12.50 USD entered charges would risk counting the same work multiple times. Provider quota percentages and renewal times come from separate readings.

## Savings scenarios

The [savings calculator](../src/Engine/Savings.swift) asks what the same local token mix would cost at **each** built-in Claude list price. Each scenario assumes one request per recorded prompt and ordinary input pricing for writes. The scenarios exclude hardware and electricity. The prices describe hypothetical API use, with no guarantee of equivalent output quality or realized savings.

For a token category with total count `T`, count `H` belonging to prompts over 100,000 input tokens, rate `r` and multiplier `m`, the price is `[(T − H)r + Hmr] / 1,000,000`. Expanding gives `[T + H(m − 1)]r / 1,000,000`. This proves that preserving the long-prompt subset is sufficient for this particular two-tier calculation. Grouped totals alone would lose the tier evidence.

Each larger reporting period contains the smaller one. Subtracting their counters must leave a possible disjoint set of requests. For every added group the long input tokens, including reads, must total at least 100,001 times its long request count. The remaining input is at most 100,000 times its regular request count. If either class has zero requests it must contain zero input and output tokens. Both shared and scoped Fleet reports use integer division to check the bounds without overflowing a product. Week and month can contain each other in either order, depending on which started first.

Consider two local prompts with 90,000 fresh tokens and 1,000 output tokens each. They have 10,000 and 10,001 cached tokens respectively. At Haiku 5.5 list rates the first costs `(9000 + 100 + 500) / 1,000,000 = 0.0096` USD. The second costs `5 × (9000 + 100.01 + 500) / 1,000,000 = 0.04800005` USD. Their total is 0.05760005 USD. The [Claude price table](https://platform.claude.com/docs/en/about-claude/pricing) supplies the tier and rates.

## Energy, hardware and budgets

Finance selects **one** monthly local-AI energy source. Entered kWh takes priority, including an explicit zero. Otherwise complete recorded request Wh, including recorded energy on failures, is divided by 1,000. Incomplete request Wh can establish a measured minimum. Only when both are absent can complete runtime samples supply an estimated local share. Partial modeled energy remains a separate estimate. Adding any two of these sources risks double-counting. A system sensor measures the computer within its hardware scope. Estimating the local AI share still requires attribution.

- Electricity in USD equals attributed kWh times configured USD per kWh.
- During the hardware allocation interval, amortization equals `purchase cents / 100 / months × allocation percent / 100 × elapsed-month fraction`. The fraction uses actual elapsed seconds divided by the duration of the local calendar month. Fully amortized hardware contributes zero. Missing hardware terms leave the full operating total unknown.
- Operating cost equals electricity plus amortization when both are known. A complete alternative API quote minus comparable operating cost is the hypothetical difference. Missing history suppresses that difference.
- Forecasts use 3 to 14 consecutive previous days ending yesterday. Every day must contain the appropriate observations. The elapsed seconds account for daylight saving changes. A day without records cannot establish zero activity. A single meter balance or a modeled runtime estimate alone supplies no rate.

Three prior days of 1,000 Wh each over 72 hours give 3 kWh used and a rate of 1 kWh per 24 hours. With 0.25 USD/kWh electricity, the energy cost is 0.75 USD. A 120 USD purchase spread over 12 months at 40% allocation adds 4 USD per full month. Halfway through that month, the operating cost is 2.75 USD. A 5 kWh budget leaves 2 kWh. Continued consumption at the observed rate reaches it in 172,800 seconds if enough time remains. When a spring clock change makes those three dates 71 hours long, the daily rate is `3 × 24 / 71` kWh.

For used quantity `U`, positive limit `B`, remaining seconds `D` and rate `r`, the projected amount is `P = U + rD`. The remaining allowance is `max(0, B − U)`. Divide this allowance by `D` and multiply by 86,400 for an allowance per remaining 24 hours when `D > 0`. An operating projection also adds the rest of the monthly hardware allocation. For `U < B ≤ P`, solving the linear path for the first whole second at the limit gives `ceil(D × (B − U) / (P − U))` seconds after the report cutoff. Known use at or above the limit takes precedence over forecasts. With no remaining seconds there is no projection.

At the default 80% warning boundary, 0.08 kWh against 0.10 kWh must warn. At 0.70 USD/kWh the bill is 0.056 USD, also exactly 80% of 0.07 USD. The comparison tolerates two units in the last binary place of the warning threshold. An amount of 0.079999 kWh remains below both warnings.

## Precision, evidence and verification

Request counts, signed billing cents and Unix seconds use integers. API prices, attributed energy and rates use binary floating point. Finance JSON rounds monetary values and energy quantities to nine decimal places. Separate rounding of components and totals can differ by a few last places. Extremely large accumulated sums can lose smaller increments. The CLI's microdollar metric and the dashboard currency labels have their own display precision. Preserve raw counts and the applicable rate revision when reconciling a bill.

The [audit tests](../Tests/Portable/FinanceAuditTests.swift) exercise the hand calculations, unknowns, dated prices and local versus permissioned Fleet results. [Finance tests](../Tests/Portable/FinanceTests.swift), [energy tests](../Tests/Portable/FinanceEnergyTests.swift) and [savings tests](../Tests/Portable/SavingsTests.swift) cover archive boundaries, credits, date changes, partial coverage, conflicting evidence and stale hosts. An older reporter can omit newer detail. The viewer cannot fill missing fields from another machine. See [monthly costs](finance.md) and [managed finance](managed-finance.md) for the supported controls.

The [independent price check](../Tests/price_oracle.py) reads the published table in this repository as decimal literals and uses 50-digit precision. It subtracts two complete invoice estimates to check the signed effect against the implementation's direct formula. A fixed seed of 9231 generates 300 cases per model, including prompt boundaries, read and write splits, the scheduled weekday hours and the UTC year change. On the reviewed table the 27,600 cases over 92 models had a maximum absolute component error of `1.7 × 10⁻¹⁴` USD, below the `10⁻¹¹` USD failure threshold. This finite test checks arithmetic against the supplied rate data. It cannot establish that an external vendor charged a particular price.

Run from the repository root on Linux or macOS with Python 3.9 or newer and a C11 compiler.

```sh
python3 -B Tests/price_oracle.py
swift test --filter FinanceAuditTests
```

## Independent invoice and rounding replay

The [CLI replay](../Tests/protocol_ledger.py) supplies an external synthetic tariff and raw responses. It calculates reference charges with 50-digit decimal arithmetic and compares the [event-time prices](../src/Engine/FinancePriceBook.swift), compact rankings and closed-month Finance total. This complements the C catalog check above by including import, archive replay, dated revisions and reporting.

[Bedrock](https://docs.aws.amazon.com/bedrock/latest/userguide/prompt-caching.html) groups cache creation by lifetime. For a synthetic tariff of 2 USD per million ordinary input tokens, 0.50 for reads, 3 for five-minute writes, 8 for one-hour writes and 4 for output, one reference request costs

```
(20 × 2 + 10 × 0.5 + 5 × 3 + 15 × 8 + 10 × 4) / 1,000,000 = 0.000220 USD
```

The previous calculation treated all 20 writes as short-lived and gave 0.000145 USD. The difference was 75 microdollars. Missing retention details still require an explicit assumption when writes are priced separately. Inconsistent detail prevents an estimate. A valid base count can survive a pricing conflict.

Six 1,000-token prompts before and at three successive price changes cost 0.002, 0.007, 0.007, unknown, unknown and 0.002 USD. Their priced subtotal is 0.018 USD with four of six priced. The [boundary tests](../Tests/Portable/ProtocolLedgerTests.swift) also cover dated model families, exact snapshots, exclusions and resets.

| Error domain on the synthetic ledger | First 0.9.3 development build | Corrected build |
|---|---:|---:|
| Monthly estimate against 0.022211 USD | 0.022061 USD | 0.022211 USD |
| Maximum absolute dollar error across published values | 0.000150 USD | 0.0000000001 USD |
| Maximum absolute ranking error | 75 microdollars | 0 |
| Incorrect half ties among 70 single-response groups | 17 | 0 |
| Incorrect half ties among 27 multi-size groups | 12 | 0 |

The two deliberate near-ties are 7.4999 and 7.5001 microdollars. Both display as 0.000007500 USD at nine decimal places. Their integer ranks remain 7 and 8. The script allows half a nanodollar for a nine-decimal amount and requires the exact expected integer for each rank. These limits describe the display and the tested inputs. They do not establish an invoice tolerance for a provider.

### Why addition matters

At 0.50 USD per million input tokens, 15 tokens cost exactly 7.5 microdollars. In binary arithmetic the per-million conversion can place this amount one representable value below the tie. The [compact conversion](../src/Query.swift) treats that particular predecessor as a tie only if the floating-point step is at most 0.0005 microdollars. The bound equals half a displayed nanodollar. A true price within this single step is indistinguishable from a conversion error by this rule. The dollar fields are calculated independently of the integer conversion. See Swift’s [next representable value](https://developer.apple.com/documentation/swift/double/nextup) and [unit in the last place](https://developer.apple.com/documentation/swift/double/ulp).

The separate addition test imports 24,455 one-token responses into 27 groups of 1 through 5,001 responses. For each odd group size `n` the expected rank is `(n + 1) / 2`. Correcting the final conversion alone still missed 11 ties. For example, 2,327 responses gave 1,163 instead of 1,164 microdollars. Each Swift cost component now retains the low-order error of addition and folds it into subsequent subtotals, following [Neumaier’s compensated summation](https://doi.org/10.1002/zamm.19740540106). The [Swift fixture](../Tests/Portable/ProtocolLedgerTests.swift) compares ranks before and after encoding each group and checks the same seven serialized fields. Only the corrected components are stored. The running correction is temporary. Combining the groups gives 12,228 microdollars for 0.0122275 USD. Summing individually rounded charges would instead give 24,455 microdollars.

The [Qt minute combiner](../Desktop/meter.cpp) applies the same correction when it assembles dashboard groups. The [Qt fixture](../Desktop/resource_tests.cpp) assigns one half-microdollar charge to each of 2,327 distinct minutes. A standalone Qt 6.11.2 check measured 1,164 microdollars for all minutes. Excluding just the first minute gave 1,163. Selecting only the first 41 gave 21. Recombining the unrounded subtotals for the first 41 and the remaining 2,286 minutes returned 1,164.

To isolate the addition step, keep the same revised Swift integer conversion and compare the two Qt combiners. After each addition from 1 through 5,001 charges, the expected rank is the integer quotient `(n + 1) / 2`. The earlier combiner missed 740 of those 5,001 values by one microdollar. The compensated combiner matched all 5,001. Run the `agent-policy` CTest in a Qt test build to check the revised behavior.

The numerical results cover the specified local CLI fixtures and Qt aggregation check. Older archived token splits, incomplete feeds, contracts, rebates and non-token charges can change a real comparison by far more than numerical rounding. No provider account or bill was queried.
