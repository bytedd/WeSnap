using System.Drawing;
using System.Drawing.Imaging;
using System.Runtime.InteropServices;
using System.Security.Cryptography;

namespace WeSnap.Services;

/// <summary>
/// Pure-CPU ROI-only Destructive Anti-Depix Mosaic &amp; Customizable Colored Solid Mask processor.
/// Locks and processes ONLY each clipped ROI (avoiding 98% whole-screen copies),
/// injecting unbiased cryptographic random color jitter (±22) per block (or deterministic-per-session
/// SplitMix64 jitter during recording to defeat multi-frame averaging and preserve static-frame dedup),
/// or filling 100% opaque solid color blocks (zero entropy, mathematically irreversible).
/// </summary>
public static class MosaicProcessor
{
    public readonly record struct MaskRegion(Rectangle Bounds, bool IsSolid, Color SolidColor, int BlockSize = 18);

    public static ulong GenerateSessionSeed()
    {
        Span<byte> buf = stackalloc byte[8];
        RandomNumberGenerator.Fill(buf);
        ulong seed = BitConverter.ToUInt64(buf);
        return seed == 0 ? 0x9E3779B97F4A7C15UL : seed;
    }

    public static void ApplyToRegions(
        Bitmap bitmap,
        IEnumerable<Rectangle> regions,
        int blockSize = 18,
        bool solidRedaction = false)
    {
        var defaultColor = Color.FromArgb(255, 28, 28, 30);
        ApplyMaskRegions(
            bitmap,
            regions.Select(r => new MaskRegion(r, solidRedaction, defaultColor, blockSize)));
    }

    public static void ApplyMaskRegions(
        Bitmap bitmap,
        IEnumerable<MaskRegion> regions)
    {
        var bounds = new Rectangle(0, 0, bitmap.Width, bitmap.Height);
        var clipped = regions
            .Select(m => m with { Bounds = Rectangle.Intersect(m.Bounds, bounds) })
            .Where(m => m.Bounds.Width >= 1 && m.Bounds.Height >= 1)
            .ToList();

        if (clipped.Count == 0) return;

        // Solid masks are painted before mosaics so block averages can never sample the
        // original pixels hidden underneath a solid mask. They are painted once more
        // afterwards so a solid mask always remains the final, exact top layer.
        var solidRegions = clipped
            .Where(m => IsSolidRegion(m, m.Bounds))
            .ToList();
        var mosaicRegions = clipped
            .Where(m => !IsSolidRegion(m, m.Bounds))
            .ToList();

        if (solidRegions.Count > 0)
        {
            FillSolids(bitmap, solidRegions);
        }

        foreach (var m in mosaicRegions)
        {
            var region = m.Bounds;
            int safeBlock = Math.Max(12, m.BlockSize);

            var data = bitmap.LockBits(region, ImageLockMode.ReadWrite, PixelFormat.Format32bppArgb);
            try
            {
                int stride = data.Stride;
                int rowBytes = region.Width * 4;
                var pixels = new byte[rowBytes * region.Height];
                // Row-by-row copy handles both top-down (stride > 0) and bottom-up (stride < 0) DIBs safely.
                for (int y = 0; y < region.Height; y++)
                {
                    Marshal.Copy(IntPtr.Add(data.Scan0, y * stride), pixels, y * rowBytes, rowBytes);
                }

                for (int by = 0; by < region.Height; by += safeBlock)
                {
                    int bh = Math.Min(safeBlock, region.Height - by);
                    for (int bx = 0; bx < region.Width; bx += safeBlock)
                    {
                        int bw = Math.Min(safeBlock, region.Width - bx);
                        long sumB = 0, sumG = 0, sumR = 0;
                        int count = bw * bh;

                        for (int y = by; y < by + bh; y++)
                        {
                            int rowOffset = y * rowBytes;
                            for (int x = bx; x < bx + bw; x++)
                            {
                                int idx = rowOffset + x * 4;
                                sumB += pixels[idx];
                                sumG += pixels[idx + 1];
                                sumR += pixels[idx + 2];
                            }
                        }

                        // Unbiased cryptographic random jitter (±22) destroys deterministic RGB averages used by Depix.
                        int jB = RandomNumberGenerator.GetInt32(-22, 23);
                        int jG = RandomNumberGenerator.GetInt32(-22, 23);
                        int jR = RandomNumberGenerator.GetInt32(-22, 23);

                        byte avgB = (byte)Math.Clamp((int)(sumB / count) + jB, 0, 255);
                        byte avgG = (byte)Math.Clamp((int)(sumG / count) + jG, 0, 255);
                        byte avgR = (byte)Math.Clamp((int)(sumR / count) + jR, 0, 255);

                        for (int y = by; y < by + bh; y++)
                        {
                            int rowOffset = y * rowBytes;
                            for (int x = bx; x < bx + bw; x++)
                            {
                                int idx = rowOffset + x * 4;
                                pixels[idx] = avgB;
                                pixels[idx + 1] = avgG;
                                pixels[idx + 2] = avgR;
                                pixels[idx + 3] = 255;
                            }
                        }
                    }
                }

                for (int y = 0; y < region.Height; y++)
                {
                    Marshal.Copy(pixels, y * rowBytes, IntPtr.Add(data.Scan0, y * stride), rowBytes);
                }
            }
            finally
            {
                bitmap.UnlockBits(data);
            }
        }

        if (solidRegions.Count > 0 && mosaicRegions.Count > 0)
        {
            FillSolids(bitmap, solidRegions);
        }
    }

