using System.Drawing;
using System.Drawing.Imaging;
using System.IO;
using System.Text;
using WeSnap.Models;
using WeSnap.Services;
using Xunit;

namespace WeSnap.Tests;

public sealed class WeSnapCoreTests
{
    private static byte[] MakeSolidBgra(int width, int height, byte b, byte g, byte r, byte a = 255)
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

    [Fact]
    public void FastGif89aEncoder_OriginalBalancedCompact_NoSharingViolationAndValidHeader()
    {
        int w = 160, h = 120;
        var f1 = MakeSolidBgra(w, h, 240, 240, 240);
        var f2 = (byte[])f1.Clone();
        for (int y = 20; y < 70; y++)
        {
            for (int x = 30; x < 100; x++)
            {
                int off = (y * w + x) * 4;
                f2[off] = 40; f2[off + 1] = 190; f2[off + 2] = 20; f2[off + 3] = 255;
            }
        }
        var f3 = (byte[])f2.Clone();
        for (int y = 60; y < 105; y++)
        {
            for (int x = 80; x < 140; x++)
            {
                int off = (y * w + x) * 4;
                f3[off] = 20; f3[off + 1] = 60; f3[off + 2] = 230; f3[off + 3] = 255;
            }
        }

        using var enc = new FastGif89aEncoder(maxFrames: 60);
        enc.AppendBgraFrame(f1, w, h, 83, FastGif89aEncoder.ComputeStrideHash64(f1, w, h));
        enc.AppendBgraFrame(f1, w, h, 83, FastGif89aEncoder.ComputeStrideHash64(f1, w, h)); // dedup
        enc.AppendBgraFrame(f2, w, h, 83, FastGif89aEncoder.ComputeStrideHash64(f2, w, h));
        enc.AppendBgraFrame(f3, w, h, 83, FastGif89aEncoder.ComputeStrideHash64(f3, w, h));

        Assert.Equal(3, enc.FrameCount);

        var dir = Path.Combine(Path.GetTempPath(), $"wesnap_test_{Guid.NewGuid():N}");
        Directory.CreateDirectory(dir);
        try
        {
            foreach (var preset in new[] { ExportCompressionPreset.Original, ExportCompressionPreset.Balanced, ExportCompressionPreset.Compact })
            {
                var path = Path.Combine(dir, $"out_{preset}.gif");
                Assert.True(enc.Export(path, preset), $"Export failed for {preset}");
                var bytes = File.ReadAllBytes(path);
                Assert.True(bytes.Length > 800);
                Assert.Equal("GIF89a", Encoding.ASCII.GetString(bytes, 0, 6));
                Assert.Equal((byte)0x3B, bytes[^1]);
            }
        }
        finally
        {
            try { Directory.Delete(dir, recursive: true); } catch { }
        }
    }

    [Fact]
    public void FastGif89aEncoder_OddWidthBottomRowChange_IsDetectedAccurately()
    {
        int w = 101, h = 77;
        var f1 = MakeSolidBgra(w, h, 200, 200, 200);
        var f2 = (byte[])f1.Clone();
        // Change a single pixel in the bottom-right corner on an odd width canvas
        int off = ((h - 1) * w + (w - 1)) * 4;
        f2[off] = 10; f2[off + 1] = 20; f2[off + 2] = 240; f2[off + 3] = 255;

        using var enc = new FastGif89aEncoder(maxFrames: 20);
        enc.AppendBgraFrame(f1, w, h, 83, 1);
        enc.AppendBgraFrame(f2, w, h, 83, 2);

        Assert.Equal(2, enc.FrameCount);
    }

    [Fact]
    public void MosaicProcessor_PreservesZOrderAndSolidRedactionExactness()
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
        MosaicProcessor.ApplyMaskRegions(bmp, regions);

        var center = bmp.GetPixel(50, 50);
        Assert.Equal(solidRed.R, center.R);
        Assert.Equal(solidRed.G, center.G);
        Assert.Equal(solidRed.B, center.B);
    }

    [Fact]
    public void MosaicProcessor_InPlaceBgra_GuardsUndersizedBufferAndAppliesAntiDepix()
    {
        var tiny = new byte[10];
        MosaicProcessor.ApplyInPlaceBgra(tiny, 100, 100, new[] { new Rectangle(0, 0, 50, 50) }); // must not throw

        int w = 96, h = 96;
        var a = MakeSolidBgra(w, h, 120, 120, 120);
        var b = (byte[])a.Clone();
        var roi = new[] { new Rectangle(16, 16, 64, 64) };
        MosaicProcessor.ApplyInPlaceBgra(a, w, h, roi, blockSize: 16, solidRedaction: false);
        MosaicProcessor.ApplyInPlaceBgra(b, w, h, roi, blockSize: 16, solidRedaction: false);

        // Outside ROI untouched
        Assert.Equal(120, a[0]);
        Assert.Equal(120, a[1]);
        Assert.Equal(120, a[2]);
        // Cryptographic random jitter makes repeated passes non-deterministic
        Assert.NotEqual(a, b);
    }

    [Fact]
    public void WatermarkRenderer_MissingOrCorruptImagePath_DoesNotThrow()
    {
        var cfg = new WatermarkConfig
        {
            Kind = WatermarkKind.Image,
            ImagePath = Path.Combine(Path.GetTempPath(), $"does_not_exist_{Guid.NewGuid():N}.png"),
            Opacity = 0.8f
        };
        using var bmp = new Bitmap(200, 100, PixelFormat.Format32bppArgb);
        using var g = Graphics.FromImage(bmp);
        var rect = WatermarkRenderer.ResolveRect(cfg, null, new RectangleF(0, 0, 200, 100), g);
        Assert.True(rect.Width > 0 && rect.Height > 0);
        WatermarkRenderer.Draw(g, cfg, null, new RectangleF(0, 0, 200, 100));
    }

    [Fact]
    public void AppSettings_AtomicSaveAndRoundTrip_WithIsolatedPath()
    {
        var dir = Path.Combine(Path.GetTempPath(), $"wesnap_settings_{Guid.NewGuid():N}");
        Directory.CreateDirectory(dir);
        var path = Path.Combine(dir, "settings.json");
        try
        {
            var s1 = new AppSettings(path)
            {
                SolidMosaicMode = true,
                ShowMainWindowOnLaunch = false
            };
            s1.Watermark.EnabledForScreenshot = true;
            s1.Watermark.Kind = WatermarkKind.Emoji;
            s1.Watermark.Emoji = "🚀";
            s1.NotifyWatermarkChanged();

            var s2 = new AppSettings(path);
            Assert.True(s2.SolidMosaicMode);
            Assert.False(s2.ShowMainWindowOnLaunch);
            Assert.True(s2.Watermark.EnabledForScreenshot);
            Assert.Equal(WatermarkKind.Emoji, s2.Watermark.Kind);
            Assert.Equal("🚀", s2.Watermark.Emoji);
        }
        finally
        {
            try { Directory.Delete(dir, recursive: true); } catch { }
        }
    }
}
