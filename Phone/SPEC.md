# AI Pocket Monitor

A private phone monitor for the owner's own AI machines. Read-only. The phone reads one JSON document over the owner's
private network (HTTPS). No accounts, analytics, ads, third-party services or tracking.

## Feed
`GET <address>/feed.json`, see `sample.json`. Times are Unix seconds. Any top-level section except `v` and `now` may be
missing or null, and any numeric field may be null: show "—" or leave the row out, never crash. Ignore unknown fields.
Response limit 1 MB, timeout 10 s. HTTPS only.

## Behaviour (both apps the same)
- First start: one screen asking for the address (host name is enough; add `https://`). "Connect" tests it before saving.
- Main screen, dark, one scrolling column of cards, in this order:
  1. Header: app name, "Updated 12s ago"; orange when the data is older than 150 s.
  2. Four tiles: Tokens today, Active agents, Models working (busy count of total), Fastest now (highest speed of busy models).
  3. Limits: per service a name, plan, tokens today; per window a label, bar of percent LEFT, "20% left", time to reset. Orange at 20 or below, red at 5 or below.
  4. Local models, tokens per second: green dot if busy, grey if not; name, detail, temperature (orange if `hot`), speed as a bold whole number (dim if not busy).
  5. AI share of CPU: machine name, memory, percent. If `seen` is older than 150 s show "last seen 3h ago" dimmed instead of the percent.
  6. Local usage at Claude API prices: table of periods and rows, plus tokens. Caption "Estimate, not a bill."
  7. Active agents: title and busy/idle.
- If `mac.seen` is older than 150 s, the parts that come from the Mac (1st two tiles, limits, savings, agents) show "Mac last seen 2h ago" and keep the last readings visible.
- Refresh every 10 s only while the app is on screen; pull to refresh. No background polling by the app.
- No connection: keep the last data, dimmed, with "Can't reach the monitor. Is Tailscale on?" and a Retry button. Last good data is cached on the phone.
- Settings: change address, turn agent titles off, erase saved data.
- Widget: small (models working, lowest limit left) and medium (up to 4 models with speed, plus limits). Shows the time of its data. Refresh about every 15-30 minutes as the system allows; tapping opens the app.
- Accessibility: system text size, screen-reader labels on bars and dots, never colour alone.
- Numbers: 42500000 -> "42.5M"; bytes -> "24.3 GB" (decimal); money "$12.34", from $1000 "$2,346".
Colours: background #12151D, card #1C2029, accent #5CE1CA, orange #FFA63D, red #FF5A5A, green #30D158, soft text #9AA0AA.
