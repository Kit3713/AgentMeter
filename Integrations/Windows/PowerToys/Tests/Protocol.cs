using AgentMeter.PowerToys;
using AgentMeter.WindowsOutside;
using System.Text;
using System.Text.Json;
using System.Text.Json.Nodes;

static class ProtocolTests
{
    private const long Now = 1_800_000_000;
    private static int _checks;
    private static void Check(bool ok)
    {
        if (!ok) throw new InvalidOperationException("Check " + (_checks+1) + " failed");
        ++_checks;
    }
    private static string Data(Options o, string state = "fresh") => JsonSerializer.Serialize(new
    {
        schema = 1, scope = o.Scope, host = o.Scope == "machine" ? o.Machine.ToLowerInvariant() : "@" + o.Scope,
        preset = o.Preset, source = "cached", state, observedAt = Now - 17, ageSeconds = 17,
        validUntil = Now + 35, compact = "2 busy", detail = "No alerts", title = "2 busy",
        metrics = new[] { new { label = "Windows process transfers", text = "11 MB/s" } },
        quotas = new[]
        {
            new { label = "Claude", provider = 1, leftPct = 15.0, minutes = 300, reset = Now + 8640 },
            new { label = "AG Claude/GPT", provider = 3, leftPct = 3.4, minutes = 10080, reset = Now + 20 }
        }
    });
    private static Reading Read(string json, Options? options = null) =>
        Reading.Parse(Encoding.UTF8.GetBytes(json), options ?? new Options(), Now);

    private static void Reject(string data)
    {
        try { Read(data); }
        catch (Exception ex) when (ex is InvalidDataException or JsonException or KeyNotFoundException or
                                             FormatException or InvalidOperationException) { Check(true); return; }
        Check(false);
    }

    private static async Task Streams()
    {
        var o = new Options();
        string data = Data(o);
        var received = new List<Reading>();
        Task Apply(Reading frame) { received.Add(frame); return Task.CompletedTask; }
        using var input = new MemoryStream(Encoding.UTF8.GetBytes(data + "\r\n" + Data(o, "denied") + "\n"));
        await MeterFeed.Pump(input, o, Apply, () => Now, CancellationToken.None);
        Check(received.Count == 2 && received[0].Metrics.Length == 1 && received[1].Metrics.Length == 0);

        foreach (var forbidden in new[] { data, new string('a', 16387) + "\n" })
        {
            using var malformed = new MemoryStream(Encoding.UTF8.GetBytes(forbidden));
            try { await MeterFeed.Pump(malformed, o, Apply, () => Now, CancellationToken.None); }
            catch (InvalidDataException) { Check(true); continue; }
            Check(false);
        }
        // A still-open reader that stops producing data must lose its live values at expiry.
        var single = JsonNode.Parse(data)!;
        single["validUntil"] = Now+1;
        await using var pipe = new BlockingStream(Encoding.UTF8.GetBytes(single.ToJsonString() + "\n"));
        using var cts = new CancellationTokenSource(TimeSpan.FromSeconds(4));
        received.Clear();
        try
        {
            await MeterFeed.Pump(pipe, o, frame =>
            {
                received.Add(frame);
                if (frame.State == "stale") cts.Cancel();
                return Task.CompletedTask;
            }, () => Now, cts.Token);
        }
        catch (OperationCanceledException) when (cts.IsCancellationRequested) { }
        Check(received.Count == 2 && received[1].State == "stale" && received[1].Quotas.Length == 0);
    }

    private sealed class BlockingStream(byte[] data) : MemoryStream(data)
    {
        public override async ValueTask<int> ReadAsync(Memory<byte> buffer, CancellationToken token = default)
        {
            if (Position >= Length) await Task.Delay(Timeout.Infinite, token);
            return await base.ReadAsync(buffer, token);
        }
    }

    private static async Task Lifecycle()
    {
        var started = new TaskCompletionSource(TaskCreationOptions.RunContinuationsAsynchronously);
        var finished = new TaskCompletionSource(TaskCreationOptions.RunContinuationsAsynchronously);
        int concurrent = 0, peak = 0, attempts = 0;
        using var feed = new MeterFeed((_, _) => Task.CompletedTask, async (options, send, token) =>
        {
            int active = Interlocked.Increment(ref concurrent);
            peak = Math.Max(peak, active);
            Interlocked.Increment(ref attempts);
            if (options.Scope == "local") started.SetResult(); else finished.SetResult();
            try { await Task.Delay(Timeout.Infinite, token); }
            finally { Interlocked.Decrement(ref concurrent); }
        });
        var first = feed.Restart(new Options());
        await started.Task.WaitAsync(TimeSpan.FromSeconds(5));
        var second = feed.Restart(new Options(Scope: "fleet"));
        await finished.Task.WaitAsync(TimeSpan.FromSeconds(5));
        await feed.Restart(null);
        await Task.WhenAll(first, second).WaitAsync(TimeSpan.FromSeconds(5));
        Check(concurrent == 0 && peak == 1 && attempts == 2);
        await feed.Restart(new Options(Scope: "machine", Machine: "--help"));
        Check(attempts == 2);
        feed.Dispose();
        await feed.Restart(new Options());
        Check(attempts == 2);
    }