    /// <summary>
    /// Ultra-fast in-place BGRA byte[] ROI mosaic / solid redaction for zero-allocation recording buffers.
    /// </summary>
    public static void ApplyInPlaceBgra(
        byte[] bgra,
        int width,
        int height,
        IEnumerable<Rectangle> regions,
        int blockSize = 18,
        bool solidRedaction = false,
        ulong? sessionSeed = null)
    {
        var defaultColor = Color.FromArgb(255, 28, 28, 30);
        ApplyMaskRegionsInPlaceBgra(
            bgra,
            width,
            height,
            regions.Select(r => new MaskRegion(r, solidRedaction, defaultColor, blockSize)),
            sessionSeed);
    }

    public static void ApplyMaskRegionsInPlaceBgra(
        byte[] bgra,
        int width,
        int height,
        IEnumerable<MaskRegion> regions,
        ulong? sessionSeed = null)
    {
        if (width <= 0 || height <= 0 || (long)width * height * 4 > bgra.Length) return;
        var bounds = new Rectangle(0, 0, width, height);
        int stride = width * 4;

        var clipped = regions
            .Select(m => m with { Bounds = Rectangle.Intersect(m.Bounds, bounds) })
            .Where(m => m.Bounds.Width >= 1 && m.Bounds.Height >= 1)
            .ToList();
        if (clipped.Count == 0) return;

        // Pre-paint solid regions, run mosaics against those already-redacted pixels,
        // then restore the solid regions as the exact final top layer.
        var solidRegions = clipped
            .Where(m => IsSolidRegion(m, m.Bounds))
            .ToList();
        var mosaicRegions = clipped
            .Where(m => !IsSolidRegion(m, m.Bounds))
            .ToList();

        foreach (var m in solidRegions)
        {
            FillSolidInPlace(bgra, width, m.Bounds, m.SolidColor);
        }

        for (int regionIndex = 0; regionIndex < mosaicRegions.Count; regionIndex++)
        {
            var m = mosaicRegions[regionIndex];
            var r = m.Bounds;
            int safeBlock = Math.Max(12, m.BlockSize);

            for (int by = r.Top; by < r.Bottom; by += safeBlock)
            {
                int bh = Math.Min(safeBlock, r.Bottom - by);
                for (int bx = r.Left; bx < r.Right; bx += safeBlock)
                {
                    int bw = Math.Min(safeBlock, r.Right - bx);
                    long sumB = 0, sumG = 0, sumR = 0;
                    int count = bw * bh;

                    for (int y = by; y < by + bh; y++)
                    {
                        int row = y * stride;
                        for (int x = bx; x < bx + bw; x++)
                        {
                            int off = row + x * 4;
                            sumB += bgra[off];
                            sumG += bgra[off + 1];
                            sumR += bgra[off + 2];
                        }
                    }

                    int jB, jG, jR;
                    if (sessionSeed is ulong seed)
                    {
                        (jB, jG, jR) = DeterministicBlockJitter(seed, regionIndex, bx, by);
                    }
                    else
                    {
                        jB = RandomNumberGenerator.GetInt32(-22, 23);
                        jG = RandomNumberGenerator.GetInt32(-22, 23);
                        jR = RandomNumberGenerator.GetInt32(-22, 23);
                    }

                    byte avgB = (byte)Math.Clamp((int)(sumB / count) + jB, 0, 255);
                    byte avgG = (byte)Math.Clamp((int)(sumG / count) + jG, 0, 255);
                    byte avgR = (byte)Math.Clamp((int)(sumR / count) + jR, 0, 255);

                    for (int y = by; y < by + bh; y++)
                    {
                        int row = y * stride;
                        for (int x = bx; x < bx + bw; x++)
                        {
                            int off = row + x * 4;
                            bgra[off] = avgB;
                            bgra[off + 1] = avgG;
                            bgra[off + 2] = avgR;
                            bgra[off + 3] = 255;
                        }
                    }
                }
            }
        }

        if (mosaicRegions.Count > 0)
        {
            foreach (var m in solidRegions)
            {
                FillSolidInPlace(bgra, width, m.Bounds, m.SolidColor);
            }
        }
    }

