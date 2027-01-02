using System.Globalization;
using System.Text.Json;
using AgentMeter.PowerToys;
using AgentMeter.Widgets;

namespace AgentMeter.Rainmeter;

// This executable only handles synthetic snapshots and builds a fixed set
// of skin resources. It does not load Rainmeter or launch the CLI.
internal static class Protocol
{
    private const long Now = 1_900_000_000;
    private static int checks;
    private static void Check(bool ok)
    {
        if (!ok) throw new Exception($"Rainmeter assertion {checks + 1} failed");
        ++checks;
    }
    private static void Reject(Action action)
    {
        try { action(); }
        catch (InvalidDataException) { Check(true); return; }
        throw new Exception("Invalid reading was accepted.");
    }

    private static void Paint(string root)
    {
        const int size = PlanImage.Edge, width = size * 10, height = size * 11;
        var target = Directory.CreateDirectory(Path.Combine(root, "Marks"));
        var signature = new HashSet<string>();
        for (int palette = 0; palette < 6; ++palette)
        for (int provider = 0; provider < 5; ++provider)
        {
            var atlas = new byte[width * height * 4];
            var bars = new byte[PlanImage.Width * PlanImage.Height * 101 * 4];
            byte[]? empty = null;
            for (int frame = 0; frame <= 100; ++frame)
            {
                var pixels = PlanImage.Pixels(new(provider, "Test", frame, 300, Now + 300), palette);
                Check(pixels is { Length: size * size * 4 });
                if (frame == 0) empty = pixels;
                if (frame == 100)
                {
                    Check(!pixels!.SequenceEqual(empty!));
                    if (palette == 0) Check(signature.Add(Convert.ToHexString(pixels!)));
                }
                for (int y = 0; y < size; ++y)
                    Buffer.BlockCopy(pixels!, y * size * 4, atlas,
                        ((frame / 10 * size + y) * width + frame % 10 * size) * 4, size * 4);
                var track = PlanImage.Track(provider, palette, frame);
                Buffer.BlockCopy(track, 0, bars, frame * track.Length, track.Length);
            }
            File.WriteAllBytes(Path.Combine(target.FullName, $"{palette}-{provider}.png"),
                PlanImage.Png(width, height, atlas));
            File.WriteAllBytes(Path.Combine(target.FullName, $"Bar-{palette}-{provider}.png"),
                PlanImage.Png(PlanImage.Width, 101 * PlanImage.Height, bars));
        }
    }

