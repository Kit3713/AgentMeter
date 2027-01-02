using System.Globalization;
using AgentMeter.PowerToys;

namespace AgentMeter.Rainmeter;

// The skin can pass only these three small numeric selectors. No command,
// pathname or computer name is ever interpolated into a Rainmeter action.
internal readonly record struct View(int Tab, int Scope, int Page)
{
    internal int Key => Tab * 1000 + Scope * 100 + Page;
    internal bool NeedsName => Tab != 3 && Scope == 1;
    internal static bool ValidNickname(string name) =>
        Options.Nickname(name) && !(name.Length == 32 && name.All(char.IsAsciiHexDigit));

    internal static bool TryParse(string[] args, out View request)
    {
        request = default;
        if (args.Length != 3 || args[0] is not ("1" or "2" or "3") ||
            args[1] is not ("0" or "1" or "2") ||
            !int.TryParse(args[2], NumberStyles.None, CultureInfo.InvariantCulture, out int page) ||
            page is < 0 or > 10 || args[2] != page.ToString(CultureInfo.InvariantCulture)) return false;
        request = new(args[0][0] - '0', args[1][0] - '0', page);
        return true;
    }

    internal Options? Select(string name)
    {
        if (NeedsName && !ValidNickname(name)) return null;
        string place = Tab == 3 || Scope == 2 ? "fleet" : NeedsName ? "machine" : "local";
        return new(place, NeedsName ? name : "", Tab switch { 1 => "quota", 2 => "build", _ => "fleet" });
    }
}

internal static class Projection
{
    // Rows use a nonempty placeholder. Rainmeter's RegExpSubstitute cannot
    // reliably return empty captures. Only printable non-executable text leaves.
    private static string Safe(string value)
    {
        var text = value.Replace(" · ", " / ", StringComparison.Ordinal).Trim();
        if (text.Length is 0 or > 128 || text.Contains("..", StringComparison.Ordinal) ||
            text.Any(c => !(char.IsAsciiLetterOrDigit(c) || " .,-_+/%<>".Contains(c))) ||
            (text.Contains('%') && (text.Count(c => c == '%') > 1 || text.IndexOf('%') == 0 ||
             !char.IsAsciiDigit(text[text.IndexOf('%') - 1])))) throw new InvalidDataException();
        string units = text.Replace(" / ", " ", StringComparison.Ordinal)
            .Replace("Claude/GPT", "Claude GPT", StringComparison.Ordinal)
            .Replace("pp/h", "pph", StringComparison.Ordinal)
            .Replace("B/s", "Bps", StringComparison.Ordinal);
        for (int i = 0; i < units.Length; ++i)
            if (units[i] == '/' && (i == 0 || i == units.Length - 1 ||
                !char.IsAsciiDigit(units[i - 1]) || !char.IsAsciiDigit(units[i + 1]))) throw new InvalidDataException();
        return text;
    }

    private static string Clock(long stamp, string format) =>
        DateTimeOffset.FromUnixTimeSeconds(stamp).ToLocalTime().ToString(format, CultureInfo.InvariantCulture);

    private static string Hint(Quota quota)
    {
        if (!string.IsNullOrWhiteSpace(quota.Forecast))
        {
            try { return Safe(quota.Forecast.Replace("≈", "about ", StringComparison.Ordinal)); }
            catch (InvalidDataException) { } // A localized hint can be missing independently.
        }
        return "";
    }

    internal static int Frame(double remaining) => remaining switch
    {
        0 => 0,
        100 => 100,
        _ => Math.Clamp((int)Math.Round(remaining, MidpointRounding.AwayFromZero), 1, 99)
    };

    private sealed record Row(string Label, string Detail, string Value, int? Kind = null, int Frame = 0);

    internal static string Packet(View view, Options? target, Reading data, long now)
    {
        if (target == null) data = Reading.Unavailable;
        if (data.Expires <= now) data = data.Expired;
        bool current = data.State is "fresh" or "partial" && data.Expires > now;
        string state = data.State switch {
            "fresh" when current => "Fresh", "partial" when current => "Partial",
            "denied" => "Denied", "stale" => "Expired", _ => "Unavailable"
        };
        string title = data.State switch {
            "denied" => "Check Fleet access",
            "stale" => "Saved reading expired",
            _ when target == null && view.NeedsName => "Set a nickname in Machine.txt",
            _ => "No saved reading"
        };
        var rows = new List<Row>();
        if (current && view.Tab == 1)
        {
            foreach (var q in data.Quotas)
            {
                string hint = Hint(q);
                rows.Add(new(Safe(q.Label), q.Period + " / Resets " + Clock(q.Reset, "ddd HH:mm") +
                    (hint.Length > 0 ? " / " + hint : ""),
                    q.Percent + " left", q.Provider, Frame(q.Remaining)));
            }
            title = rows.Count switch { 0 => "No current allowance", 1 => "1 plan window", _ => $"{rows.Count} plan windows" };
        }
        else if (current)
        {
            title = Safe(data.Title);
            foreach (var metric in data.Metrics)
                rows.Add(new(Safe(metric.Label), "-", Safe(metric.Text)));
        }

        int pages = Math.Max(1, (rows.Count + 2) / 3), page = view.Page % pages;
        string stamp = data.ObservedAt is long at ? "Cached " + Clock(at, "MMM d HH:mm:ss") : "Observation time unavailable";
        string host = target == null ? (view.NeedsName ? "Machine" : view.Select("")!.Label) : Safe(target.Label);
        var parts = new List<string> {
            "AM1", view.Key.ToString(), now.ToString(), current ? data.Expires!.Value.ToString() : "0",
            current ? "1" : "0", host, state, title, stamp, $"{page + 1}/{pages}", ((page + 1) % pages).ToString(),
            Math.Min(3, rows.Count - page * 3).ToString()
        };
        for (int i = 0; i < 3; ++i)
        {
            Row? row = rows.ElementAtOrDefault(page * 3 + i);
            int frame = row?.Frame ?? 0;
            parts.AddRange([row?.Label ?? "-", row?.Detail ?? "-", row?.Value ?? "-",
                row?.Kind != null ? "1" : "0", (row?.Kind ?? 0).ToString(),
                (frame % 10 * 48).ToString(), (frame / 10 * 48).ToString()]);
        }
        parts.Add((data.ObservedAt ?? 0).ToString());
        parts.Add(pages.ToString());
        return string.Join('|', parts) + "|";
    }
}
