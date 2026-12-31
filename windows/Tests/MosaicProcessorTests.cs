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

    [Fact]
    public void ApplyMaskRegions_OverlappingMosaic_DoesNotSampleOriginalPixelsBehindSolidMask()
    {
        using var bmp = new Bitmap(64, 64, PixelFormat.Format32bppArgb);
        using (var g = Graphics.FromImage(bmp))
        {
            g.Clear(Color.White);
            // Highly identifying original pixels that sit underneath the final solid mask.
            using var hidden = new SolidBrush(Color.FromArgb(255, 255, 0, 0));
            g.FillRectangle(hidden, 8, 0, 16, 32);
        }

        var green = Color.FromArgb(255, 0, 200, 0);
        var regions = new[]
        {
            new MosaicProcessor.MaskRegion(new Rectangle(0, 0, 32, 32), IsSolid: false, Color.Black, BlockSize: 16),
            new MosaicProcessor.MaskRegion(new Rectangle(8, 0, 16, 32), IsSolid: true, green, BlockSize: 16)
        };
        MosaicProcessor.ApplyMaskRegions(bmp, regions);

        // This pixel is outside the solid mask but shares a mosaic block with it.
        // Safe average is white + green (R~127, G~227), never white + hidden red (R~255, G~127).
        var exposed = bmp.GetPixel(4, 4);
        Assert.InRange((int)exposed.R, 0, 160);
        Assert.InRange((int)exposed.G, 185, 255);

        // The solid region itself must remain the exact final top layer.
        var solid = bmp.GetPixel(12, 4);
        Assert.Equal(green.R, solid.R);
        Assert.Equal(green.G, solid.G);
        Assert.Equal(green.B, solid.B);
    }

    [Fact]
    public void ApplyInPlaceBgra_OverlappingMosaic_DoesNotSampleOriginalPixelsBehindSolidMask()
    {
        int w = 64, h = 64;
        var frame = TestFixtures.MakeSolidBgra(w, h, 255, 255, 255);
        for (int y = 0; y < 32; y++)
        {
            for (int x = 8; x < 24; x++)
            {
                int off = (y * w + x) * 4;
                frame[off] = 0;
                frame[off + 1] = 0;
                frame[off + 2] = 255;
                frame[off + 3] = 255;
            }
        }

        var green = Color.FromArgb(255, 0, 200, 0);
        MosaicProcessor.ApplyMaskRegionsInPlaceBgra(frame, w, h, new[]
        {
            new MosaicProcessor.MaskRegion(new Rectangle(0, 0, 32, 32), IsSolid: false, Color.Black, BlockSize: 16),
            new MosaicProcessor.MaskRegion(new Rectangle(8, 0, 16, 32), IsSolid: true, green, BlockSize: 16)
        });

        int exposedOff = (4 * w + 4) * 4;
        Assert.InRange((int)frame[exposedOff + 2], 0, 160);   // R
        Assert.InRange((int)frame[exposedOff + 1], 185, 255);  // G

        int solidOff = (4 * w + 12) * 4;
        Assert.Equal(0, frame[solidOff]);
        Assert.Equal(200, frame[solidOff + 1]);
        Assert.Equal(0, frame[solidOff + 2]);
        Assert.Equal(255, frame[solidOff + 3]);
    }

    [Fact]
    public void ApplyInPlaceBgra_SessionSeed_IsDeterministicWithinSession_AndDistinctAcrossSessions()
    {
        int w = 64, h = 64;
        var regions = new[]
        {
            new MosaicProcessor.MaskRegion(new Rectangle(8, 8, 48, 48), IsSolid: false, Color.Black, BlockSize: 16)
        };

        ulong seedA = 0x1234_5678_9ABC_DEF0UL;
        ulong seedB = 0x0FED_CBA9_8765_4321UL;

        var f1 = TestFixtures.MakeSolidBgra(w, h, 128, 128, 128);
        var f2 = TestFixtures.MakeSolidBgra(w, h, 128, 128, 128);
        var f3 = TestFixtures.MakeSolidBgra(w, h, 128, 128, 128);

        MosaicProcessor.ApplyMaskRegionsInPlaceBgra(f1, w, h, regions, sessionSeed: seedA);
        MosaicProcessor.ApplyMaskRegionsInPlaceBgra(f2, w, h, regions, sessionSeed: seedA);
        MosaicProcessor.ApplyMaskRegionsInPlaceBgra(f3, w, h, regions, sessionSeed: seedB);

        Assert.Equal(f1, f2);
        Assert.NotEqual(f1, f3);
    }
}