    public static async Task Main()
    {
        foreach (string scope in new[] { "local", "machine", "fleet" })
        foreach (string preset in new[] { "attention", "quota", "build", "local", "fleet" })
        {
            Options o = new(scope, "Builder-2", preset);
            Check(PackagedCli.ValidArguments(o.Arguments()) && PackagedCli.ValidArguments(o.SnapshotArguments()));
            var reading = Read(Data(o, "partial"), o);
            Check(reading.State == "partial" && reading.Expires == Now+20 &&
                  reading.Metrics.Single().Label == "Windows process transfers");
            Check(reading.DockQuotas(o).First().Provider == 3);
            Check(reading.DockQuotas(o with { Window = 300 }).Single().Provider == 1);
            foreach (string state in new[] { "denied", "unavailable", "stale" })
            {
                var masked = Read(Data(o, state), o);
                Check(masked.State == state && masked.Metrics.Length == 0 && masked.Quotas.Length == 0 &&
                      !masked.Compact.Contains("busy") && masked.Detail == "");
            }
        }
        foreach (string alias in new[] { "", "--fleet", "a b", "a&b", "a.b", "@local", "X\n", "../other",
                                         "x|x", "x\0", "x\ufeff", "東京", new string('a', 33) })
        {
            Check(!new Options("machine", alias).Valid);
            Check(!PackagedCli.ValidArguments(["glance","--preset","build","--machine",alias,"--json"]));
        }
        Check(!PackagedCli.ValidArguments(["glance","--preset","quota","--machine","msi","--fleet","--json"]));
        Check(!PackagedCli.ValidArguments(["glance","--preset","quota","--json","--watch","--interval","1"]));
        Check(!PackagedCli.ValidArguments(["doctor", "--privacy", "--json"]));
        var data = Data(new Options());
        var waits = JsonNode.Parse(data)!;
        waits["metrics"]![0]!["label"] = "Waiting";
        Check(Read(waits.ToJsonString()).Metrics[0].Label == "Verified waits");
        waits["waitingComplete"] = false;
        Check(Read(waits.ToJsonString()).Metrics[0].Label == "Verified waits");
        waits["waitingComplete"] = true;
        Check(Read(waits.ToJsonString()).Metrics[0].Label == "Waiting");
        var forecasts = JsonNode.Parse(data)!;
        var window = forecasts["quotas"]![0]!;
        window["forecast"] = "≈20m left";
        Check(Read(forecasts.ToJsonString()).Quotas[0].Forecast is null);
        window["forecastUntil"] = Now;
        Check(Read(forecasts.ToJsonString()).Quotas[0].Forecast is null);
        window["forecastUntil"] = Now+8;
        var estimated = Read(forecasts.ToJsonString());
        Check(estimated.Quotas[0].Forecast == "≈20m left" && estimated.Expires == Now+8);
        Reject(data.Replace("\"schema\":1", "\"schema\":1,\"schema\":1"));
        Reject(data.Replace("\"schema\":1", "\"schema\":2"));
        Reject(data.Replace("@local", "other"));
        Reject(data.Replace("attention", "other"));
        Reject(data.Replace("cached", "network"));
        Reject(data.Replace("fresh", "invalid"));
        Reject(data.Replace("2 busy", "bad\\ntext"));
        Reject(data.Replace("3.4", "1000.0"));
        Reject(data.Replace("10080", "120"));
        Reject(new string('x', 16385));
        var missing = JsonNode.Parse(data)!;
        missing["validUntil"] = null;
        Check(Read(missing.ToJsonString()).Metrics.Length == 0);
        missing["validUntil"] = Now;
        Check(Read(missing.ToJsonString()).State == "stale");
        await Streams();
        await Lifecycle();
        Console.WriteLine("PASS " + _checks + " PowerToys checks across scopes, expiry, redaction and reader lifecycle");
    }
}
