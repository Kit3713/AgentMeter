using Microsoft.CommandPalette.Extensions.Toolkit;
using System.Runtime.InteropServices;
using Windows.Graphics.Imaging;
using Windows.Storage.Streams;

namespace AgentMeter.PowerToys;

internal sealed class QuotaIcons
{
    private const int Size = 64;
    private readonly Dictionary<(int Kind, double Left, int Palette), IconInfo> _cache = new();

    [DefaultDllImportSearchPaths(DllImportSearchPath.ApplicationDirectory | DllImportSearchPath.System32)]
    [DllImport("AgentMeterQuota.dll", CallingConvention = CallingConvention.Cdecl, ExactSpelling = true)]
    private static extern int am_quota_mark([Out] byte[] rgba, int size, int provider, double left, int palette, int dark);

    internal static byte[] Pixels(int provider, double left, int palette, bool dark)
    {
        byte[] pixels = new byte[Size * Size * 4];
        if (am_quota_mark(pixels, Size, provider, left, palette, dark ? 1 : 0) != 1)
            throw new InvalidDataException("Unsupported quota artwork.");
        return pixels;
    }

    // Pass a light and a dark PNG to CmdPal in memory. No per-update icon files.
    private static async Task<IconData> Image(int provider, double left, int palette, bool dark)
    {
        var stream = new InMemoryRandomAccessStream();
        var encoder = await BitmapEncoder.CreateAsync(BitmapEncoder.PngEncoderId, stream);
        encoder.SetPixelData(BitmapPixelFormat.Rgba8, BitmapAlphaMode.Straight, Size, Size,
            96, 96, Pixels(provider, left, palette, dark));
        await encoder.FlushAsync();
        stream.Seek(0);
        return new IconData(RandomAccessStreamReference.CreateFromStream(stream));
    }

    internal async Task<IconInfo> Get(Quota plan, int palette, IconInfo fallback)
    {
        if (plan.Provider is not int provider) return fallback;
        var key = (provider, plan.Remaining, palette);
        if (_cache.TryGetValue(key, out var icon)) return icon;
        if (_cache.Count >= 32) _cache.Clear();
        try
        {
            icon = new IconInfo(await Image(provider, plan.Remaining, palette, false),
                                await Image(provider, plan.Remaining, palette, true));
            _cache.Add(key, icon);
            return icon;
        }
        catch (Exception) { return fallback; } // Numbers remain readable without the image codec.
    }

    internal void Clear() => _cache.Clear();
}
