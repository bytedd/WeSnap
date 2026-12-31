using System.Drawing;
using System.Drawing.Imaging;
using System.IO;
using WeSnap.Models;
using WeSnap.Services;
using Xunit;

namespace WeSnap.Tests;

public sealed class WatermarkTests
{
    [Fact]
    public void WatermarkConfig_Defaults_InvalidHexFallback_AndClamping()
    {
        var cfg = new WatermarkConfig();
        Assert.False(cfg.EnabledForScreenshot);
        Assert.False(cfg.EnabledForGif);
        Assert.False(cfg.EnabledForVideo);
        Assert.Equal(WatermarkPosition.BottomRight, cfg.DefaultPosition);
        Assert.True(cfg.StrokeEnabled);
        Assert.Equal("#1F2329", cfg.StrokeColorHex);

        cfg.StrokeWidth = 99f;
        Assert.Equal(8.0f, cfg.ClampedStrokeWidth);
        cfg.StrokeWidth = -5f;
        Assert.Equal(0.5f, cfg.ClampedStrokeWidth);

        cfg.TextColorHex = "not-a-color";
        cfg.StrokeColorHex = "bad-hex";
        Assert.Equal(Color.White, cfg.GetTextColor());
        Assert.Equal(Color.FromArgb(0x1F, 0x23, 0x29), cfg.GetStrokeColor());
    }

    [Theory]
    [InlineData(WatermarkPosition.BottomRight, true, true)]
    [InlineData(WatermarkPosition.BottomLeft, false, true)]
    [InlineData(WatermarkPosition.TopRight, true, false)]
    [InlineData(WatermarkPosition.TopLeft, false, false)]
    public void WatermarkRenderer_AllCornerPositions_SitInExpectedQuadrants(
        WatermarkPosition position,
        bool expectRightHalf,
        bool expectBottomHalf)
    {
        var cfg = new WatermarkConfig { DefaultPosition = position };
        using var bmp = new Bitmap(600, 400, PixelFormat.Format32bppArgb);
        using var g = Graphics.FromImage(bmp);
        var canvas = new RectangleF(0, 0, 600, 400);

        var rect = WatermarkRenderer.ResolveRect(cfg, null, canvas, g);
        float midX = rect.Left + rect.Width / 2f;
        float midY = rect.Top + rect.Height / 2f;

        Assert.Equal(expectRightHalf, midX > 300f);
        Assert.Equal(expectBottomHalf, midY > 200f);
    }

    [Fact]
    public void WatermarkRenderer_Center_TinyCanvasClamp_AndSessionOverrideIsolation()
    {
        var cfg = new WatermarkConfig { DefaultPosition = WatermarkPosition.Center };
        using var bmp = new Bitmap(600, 400, PixelFormat.Format32bppArgb);
        using var g = Graphics.FromImage(bmp);

        var centerRect = WatermarkRenderer.ResolveRect(cfg, null, new RectangleF(0, 0, 600, 400), g);
        Assert.InRange(centerRect.Left + centerRect.Width / 2f, 298f, 302f);
        Assert.InRange(centerRect.Top + centerRect.Height / 2f, 198f, 202f);

        var tinyRect = WatermarkRenderer.ResolveRect(cfg, null, new RectangleF(0, 0, 40, 30), g);
        Assert.True(tinyRect.Width <= 40f * 0.9f + 0.5f && tinyRect.Height <= 30f * 0.9f + 0.5f);

        var ov = new WatermarkSessionOverride
        {
            CustomCenterNormalized = new PointF(0.2f, 0.2f),
            ScaleMultiplier = 10.0f
        };
        ov.ClampScale();
        Assert.Equal(4.0f, ov.ScaleMultiplier);

        var movedRect = WatermarkRenderer.ResolveRect(cfg, ov, new RectangleF(0, 0, 600, 400), g);
        Assert.True(movedRect.Left + movedRect.Width / 2f < 300f);
        Assert.Equal(WatermarkPosition.Center, cfg.DefaultPosition);
    }

