using System.Text.Json;
using AgentMeter.PowerToys;

namespace AgentMeter.Widgets;

internal enum Panel { Overview, Plans }
internal enum Layout { Medium, Large }

// The host owns one small CustomState value per pin. No readings, installation
// IDs, filesystem paths or command strings are stored in it.
internal sealed record Settings
{
    internal const string OverviewId = "AgentMeterOverview";
    internal const string PlansId = "AgentMeterPlans";
    internal static readonly string[] PaletteNames = ["Brand to mono", "Brand to gray", "Mint", "Sky", "Amber", "High contrast"];
    internal static readonly (string Value, string Title)[] Views =
        [("attention", "Needs attention"), ("build", "Build impact"), ("local", "Local AI"), ("fleet", "Fleet coverage")];

    internal static IEnumerable<(string Value, string Title)> Choices(Panel panel)
    {
        if (panel == Panel.Overview) return Views;
        return PaletteNames.SelectMany((name, i) => new (string, string)[] {
            ($"pct{i}", $"{name} · percentage"), ($"mark{i}", $"{name} · logo")
        }).Append(("text", "Percentage only"));
    }

    internal Panel Panel { get; }
    internal string Target { get; }
    internal string Choice { get; }
    internal Options Options { get; }
    internal bool DrawMark => Panel == Panel.Plans && Choice != "text";

    private Settings(Panel panel, string target, string choice)
    {
        Panel = panel;
        Target = target;
        Choice = choice;
        string scope = target switch { "@local" => "local", "@fleet" => "fleet", _ => "machine" };
        Options = new(scope, scope == "machine" ? target : "", panel == Panel.Plans ? "quota" : choice,
            Palette: DrawMark ? choice[^1] - '0' : 0, Percent: !choice.StartsWith("mark", StringComparison.Ordinal));
    }

    internal static Settings Defaults(Panel panel) =>
        new(panel, "@local", panel == Panel.Plans ? "pct0" : "attention");

    internal static Settings Quick(Panel panel, bool fleet) =>
        new(panel, fleet ? "@fleet" : "@local", panel == Panel.Plans ? "pct0" : fleet ? "fleet" : "attention");

    internal string Encode() => JsonSerializer.Serialize(new { v = 1, panel = Panel.ToString(), target = Target, choice = Choice });

    internal static Settings? Read(Panel panel, string? json, bool saved)
    {
        if (string.IsNullOrEmpty(json) || json.Length > 300) return null;
        try
        {
            using var doc = JsonDocument.Parse(json, new JsonDocumentOptions { MaxDepth = 2, AllowDuplicateProperties = false });
            var root = doc.RootElement;
            if (root.ValueKind != JsonValueKind.Object || root.EnumerateObject().Count() != (saved ? 4 : 2)) return null;
            if (saved && (root.GetProperty("v").GetInt32() != 1 || root.GetProperty("panel").GetString() != panel.ToString()))
                return null;
            string? target = root.GetProperty("target").GetString(), choice = root.GetProperty("choice").GetString();
            if (target == null || choice == null || target.Length == 32 && target.All(char.IsAsciiHexDigit) ||
                !Choices(panel).Any(x => x.Value == choice) ||
                (target is not ("@local" or "@fleet") && !Options.Nickname(target))) return null;
            return new(panel, target, choice);
        }
        catch (Exception e) when (e is JsonException or InvalidOperationException or KeyNotFoundException or FormatException)
        {
            return null;
        }
    }
}
