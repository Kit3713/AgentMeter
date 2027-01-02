using System.Globalization;
using System.Security.Principal;
using System.Text;
using AgentMeter.PowerToys;
using AgentMeter.WindowsOutside;

namespace AgentMeter.Rainmeter;

internal static class Program
{
    private static string Nickname()
    {
        var path = Path.GetFullPath(Path.Combine(AppContext.BaseDirectory, "..", "Machine.txt"));
        var file = new FileInfo(path);
        if (!file.Exists || file.Length is < 1 or > 64 ||
            (file.Attributes & (FileAttributes.Directory | FileAttributes.Offline | FileAttributes.ReparsePoint)) != 0 ||
            file.Directory == null || (file.Directory.Attributes & FileAttributes.ReparsePoint) != 0)
            return "";
        using var input = file.OpenRead();
        Span<byte> bytes = stackalloc byte[65];
        int count = input.ReadAtLeast(bytes, bytes.Length, throwOnEndOfStream: false);
        if (count is < 1 or > 64) return "";
        var name = Encoding.UTF8.GetString(bytes[..count]).TrimStart('\uFEFF').TrimEnd('\r', '\n');
        return View.ValidNickname(name) ? name : "";
    }

    private static async Task<int> Main(string[] args)
    {
        CultureInfo.CurrentCulture = CultureInfo.InvariantCulture;
        if (!OperatingSystem.IsWindows() || !View.TryParse(args, out var view)) return 2;
        string text;
        try
        {
            using var user = WindowsIdentity.GetCurrent();
            if (user.IsSystem || new WindowsPrincipal(user).IsInRole(WindowsBuiltInRole.Administrator)) return 2;
            var scope = view.Select(view.NeedsName ? Nickname() : "");
            var reading = scope == null ? Reading.Unavailable : await Snapshot.ReadAsync(scope, CancellationToken.None);
            text = Projection.Packet(view, scope, reading, DateTimeOffset.UtcNow.ToUnixTimeSeconds());
        }
        catch (Exception)
        {
            // Command errors, paths and diagnostics must not become meter text.
            text = Projection.Packet(view, null, Reading.Unavailable, DateTimeOffset.UtcNow.ToUnixTimeSeconds());
        }
        Console.Write(text);
        return 0;
    }
}
