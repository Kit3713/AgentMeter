# Subscription limits and local waits

Use **Usage → Quotas** on the desktop or inspect the same local measurements from the CLI.

```sh
agentmeter quotas --json
agentmeter quotas --account CC --window 5h --latest --json
agentmeter quotas --account Work --window 7d
agentmeter wait --account Work --window 7d --below 50 --timeout 600 --json
```

Choose a unique account label or its key from `agentmeter accounts`. The default keys are `CX` for Codex, `CC` for Claude Code, `AGG` for Antigravity Gemini and `AGC` for the Antigravity Claude/GPT pool. The aliases `codex`, `claude` and `gemini` refer to the first three. Account folders are distinct. A status line for a secondary profile must supply that profile's key.

## Reading a result

The default report uses the most recent dashboard snapshot if its age is at most 90 seconds and the profile list matches. This keeps the quota rings, token breakdown and CLI on the same cutoff. Use `--latest` to include newer local observations in the index or Claude status line. These observations are also checked when no current dashboard snapshot exists. A compatible recent Qt summary can supply readings from an earlier desktop installation.

Each row in `windows` describes one account and one duration. The numeric `minutes` field is 300 or 10,080. Timestamps are Unix seconds. Read `observed` and `reset` on each row. An update to one window leaves the other window's timestamp alone.

- **Fresh** readings include `usedPct` and `remainingPct`. Zero is valid. A reading expires at the earlier of reset or 30 minutes after observation for Codex and Claude, or 10 minutes for Antigravity.
- **Unknown or stale** windows omit percentages. This includes missing readings, expired resets and clocks more than five seconds ahead. A reset passing cannot establish the new percentage.
- **No 5h cap** requires a current weekly observation with explicit compatible plan evidence and no fresh session limit. Codex must report a supported Pro tier, a primary weekly window and an explicitly empty secondary window. The Claude usage screen must identify Ultra and a weekly limit without a session cap. A weekly status-line callback alone cannot establish this. An actual fresh session limit takes precedence.
- **Last 300 complete minutes** counts tokens from local logs when the dashboard supplies them. Provider resets can occur anywhere within that period. A token count cannot establish a percentage of a subscription.

The low-balance warning starts at exactly **85% used**. A reading of 84.51% used leaves 15.49%, even if a compact view shows 15%. That reading alone does not trigger the warning. A forecast can still flag an earlier limit when more than 15% remains.

When use could reach the limit before reset, the [plan outlook](plan-forecasts.md) gives the projected gap. In JSON, look for `plans[].secondsBeforeReset`. With `--window`, the recent estimate is in `windows[].paceDisplay.secondsBeforeReset` and a personal estimate can supply `paceDisplay.pattern.secondsBeforeReset`. Each value belongs to its own estimate. A tie reaches reset. Stale readings cannot supply a live gap. An authorized Fleet viewer computes the same values from the selected computer’s readings.

## Waiting in scripts

`wait` checks immediately, then at most every 15 seconds until the deadline. Use `--timeout 0` for a single check. The default is 86,400 seconds and the maximum is 604,800 seconds. The threshold must be greater than zero and at most 100.

A successful wait requires a fresh numeric **used** percentage strictly below the threshold. For example, 32.5% qualifies for `--below 33` and times out for `--below 32.5`. An uncapped plan without a numeric session reading cannot satisfy that test. Archived observations require a current index update within 90 seconds for a wait. A valid Claude callback can satisfy a wait independently of a running dashboard.

| Exit | Meaning |
| --- | --- |
| 0 | Matching numeric reading returned |
| 1 | Invalid arguments or unknown profile |
| 3 | Deadline reached without a qualifying reading |

Neither command launches a provider client, refreshes remote data or starts a collector. Leave the dashboard or another local producer running for new readings. A local `agentmeter index update` can import plan observations already recorded in session logs.

## Check another machine

With a direct [Fleet enrollment](fleet-management.md) and the reporter’s `insights` permission, inspect its existing quota report. Copy the opaque 32-character account ID from a relevant window. Use the same grant and target throughout the wait.

```sh
agentmeter manage inspect studio quotas --source live --json
agentmeter manage wait studio ACCOUNT_ID --window 7d --below 80 --timeout 600 --source live --json
```

The controller requests a fresh reading, checks the same strict threshold and waits at least 15 seconds between requests. The reporter never starts a waiting process or contacts the provider for this command. A missing reading, stale producer, expired grant or changed target stops the wait with exit 2. A timeout exits 3. A cached result cannot satisfy a wait.

## Optional collection

Codex session logs can supply windows directly. Claude Code can deliver counters through its [status line](https://code.claude.com/docs/en/statusline). AgentMeter retains observation times, reset times and percentages independently for each profile. The callback discards unrelated fields. Existing native and Qt receipt formats remain readable.

If enabled in desktop settings, additional account checks can run the installed provider's signed-in CLI. Those programs may contact their services. Codex uses its account rate-limit request, Antigravity uses `agy usage`, and Claude Code uses a private terminal for `/usage`. AgentMeter sends no chat prompt and never answers trust or sign-in prompts. The Claude integration needs a compatible [Claude Code CLI](https://code.claude.com/docs/en/cli-reference). macOS and Linux use a private pseudo-terminal. Windows requires a native `claude.exe` and [pseudoconsole support](https://learn.microsoft.com/en-us/windows/console/creating-a-pseudoconsole-session). If a client is missing, requires interaction or has an unrecognized output format, its check supplies no new limit. Use the Claude status line when a terminal check is unavailable.

Provider checks have fixed arguments, bounded output and a time limit. Raw terminal output stays in memory. The numeric report contains no provider response body, credentials, account folder or terminal transcript. Account labels are user-defined and may still identify a workspace.

Claude usage events and plan limits arrive independently. If the weekly limit disappears, compare `agentmeter claude --json` with `agentmeter quotas --account CC --latest --json` for the default account. New tokens can still be indexed while a limit is unavailable. Weekly reset dates can include an explicit year. A January reset printed in December belongs to the year shown in the report. An expired reset stays expired.

On macOS and Linux the check prefers an already trusted working directory outside Documents, Desktop and Library. The default profile checks `~/.claude.json`. An explicit configuration directory keeps its own trust file. Windows uses the application data directory when available and the home directory otherwise. AgentMeter never adds trusted folders.
