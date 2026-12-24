using System.Drawing;
using System.Drawing.Imaging;
using WeSnap.Services;
using Xunit;

namespace WeSnap.Tests;

public sealed class MosaicProcessorTests
{
    [Fact]
    public void ApplyMaskRegions_PreservesZOrderAndSolidRedactionExactness()
    {
        using var bmp = new Bitmap(120, 120, PixelFormat.Format32bppArgb);
        using (var g = Graphics.FromImage(bmp))
        {
            g.Clear(Color.White);
        }

        var solidRed = Color.FromArgb(255, 220, 40, 40);
        // Pixel mosaic drawn first, solid mask drawn on top -> solid red must win in overlapping center
        var regions = new[]
        {
            new MosaicProcessor.MaskRegion(new Rectangle(10, 10, 80, 80), IsSolid: false, Color.Black, BlockSize: 16),
            new MosaicProcessor.MaskRegion(new Rectangle(30, 30, 40, 40), IsSolid: true, solidRed, BlockSize: 16)
        };
        // Even if the user draws a pixel mosaic after a solid mask, solid must win.
        MosaicProcessor.ApplyMaskRegions(bmp, regions.Reverse());

        var center = bmp.GetPixel(50, 50);
        Assert.Equal(solidRed.R, center.R);
        Assert.Equal(solidRed.G, center.G);
        Assert.Equal(solidRed.B, center.B);
    }

    [Fact]
    public void ApplyInPlaceBgra_GuardsBounds_AppliesCustomSolidColor_AndEnforcesAntiDepixEnvelope()
    {
        // Undersized buffer & out-of-bounds/tiny ROIs must never throw.
        var tiny = new byte[10];
        MosaicProcessor.ApplyInPlaceBgra(tiny, 100, 100, new[] { new Rectangle(0, 0, 50, 50) });

        int w = 96, h = 96;
        var a = TestFixtures.MakeSolidBgra(w, h, 120, 120, 120);
        var b = (byte[])a.Clone();

        var mixedRegions = new[]
        {
            new MosaicProcessor.MaskRegion(new Rectangle(-20, -20, 21, 21), IsSolid: false, Color.Black, BlockSize: 16), // clips to 1x1 -> opaque fallback
            new MosaicProcessor.MaskRegion(new Rectangle(16, 16, 64, 64), IsSolid: false, Color.Black, BlockSize: 16),
            new MosaicProcessor.MaskRegion(new Rectangle(32, 32, 32, 32), IsSolid: true, Color.FromArgb(255, 33, 150, 242), BlockSize: 16)
        };
        MosaicProcessor.ApplyMaskRegionsInPlaceBgra(a, w, h, mixedRegions);
        MosaicProcessor.ApplyMaskRegionsInPlaceBgra(b, w, h, mixedRegions);

        // Outside ROI untouched
        Assert.Equal(0, a[0]);
        Assert.Equal(0, a[1]);
        Assert.Equal(0, a[2]);
        Assert.Equal(120, a[4]);
        Assert.Equal(120, a[5]);
        Assert.Equal(120, a[6]);

        // Center covered by top solid mask has exact BGRA (242, 150, 33, 255)
        int cOff = (48 * w + 48) * 4;
        Assert.Equal(242, a[cOff]);
        Assert.Equal(150, a[cOff + 1]);
        Assert.Equal(33, a[cOff + 2]);
        Assert.Equal(255, a[cOff + 3]);

        // Surrounding anti-Depix mosaic ring is non-deterministic and stays within ±22 around 120 with alpha=255.
        Assert.NotEqual(a, b);
        int ringOff = (20 * w + 20) * 4;
        Assert.InRange((int)a[ringOff], 120 - 22, 120 + 22);
        Assert.InRange((int)a[ringOff + 1], 120 - 22, 120 + 22);
        Assert.InRange((int)a[ringOff + 2], 120 - 22, 120 + 22);
        Assert.Equal(255, a[ringOff + 3]);
    }
}