    [Fact]
    public void WatermarkRenderer_WhiteTextWithStrokeVisibleOnWhite_AndImageMissingOrCorruptDoesNotThrow()
    {
        using var whiteBase = new Bitmap(300, 140, PixelFormat.Format32bppArgb);
        using var strokedOut = new Bitmap(300, 140, PixelFormat.Format32bppArgb);
        using (var g1 = Graphics.FromImage(whiteBase)) g1.Clear(Color.White);
        using (var g2 = Graphics.FromImage(strokedOut))
        {
            g2.Clear(Color.White);
            var textCfg = new WatermarkConfig
            {
                Kind = WatermarkKind.Text,
                Text = "WHITE",
                TextColorHex = "#FFFFFF",
                StrokeEnabled = true,
                StrokeColorHex = "#1F2329",
                StrokeWidth = 3.0f,
                Opacity = 1.0f
            };
            WatermarkRenderer.Draw(g2, textCfg, null, new RectangleF(0, 0, 300, 140));
        }
        Assert.True(TestFixtures.CountDifferingPixels(whiteBase, strokedOut) > 50, "White text with dark stroke must be visible on white background");

        TestFixtures.WithTempDirectory(dir =>
        {
            // Valid PNG image watermark preserves 2:1 aspect ratio
            var validPng = Path.Combine(dir, "logo.png");
            using (var logo = new Bitmap(80, 40, PixelFormat.Format32bppArgb))
            {
                using (var lg = Graphics.FromImage(logo)) lg.Clear(Color.Red);
                logo.Save(validPng, ImageFormat.Png);
            }

            using var canvasBmp = new Bitmap(240, 140, PixelFormat.Format32bppArgb);
            using var cg = Graphics.FromImage(canvasBmp);
            var validImgCfg = new WatermarkConfig { Kind = WatermarkKind.Image, ImagePath = validPng, ImageMaxDimension = 80f };
            var imgSize = WatermarkRenderer.MeasureIntrinsicSize(validImgCfg, 1.0f, cg);
            Assert.InRange(imgSize.Width, 79f, 81f);
            Assert.InRange(imgSize.Height, 39f, 41f);
            WatermarkRenderer.Draw(cg, validImgCfg, null, new RectangleF(0, 0, 240, 140));

            // Corrupt image file bytes & missing image path must not throw
            var corruptPath = Path.Combine(dir, "corrupt.png");
            File.WriteAllBytes(corruptPath, new byte[] { 1, 2, 3, 4, 5 });
            foreach (var badPath in new[] { corruptPath, Path.Combine(dir, "missing.png") })
            {
                var badCfg = new WatermarkConfig { Kind = WatermarkKind.Image, ImagePath = badPath, Opacity = 0.8f };
                var rect = WatermarkRenderer.ResolveRect(badCfg, null, new RectangleF(0, 0, 240, 140), cg);
                Assert.True(rect.Width > 0 && rect.Height > 0);
                WatermarkRenderer.Draw(cg, badCfg, null, new RectangleF(0, 0, 240, 140));
            }
        });
    }

    [Fact]
    public void InvalidWatermark_NeverDrawsPlaceholder_AndTinyGeometryStaysInside()
    {
        using var bmp = new Bitmap(64, 64, PixelFormat.Format32bppArgb);
        using var g = Graphics.FromImage(bmp);
        g.Clear(Color.White);
        foreach (var cfg in new[] {
            new WatermarkConfig { Kind = WatermarkKind.Text, Text = " " },
            new WatermarkConfig { Kind = WatermarkKind.Emoji, Emoji = "" },
            new WatermarkConfig { Kind = WatermarkKind.Image, ImagePath = "" }
        })
        {
            Assert.False(WatermarkRenderer.HasRenderableContent(cfg));
            WatermarkRenderer.Draw(g, cfg, null, new RectangleF(0, 0, 64, 64));
        }
        for (int y = 0; y < 64; y++)
            for (int x = 0; x < 64; x++)
                Assert.Equal(Color.White.ToArgb(), bmp.GetPixel(x, y).ToArgb());
        var canvas = new RectangleF(0, 0, 8, 8);
        Assert.True(canvas.Contains(WatermarkRenderer.ResolveRect(new WatermarkConfig(), null, canvas, g)));
    }

