using System;
using System.Collections.Generic;
using System.Globalization;
using System.IO;
using System.Linq;
using System.Text;
using System.Text.Json;

namespace AgentMeter.PowerToys;

// Presentation and request validation only. The shared Swift engine decides scope,
// eligibility, history, quota identity, measurements, wording and units.
internal sealed record Options(string Scope = "local", string Machine = "", string Preset = "attention",
                               int Seconds = 30, int Palette = 0, bool Percent = true, int Window = 0)
{
    internal static bool Nickname(string value) =>
        value.Length is >= 1 and <= 32 && char.IsAsciiLetterOrDigit(value[0]) &&
        value.All(c => char.IsAsciiLetterOrDigit(c) || c is '_' or '-');

    internal bool Valid =>
        (Scope is "local" or "fleet" || (Scope == "machine" && Nickname(Machine))) &&
        Preset is "attention" or "quota" or "build" or "local" or "fleet" &&
        Seconds is 15 or 30 or 60 && Palette is >= 0 and <= 5 && Window is 0 or 300 or 10080;

    internal string Label => Scope switch
    {
        "local" => "This computer",
        "fleet" => "Fleet",
        "machine" when Nickname(Machine) => Machine,
        _ => "Choose a computer"
    };

    internal string[] SnapshotArguments()
    {
        if (!Valid) throw new ArgumentException("Invalid display settings.");
        string[] scope = Scope switch
        {
            "machine" => ["--machine", Machine],
            "fleet" => ["--fleet"],
            _ => []
        };
        return ["glance", "--preset", Preset, .. scope, "--json"];
    }
    internal string[] Arguments() => [.. SnapshotArguments(), "--watch", "--interval",
        Seconds.ToString(CultureInfo.InvariantCulture)];
}

internal sealed record Quota(int? Provider, string Label, double Remaining, int Minutes, long Reset)
{
    internal string? Forecast { get; init; }
    internal string Period => Minutes == 300 ? "5h" : "7d";
    internal string Percent => Remaining switch
    {
        > 0 and < 1 => "<1%",
        > 99 and < 100 => ">99%",
        _ => Remaining.ToString("0.#", CultureInfo.InvariantCulture) + "%"
    };
    internal string Caption => $"{Label} · {Period} · {Percent} remaining";
}

internal sealed record Metric(string Label, string Text);

