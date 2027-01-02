using System.Text;
using System.Text.Json;
using AgentMeter.PowerToys;
using AgentMeter.WindowsOutside;

namespace AgentMeter.Widgets;

// Portable tests do not open the user's profile, register a package, invoke
// the OS widget host or start a reader. The native artwork is the actual C.
internal static class Scenarios
{
    private const long Now = 1_800_000_000;
    private const string Canary = "private-canary";
    private static int checks;

    private static void Check(bool condition, string note)
    {
        ++checks;
        if (!condition) throw new InvalidDataException(note);
    }

    private static string Form(string target, string choice) => JsonSerializer.Serialize(new { target, choice });
    private static Settings Chosen(string target, string choice = "attention", Panel panel = Panel.Overview) =>
        Settings.Read(panel, Form(target, choice), false) ?? throw new InvalidDataException("Settings rejected");

    private static byte[] Fixture(Settings settings, string state = "fresh", string? host = null, long expiry = Now + 70)
    {
        var plans = new[] { "Codex", "Claude", "AG Gemini", "AG Claude/GPT", "Grok" };
        return JsonSerializer.SerializeToUtf8Bytes(new {
            schema = 1, host = host ?? settings.Target, scope = settings.Options.Scope, source = "cached",
            preset = settings.Options.Preset, state, validUntil = expiry, observedAt = Now - 13, ageSeconds = 13,
            title = "1 waiting", detail = "2 busy · 18 MB/s Windows process transfers", compact = "1 waiting · 2 busy",
            waiting = 1, busy = 2, expired = 0, untrusted = Canary,
            metrics = new[] {
                new { id = "agents.waiting", label = "Waiting", value = 1, text = "1", unit = "count" },
                new { id = "ai.power", label = "Estimated AI power", value = 3, text = "3 W", unit = "W" },
                new { id = "ai.transfers", label = "Windows process transfers", value = 400, text = "400 B/s", unit = "B/s" }
            },
            quotas = plans.Select((label, i) => new { provider = i, label, minutes = i % 2 == 0 ? 300 : 10080,
                reset = Now + 600, leftPct = new[] { 0d, 12.5, 37, 84, 100 }[i], account = Canary,
                forecast = i == 0 ? "Limit reached" : "≈14m left", forecastUntil = Now + 77 })
        });
    }

    private static Reading Read(Settings settings, string state = "fresh") =>
        Reading.Parse(Fixture(settings, state), settings.Options, Now);

    private static void CheckCard(Card card)
    {
        using var template = JsonDocument.Parse(card.Template);
        using var payload = JsonDocument.Parse(card.Data);
        Check(template.RootElement.GetProperty("type").GetString() == "AdaptiveCard", "adaptive card");
        Check(card.Template.Contains("$host.isUserContextAuthenticated") && !card.Template.Contains("Action.OpenUrl"), "locked context");
        Check(!card.Data.Contains(Canary) && !card.Template.Contains(Canary) && !card.CustomState.Contains(Canary), "redaction");
        Check(Encoding.UTF8.GetByteCount(card.Data + card.Template) <= 24576, "payload limit");
        Check(!card.CustomState.Contains("leftPct") && !card.CustomState.Contains("waiting"), "settings only");
    }

    private static void Syntax()
    {
        foreach (string target in new[] { "", "-bad", "--fleet", "name/spoof", ".hidden", "x\nz", "a.b", "a b",
                 "a\"-x", "a&run", "@other", "id:" + new string('7', 32), new string('b', 32), new string('q', 33) })
            Check(Settings.Read(Panel.Overview, Form(target, "build"), false) == null, "invalid target");
        foreach (string bad in new[] { "{}", "null", "[]", "{\"target\":\"a\",\"target\":\"b\",\"choice\":\"local\"}",
                 "{\"target\":\"a\",\"choice\":\"attention\",\"args\":\"--watch\"}", Form("a", "quota"), Form("a", "shell") })
            Check(Settings.Read(Panel.Overview, bad, false) == null, "invalid action");
        foreach (var panel in new[] { Panel.Overview, Panel.Plans })
        foreach (var target in new[] { "@local", "builder-2_A", "@fleet" })
        foreach (var option in Settings.Choices(panel))
        {
            var settings = Chosen(target, option.Value, panel);
            Check(Settings.Read(panel, settings.Encode(), true) == settings, "round-trip");
            Check(Settings.Read(panel == Panel.Plans ? Panel.Overview : Panel.Plans, settings.Encode(), true) == null, "wrong definition");
            var args = settings.Options.SnapshotArguments();
            Check(PackagedCli.ValidArguments(args) && !args.Contains("--watch") && args.Last() == "--json", "fixed single read");
            Check(args.Contains("--fleet") == (target == "@fleet") && args.Contains("--machine") == (target == "builder-2_A"), "scope");
        }
        string[] malicious = ["glance", "--preset", "build", "--machine", "--fleet", "--json"];
        Check(!PackagedCli.ValidArguments(malicious), "no switch injection");
    }

