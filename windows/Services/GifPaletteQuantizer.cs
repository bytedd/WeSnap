namespace WeSnap.Services;

/// <summary>
/// Fixed 255-color global GIF89a palette (216-color 6x6x6 RGB cube + 39 grayscale ramp)
/// with transparent index 255, closed-form O(1) 5-5-5 LUT initialization, and RGB area-averaging downscale.
/// </summary>
internal static class GifPaletteQuantizer
{
    internal const byte TransparentIndex = 255;

    internal static readonly byte[] GlobalPaletteRgb = BuildPaletteRgb();
    internal static readonly byte[] Lut555 = BuildLut555(GlobalPaletteRgb);

    internal static void QuantizeFullFrame(byte[] bgra, int pixelCount, byte[] dstIndices)
    {
        var lut = Lut555;
        for (int i = 0; i < pixelCount; i++)
        {
            int off = i * 4;
            dstIndices[i] = lut[((bgra[off + 2] >> 3) << 10) | ((bgra[off + 1] >> 3) << 5) | (bgra[off] >> 3)];
        }
    }

    /// <summary>
    /// Box-filter RGB area-averaging downscale on an indexed canvas, re-quantized through Lut555.
    /// Avoids nearest-neighbor aliasing on text and thin UI borders during Balanced/Compact exports.
    /// </summary>
    internal static void DownscaleIndexedCanvas(
        byte[] srcIndices,
        int srcW,
        int srcH,
        byte[] dstIndices,
        int dstW,
        int dstH)
    {
        var pal = GlobalPaletteRgb;
        var lut = Lut555;
        for (int ty = 0; ty < dstH; ty++)
        {
            int sy0 = (ty * srcH) / dstH;
            int sy1 = Math.Max(sy0 + 1, Math.Min(srcH, ((ty + 1) * srcH + dstH - 1) / dstH));
            int dstRow = ty * dstW;
            for (int tx = 0; tx < dstW; tx++)
            {
                int sx0 = (tx * srcW) / dstW;
                int sx1 = Math.Max(sx0 + 1, Math.Min(srcW, ((tx + 1) * srcW + dstW - 1) / dstW));
                int sumR = 0, sumG = 0, sumB = 0, count = 0;
                for (int sy = sy0; sy < sy1; sy++)
                {
                    int srcRow = sy * srcW;
                    for (int sx = sx0; sx < sx1; sx++)
                    {
                        int p = srcIndices[srcRow + sx] * 3;
                        sumR += pal[p];
                        sumG += pal[p + 1];
                        sumB += pal[p + 2];
                        count++;
                    }
                }
                int avgR = sumR / count;
                int avgG = sumG / count;
                int avgB = sumB / count;
                dstIndices[dstRow + tx] = lut[((avgR >> 3) << 10) | ((avgG >> 3) << 5) | (avgB >> 3)];
            }
        }
    }

    private static byte[] BuildPaletteRgb()
    {
        var pal = new byte[256 * 3];
        int idx = 0;
        for (int r = 0; r < 6; r++)
        {
            byte rv = (byte)((r * 255 + 2) / 5);
            for (int g = 0; g < 6; g++)
            {
                byte gv = (byte)((g * 255 + 2) / 5);
                for (int b = 0; b < 6; b++)
                {
                    byte bv = (byte)((b * 255 + 2) / 5);
                    pal[idx * 3] = rv;
                    pal[idx * 3 + 1] = gv;
                    pal[idx * 3 + 2] = bv;
                    idx++;
                }
            }
        }
        for (int i = 0; i < 39; i++)
        {
            byte v = (byte)(((i + 1) * 255) / 40);
            pal[(216 + i) * 3] = v;
            pal[(216 + i) * 3 + 1] = v;
            pal[(216 + i) * 3 + 2] = v;
        }
        return pal;
    }

    /// <summary>
    /// Closed-form separable 6x6x6 cube lookup + 39-entry grayscale ramp check.
    /// Produces the exact Euclidean nearest neighbor among all 255 entries in ~1/6th the startup time.
    /// </summary>
    private static byte[] BuildLut555(byte[] pal)
    {
        var lut = new byte[32768];
        var levelVal = new int[6];
        for (int i = 0; i < 6; i++) levelVal[i] = (i * 255 + 2) / 5;

        var nearestLevel = new int[32];
        var levelSqErr = new int[32];
        var ch8 = new int[32];
        for (int c5 = 0; c5 < 32; c5++)
        {
            int c8 = (c5 << 3) | (c5 >> 2);
            ch8[c5] = c8;
            int bestLvl = 0;
            int bestErr = int.MaxValue;
            for (int l = 0; l < 6; l++)
            {
                int diff = c8 - levelVal[l];
                int err = diff * diff;
                if (err < bestErr)
                {
                    bestErr = err;
                    bestLvl = l;
                }
            }
            nearestLevel[c5] = bestLvl;
            levelSqErr[c5] = bestErr;
        }

        var grayVals = new int[39];
        for (int i = 0; i < 39; i++) grayVals[i] = pal[(216 + i) * 3];

        for (int r5 = 0; r5 < 32; r5++)
        {
            int r8 = ch8[r5];
            int rl = nearestLevel[r5];
            int rErr = levelSqErr[r5];
            for (int g5 = 0; g5 < 32; g5++)
            {
                int g8 = ch8[g5];
                int gl = nearestLevel[g5];
                int rgErr = rErr + levelSqErr[g5];
                int rgBase = (rl * 6 + gl) * 6;
                for (int b5 = 0; b5 < 32; b5++)
                {
                    int b8 = ch8[b5];
                    int bestIdx = rgBase + nearestLevel[b5];
                    int bestDist = rgErr + levelSqErr[b5];

                    if (bestDist > 0)
                    {
                        for (int gi = 0; gi < 39; gi++)
                        {
                            int gv = grayVals[gi];
                            int dr = r8 - gv;
                            int dg = g8 - gv;
                            int db = b8 - gv;
                            int d = dr * dr + dg * dg + db * db;
                            if (d < bestDist)
                            {
                                bestDist = d;
                                bestIdx = 216 + gi;
                                if (d == 0) break;
                            }
                        }
                    }
                    lut[(r5 << 10) | (g5 << 5) | b5] = (byte)bestIdx;
                }
            }
        }
        return lut;
    }
}
