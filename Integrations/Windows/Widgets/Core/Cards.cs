using System.Globalization;
using System.Text;
using System.Text.Json.Nodes;
using AgentMeter.PowerToys;

namespace AgentMeter.Widgets;

internal sealed record Card(string Template, string Data, string CustomState);

internal static class Cards
{
    private static string Bind(string field) => "${" + field + "}";

    private static JsonObject Text(string field, string size = "Default", bool bold = false,
        string color = "Default", int lines = 1) => new()
    {
        ["type"] = "TextBlock", ["text"] = Bind(field), ["size"] = size, ["color"] = color,
        ["weight"] = bold ? "Bolder" : "Default", ["wrap"] = true, ["maxLines"] = lines, ["spacing"] = "Small"
    };

    private static JsonObject Button(string label, string verb, bool submit = false) => new()
    {
        ["type"] = "Action.Execute", ["title"] = label, ["verb"] = verb,
        ["associatedInputs"] = submit ? "auto" : "none"
    };

    private static Card Render(Settings? saved, JsonArray body, JsonObject data, params JsonObject[] actions)
    {
        body.Add(new JsonObject { ["type"] = "ActionSet", ["actions"] = new JsonArray(actions) });
        var card = new JsonObject {
            ["type"] = "AdaptiveCard", ["version"] = "1.5",
            ["$schema"] = "http://adaptivecards.io/schemas/adaptive-card.json",
            ["body"] = new JsonArray(
                new JsonObject { ["type"] = "Container", ["$when"] = Bind("$host.isUserContextAuthenticated == true"), ["items"] = body },
                new JsonObject { ["type"] = "TextBlock", ["$when"] = Bind("$host.isUserContextAuthenticated != true"),
                    ["text"] = "Sign in to the Widgets Board to use AgentMeter.", ["wrap"] = true })
        };
        return new(card.ToJsonString(), data.ToJsonString(), saved?.Encode() ?? "");
    }

    internal static Card Welcome(Panel panel) =>
        Render(null, new JsonArray(Text("title", "Medium", true), Text("help", lines: 3)),
            new JsonObject {
                ["title"] = panel == Panel.Plans ? "Plan windows" : "Activity overview",
                ["help"] = "Choose whose saved readings to show on this board. Customize to enter a machine nickname."
            }, Button("Local", "local"), Button("Fleet", "fleet"), Button("Customize", "edit"));

    internal static Card Configure(Panel panel, Settings? saved, bool invalid = false)
    {
        var current = saved ?? Settings.Defaults(panel);
        var items = new JsonArray(
            Text("help", "Small", color: invalid ? "Attention" : "Default", lines: 2),
            new JsonObject {
                ["type"] = "Input.Text", ["id"] = "target", ["label"] = "Computer", ["value"] = Bind("target"),
                ["placeholder"] = "@local, @fleet or nickname", ["maxLength"] = 32, ["isRequired"] = true
            },
            new JsonObject {
                ["type"] = "Input.ChoiceSet", ["id"] = "choice", ["value"] = Bind("choice"), ["style"] = "compact",
                ["label"] = panel == Panel.Plans ? "Allowance display" : "View",
                ["choices"] = new JsonArray(Settings.Choices(panel).Select(pair =>
                    new JsonObject { ["title"] = pair.Title, ["value"] = pair.Value }).ToArray())
            });
        var data = new JsonObject {
            ["help"] = invalid ? "Enter @local, @fleet or a valid Fleet nickname." :
                "Show saved readings for @local, @fleet or a Fleet nickname.",
            ["target"] = current.Target, ["choice"] = current.Choice
        };
        JsonObject[] actions = saved == null ? [Button("Show readings", "save", true)] :
            [Button("Save", "save", true), Button("Stop showing", "stop")];
        return Render(saved, items, data, actions);
    }

    // Only bind the CLI's public display vocabulary. Never interpolate a
    // nickname, provider label or metric into a template or action.
    private static string Display(string value)
    {
        string plain = value.Replace("B/s", "Bps", StringComparison.Ordinal)
            .Replace("pp/h", "pph", StringComparison.Ordinal)
            .Replace("Claude/GPT", "Claude GPT", StringComparison.Ordinal);
        for (int i = 0; i < plain.Length; ++i)
        {
            char c = plain[i];
            if (char.IsLetterOrDigit(c) || " .,-_%+·–—…≈".Contains(c)) continue;
            if (c == '/' && i > 0 && i + 1 < plain.Length && char.IsAsciiDigit(plain[i - 1]) && char.IsAsciiDigit(plain[i + 1])) continue;
            if (c is '<' or '>' && i + 1 < plain.Length && char.IsAsciiDigit(plain[i + 1])) continue;
            throw new InvalidDataException();
        }
        return value;
    }

    private static string Clock(long time, string format) =>
        DateTimeOffset.FromUnixTimeSeconds(time).ToLocalTime().ToString(format, CultureInfo.InvariantCulture);

    private static string TimeLabel(Reading reading, long now)
    {
        if (reading.ObservedAt is not long observed) return "Cached · Observation time unavailable";
        long age = Math.Max(0, now - observed);
        string elapsed = age < 60 ? $"{age}s" : age < 3600 ? $"{age / 60}m" : $"{age / 3600}h";
        return $"Cached {Clock(observed, "MMM d HH:mm:ss")} · {elapsed} old at refresh";
    }

    internal static int PageSize(Layout size) => size == Layout.Large ? 4 : 2;