    private static void Presentation()
    {
        foreach (var size in new[] { Layout.Medium, Layout.Large })
        foreach (var panel in new[] { Panel.Overview, Panel.Plans })
        foreach (var target in new[] { "@local", "lab_1", "@fleet" })
        {
            var settings = Chosen(target, panel == Panel.Plans ? "pct0" : "attention", panel);
            CheckCard(Cards.Welcome(panel));
            CheckCard(Cards.Configure(panel, null));
            CheckCard(Cards.Configure(panel, settings));
            foreach (string state in new[] { "fresh", "partial", "stale", "unavailable", "denied" })
            {
                var data = Read(settings, state);
                var card = Cards.Show(settings, data, size, Now);
                CheckCard(card);
                var fields = JsonDocument.Parse(card.Data).RootElement;
                Check(fields.GetProperty("host").GetString()!.Contains(settings.Options.Label), "scope label");
                Check(fields.GetProperty("stamp").GetString()!.StartsWith("Cached"), "cached source");
                if (state is "fresh" or "partial")
                {
                    Check(fields.GetProperty("stamp").GetString()!.Contains("13s"), "source age");
                    if (panel == Panel.Plans)
                    {
                        Check(fields.GetProperty("pct0").GetString() == "0% left", "measured zero");
                        Check(fields.GetProperty("img0").GetString()!.StartsWith("data:image/png;base64,"), "embedded PNG");
                        Check(fields.GetProperty("alt0").GetString()!.Contains("0%"), "accessible marker");
                    }
                    else if (size == Layout.Large)
                        Check(card.Data.Contains("Estimated AI power") && card.Data.Contains("Windows process transfers"), "terms");
                }
                else Check(!card.Data.Contains("waiting") && !card.Data.Contains("left") && !card.Data.Contains("data:image"), "clear unusable values");
            }
            var expired = Cards.Show(settings, Read(settings), size, Now + 70);
            Check(expired.Data.Contains("expired") && !expired.Data.Contains("data:image"), "deadline exclusive");
            try
            {
                Reading.Parse(Fixture(settings, host: "wrong-scope"), settings.Options, Now);
                throw new Exception("scope accepted");
            }
            catch (InvalidDataException) { ++checks; }
        }
        var logo = Chosen("builder", "mark1", Panel.Plans);
        var payload = Cards.Show(logo, Read(logo), Layout.Medium, Now);
        Check(payload.Data.Contains("strip0") && payload.Data.Contains("Limit reached") &&
            payload.Data.Contains("14m left"), "branded track and forecast");
        Check(!payload.Data.Contains("\"pct0\"") && payload.Data.Contains("\"alt0\""), "logo-only visual with alternative");
        var plain = Cards.Show(logo, Read(logo), Layout.Medium, Now, images:false);
        Check(plain.Data.Contains("0% left") && !plain.Data.Contains("data:image"), "image fallback");
        var status = Chosen("builder");
        var unsafeText = Read(status) with { Title = "[link](file:///untouched)" };
        try { Cards.Show(status, unsafeText, Layout.Medium, Now); throw new Exception("markup accepted"); }
        catch (InvalidDataException) { ++checks; }
    }

    private sealed class Clock : TimeProvider
    {
        private long current = Now;
        private readonly List<Deadline> timers = [];
        internal void Advance(long seconds)
        {
            current += seconds;
            foreach (var timer in timers.ToArray()) timer.Fire(current);
        }
        public override DateTimeOffset GetUtcNow() => DateTimeOffset.FromUnixTimeSeconds(current);
        public override ITimer CreateTimer(TimerCallback callback, object? state, TimeSpan dueTime, TimeSpan period)
        {
            Check(period == Timeout.InfiniteTimeSpan, "no periodic timer");
            var timer = new Deadline(callback, state, current + (long)dueTime.TotalSeconds);
            timers.Add(timer);
            return timer;
        }
        private sealed class Deadline(TimerCallback callback, object? state, long when) : ITimer
        {
            private bool disposed;
            internal void Fire(long now) { if (!disposed && now >= when) { disposed = true; callback(state); } }
            public bool Change(TimeSpan dueTime, TimeSpan period) => throw new InvalidOperationException();
            public void Dispose() => disposed = true;
            public ValueTask DisposeAsync() { Dispose(); return ValueTask.CompletedTask; }
        }
    }

