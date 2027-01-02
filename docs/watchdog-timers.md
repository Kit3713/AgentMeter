# Watchdog timers

Each timer has its own ID, deadline or observation rule, and state. A countdown
survives sleep, closed terminals and app restarts. Its next reader recognizes
the absolute deadline. A running desktop app can notify you. A CLI process
can wait for the same alert independently, including on a headless machine.

## Ask an agent to watch while it works

For a Claude weekly allowance milestone, run this single command in a
background task that reports its output.

```sh
agentmeter timer set --watch quota-used --provider claude --window 7d --at-least 80 --wait --timeout 270 --json
```

The command creates a persistent rule and waits for one result. The process
prints **one JSON line** with an `outcome` of `alert`, `timeout` or `stopped`,
then exits. On an alert, inspect `id`, `watch`, `observation.value`,
`observation.through` and `deadline`. Times are Unix seconds. A countdown
uses its due time. A condition records the time of the qualifying observation.
Errors go to stderr. A wait never acknowledges an alert.

In a Claude Code session with [Monitor](https://code.claude.com/docs/en/tools-reference#monitor-tool)
available and permitted, ask Claude to run that command with Monitor, continue
working, and review the result when its line arrives. Monitor delivers each
stdout line as an event. Its default lifetime is 5 minutes, with a maximum
of 30 minutes, or 10 minutes in noninteractive mode. The example leaves time
for the result to arrive before the default limit. Other agents can use their
own background command support. AgentMeter does not change any agent's
configuration, run callbacks, or inject messages.

An external process limit or a wait timeout leaves the timer armed. Use the
ID in the result, or find it with `agentmeter timer list --json` if the
process was interrupted. Reconnect to that ID instead of creating another
rule. Replace `ID` below with all 32 lowercase hexadecimal characters.

```sh
agentmeter timer wait ID --timeout 270 --json
agentmeter timer status ID --json
agentmeter timer acknowledge ID
```

For a long watch, create the timer without `--wait` to receive its ID
immediately. Run independent waits on specific IDs, or use
`agentmeter timer wait --any --timeout 270 --json` for the oldest outstanding
alert. It returns the same alert until someone acknowledges it. A wait for
any timer stops if there are no active timers or outstanding alerts.

## Let me know when quota comes back

In AgentMeter 0.9.7, choose **5-hour quota left** or **7-day quota left**
in the watchdog editor. Choose the default plan and a threshold. If you
normally pause Codex when the five-hour balance falls to 15%, use the
first command. The second example watches a weekly Claude plan.

```sh
agentmeter timer set --watch quota-left --provider codex --window 5h --above 15
agentmeter timer set --watch quota-left --provider claude --window 7d --at-least 25
```

**Arm the watch while the balance is below your target.** The first
qualifying observation at or after arming can alert immediately. A prior
low reading is not required. At exactly 15% left, `--above 15` stays quiet
and `--at-least 15` qualifies. AgentMeter checks the provider’s reported
usage before rounding for display. A displayed 15% can be just above or
below the threshold.

Each rule checks one window. The other window can still limit a request.
A reset time, predicted refill or missing reading cannot trigger an alert.
Leave a collector running with access to the plan. The next reading may
arrive after the reset. Run `agentmeter timer wait ID --json` to reconnect.

For a sustained alert, put a duration after `set`, for example `set 10m`.
Spending down from 30% to 20% can still qualify above 15%. A refill,
corrected interval, changed reset, missing evidence or a gap over six
minutes starts the hold over. Rechecking the same sample adds no time.

## Count down or monitor progress

```sh
agentmeter timer set 2m --name build --wait --json
agentmeter timer set 15m --heartbeat --name indexing --json
agentmeter timer check-in ID
agentmeter timer cancel ID
```

Use one positive whole number with `s`, `m`, `h` or `d`, from 1 second to
30 days. The heartbeat mode tells readers that a check-in is expected.
Checking in before expiry restarts the original interval for any active timer
and clears any partial condition streak. Only active timers can be canceled.
A fired timer stays expired until acknowledged. Acknowledgment closes the
timer. Create a new timer to watch again.

A local name starts with an ASCII letter or digit. It can include letters,
digits, spaces, dots, underscores or hyphens, up to 48 characters with no
trailing space. Names may repeat. They stay on this machine. The store keeps
up to 256 timers and discards the oldest canceled or acknowledged entry first
when a new timer needs space. All active and unacknowledged timers are retained.

Several commands can wait and update rules together. Ordinary status checks
can read the last complete save while a writer prepares the next one.
Recording an expired rule, updating evidence and claiming a desktop alert
still require a turn to save. A writer can wait up to 2.5 seconds per attempt.
A sleeping listener releases the file between checks. If a command reports
a busy store, check the timer list before resubmitting a request.

## Choose a measurement

```sh
agentmeter timer set --watch tokens-today --provider codex --at-least 1000000
agentmeter timer set --watch tokens-minute --provider local --above 5000
agentmeter timer set --watch quota-burn --provider claude --window 5h --above 12
agentmeter timer set 10m --watch inactive --provider claude
agentmeter timer set 2m --watch system-cpu --above 90
agentmeter timer set 1m --watch local-watts --above 40
agentmeter timer set --watch waiting --at-least 1
```

Omit the duration for the first qualifying reading at or after arming.
Supply a duration to require a sustained sequence of qualifying observations.
`--above` is strict. `--at-least` includes equality. Inactivity needs a
duration and provider and takes no threshold.

| Watch | Measurement |
| --- | --- |
| `quota-left` | Remaining percent in a reported 5-hour or 7-day plan window. Stored as `quota-left-5h` or `quota-left-7d`. |
| `quota-used` | Observed provider allowance used, 0–100 percent. Choose `--window 5h` or `--window 7d`. |
| `quota-burn` | Observed allowance change in percentage points per hour for the chosen window. Requires comparable readings. |
| `tokens-today` | Recorded input, cached input and output tokens since the reporting machine's local midnight. |
| `tokens-minute` | Recorded tokens in the latest complete minute. |
| `inactive` | Time with no recorded token activity for the selected provider during verified index coverage. |
| `system-cpu`, `ai-cpu` | Percent of the host's CPU capacity used overall or by linked AI processes. |
| `ai-watts`, `local-watts` | Estimated watts attributed to linked AI processes or the local model subset, where supported. |
| `host-writes`, `ai-writes` | Host disk writes or linked process storage writes in bytes per second. Windows process transfers cannot establish storage writes. |
| `waiting` | Sessions observed waiting for input. |

Quota rules require a supported default account, `codex` (`CX`), `claude`
(`CC`), `AGG` or `AGC`. Inactivity also supports `grok` (`GR`). Token rules
accept those providers and `local` (`LOCAL`), or omit the provider to cover
enabled sources together. The local list includes a `metrics` catalog with
normalized names, units, accepted providers and threshold limits.

A wait rechecks saved readings. Keep the desktop collector or headless
history collector running for new measurements. The watcher never launches
a provider or starts a separate sampler. A reading may be `unavailable`,
`stale`, `clear`, `observing` or `triggered`. Polling an unchanged reading
does not advance its observation time. Measurement gaps, missing coverage and
allowance resets can break a streak. Missing data cannot prove inactivity.
An unobserved spike between samples can be missed. A running collector records
confirmed alerts even with no wait attached. Desktop delivery depends on the
app being open and the OS allowing notifications.

## Read results from scripts

Local `--timeout` is a whole number of seconds from 0 to 2592000. The default
is 2592000. Zero checks once. A wait tracks elapsed time and the wall clock.
If sleep spans the timeout and a later expiration, the wait times out and the
later alert remains available. A clock behind a saved change can prevent
verification until the clock catches up.

| Exit | Meaning |
| --- | --- |
| 0 | Command succeeded. For a wait, the alert fired. |
| 1 | Invalid syntax or arguments. |
| 2 | Unknown timer, invalid transition, unavailable store or missing authorization. |
| 3 | `status ID` found an expired, unacknowledged timer. |
| 4 | Wait timed out. |
| 5 | Timer canceled or acknowledged, or no timer left for `--any`. |

## Check another machine

```sh
agentmeter timer list --fleet --json
agentmeter timer list --machine studio --json
agentmeter manage inspect studio timers --source live --json
agentmeter manage inspect studio timers --source live --details --json
agentmeter manage timer-wait studio --any --source live --details --timeout 270 --json
```

The first two commands read existing summaries. They contain counts and
earliest times only. Use `--machine @local` to see the same summary locally.
Paused or stale sources, older reporters without counts, and reports whose
next deadline has already passed cannot contribute live totals. Historical
rows remain visible with their source and age. A controller needs a new
report to confirm expiration.

On an enrolled machine, `timers` permission allows inspection of countdowns
and heartbeats. Add `--details` with `insights` permission for condition rules.
Use `--timer ID` to narrow the inspection. A live managed wait requires
`--source live` and an explicit timeout from 0 to 604800 seconds. It checks
at most once per 15 seconds. Cached results cannot trigger a managed wait.

For changes, review the preview before applying its request ID. A timer ID
and a request ID identify different things.

```sh
agentmeter manage preview studio timer-set 15m --heartbeat
agentmeter manage apply studio REQUEST --apply
agentmeter manage status studio REQUEST
```

For a refill alert on another computer, use AgentMeter 0.9.7 or later on
the controller and reporter. Update the dashboard and CLI together.
Older versions do not understand these rules. A fresh, complete direct
report and an enrollment with `timers`, `timer-control` and `insights`
are required. Review the preview, then substitute its request ID.

```sh
agentmeter manage preview studio timer-set --watch quota-left --provider codex --window 5h --above 15
agentmeter manage apply studio REQUEST --apply
agentmeter manage inspect studio timers --source live --details --json
```

The selected machine evaluates its own observations. A headless reporter
can run the same rule if it has fresh provider readings. Neither your
controller's quota nor an offline machine's stored balance can satisfy it.

Use `timer-check-in ID`, `timer-cancel ID` or `timer-acknowledge ID` in a
new preview to change that timer. Changes require both `timers` and
`timer-control`, plus `insights` for conditions. The reporter checks the
reviewed timer, generation, state, deadline and applicable reset again before
applying the change. No names, paths, commands, prompts or callbacks travel
with the timer.
