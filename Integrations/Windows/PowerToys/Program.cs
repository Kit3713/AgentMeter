using System.Runtime.InteropServices;
using Microsoft.CommandPalette.Extensions;

namespace AgentMeter.PowerToys;

internal static class Program
{
    [DllImport("combase.dll", ExactSpelling = true)]
    [DefaultDllImportSearchPaths(DllImportSearchPath.System32)]
    private static extern int RoInitialize(uint type);

    [DllImport("combase.dll", ExactSpelling = true)]
    [DefaultDllImportSearchPaths(DllImportSearchPath.System32)]
    private static extern void RoUninitialize();

    [MTAThread]
    private static int Main(string[] args)
    {
        // COM may append its own activation switches. Never forward them.
        if (args.Length == 0 || args[0] != "-RegisterProcessAsComServer") return 0;
        Marshal.ThrowExceptionForHR(RoInitialize(1)); // RO_INIT_MULTITHREADED
        try
        {
            using var stopped = new ManualResetEvent(false);
            using var extension = new MeterExtension(stopped);
            using var server = new ExtensionServer();
            server.RegisterExtension(() => extension, restrictToMicrosoftExtensionHosts: true);
            stopped.WaitOne();
            return 0;
        }
        finally { RoUninitialize(); }
    }
}

[Guid("A72094C8-3778-47B4-A336-0890D1E7E2E4")]
public sealed partial class MeterExtension : IExtension, IDisposable
{
    private readonly ManualResetEvent _stopped;
    private readonly Lazy<MeterProvider> _provider = new(() => new MeterProvider());
    private int _closed;

    internal MeterExtension(ManualResetEvent stopped) => _stopped = stopped;

    public object? GetProvider(ProviderType providerType) =>
        providerType == ProviderType.Commands && Volatile.Read(ref _closed) == 0 ? _provider.Value : null;

    public void Dispose()
    {
        if (Interlocked.Exchange(ref _closed, 1) != 0) return;
        if (_provider.IsValueCreated) _provider.Value.Dispose();
        _stopped.Set();
    }
}
