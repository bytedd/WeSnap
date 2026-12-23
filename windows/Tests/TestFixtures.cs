using System.Drawing;
using System.Drawing.Imaging;
using System.IO;

namespace WeSnap.Tests;

internal static class TestFixtures
{
    public static byte[] MakeSolidBgra(int width, int height, byte b, byte g, byte r, byte a = 255)
    {
        var buf = new byte[width * height * 4];
        for (int i = 0; i < buf.Length; i += 4)
        {
            buf[i] = b;
            buf[i + 1] = g;
            buf[i + 2] = r;
            buf[i + 3] = a;
        }
        return buf;
    }

    public static byte[] MakeHighEntropyBgra(int width, int height, ulong seed = 0x517CC1B727220A95UL)
    {
        ulong state = seed == 0 ? 1UL : seed;
        byte NextU8()
        {
            state ^= state << 13;
            state ^= state >> 7;
            state ^= state << 17;
            return (byte)(state >> 24);
        }

        var buf = new byte[width * height * 4];
        for (int i = 0; i < buf.Length; i += 4)
        {
            buf[i] = NextU8();
            buf[i + 1] = NextU8();
            buf[i + 2] = NextU8();
            buf[i + 3] = 255;
        }
        return buf;
    }

    public static void WithTempDirectory(Action<string> action)
    {
        var dir = Path.Combine(Path.GetTempPath(), $"wesnap_test_{Guid.NewGuid():N}");
        Directory.CreateDirectory(dir);
        try
        {
            action(dir);
        }
        finally
        {
            try { Directory.Delete(dir, recursive: true); } catch { }
        }
    }

    public static int CountDifferingPixels(Bitmap a, Bitmap b, int channelTolerance = 2)
    {
        if (a.Width != b.Width || a.Height != b.Height)
            return Math.Max(a.Width * a.Height, b.Width * b.Height);

        int diff = 0;
        for (int y = 0; y < a.Height; y++)
        {
            for (int x = 0; x < a.Width; x++)
            {
                var ca = a.GetPixel(x, y);
                var cb = b.GetPixel(x, y);
                if (Math.Abs(ca.R - cb.R) > channelTolerance
                    || Math.Abs(ca.G - cb.G) > channelTolerance
                    || Math.Abs(ca.B - cb.B) > channelTolerance
                    || Math.Abs(ca.A - cb.A) > channelTolerance)
                {
                    diff++;
                }
            }
        }
        return diff;
    }

    public static (int FrameCount, int Width, int Height) DecodeGifMetadata(string path)
    {
        using var img = Image.FromFile(path);
        var dim = new FrameDimension(img.FrameDimensionsList[0]);
        return (img.GetFrameCount(dim), img.Width, img.Height);
    }
}
