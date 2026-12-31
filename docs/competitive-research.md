# What should an AI task manager make easier?

Review dated December 31, 2026 · [Measurement audit](measurement-audit.md) · [Roadmap](../ROADMAP.md) · [Earlier community research](usage-research-0.9.md)

A build can consume little of a subscription and still write a terabyte. A quiet machine can still be minutes away from a quota reset. A useful monitor should explain both observations, say how much evidence it has and let the user make a decision on the computer doing the work.

## How we compared

We started with [Usage, Cost & Quota Monitors in Awesome Agent Clients](https://github.com/arach/awesome-agent-clients/blob/e23cc684547c0311d244d24e2ded2032ff3621d6/README.md#usage-cost--quota-monitors). We sampled tools with different approaches and added specialist tools outside the list. The linked reviews cover 13 published versions and two source-only examples. They record versioned source, release evidence and the tests a competing implementation should pass. Our [starting point](https://github.com/Kit3713/AgentMeter/commit/9a402a340efff5746978294e6027a161ba536e0b) predates the changes below.

The comparison concerns specific workflows. We did not run a controlled speed or accuracy contest, examine private bills or establish market share. Issue reports identify individual problems. Stars and download counts do not establish correctness. A feature missing from this sample may exist elsewhere.

| Decision | Useful precedent | What AgentMeter should demonstrate |
|---|---|---|
| Will this job finish before a limit? | [CodexBar’s historical curves, ClaudeBar’s reset gap and three other approaches](competitive-quotas.md) | Explain the earliest constraint, an earlier recent-pace warning and a clock-time gap. Clear it after a reset or loss of fresh evidence. |
| Can I trust my first token and cost report? | [ccusage’s mirror fixture, Token Monitor’s onboarding and CodeBurn’s billing filters](competitive-usage.md) | Explain imports still in progress, excluded copies, billing evidence and unassigned costs. Never present an API price as the user's bill. |
| Which project consumed the work? | [Splitrail’s worktree grouping](competitive-usage.md) | Distinguish repositories with the same name. Show unassigned records. Keep device paths off the wire. |
| Which agent left the machine busy? | [agtop’s session evidence and the listener views in abtop and cctop](competitive-host.md) | Follow a spike to an observed process lifetime. Explain the difference between a live branch and a helper that outlived the parent. |
| Can I recover space without losing work? | [Agentinel’s cache and model categories](competitive-host.md) | Rank retained growth separately from bytes written. Explain the cost of rebuilding or downloading before suggesting a change. |
| Is this local model more efficient? | [AIPerf’s energy comparisons](competitive-host.md) | Compare eligible output and energy from the same work. Show the denominator and separate profiling, request and whole-machine scopes. |

## Which changes made it into 0.9.3?

- **Allowance before reset.** A remaining balance of 15.49% used to trip a 15% alert. We now test the original value. When a plan may run out in 30 minutes and reset in 50, the new [plan detail](plan-forecasts.md) shows the 20-minute gap. The [tests](../Tests/Portable/QuotaPatternTests.swift) distinguish tie, expiry and conflicting evidence. The provider may still change the window.
- **Local model energy.** [Model lab](laboratory.md) shows output tokens per joule where request-level evidence permits a calculation. For example, 1,000 tokens over 0.05 Wh gives 1,000 / 180 ≈ 5.56 output tokens/J. The [replay](../Tests/lab_accuracy.py) also includes requests that cannot supply a pair. Failures can still consume energy. The host power estimate is never the denominator.
- **Prove what changed.** The [first two commands](installation.md#try-a-reading-without-a-background-collector) need no background collector. The [storage replay](../Tests/storage.py) verifies that the headline follows two different toolchains for the same 98% share of writes. The [usage ledger](../Tests/protocol_ledger.py) independently reconciles record and token totals. These checks cover named fixtures. They do not prove every possible mirror is recognized.

## Where to focus next

1. **Make the first total auditable.** Show accepted, duplicated, unreadable and pending inputs together. The test case with one verified mirror should total 127 inputs. Make it an independent account and expect 227. Show which portion of a mixed session has billing evidence. [Fixtures and decision rules](competitive-usage.md)
2. **Follow a helper after its parent exits.** Preserve the last proven link briefly, stop charging the old session and never transfer history across process ID reuse. A directory match alone cannot justify a new link. [Resource scenarios](competitive-host.md)
3. **Explain growing folders.** Separate overwrites, replaceable caches, model downloads and possible original work. A 10 GB overwrite with no growth should rank below a 4 GB new model in a space report. Keep the last complete baseline through an incomplete scan. [Proposed storage test](competitive-host.md#2-explain-the-cost-of-removing-growing-files)
4. **Plan longer jobs.** Test a sustainable 24-hour budget and opt-in warnings when recent use is faster than the usual weekday profile. Require held-out results and enough cycles before claiming a probability. [Quota scenarios](competitive-quotas.md#three-priorities-to-test)

These are research priorities. Each proposed calculation needs an independent expected answer, matching local and authorized headless results, a visible machine and source, and tests for missing, stale, legacy and revoked data. A monitor may point out a problem without taking action. Device changes require a separate review and permission.

[Suggest a reproducible case](https://github.com/Kit3713/AgentMeter/issues/new?template=measurement.md) or [compare workflows](https://github.com/Kit3713/AgentMeter/discussions) using invented records. Leave account identities, prompts, local paths and private logs out of public reports.
