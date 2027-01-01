# Compare dates, weekdays and computers

Open **Activity → Day history** for the selected computer. Switch from **This computer** to a reporter to see just its history. **Fleet → Day history** keeps an overall column beside the machines, including the computer you’re using.

For a plan, open **History & changes**. The [account history](plan-forecasts.md) measures percentage-point changes within comparable windows. The Activity and Fleet views measure tokens. Never add percentages across accounts.

```sh
agentmeter days --days 7
agentmeter days --days 28 --machine studio --json
agentmeter days --days 84 --fleet --json
agentmeter quotas --account CC --window 7d --explain --json
agentmeter analytics --by weekday --since 28d --json
```

- **Dates** shows recorded input, output and cache reads. Excluding reads counts input and output without cached input. Local AI is a subset wherever the local feed recorded requests.
- **Weekdays** averages the observed prior dates for each weekday. Today is unfinished and excluded. A blank date means no usable reading. Some machines log work only on active days, so recorded averages can be higher than actual calendar averages.
- **Fleet** deduplicates installation IDs. Current totals exclude stale hosts. A prior day can show an offline machine’s last historical reading. The same job can still be recorded on two different machines. Always read how many reported.

### Worked example: a missing day and a recorded zero

The numbers below are invented. Suppose three completed Mondays look like this:

| Monday | Reading | Counts toward the average? |
| --- | --- | --- |
| 1st | 120 tokens | Yes |
| 8th | No reading (the computer was off) | No, the date is blank |
| 15th | 0 tokens (recorded, nothing used) | Yes |

The Monday average is (120 + 0) / 2 = 60 tokens. It divides by the two observed dates, not by three. Counting the blank date as zero would give 40 and would treat "not observed" as "no work".

Today is left out even if it is a Monday, because the day is not finished yet, whatever its total so far.

To see which computers contributed, open **Fleet → Day history** and read the per-machine columns next to the overall column. A blank date for a machine means there is no usable reading for that day, which is not always the same as the machine not reporting. Also read how many reported, because the overall column adds only the machines that have a reading.

The local view uses the archive under current retention settings. Fleet can retain up to 30 days of already received data. Calendar boundaries use the viewer's local time for comparisons. A direct connection can keep the final observed day-to-date counter before a date change. It may miss work later that evening. It never invents events between polls. A previously synchronized minute history can supply coverage when day boundaries differ. When both sources cover a day the latest applicable source is used once. No account names, prompts, model names, paths or task text are written to the daily summary.

Unenrolled or older reporters can have fewer observations. Reading a date comparison never grants history access or triggers a backfill. To bring in complete minutes from a managed server, use [authorized usage synchronization](fleet-management.md).
