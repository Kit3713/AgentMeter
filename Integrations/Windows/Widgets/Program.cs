using System.Runtime.InteropServices;
using System.Security.Principal;
using Microsoft.Windows.Widgets.Providers;
using Windows.ApplicationModel;
using WinRT;

namespace AgentMeter.Widgets;

[ComImport, Guid("00000001-0000-0000-C000-000000000046"), InterfaceType(ComInterfaceType.InterfaceIsIUnknown)]
internal interface IClassFactory
{
    [PreserveSig] int CreateInstance(nint outer, ref Guid iid, out nint instance);
    [PreserveSig] int LockServer([MarshalAs(UnmanagedType.Bool)] bool hold);
}

[ComVisible(true), ClassInterface(ClassInterfaceType.None)]
internal sealed class Factory(Server server) : IClassFactory
{
    public int CreateInstance(nint outer, ref Guid iid, out nint instance)
    {
        instance = 0;
        if (outer != 0) return unchecked((int)0x80040110); // CLASS_E_NOAGGREGATION
        nint pointer = 0;
        try
        {
            pointer = MarshalInspectable<IWidgetProvider>.FromManaged(new Provider(server));
            return Marshal.QueryInterface(pointer, in iid, out instance);
        }
        catch (Exception) { return unchecked((int)0x80004005); }
        finally { if (pointer != 0) Marshal.Release(pointer); }
    }

    public int LockServer(bool hold) { server.Lock(hold); return 0; }
}

internal static class Program
{
    internal static readonly Guid ClassId = new("361D89A6-7618-4BD7-A229-1C33B3E5D47B");
    internal const string Identity = "Kit3713.AgentMeter.Widgets";

    [DllImport("ole32.dll", ExactSpelling = true)]
    private static extern int CoRegisterClassObject(in Guid clsid, [MarshalAs(UnmanagedType.IUnknown)] object factory,
        uint context, uint flags, out uint cookie);
    [DllImport("ole32.dll", ExactSpelling = true)]
    private static extern int CoRevokeClassObject(uint cookie);
    [DllImport("combase.dll", ExactSpelling = true)]
    private static extern int RoInitialize(uint mode);
    [DllImport("combase.dll", ExactSpelling = true)]
    private static extern void RoUninitialize();

    // In-process lifetime registration only. The MSIX supplies the durable
    // mapping from the widget definition to its out-of-process COM class.
    internal static void Register(Guid clsid, Action<Server> run)
    {
        Marshal.ThrowExceptionForHR(RoInitialize(1)); // RO_INIT_MULTITHREADED
        try
        {
            ComWrappersSupport.InitializeComWrappers();
            using var server = new Server();
            var factory = new Factory(server);
            Marshal.ThrowExceptionForHR(CoRegisterClassObject(in clsid, factory, 4, 1, out uint cookie));
            try { run(server); }
            finally
            {
                Marshal.ThrowExceptionForHR(CoRevokeClassObject(cookie));
                GC.KeepAlive(factory);
            }
        }
        finally { RoUninitialize(); }
    }

    internal static bool Activation(string[] args) =>
        args.Length is 1 or 2 && args[0] == "-RegisterProcessAsComServer" &&
        (args.Length == 1 || args[1].Equals("-Embedding", StringComparison.OrdinalIgnoreCase));

    [MTAThread]
    private static int Main(string[] args)
    {
        try
        {
            if (!Activation(args) || !OperatingSystem.IsWindowsVersionAtLeast(10, 0, 22621)) return 2;
            var package = Package.Current;
            if (package.Id.Name != Identity || !string.Equals(Path.TrimEndingDirectorySeparator(AppContext.BaseDirectory),
                package.InstalledLocation.Path, StringComparison.OrdinalIgnoreCase)) return 2;
            using var identity = WindowsIdentity.GetCurrent();
            if (identity.IsSystem || new WindowsPrincipal(identity).IsInRole(WindowsBuiltInRole.Administrator)) return 2;
            Register(ClassId, server => server.Wait());
            return 0;
        }
        catch (Exception) { return 1; }
    }
}
