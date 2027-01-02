using System;
using System.Diagnostics;
using System.IO;
using System.Linq;
using System.Runtime.InteropServices;
using System.Text;
using System.Threading;
using System.Threading.Tasks;

namespace AgentMeter.WindowsOutside;

// Shared by the Windows companions. The installed MSIX owns this exact
// executable and its runtime. A machine nickname never becomes a command.
internal static class PackagedCli
{
    [DllImport("shell32.dll", ExactSpelling = true)]
    [DefaultDllImportSearchPaths(DllImportSearchPath.System32)]
    private static extern int SHGetKnownFolderPath(ref Guid id, uint flags, IntPtr token, out IntPtr path);

    [DllImport("kernel32.dll", ExactSpelling = true, CharSet = CharSet.Unicode)]
    [DefaultDllImportSearchPaths(DllImportSearchPath.System32)]
    private static extern int GetCurrentPackageFamilyName(ref uint length, StringBuilder? family);

    private static string OriginalFolder(Guid id)
    {
        int result = SHGetKnownFolderPath(ref id, 0x10000, IntPtr.Zero, out var ptr); // KF_FLAG_NO_PACKAGE_REDIRECTION
        try
        {
            Marshal.ThrowExceptionForHR(result);
            return Marshal.PtrToStringUni(ptr) ?? throw new IOException("Unknown user directory.");
        }
        finally { Marshal.FreeCoTaskMem(ptr); }
    }

    // A private copy could hide the desktop's reports. Do not read from it,
    // merge the two profiles or silently attribute its data to the real one.
    private static void CheckProfile(string local)
    {
        uint length = 0;
        var result = GetCurrentPackageFamilyName(ref length, null);
        if (result == 15700) return; // APPMODEL_ERROR_NO_PACKAGE (unpackaged test)
        if (result != 122 || length is < 2 or > 256) throw new IOException("Unknown package identity.");
        var family = new StringBuilder((int)length);
        if (GetCurrentPackageFamilyName(ref length, family) != 0) throw new IOException("Unknown package identity.");
        var shadow = Path.Combine(local, "Packages", family.ToString(), "LocalCache",
                                  "Local", "AgentMeter", "AgentMeterDesktop");
        try { _ = File.GetAttributes(shadow); }
        catch (FileNotFoundException) { return; }
        catch (DirectoryNotFoundException) { return; }
        throw new IOException("A package-private copy hides the desktop profile.");
    }

    internal static bool ValidArguments(string[] args)
    {
        if (args.Length < 4 || args[0] != "glance" || args[1] != "--preset" ||
            args[2] is not ("attention" or "quota" or "build" or "local" or "fleet")) return false;
        int i = 3;
        if (args[i] == "--machine")
        {
            if (++i >= args.Length) return false;
            string host = args[i++];
            if (host.Length is < 1 or > 32 || !char.IsAsciiLetterOrDigit(host[0]) ||
                !host.All(c => char.IsAsciiLetterOrDigit(c) || c is '_' or '-')) return false;
        }
        else if (args[i] == "--fleet") ++i;
        if (i >= args.Length || args[i++] != "--json") return false;
        return i == args.Length || (args.Length == i + 3 && args[i] == "--watch" &&
            args[i + 1] == "--interval" && args[i + 2] is "15" or "30" or "60");
    }

    internal static ProcessStartInfo StartInfo(string[] arguments)
    {
        var args = (string[])arguments.Clone();
        if (!ValidArguments(args)) throw new ArgumentException("Expected a fixed glance request.");
        string package = Path.TrimEndingDirectorySeparator(Path.GetFullPath(AppContext.BaseDirectory));
        string directory = Path.Combine(package, "AgentMeter-CLI");
        string binary = Path.Combine(directory, "agentmeter.exe");
        if (!OperatingSystem.IsWindows() || Path.GetPathRoot(package) is not { Length: 3 } ||
            package[1] != ':' || !File.Exists(binary) ||
            (File.GetAttributes(package) & FileAttributes.ReparsePoint) != 0 ||
            (File.GetAttributes(directory) & FileAttributes.ReparsePoint) != 0 ||
            (File.GetAttributes(binary) & (FileAttributes.ReparsePoint | FileAttributes.Directory)) != 0)
            throw new FileNotFoundException("The packaged AgentMeter reader is unavailable.");

        var start = new ProcessStartInfo(binary)
        {
            UseShellExecute = false, WorkingDirectory = directory, CreateNoWindow = true,
            RedirectStandardOutput = true, RedirectStandardError = true, RedirectStandardInput = true
        };
        foreach (string arg in args) start.ArgumentList.Add(arg);
        // Do not pass arbitrary host variables, credentials, debug or plugin
        // overrides to the child. System and user folders come from Windows.
        start.Environment.Clear();
        void Folder(string name, Environment.SpecialFolder key)
        {
            string path = Environment.GetFolderPath(key);
            if (!string.IsNullOrEmpty(path)) start.Environment[name] = path;
        }
        Folder("SystemRoot", Environment.SpecialFolder.Windows);
        Folder("WINDIR", Environment.SpecialFolder.Windows);
        Folder("USERPROFILE", Environment.SpecialFolder.UserProfile);
        string local = OriginalFolder(new Guid("F1B32785-6FBA-4FCF-9D55-7B8E7F157091"));
        CheckProfile(local);
        start.Environment["LOCALAPPDATA"] = local;
        start.Environment["APPDATA"] = OriginalFolder(new Guid("3EB685DB-65F9-4CF6-A03A-E3EF65729F3D"));
        Folder("ProgramData", Environment.SpecialFolder.CommonApplicationData);
        start.Environment["PATH"] = Environment.SystemDirectory;
        start.Environment["TEMP"] = start.Environment["TMP"] = Path.GetTempPath();
        return start;
    }

    // Never copy diagnostics into a log or across a surface boundary.
    internal static Task DiscardErrors(Process reader, CancellationToken cancellation) =>
        reader.StandardError.BaseStream.CopyToAsync(Stream.Null, 4096, cancellation);
}
