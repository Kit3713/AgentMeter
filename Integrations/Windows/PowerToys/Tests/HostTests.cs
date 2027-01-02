using AgentMeter.PowerToys;
using AgentMeter.WindowsOutside;
using Microsoft.CommandPalette.Extensions;
using Microsoft.CommandPalette.Extensions.Toolkit;
using System.Diagnostics;
using Windows.Foundation;

// Runs in a standalone directory on Windows. Never registers an extension, touches
// a live profile, activates PowerToys, opens a UI, or changes an installed app.
internal static class HostTests
{
    private static void Check(bool ok, string message)
    {
        if (!ok) throw new InvalidDataException(message);
    }

    private static async Task Host()
    {
        var first = new TaskCompletionSource(TaskCreationOptions.RunContinuationsAsynchronously);
        var revoke = new TaskCompletionSource(TaskCreationOptions.RunContinuationsAsynchronously);
        var stopped = new TaskCompletionSource(TaskCreationOptions.RunContinuationsAsynchronously);
        var denied = new TaskCompletionSource(TaskCreationOptions.RunContinuationsAsynchronously);
        int started = 0;
        using var provider = new MeterProvider(async (_, send, cancellation) =>
        {
            Interlocked.Increment(ref started);
            long now = DateTimeOffset.UtcNow.ToUnixTimeSeconds();
            await send(new Reading("partial", "2 busy", "Saved summary", now-3, now+40,
                [new Metric("Estimated AI power", "3 W")],
                [new Quota(3, "AG Claude/GPT", 8.5, 10080, now+300)]));
            first.TrySetResult();
            await revoke.Task.WaitAsync(cancellation);
            await send(Reading.Empty("denied", "Access unavailable"));
            denied.TrySetResult();
            try { await Task.Delay(Timeout.Infinite, cancellation); }
            finally { stopped.TrySetResult(); }
        }, persist: false);
        var commands = ((ICommandProvider)provider).TopLevelCommands();
        var bands = ((ICommandProvider3)provider).GetDockBands();
        Check(commands.Length == 1 && bands.Length == 2, "Expected one command and two Dock bands.");
        Check(provider.Settings is not null, "Missing settings.");
        Check(bands.All(x => !string.IsNullOrWhiteSpace(x.Command.Id) &&
            provider.GetCommandItem(x.Command.Id) == x), "Invalid band identity.");
        var details = (IListPage)commands[0].Command;
        var summary = (IListPage)bands[0].Command;
        var plans = (IListPage)bands[1].Command;
        Check(started == 0, "Enumeration alone started a reader.");
        int updates = 0;
        TypedEventHandler<object, IItemsChangedEventArgs> changed = (_, _) => Interlocked.Increment(ref updates);
        details.ItemsChanged += changed;
        plans.ItemsChanged += changed;
        summary.ItemsChanged += changed;
        await first.Task.WaitAsync(TimeSpan.FromSeconds(10));
        var item = plans.GetItems().Single();
        Check(Volatile.Read(ref started)==1 && Volatile.Read(ref updates)>0, "Live pages must share one reader.");
        Check(item.Title.Contains("8.5%") && item.Subtitle.Contains("AG Claude/GPT"), "Quota display failed.");
        Check(item.Icon?.Light?.Data != null && item.Icon.Dark?.Data != null, "Missing light or dark PNG.");
        using var icon = await item.Icon!.Dark!.Data!.OpenReadAsync();
        Check(icon.Size > 100, "Quota logo stream empty.");
        Check(summary.GetItems().Single().Title == "2 busy" &&
            details.GetItems().Any(i => i.Title.Contains("Estimated AI power")), "Live reading failed.");
        summary.ItemsChanged -= changed;
        details.ItemsChanged -= changed;
        Check(!stopped.Task.IsCompleted, "Unsubscribing another page stopped a live band.");
        revoke.TrySetResult();
        await denied.Task.WaitAsync(TimeSpan.FromSeconds(5));
        Check(!plans.GetItems().Any(x => x.Title.Contains("8.5%") || x.Subtitle.Contains("AG Claude/GPT")),
            "Revoked readings remained in the band.");
        plans.ItemsChanged -= changed;
        await stopped.Task.WaitAsync(TimeSpan.FromSeconds(5));
        for (int providerId=0; providerId<=4; providerId++)
        for (int palette=0; palette<=5; palette++)
        {
            var full = QuotaIcons.Pixels(providerId, 100, palette, true);
            var empty = QuotaIcons.Pixels(providerId, 0, palette, true);
            Check(!full.SequenceEqual(empty), "Quota artwork did not respond to depletion.");
        }
        Console.WriteLine("PASS SDK provider, two visible Dock bands, shared lifecycle, signed-out state and in-memory icons");
    }

    private static async Task Reader()
    {
        var sandbox = Directory.CreateTempSubdirectory("AgentMeter-Dock-test-");
        try
        {
            File.WriteAllText(Path.Combine(sandbox.FullName, ".agentmeter-test"), "");
            foreach (var options in new[] { new Options(), new Options("machine", "missing"), new Options("fleet") })
            {
                ProcessStartInfo start = PackagedCli.StartInfo(options.SnapshotArguments());
                Check(!start.UseShellExecute && start.CreateNoWindow && start.RedirectStandardOutput &&
                    start.RedirectStandardError && !start.Environment.ContainsKey("AGENTMETER_TEST_HOME"),
                    "Unexpected inherited CLI configuration.");
                foreach (string key in new[] { "AGENTMETER_TEST_HOME","HOME","APPDATA","LOCALAPPDATA","USERPROFILE","TMP","TEMP" })
                    start.Environment[key] = sandbox.FullName;
                using var token = new CancellationTokenSource(TimeSpan.FromSeconds(20));
                using var process = Process.Start(start) ?? throw new InvalidOperationException();
                using var cleanup = token.Token.Register(() =>
                {
                    try { if (!process.HasExited) process.Kill(); } catch (InvalidOperationException) { }
                });
                process.StandardInput.Close();
                var ignore = PackagedCli.DiscardErrors(process, token.Token);
                var output = new byte[16387];
                int bytes = await process.StandardOutput.BaseStream.ReadAtLeastAsync(
                    output, output.Length, throwOnEndOfStream: false, cancellationToken: token.Token);
                await process.WaitForExitAsync(token.Token);
                await ignore;
                Check(bytes < output.Length && process.ExitCode == 0, "Fixture reader failed.");
                while (bytes > 0 && (output[bytes-1] == '\n' || output[bytes-1] == '\r')) --bytes;
                var view = Reading.Parse(output.AsMemory(0, bytes), options, DateTimeOffset.UtcNow.ToUnixTimeSeconds());
                Check(view.Quotas.Length == 0, "A new isolated home should have no plans.");
            }
        }
        finally { sandbox.Delete(recursive: true); }
        Console.WriteLine("PASS bundled CLI local, missing reporter and Fleet using an empty synthetic home");
    }

    [MTAThread]
    private static async Task Main()
    {
        await Host();
        await Reader();
    }
}