    internal static Card Show(Settings settings, Reading reading, Layout size, long now, int page = 0, bool images = true)
    {
        if (reading.Expires <= now) reading = reading.Expired;
        bool current = reading.State is "fresh" or "partial" && reading.Expires > now;
        var data = new JsonObject { ["host"] = settings.Options.Label + " · " + reading.State, ["stamp"] = TimeLabel(reading, now) };
        var body = new JsonArray(Text("host", "Default", true, reading.State == "fresh" ? "Accent" : "Warning", 2));
        var actions = new List<JsonObject> { Button("Refresh", "refresh") };
        if (!current)
        {
            data["reason"] = reading.State switch {
                "denied" => "Access denied. Review Fleet permissions in AgentMeter.",
                "stale" => "Reading expired. Refresh after the computer reports again.",
                "loading" => "Checking saved readings…",
                "paused" => "Open the board to check the saved reading.",
                _ => "No saved reading. Open AgentMeter or check the computer."
            };
            body.Add(Text("reason", lines: 3));
        }
        else if (settings.Panel == Panel.Plans)
        {
            int perPage = PageSize(size);
            int pages = (reading.Quotas.Length + perPage - 1) / perPage;
            int start = pages == 0 ? 0 : Math.Max(0, page) % pages * perPage;
            if (pages == 0)
            {
                data["reason"] = "No current plan window";
                body.Add(Text("reason", lines: 2));
            }
            for (int n = 0; n < perPage && start + n < reading.Quotas.Length; ++n)
                body.Add(PlanEntry(data, reading.Quotas[start + n], n, settings, images));
            if (pages > 1) actions.Add(Button($"Next · {start / perPage + 1}/{pages}", "next"));
        }
        else
        {
            data["title"] = Display(reading.Title);
            body.Add(Text("title", "Large", true, lines: 2));
            if (size == Layout.Large && reading.Metrics.Length > 0)
            {
                var fields = new JsonArray();
                int index = 0;
                foreach (var metric in reading.Metrics.Take(6))
                {
                    data["name" + index] = Display(metric.Label);
                    data["value" + index] = Display(metric.Text);
                    fields.Add(new JsonObject { ["title"] = Bind("name" + index), ["value"] = Bind("value" + index) });
                    ++index;
                }
                body.Add(new JsonObject { ["type"] = "FactSet", ["facts"] = fields });
            }
            else if (reading.Detail.Length > 0)
            {
                data["detail"] = Display(reading.Detail);
                body.Add(Text("detail", lines: 3));
            }
        }
        body.Add(Text("stamp", "Small", lines: 2));
        actions.Add(Button("Settings", "edit"));
        var card = Render(settings, body, data, actions.ToArray());
        if (images && Encoding.UTF8.GetByteCount(card.Data) + Encoding.UTF8.GetByteCount(card.Template) > 24576)
            return Show(settings, reading, size, now, page, images: false);
        return card;
    }

    private static JsonObject PlanEntry(JsonObject data, Quota plan, int n, Settings settings, bool images)
    {
        var columns = new JsonArray();
        string? image = null;
        if (settings.DrawMark && images)
        {
            try { image = PlanImage.DataUri(plan, settings.Options.Palette); }
            catch (Exception e) when (e is DllNotFoundException or EntryPointNotFoundException or BadImageFormatException) { }
        }
        string label = Display(plan.Label);
        if (image is not null)
        {
            data["img" + n] = image;
            data["alt" + n] = $"{label}, {plan.Period}, {plan.Percent} remaining";
            columns.Add(new JsonObject {
                ["type"] = "Column", ["width"] = "auto", ["verticalContentAlignment"] = "Center",
                ["items"] = new JsonArray(new JsonObject {
                    ["type"] = "Image", ["url"] = Bind("img" + n), ["altText"] = Bind("alt" + n),
                    ["width"] = "41px", ["height"] = "41px"
                })
            });
        }
        data["plan" + n] = $"{label} · {plan.Period}";
        string hint = "";
        if (plan.Forecast is string forecast)
        {
            try { hint = Display(forecast) + " · "; }
            catch (InvalidDataException) { } // A localized hint is optional.
        }
        data["reset" + n] = hint + "Resets " + Clock(plan.Reset, "ddd HH:mm");
        var lines = new JsonArray(Text("plan" + n, bold: true, lines: 2),
            Text("reset" + n, "Small", lines: hint.Length == 0 ? 1 : 2));
        if (image != null && plan.Provider is int provider)
        {
            var strip = PlanImage.Track(provider, settings.Options.Palette, plan.Remaining);
            data["strip" + n] = "data:image/png;base64," +
                Convert.ToBase64String(PlanImage.Png(PlanImage.Width, PlanImage.Height, strip));
            lines.Add(new JsonObject {
                ["type"] = "Image", ["url"] = Bind("strip" + n), ["size"] = "Stretch",
                ["height"] = "3px", ["spacing"] = "Small", ["altText"] = ""
            });
        }
        columns.Add(new JsonObject {
            ["type"] = "Column", ["width"] = "stretch", ["verticalContentAlignment"] = "Center",
            ["items"] = lines
        });
        if (settings.Options.Percent || image == null)
        {
            data["pct" + n] = plan.Percent + " left";
            columns.Add(new JsonObject {
                ["type"] = "Column", ["width"] = "auto", ["verticalContentAlignment"] = "Center",
                ["items"] = new JsonArray(Text("pct" + n, bold: true, color: plan.Remaining == 0 ? "Attention" : "Default"))
            });
        }
        return new JsonObject { ["type"] = "ColumnSet", ["columns"] = columns, ["separator"] = n > 0 };
    }
}