    private static (int Jb, int Jg, int Jr) DeterministicBlockJitter(ulong seed, int regionIndex, int bx, int by)
    {
        ulong key = seed
            ^ ((ulong)(uint)regionIndex * 0xBF58476D1CE4E5B9UL)
            ^ ((ulong)(uint)bx * 0x9E3779B97F4A7C15UL)
            ^ ((ulong)(uint)by * 0x94D049BB133111EBUL);
        ulong h = SplitMix64(key);
        int jB = (int)((h & 0xFFFFUL) % 45UL) - 22;
        int jG = (int)(((h >> 16) & 0xFFFFUL) % 45UL) - 22;
        int jR = (int)(((h >> 32) & 0xFFFFUL) % 45UL) - 22;
        return (jB, jG, jR);
    }

    private static ulong SplitMix64(ulong x)
    {
        x += 0x9E3779B97F4A7C15UL;
        x = (x ^ (x >> 30)) * 0xBF58476D1CE4E5B9UL;
        x = (x ^ (x >> 27)) * 0x94D049BB133111EBUL;
        return x ^ (x >> 31);
    }

    private static bool IsSolidRegion(MaskRegion mask, Rectangle clippedBounds) =>
        mask.IsSolid || clippedBounds.Width == 1 || clippedBounds.Height == 1;

    private static void FillSolids(Bitmap bitmap, List<MaskRegion> solidRegions)
    {
        using var g = Graphics.FromImage(bitmap);
        foreach (var m in solidRegions)
        {
            using var brush = new SolidBrush(Color.FromArgb(255, m.SolidColor.R, m.SolidColor.G, m.SolidColor.B));
            g.FillRectangle(brush, m.Bounds);
        }
    }

    private static void FillSolidInPlace(byte[] bgra, int width, Rectangle region, Color color)
    {
        int stride = width * 4;
        byte sb = color.B;
        byte sg = color.G;
        byte sr = color.R;
        for (int y = region.Top; y < region.Bottom; y++)
        {
            int row = y * stride;
            for (int x = region.Left; x < region.Right; x++)
            {
                int off = row + x * 4;
                bgra[off] = sb;
                bgra[off + 1] = sg;
                bgra[off + 2] = sr;
                bgra[off + 3] = 255;
            }
        }
    }
}