internal sealed record Reading(string State, string Compact, string Detail, long? ObservedAt,
                               long? Expires, Metric[] Metrics, Quota[] Quotas)
{
    internal string Title { get; init; } = Compact;
    internal static Reading Empty(string state, string message, long? at = null) =>
        new(state, message, "", at, null, [], []);

    internal static Reading Unavailable => Empty("unavailable", "No saved reading");
    internal static Reading Checking => Empty("loading", "Checking saved readings…");
    internal Reading Expired => Empty("stale", "Saved reading expired", ObservedAt);

    internal string Context(Options options, long now)
    {
        string age = ObservedAt is long when ? $" · {Math.Max(0, now-when)}s old" : " · age unknown";
        return $"{options.Label} · cached · {State}{age}";
    }

    internal Quota[] DockQuotas(Options options) =>
        Quotas.Where(q => options.Window == 0 || q.Minutes == options.Window)
              .OrderBy(q => q.Remaining).ThenBy(q => q.Reset).Take(4).ToArray();

    private static string Text(JsonElement row, string key, int limit)
    {
        string? text = row.GetProperty(key).GetString();
        if (text is null || Encoding.UTF8.GetByteCount(text) > limit ||
            text.Any(c => char.IsControl(c) || char.GetUnicodeCategory(c) is
                      UnicodeCategory.Format or UnicodeCategory.LineSeparator or UnicodeCategory.ParagraphSeparator))
            throw new InvalidDataException();
        return text;
    }

    private static long? Timestamp(JsonElement row, string key)
    {
        if (!row.TryGetProperty(key, out var value) || value.ValueKind == JsonValueKind.Null) return null;
        long t = value.GetInt64();
        return t is > 0 and < 253402300800L ? t : throw new InvalidDataException();
    }

    private static void Object(JsonElement row)
    {
        HashSet<string> keys = new(StringComparer.Ordinal);
        if (row.ValueKind != JsonValueKind.Object || row.EnumerateObject().Any(p => !keys.Add(p.Name)))
            throw new InvalidDataException();
    }

    internal static Reading Parse(ReadOnlyMemory<byte> bytes, Options options, long now)
    {
        if (!options.Valid || bytes.Length is 0 or > 16384) throw new InvalidDataException();
        using var doc = JsonDocument.Parse(bytes, new JsonDocumentOptions { MaxDepth = 8 });
        var root = doc.RootElement;
        Object(root);
        if (root.GetProperty("schema").GetInt32() != 1 || Text(root, "scope", 16) != options.Scope ||
            Text(root, "preset", 16) != options.Preset || Text(root, "source", 16) != "cached")
            throw new InvalidDataException();

        string state = Text(root, "state", 16);
        // Never display names, counts or descriptions from an ineligible reply.
        if (state == "denied") return Empty("denied", "Access unavailable");
        if (state == "unavailable") return Unavailable;
        string host = Text(root, "host", 32);
        string expected = options.Scope == "machine" ? options.Machine : "@" + options.Scope;
        if (!string.Equals(host, expected, StringComparison.OrdinalIgnoreCase))
            throw new InvalidDataException();
        long? at = Timestamp(root, "observedAt");
        if (at > now + 10) throw new InvalidDataException();
        if (state == "stale") return Empty("stale", "Saved reading expired", at);
        if (state is not ("fresh" or "partial")) throw new InvalidDataException();

        long? expiry = Timestamp(root, "validUntil");
        if (expiry is null || expiry <= now) return Empty("stale", "Saved reading expired", at);
        var metrics = root.GetProperty("metrics");
        var quotas = root.GetProperty("quotas");
        bool complete = root.TryGetProperty("waitingComplete", out var coverage) &&
                        coverage.ValueKind == JsonValueKind.True;
        if (metrics.GetArrayLength() > 8 || quotas.GetArrayLength() > 32) throw new InvalidDataException();
        var rows = new List<Metric>();
        foreach (var metric in metrics.EnumerateArray())
        {
            Object(metric);
            string label = Text(metric, "label", 64);
            if (!complete && label == "Waiting") label = "Verified waits";
            rows.Add(new(label, Text(metric, "text", 80)));
        }
        var plans = new List<Quota>();
        foreach (var q in quotas.EnumerateArray())
        {
            Object(q);
            int? provider = q.TryGetProperty("provider", out var p) && p.ValueKind != JsonValueKind.Null
                ? p.GetInt32() : null;
            double remaining = q.GetProperty("leftPct").GetDouble();
            int minutes = q.GetProperty("minutes").GetInt32();
            long reset = Timestamp(q, "reset") ?? throw new InvalidDataException();
            if (provider is < 0 or > 4 || !double.IsFinite(remaining) || remaining is < 0 or > 100 ||
                minutes is not (300 or 10080)) throw new InvalidDataException();
            if (reset <= now) return Empty("stale", "Saved reading expired", at);
            expiry = Math.Min(expiry.Value, reset);
            string? forecast = null;
            if (q.TryGetProperty("forecast", out var estimate) && estimate.ValueKind == JsonValueKind.String &&
                Timestamp(q, "forecastUntil") is long end && end > now)
            {
                forecast = Text(q, "forecast", 80);
                expiry = Math.Min(expiry.Value, end);
            }
            plans.Add(new(provider, Text(q, "label", 80), remaining, minutes, reset){ Forecast = forecast });
        }
        return new(state, Text(root, "compact", 128), Text(root, "detail", 256),
                   at, expiry, rows.ToArray(), plans.ToArray()) { Title = Text(root, "title", 96) };
    }
}
