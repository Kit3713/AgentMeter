# What people need to know before starting another AI task

Research for AgentMeter 0.9.0 · December 30, 2026 UTC

## Finding

The most useful question before starting another build is “Which allowance will interrupt this work first, and what can I change?” After an unexpected jump, it becomes “What ran between those readings?” For people supervising several machines, it is “Which one is waiting on me, and what else is using it?”

The clearest product opportunity is to answer these questions from the same machine and time period, with a visible distinction between what a provider reports, what the OS measures and what AgentMeter estimates. The hypothesis still needs testing with users.

## Method and limits

This is a qualitative review of public reports, replies, project documentation and tools proposed by users. It includes developer support forums, GitHub issues and discussions, Reddit, Hacker News, DEV Community and tool documentation. X search returned summaries without enough primary material to verify specific posts. No X anecdotes were counted. Listings and launch posts illustrate available alternatives. Reports of broken behavior describe an individual experience at the time and cannot establish today's platform behavior, prevalence, vendor intent or a cause for a bill.

The review grouped repeated examples of the same decision. A remedy qualifies for AgentMeter when a user can get a more specific answer with less investigation, less private information leaving their machine or clearer evidence. The comparisons below define the test for that improvement. They do not claim that every competing product lacks the feature.

## 1. Plan time, overlapping limits and a useful budget