    [Fact]
    public void WatermarkTogglePolicy_RemembersAndRestoresGranularFormatSubset()
    {
        var policy = new WatermarkTogglePolicy();
        var cfg = new WatermarkConfig();

        policy.ApplyToggle(true, cfg);
        Assert.True(cfg.EnabledForScreenshot && cfg.EnabledForGif && cfg.EnabledForVideo);

        cfg.EnabledForScreenshot = true;
        cfg.EnabledForGif = false;
        cfg.EnabledForVideo = true;
        policy.ApplyToggle(false, cfg);
        Assert.False(cfg.EnabledForScreenshot || cfg.EnabledForGif || cfg.EnabledForVideo);

        // Repeated OFF must not erase remembered subset.
        policy.ApplyToggle(false, cfg);

        policy.ApplyToggle(true, cfg);
        Assert.True(cfg.EnabledForScreenshot);
        Assert.False(cfg.EnabledForGif);
        Assert.True(cfg.EnabledForVideo);
    }

    [Fact]
    public void LongTextAndEmojiWatermarks_StayWithinResolvedTinyCanvasRect()
    {
        var canvas = new RectangleF(0, 0, 80, 32);
        var configs = new[]
        {
            new WatermarkConfig
            {
                Kind = WatermarkKind.Text,
                Text = new string('W', 120),
                FontSize = 64f,
                Opacity = 1f
            },
            new WatermarkConfig
            {
                Kind = WatermarkKind.Emoji,
                Emoji = "🚀✨🔥📌🚀✨🔥📌🚀✨🔥📌",
                EmojiSize = 140f,
                Opacity = 1f
            }
        };

        foreach (var cfg in configs)
        {
            using var bmp = new Bitmap((int)canvas.Width, (int)canvas.Height, PixelFormat.Format32bppArgb);
            using var g = Graphics.FromImage(bmp);
            g.Clear(Color.Transparent);
            var rect = WatermarkRenderer.ResolveRect(cfg, null, canvas, g);
            WatermarkRenderer.Draw(g, cfg, null, canvas);

            bool painted = false;
            for (int y = 0; y < bmp.Height; y++)
            {
                for (int x = 0; x < bmp.Width; x++)
                {
                    if (bmp.GetPixel(x, y).A == 0) continue;
                    painted = true;
                    Assert.True(
                        x >= rect.Left - 2f && x <= rect.Right + 2f &&
                        y >= rect.Top - 2f && y <= rect.Bottom + 2f,
                        $"{cfg.Kind} watermark painted at ({x},{y}) outside resolved rect {rect}");
                }
            }
            Assert.True(painted, $"{cfg.Kind} watermark should remain visible after shrinking to fit");
        }
    }

    [Fact]
    public void WatermarkConfig_StrictHexValidation_AndImageCacheRefreshOnModification()
    {
        var cfg = new WatermarkConfig
        {
            TextColorHex = "Transparent",
            StrokeColorHex = "#abc"
        }.Normalize();
        Assert.Equal("#FFFFFF", cfg.TextColorHex);
        Assert.Equal("#AABBCC", cfg.StrokeColorHex);

        var ov = new WatermarkSessionOverride { ScaleMultiplier = float.NaN };
        ov.ClampScale();
        Assert.Equal(1.0f, ov.ScaleMultiplier);

        TestFixtures.WithTempDirectory(dir =>
        {
            WatermarkRenderer.InvalidateImageCache();
            var path = Path.Combine(dir, "cached_logo.png");
            using (var b1 = new Bitmap(80, 40, PixelFormat.Format32bppArgb))
                b1.Save(path, ImageFormat.Png);

            using var canvas = new Bitmap(200, 120, PixelFormat.Format32bppArgb);
            using var g = Graphics.FromImage(canvas);
            var imgCfg = new WatermarkConfig { Kind = WatermarkKind.Image, ImagePath = path, ImageMaxDimension = 80f };
            var sz1 = WatermarkRenderer.MeasureIntrinsicSize(imgCfg, 1.0f, g);
            Assert.InRange(sz1.Width, 79f, 81f);
            Assert.InRange(sz1.Height, 39f, 41f);

            using (var b2 = new Bitmap(40, 80, PixelFormat.Format32bppArgb))
                b2.Save(path, ImageFormat.Png);
            File.SetLastWriteTimeUtc(path, DateTime.UtcNow.AddSeconds(5));

            var sz2 = WatermarkRenderer.MeasureIntrinsicSize(imgCfg, 1.0f, g);
            Assert.InRange(sz2.Width, 39f, 41f);
            Assert.InRange(sz2.Height, 79f, 81f);
            WatermarkRenderer.InvalidateImageCache();
        });
    }
}