    public static int Main(string[] args)
    {
        CultureInfo.CurrentCulture = CultureInfo.InvariantCulture;
        if (args.Length != 1 || Directory.Exists(args[0])) return 2;
        var cases = new Dictionary<string,string>();
        var headless = new View(1, 1, 0);
        var local = new View(2, 0, 0);
        var fleet = new View(3, 1, 0);
        var named = headless.Select("build-7")!;
        Check(named.SnapshotArguments().SequenceEqual(["glance", "--preset", "quota", "--machine", "build-7", "--json"]));
        Check(fleet.Select("ignored")!.SnapshotArguments().SequenceEqual(["glance", "--preset", "fleet", "--fleet", "--json"]));
        Check(local.Select("")!.SnapshotArguments().SequenceEqual(["glance", "--preset", "build", "--json"]));
        foreach (string invalid in new[] { "", "--fleet", "abc!", "host.exe", "D:/path", "a b", new string('b',32), new string('x',33) })
            Check(headless.Select(invalid) == null);
        foreach (string bad in new[] { "2,0,01", "0,0,0", "1,3,0", "1,2,-1", "3,1,11", "2,0,0,0", "1,1,1 &", "x,1,1" })
            Check(!View.TryParse(bad.Split(','), out _));
        Check(View.TryParse(["3","2","10"], out var parsed) && parsed.Key == 3210);
        Check(Projection.Frame(0) == 0 && Projection.Frame(0.01) == 1 && Projection.Frame(99.9) == 99 && Projection.Frame(100) == 100);
        var partial = PlanImage.Track(0, 0, 50);
        var full = PlanImage.Track(0, 0, 100);
        var empty = PlanImage.Track(0, 0, 0);
        Check(Convert.ToHexString(partial[..3]) == "407CF6" && Convert.ToHexString(partial[588..591]) == "6D78FB");
        Check(partial[592..].Take(592).SequenceEqual(empty.Take(592)) && full[1180] == 0x6D);
        Check(PlanImage.Track(2,0,50).SequenceEqual(PlanImage.Track(3,0,50)));
        Check(PlanImage.Track(2,5,50)[0] == 255 && PlanImage.Track(2,5,50)[1] == 216);
        var plans = new object[] {
            new { provider = 3, label = "AG Claude/GPT", leftPct = 0, minutes = 300, reset = Now + 60,
                forecast = "Limit reached", forecastUntil = Now + 38 },
            new { provider = 2, label = "AG Gemini", leftPct = 0.4, minutes = 10080, reset = Now + 600,
                forecast = "≈14m left", forecastUntil = Now + 60 },
            new { provider = 1, label = "Claude", leftPct = 75.3, minutes = 300, reset = Now + 90 },
            new { provider = 0, label = "Codex", leftPct = 100, minutes = 300, reset = Now + 490 },
            new { label = "Other", leftPct = 100, minutes = 300, reset = Now + 90 }
        };
        byte[] Payload(Options target, string host, string state, int schema = 1) => JsonSerializer.SerializeToUtf8Bytes(new {
            schema, host, state, scope = target.Scope, source = "cached", preset = target.Preset,
            observedAt = Now - 17, validUntil = Now + 80, quotas = plans,
            metrics = new[] { new { label = "Windows process transfers", text = "7.3 MB/s" },
                new { label = "Estimated AI power", text = "2.1 W" }, new { label = "AI CPU", text = "<0.1%" } },
            title = "7.3 MB/s Windows process transfers", compact = "Test", detail = "Opaque / omitted"
        });
        string[] Emit(string key, View view, Reading reading, long now = Now)
        {
            var raw = Projection.Packet(view, view.Select("build-7"), reading, now);
            cases.Add(key, raw);
            Check(raw.StartsWith("AM1|") && raw.EndsWith('|') && raw.Length <= 2048 &&
                raw.All(c => c >= 32 && c <= 126 && !"\\!;[]#".Contains(c)));
            var fields = raw.Split('|')[1..^1];
            Check(fields.Length == 34 && fields.All(s => s.Length > 0));
            return fields;
        }
        var reading = Reading.Parse(Payload(named, "build-7", "fresh"), named, Now);
        var q = Emit("plans", headless, reading);
        Check(q[0] == "1100" && q[2] == (Now + 38).ToString() && q[4] == "build-7" && q[8] == "1/2" && q[9] == "1");
        Check(q[11] == "AG Claude/GPT" && q[12].Contains("Limit reached") && q[13] == "0% left" &&
            q[14] == "1" && q[15] == "3" && q[16] == "0" && q[17] == "0");
        Check(q[19].Contains("about 14m left") && q[20] == "<1% left" && q[22] == "2" && q[23] == "48");
        var next = Emit("next", headless with { Page = 1 }, reading);
        Check(next[8] == "2/2" && next[9] == "0" && next[10] == "2" && next[17] == "480" && next[21] == "0");
        Check(Emit("deadline", headless, reading, Now + 38)[5] == "Expired");
        foreach (var state in new[] { "stale", "denied", "unavailable" })
        {
            var result = Emit(state, headless, Reading.Parse(Payload(named, "build-7", state), named, Now));
            Check(result[2] == "0" && result[3] == "0" && result[10] == "0" && result[11] == "-" && result[13] == "-");
        }
        var build = Emit("build", local, Reading.Parse(Payload(local.Select("")!, "@local", "fresh"), local.Select("")!, Now));
        Check(build[11] == "Windows process transfers" && build[13] == "7.3 MB/s" && build[18] == "Estimated AI power");
        var summary = Emit("fleet", fleet, new Reading("partial","1/2 reporting","",Now-20,Now+33,
            [new("Reporting","1"),new("Computers","2"),new("Verified waits","0")],[]));
        Check(summary[3] == "1" && summary[4] == "Fleet" && summary[5] == "Partial" && summary[27] == "0");
        Reject(() => Reading.Parse(Payload(named,"build-7","fresh",0),named,Now));
        Reject(() => Reading.Parse(Payload(named,"unrelated","fresh"),named,Now));
        Reject(() => Reading.Parse(Payload(named,"build-7","fresh"),local.Select("")!,Now));
        foreach (string injection in new[] { "Other|1", "#@#file", "[!Refresh]", "a;b", "https://bad", "C:\\private", "raw/path" })
            Reject(() => Projection.Packet(headless, named,
                reading with { Quotas = [new(4, injection, 12, 300, Now + 30)] }, Now));
        Check(!Projection.Packet(headless, null, reading, Now).Contains("Claude"));
        Directory.CreateDirectory(args[0]);
        File.WriteAllBytes(Path.Combine(args[0],"packets.json"), JsonSerializer.SerializeToUtf8Bytes(cases));
        Paint(args[0]);
        Console.WriteLine($"Rainmeter protocol and artwork passed {checks} checks.");
        return 0;
    }
}