A Codex user saw a positive short-window balance even after the weekly limit ran out. A Google forum exchange describes the same confusion around two windows. A Cursor user needed several screens to understand a model-specific limit. [OpenAI community](https://community.openai.com/t/codex-usage-ui-is-misleading-when-weekly-reaches-0-but-5h-still-shows-remaining-quota/1404599) · [Google AI Developers](https://discuss.ai.google.dev/t/quota-consumes-at-the-same-speed-on-weekly-quota-and-5-hour-quota/203656) · [Cursor feedback](https://forum.cursor.com/t/the-corner-usage-ring-should-show-of-quota-for-my-current-agent-model/159409)

People use status commands, menu-bar percentages and live burn monitors. A developer built CodexBuddy to compare exhaustion with reset. CodexBar users ask for a sustainable reserve and the percentage used today. ccusage documents projected block usage and its assumed limit. [Reddit status workflow](https://www.reddit.com/r/codex/comments/1tn6pe9) · [CodexBuddy on DEV](https://dev.to/duoduocat/i-built-a-mac-menu-bar-app-to-tell-when-my-codex-quota-might-run-out-3h54) · [Pace reserve](https://github.com/steipete/CodexBar/issues/2842) · [Daily allowance change](https://github.com/steipete/CodexBar/issues/3520) · [ccusage blocks](https://ccusage.com/guide/blocks-reports)

**What to improve.** Put both windows on the individual account page. Preserve each measured percentage. Identify the first credible constraint and show its reset separately. Give the user a way to judge whether the current pace is sustainable. Base the estimate on observed changes in quota. Never turn a token count into an invented subscription limit. Preserve small changes and show the time span of actual observations.

**Acceptance check.** A weekly window at zero must remain obvious beside a usable-looking five-hour balance. Five-hour and weekly rates must use independent observations from one account and reset cycle. No estimate may survive a reset, a stale reading or a conflicting account. A weekly-only account cannot acquire a five-hour cap.

The [irregular schedule trial](../Tests/Portable/ForecastScheduleTests.swift) exposed a second risk. A familiar day off may turn into a long shift. When recent pace points to an earlier limit, the plan now shows which window could intervene and when. [How to compare the estimates](plan-forecasts.md)

## 2. A quota jump without an explanation

One Codex user tried to reconcile credit loss across clients. Another could see a percentage but wanted the token total for the task. A Cursor discussion asks what model, context and tools changed during a spike. A developer behind CodeBurn wanted a finer breakdown than the daily model view. [Credit attribution discussion](https://community.openai.com/t/unexpected-codex-usage-attribution-500-credits-consumed-in-less-than-1-hour/1379100) · [OpenAI token question](https://community.openai.com/t/how-to-see-the-number-of-tokens-used-in-the-codex-app/1381131) · [Cursor spike report](https://forum.cursor.com/t/cursor-usage-spikes-are-becoming-impossible-to-explain/161244) · [CodeBurn discussion](https://news.ycombinator.com/item?id=47759035)

People compare provider dashboards, usage exports and local session logs by hand. These sources use different units and time periods. A token-heavy interval can coincide with a quota jump and still leave the actual billing cause unknown.

**What to improve.** Start with two observations of the same window. Report the change in percentage points and the elapsed time. Look up the matching local activity and show which sessions or models contributed the most recorded input, cache reads and output. Surface missing coverage and activity from other clients that this computer cannot see. Keep counts of overlapping parents and children separate. An anonymous view should be useful for explaining a problem without pasting a transcript into a support ticket.

**Acceptance check.** The count excludes earlier work and covers each stored response once. An interval with a real allowance change and no matching local events stays unexplained. A contributor ranking never assigns a credit price or a share of the provider limit to an individual response.

## 3. Finding a blocked agent without an alert storm

Users running many terminals described returning to idle tasks long after they asked for a decision. One had already added a monitor. Others built hooks, separate sounds or tab indicators. Hook execution and repeated notifications have their own costs. [Parallel sessions](https://www.reddit.com/r/ClaudeCode/comments/1qxdmcw/no_notification_when_a_claude_code_session_is/) · [Using a monitor with Warp](https://www.reddit.com/r/ClaudeCode/comments/1ytdicx/how_do_you_handle_multiple_claude_code_sessions/) · [Cursor workaround](https://forum.cursor.com/t/os-notifications-for-cli-claude-code-parity/155106) · [Hacker News on agent teams](https://news.ycombinator.com/item?id=47602986)

Reports include repeated questions after switching threads, idle reminders while other workers were active and a mobile task with no visible way to find its pending request. [Codex thread switching](https://github.com/openai/codex/issues/68835) · [Claude Code background workers](https://github.com/anthropics/claude-code/issues/93672) · [GitHub Community](https://github.com/orgs/community/discussions/213399)

**What to improve.** Give each machine a quiet, current count of verified outstanding waits. Show the age and which machine or tool needs attention. Keep these separate from quiet processes, recent work and generic slowdowns. Make the next click lead toward the relevant activity. A dashboard is useful even where sound alerts or opening another app are inappropriate.

**Acceptance check.** A machine without fresh evidence does not contribute to a current count. A resumed task clears. A repeated snapshot cannot multiply a wait. Sharing excludes prompt text, command lines and session identifiers. AgentMeter must never take the user's decision on their behalf.

## 4. Disk growth that survives project cleanup

Developers reported large checkpoint objects in Git storage and a growing editor database outside the project tree. Suggestions include manual inspection, caps and deletion. A broad cleanup risks losing useful history. [Codex object growth](https://github.com/openai/codex/issues/29388) · [Storage controls request](https://github.com/openai/codex/issues/51361) · [Cursor database report](https://forum.cursor.com/t/add-storage-caps-for-cursors-chat-agent-database/176074)

**What to improve.** Make retained data in checkouts, caches and editor databases discoverable in the existing Storage tools. Identify the relevant directory class and give the user the measured change between comparable scans. Keep the review read-only and use the same interval for writer activity. Show a shared-block or incomplete measurement as uncertain.

**Acceptance check.** A large overwrite can increase writes with no retained growth. Deleting a tracked file can shrink a directory while another grows. Never present an entire project or shared object store as AI-generated, or a directory total as guaranteed recoverable bytes.

## 5. A busy host with no named agent

A Codex user observed subprocess activity when no task seemed active. A separate local field check found a busy Linux build host and a speech service outside the reporter's user account. Process names, elapsed time and host load alone cannot prove which prompt launched the work. [Background process report](https://github.com/openai/codex/issues/15620)

**What to improve.** Keep whole-machine CPU, memory and disk traffic visible beside the portion linked to AI. Distinguish a successful empty observation from denied or missing data. Include narrowly recognized runtime services in their own scope, with no double counting. Show when the reporter last saved data, and guide installation of a CLI-only collector when a machine lacks one.

**Acceptance check.** A busy server with no linked user process still has host readings. A visible service can report memory while its I/O remains unknown. A controller changes hosts without displaying the previous machine's charts. The original reporting route remains usable without granting administrative rights.

## Local AI follow-up · What does it cost to leave the machine running?

People comparing local inference setups often start with a plug-in meter or a machine-specific estimate. Idle draw, peak inference and the number of hours spent in each state can change the answer. A dedicated model server and a laptop that also builds software need different interpretations of the same wall reading. [Mac electricity discussion](https://www.reddit.com/r/LocalLLaMA/comments/1yg7sgy/electricity_cost_to_run_llm_on_mac/) · [Home server discussion](https://www.reddit.com/r/LocalLLaMA/comments/1f4ow7g)

[CodeCarbon's power methods](https://docs.codecarbon.io/3.3/explanation/power-estimation/) and [accuracy notes](https://docs.codecarbon.io/latest/explanation/accuracy/) explain tradeoffs when hardware counters are unavailable. [Kepler’s attribution model](https://sustainable-computing.io/kepler/usage/power-attribution/) illustrates separating idle draw from the share assigned to running work.

**What to improve.** Keep system power, the estimated AI share and a local runtime's covered energy together. Show the work a cloud client and its compiler do on the user's own computer. Let a user calibrate a machine from idle and load readings, enter their electricity rate and follow a monthly energy goal. A meter reading should never be added to an estimate for the same work.

**Acceptance check.** Five minutes observed at 60 W contributes 5 Wh, even if the collector then sleeps for an hour. The sum assigned to AI cannot exceed the host. Unsupported process attribution stays unknown. A GPU draw with no matching process remains visible as hardware evidence. Never claim a measurement of a cloud provider's energy.

## Follow the findings into the app

| Community question | Place to check | What would make the answer misleading? |
|---|---|---|
| Which allowance will interrupt my work? | [Individual account outlook](plan-forecasts.md) | Carrying yesterday's pace through a refill |
| What happened during that jump? | [History & changes](plan-forecasts.md#explain-a-change) | Converting concurrent activity into a claimed charge |
| Is a worker waiting for me? | [Activity and Fleet](fleet-dashboard.md), [timers for custom alerts](watchdog-timers.md) | Calling an idle process a request for approval |
| What stayed after a build? | [Storage breakdown](storage-folders.md#what-stayed-on-disk) | Promising that shared files can be reclaimed |
| What is using this server? | [Selected computer](fleet-dashboard.md), [power and services](power.md) | Treating missing permission as zero usage |
| How much energy did local AI use? | [Power](power.md), [monthly costs](finance.md) | Counting a gap as measured time or billing a whole machine to one process |

## How to evaluate the product claim

The closest direct comparison for plan visibility is [CodexBar](https://github.com/steipete/CodexBar/blob/main/docs/ui.md). [Claude Code Usage Monitor](https://github.com/Maciek-roboblog/Claude-Code-Usage-Monitor) and [ccusage](https://ccusage.com/guide/blocks-reports) are important alternatives for terminal users. A countdown alone is already familiar. A stronger demonstration is one task that spans the account window, a remote build and a wait for user input.

In a side-by-side trial, ask participants to identify the constraining window, explain a sample spike, locate a blocked session and distinguish host disk activity from AI-attributed work. Record time, navigation steps, wrong answers, confidence and whether private material had to be shared. Prefer the workflow that reduces errors and work. No comparative user trial or willingness-to-pay study has been performed.

These criteria guide development. The changelog records what actually shipped.
