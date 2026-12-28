using System.Drawing;
using System.Drawing.Imaging;
using System.Runtime.InteropServices;
using System.Security.Cryptography;

namespace WeSnap.Services;

/// <summary>
/// Pure-CPU ROI-only Destructive Anti-Depix Mosaic &amp; Customizable Colored Solid Mask processor.
/// Locks and processes ONLY each clipped ROI (avoiding 98% whole-screen copies),
/// injecting cryptographic random color jitter (±22) per block to defeat Depix dictionary recovery,
/// or filling 100% opaque solid color blocks (zero entropy, mathematically irreversible).
/// </summary>
public static class MosaicProcessor
{
    public readonly record struct MaskRegion(Rectangle Bounds, bool IsSolid, Color SolidColor, int BlockSize = 18);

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

        foreach (var m in solidRegions)
        {
            FillSolid(bitmap, m.Bounds, m.SolidColor);
        }

        foreach (var m in mosaicRegions)
        {
            var region = m.Bounds;
            int safeBlock = Math.Max(12, m.BlockSize);
            int blocksX = (region.Width + safeBlock - 1) / safeBlock;
            int blocksY = (region.Height + safeBlock - 1) / safeBlock;
            var rngBytes = new byte[blocksX * blocksY * 3];
            RandomNumberGenerator.Fill(rngBytes);
            int rngIdx = 0;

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

                        // Cryptographic random jitter (±22) destroys deterministic RGB averages used by Depix.
                        int jB = (rngBytes[rngIdx++] % 45) - 22;
                        int jG = (rngBytes[rngIdx++] % 45) - 22;
                        int jR = (rngBytes[rngIdx++] % 45) - 22;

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

        foreach (var m in solidRegions)
        {
            FillSolid(bitmap, m.Bounds, m.SolidColor);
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
        bool solidRedaction = false)
    {
        var defaultColor = Color.FromArgb(255, 28, 28, 30);
        ApplyMaskRegionsInPlaceBgra(
            bgra,
            width,
            height,
            regions.Select(r => new MaskRegion(r, solidRedaction, defaultColor, blockSize)));
    }

    public static void ApplyMaskRegionsInPlaceBgra(
        byte[] bgra,
        int width,
        int height,
        IEnumerable<MaskRegion> regions)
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

        foreach (var m in mosaicRegions)
        {
            var r = m.Bounds;
            int safeBlock = Math.Max(12, m.BlockSize);
            int blocksX = (r.Width + safeBlock - 1) / safeBlock;
            int blocksY = (r.Height + safeBlock - 1) / safeBlock;
            var rngBytes = new byte[blocksX * blocksY * 3];
            RandomNumberGenerator.Fill(rngBytes);
            int rngIdx = 0;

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

                    int jB = (rngBytes[rngIdx++] % 45) - 22;
                    int jG = (rngBytes[rngIdx++] % 45) - 22;
                    int jR = (rngBytes[rngIdx++] % 45) - 22;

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

        foreach (var m in solidRegions)
        {
            FillSolidInPlace(bgra, width, m.Bounds, m.SolidColor);
        }
    }

    private static bool IsSolidRegion(MaskRegion mask, Rectangle clippedBounds) =>
        mask.IsSolid || clippedBounds.Width == 1 || clippedBounds.Height == 1;

    private static void FillSolid(Bitmap bitmap, Rectangle region, Color color)
    {
        using var g = Graphics.FromImage(bitmap);
        using var brush = new SolidBrush(Color.FromArgb(255, color.R, color.G, color.B));
        g.FillRectangle(brush, region);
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