    private static async Task Lifecycle()
    {
        var clock = new Clock();
        var cards = new List<Card>();
        int calls = 0;
        var pin = new Pin(Panel.Plans, null, Layout.Medium, cards.Add, (choice, _) =>
        {
            ++calls;
            return Task.FromResult(Read(choice));
        }, clock);
        pin.Activate(Layout.Medium);
        pin.Act("refresh");
        pin.Act("edit");
        pin.Act("save", Form("../not-an-alias", "pct0"));
        Check(calls == 0 && cards[^1].CustomState == "", "explicit opt-in");
        pin.Act("save", Form("builder", "pct0"));
        await pin.Pending;
        Check(calls == 1 && cards[^1].Data.Contains("Codex"), "first snapshot");
        pin.Act("next");
        Check(calls == 1 && cards[^1].Data.Contains("AG Gemini") && cards[^1].Data.Contains("AG Claude/GPT"), "next plans");
        pin.Resize(Layout.Large);
        pin.Activate(Layout.Large);
        Check(calls == 1, "resize and repeat activation are local");
        clock.Advance(70);
        Check(calls == 1 && cards[^1].Data.Contains("expired") && !cards[^1].Data.Contains("Codex"), "invalidate without another read");
        var restore = cards[^1].CustomState;
        pin.Deactivate();
        pin.Dispose();
        int count = cards.Count;
        pin.Act("refresh");
        clock.Advance(900);
        Check(cards.Count == count && calls == 1, "unpin stops everything");

        var first = new TaskCompletionSource<Reading>(TaskCreationOptions.RunContinuationsAsynchronously);
        var begun = new TaskCompletionSource(TaskCreationOptions.RunContinuationsAsynchronously);
        using var next = new Pin(Panel.Plans, restore, Layout.Medium, cards.Add, (settings, _) =>
        {
            if (settings.Target == "@fleet") return Task.FromResult(Reading.Empty("denied", "Denied"));
            begun.TrySetResult();
            return first.Task;
        }, new Clock());
        next.Activate(Layout.Medium);
        await begun.Task.WaitAsync(TimeSpan.FromSeconds(3));
        var late = next.Pending;
        next.Act("edit");
        next.Act("save", Form("@fleet", "pct2"));
        await next.Pending;
        first.SetResult(Read(Chosen("builder", "pct0", Panel.Plans)));
        await late;
        Check(cards[^1].Data.Contains("denied") && !cards[^1].Data.Contains("builder") && !cards[^1].Data.Contains("Codex"), "retired scope");
        next.Act("stop");
        Check(cards[^1].CustomState == "" && !cards[^1].Data.Contains("builder"), "withdraw opt-in");
        next.Act("fleet");
        await next.Pending;
        Check(cards[^1].Data.Contains("denied") && cards[^1].CustomState.Contains("@fleet"), "direct Fleet action");
    }

    private static void Artwork(string? directory)
    {
        var unique = new HashSet<string>();
        for (int provider = 0; provider <= 4; ++provider)
        for (int palette = 0; palette <= 5; ++palette)
        foreach (int remaining in new[] { 0, 37, 84, 100 })
        {
            var q = new Quota(provider, "Plan", remaining, 300, Now + 60);
            var uri = PlanImage.DataUri(q, palette)!;
            var png = Convert.FromBase64String(uri.Split(',')[1]);
            Check(png.AsSpan().StartsWith(new byte[] { 137, 80, 78, 71, 13, 10, 26, 10 }) && png.Length < 8192, "PNG bounds");
            if (palette == 0) Check(unique.Add(uri), "different provider/depletion artwork");
            if (directory != null && palette == 0 && remaining == (provider == 3 ? 84 : 37))
                File.WriteAllBytes(Path.Combine(directory, "plan" + provider + ".png"), png);
        }
    }

    static async Task Main(string[] args)
    {
        if (args.Length > 1) throw new ArgumentException();
        Syntax();
        Artwork(args.SingleOrDefault());
        Presentation();
        await Lifecycle();
        foreach (int n in new[] { 0, 1, 16_384, 16_385 })
        {
            try
            {
                var output = await Snapshot.PayloadAsync(new MemoryStream(new byte[n]), CancellationToken.None);
                Check(output.Length == n && n is > 0 and <= 16_384, "reader bound");
            }
            catch (InvalidDataException) { Check(n is 0 or 16_385, "valid output was refused"); }
        }
        Console.WriteLine($"PASS {checks} Windows widget assertions using synthetic snapshots and shared artwork.");
    }
}
