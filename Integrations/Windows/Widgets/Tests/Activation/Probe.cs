using System.Diagnostics;
using System.Runtime.InteropServices;
using System.Text;
using System.Text.Json;
using AgentMeter.PowerToys;
using AgentMeter.WindowsOutside;
using Microsoft.Windows.Widgets.Providers;

namespace AgentMeter.Widgets;

// Separate test binary, excluded from the MSIX. No installed applications,
// package registration, desktop surfaces, account or network access.
internal static class Probe
{
    [DllImport("ole32.dll", ExactSpelling = true)]
    private static extern int CoCreateInstance(in Guid clsid, nint outer, uint context, in Guid iid, out nint instance);

    private static void Check(bool ok, string label)
    {
        if (!ok) throw new InvalidDataException(label);
    }

    private static void ComActivation()
    {
        Check(Program.Activation(["-RegisterProcessAsComServer"]), "manifest arguments");
        Check(!Program.Activation([]) && !Program.Activation(["-RegisterProcessAsComServer", "glance"]), "closed activation");
        // Dynamic process-lifetime registration under a random test ID cannot
        // install or activate the production provider or replace a real pin.
        Guid id = Guid.NewGuid();
        Program.Register(id, server =>
        {
            Guid first = typeof(IWidgetProvider).GUID, second = typeof(IWidgetProvider2).GUID;
            Check(first != Guid.Empty && second != Guid.Empty && first != second, "projection identifiers");
            var factory = new Factory(server);
            Check(factory.CreateInstance(1, ref first, out var refused) < 0 && refused == 0, "aggregation");
            Marshal.ThrowExceptionForHR(CoCreateInstance(in id, 0, 4, in first, out nint provider));
            Check(provider != 0, "out-of-process class factory");
            try
            {
                Marshal.ThrowExceptionForHR(Marshal.QueryInterface(provider, in second, out nint custom));
                Check(custom != 0, "customization interface");
                Marshal.Release(custom);
            }
            finally { Marshal.Release(provider); }
        });
    }

    private static async Task<Reading> Call(string root, Settings settings)
    {
        var info = PackagedCli.StartInfo(settings.Options.SnapshotArguments());
        Check(info.Environment.Keys.All(k => !k.Contains("TOKEN") && !k.Contains("SECRET")), "clean environment");
        foreach (string key in new[] { "AGENTMETER_TEST_HOME", "HOME", "USERPROFILE", "LOCALAPPDATA", "APPDATA", "TEMP", "TMP" })
            info.Environment[key] = root;
        using var timeout = new CancellationTokenSource(TimeSpan.FromSeconds(15));
        using var child = new Process { StartInfo = info };
        Check(child.Start(), "stock reader start");
        try
        {
            child.StandardInput.Close();
            Task drain = PackagedCli.DiscardErrors(child, timeout.Token);
            byte[] payload = await Snapshot.PayloadAsync(child.StandardOutput.BaseStream, timeout.Token);
            await child.WaitForExitAsync(timeout.Token);
            await drain;
            Check(child.ExitCode == 0, "stock reader status");
            string text = Encoding.UTF8.GetString(payload);
            Check(!text.Contains("private-canary") && !text.Contains("1122334411223344") && !text.Contains(root),
                "no installation ID, profile or raw fields");
            return Reading.Parse(payload, settings.Options, DateTimeOffset.UtcNow.ToUnixTimeSeconds());
        }
        finally { if (!child.HasExited) child.Kill(entireProcessTree: false); }
    }

    private static async Task Reader()
    {
        var home = Directory.CreateTempSubdirectory("AgentMeter-board-fixture-");
        try
        {
            File.WriteAllBytes(Path.Combine(home.FullName, ".agentmeter-test"), []);
            var local = Settings.Defaults(Panel.Overview);
            Check((await Call(home.FullName, local)).State == "unavailable", "empty isolated profile");
            string folder = Directory.CreateDirectory(Path.Combine(home.FullName, "data", "DirectFleet")).FullName;
            string path = Path.Combine(folder, "builder.agentmeter.json");
            long t = DateTimeOffset.UtcNow.ToUnixTimeSeconds();
            byte[] fixture = JsonSerializer.SerializeToUtf8Bytes(new
            {
                version = 1, id = "builder", machineID = "11223344112233441122334411223344",
                platform = "Windows", timestamp = t, cores = 8, sampleSeconds = 5, linked = 1, measured = 1,
                runtimes = Array.Empty<string>(), tools = Array.Empty<string>(),
                aiCPUPercent = 45, aiMemoryBytes = 25_000_000, writeBytesPerSecond = 600,
                childWriteBytesPerSecond = 340, busy = 2,
                waiting = new { observed = t, tools = new[] { new { tool = "Claude", count = 1, oldestWaitSince = t - 20 } } }
            });
            File.WriteAllBytes(path, fixture);
            var machine = Settings.Read(Panel.Overview, """{"target":"builder","choice":"build"}""", false)!;
            var remote = await Call(home.FullName, machine);
            Check(remote.Metrics.Any(m => m.Label == "Windows process transfers" && m.Text == "600 B/s"), "selected Windows units");
            Check(Cards.Show(machine, remote, Layout.Large, t).Data.Contains("builder"), "correct machine on card");
            var fleet = await Call(home.FullName, Settings.Quick(Panel.Overview, true));
            Check(fleet.State is "fresh" or "partial" && fleet.Metrics.Length != 0, "Fleet snapshot");
            Check((await Call(home.FullName, local)).State == "unavailable", "no selected-to-local fallback");
            Check(File.ReadAllBytes(path).SequenceEqual(fixture), "immutable saved report");
        }
        finally { home.Delete(recursive: true); }
    }

    [MTAThread]
    private static void Main()
    {
        ComActivation();
        Reader().GetAwaiter().GetResult();
        Console.WriteLine("PASS transient COM activation, both widget interfaces and isolated local, selected and Fleet CLI reads");
    }
}
