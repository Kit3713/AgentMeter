using System.Buffers.Binary;
using System.IO.Compression;
using System.Runtime.InteropServices;
using AgentMeter.PowerToys;

namespace AgentMeter.Widgets;

// The angle, split artwork, stale marks and palettes all come from the
// application's shared renderer. Only the decorative plate is widget-specific.
internal static class PlanImage
{
    internal const int Edge = 48;
    internal const int Width = 296, Height = 3;

    // Stretch the palette across the remaining portion. Empty windows have
    // a plain track. Positive sub-pixel amounts remain distinguishable.
    internal static byte[] Track(int provider, int palette, double left)
    {
        if (provider is < 0 or > 4 || palette is < 0 or > 5 || !double.IsFinite(left) || left is < 0 or > 100)
            throw new ArgumentException("Invalid quota track.");
        int[] stops = palette switch {
            2 => [0x47E8C0], 3 => [0x5FB9FF], 4 => [0xFFB652], 5 => [0xFFD821],
            _ => provider switch {
                0 => [0x407CF6, 0x80BFFF, 0xD5EEFF, 0x91BAFF, 0x6D78FB],
                1 => [0xD97757, 0xF69B77, 0xD97757],
                2 or 3 => [0x3186FF, 0x00B95C, 0xFBBC04, 0xFC413D],
                _ => [0xA5B4CA, 0xF1F6FF]
            }
        };
        int end = left == 0 ? 0 : left == 100 ? Width : Math.Clamp((int)Math.Round(Width * left / 100), 1, Width - 1);
        var pixels = new byte[Width * Height * 4];
        for (int x = 0; x < Width; ++x)
        {
            double step = x < end ? (double)x * (stops.Length - 1) / Math.Max(1, end - 1) : 0;
            int index = Math.Min((int)step, stops.Length - 1);
            double blend = step - index;
            for (int channel = 0; channel < 3; ++channel)
            {
                int shift = 16 - 8 * channel;
                int a = stops[index] >> shift & 255;
                int b = stops[Math.Min(index + 1, stops.Length - 1)] >> shift & 255;
                int background = palette == 5 ? 0x151515 : 0x445269;
                pixels[4*x + channel] = (byte)(x < end ? Math.Round(a + (b - a) * blend) : background >> shift & 255);
            }
            pixels[4*x + 3] = 255;
        }
        for (int y = 1; y < Height; ++y)
            Buffer.BlockCopy(pixels, 0, pixels, 4 * y * Width, 4 * Width);
        return pixels;
    }

    [DllImport("AgentMeterQuotaMark", EntryPoint = "am_quota_mark", CallingConvention = CallingConvention.Cdecl,
        ExactSpelling = true)]
    [DefaultDllImportSearchPaths(DllImportSearchPath.AssemblyDirectory | DllImportSearchPath.System32)]
    private static extern int Paint([Out] byte[] rgba, int side, int provider, double left, int palette, int dark);

    internal static string? DataUri(Quota quota, int palette)
    {
        var pixels = Pixels(quota, palette);
        return pixels == null ? null : "data:image/png;base64," + Convert.ToBase64String(Png(Edge, Edge, pixels));
    }

    internal static byte[]? Pixels(Quota quota, int palette)
    {
        if (quota.Provider is not int kind || kind is < 0 or > 4 || palette is < 0 or > 5 ||
            !double.IsFinite(quota.Remaining) || quota.Remaining is < 0 or > 100) return null;
        const int inset = 4, edge = Edge, side = edge - inset * 2;
        var art = new byte[side * side * 4];
        if (Paint(art, side, kind, quota.Remaining, palette, 1) != 1) return null;
        int top = kind switch
        {
            0 => 0x194F96, 1 => 0x8A402C, 2 => 0x265D69, 3 => 0x67458D, _ => 0x36445A
        };
        if (palette == 5 || quota.Remaining == 0) top = 0x212121;
        int bottom = palette == 5 || quota.Remaining == 0 ? 0x080808 : 0x10151F;
        var pixels = new byte[edge * edge * 4];
        for (int y = 0; y < edge; ++y)
        for (int x = 0; x < edge; ++x)
        {
            int cornerX = Math.Max(0, 8 - Math.Min(x, edge - 1 - x));
            int cornerY = Math.Max(0, 8 - Math.Min(y, edge - 1 - y));
            if (cornerX * cornerX + cornerY * cornerY > 64) continue;
            int p = 4 * (edge * y + x);
            int a = 4 * (side * (y - inset) + x - inset);
            bool inArt = x >= inset && x < inset + side && y >= inset && y < inset + side;
            int alpha = inArt ? art[a + 3] : 0;
            for (int channel = 0; channel < 3; ++channel)
            {
                int shift = 16 - channel * 8;
                int back = (((top >> shift) & 255) * (edge - 1 - y) + ((bottom >> shift) & 255) * y) / (edge - 1);
                int front = alpha > 0 ? art[a + channel] : 0;
                pixels[p + channel] = (byte)((front * alpha + back * (255 - alpha) + 127) / 255);
            }
            pixels[p + 3] = 255;
        }
        return pixels;
    }

    // Encode the tiny RGBA image in memory. No System.Drawing, network image
    // URL, temporary file or per-account disk cache.
    internal static byte[] Png(int width, int height, byte[] pixels)
    {
        if (width is < 1 or > 1024 || height is < 1 or > 1024 || pixels.Length != width * height * 4)
            throw new ArgumentException("Invalid image dimensions.");
        using var output = new MemoryStream();
        output.Write([137, 80, 78, 71, 13, 10, 26, 10]);
        void UInt(uint number)
        {
            Span<byte> bytes = stackalloc byte[4];
            BinaryPrimitives.WriteUInt32BigEndian(bytes, number);
            output.Write(bytes);
        }
        void Chunk(ReadOnlySpan<byte> name, ReadOnlySpan<byte> bytes)
        {
            UInt((uint)bytes.Length);
            int offset = (int)output.Position;
            output.Write(name);
            output.Write(bytes);
            uint crc = uint.MaxValue;
            foreach (byte b in output.GetBuffer().AsSpan(offset, bytes.Length + 4))
            {
                crc ^= b;
                for (int bit = 0; bit < 8; ++bit) crc = (crc >> 1) ^ ((crc & 1) == 1 ? 0xedb88320u : 0u);
            }
            UInt(~crc);
        }
        byte[] header = new byte[13];
        BinaryPrimitives.WriteInt32BigEndian(header, width);
        BinaryPrimitives.WriteInt32BigEndian(header.AsSpan(4), height);
        header[8] = 8;
        header[9] = 6;
        Chunk("IHDR"u8, header);
        using var payload = new MemoryStream();
        using (var zlib = new ZLibStream(payload, CompressionLevel.SmallestSize, true))
            for (int y = 0; y < height; ++y)
            {
                zlib.WriteByte(0);
                zlib.Write(pixels, y * width * 4, width * 4);
            }
        Chunk("IDAT"u8, payload.ToArray());
        Chunk("IEND"u8, []);
        return output.ToArray();
    }
}
