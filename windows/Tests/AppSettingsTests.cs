using System.IO;
using WeSnap.Models;
using WeSnap.Services;
using Xunit;

namespace WeSnap.Tests;

public sealed class AppSettingsTests
{
    [Fact]
    public void AtomicSaveAndRoundTrip_WithIsolatedPath_AndEvents()
    {
        TestFixtures.WithTempDirectory(dir =>
        {
            var path = Path.Combine(dir, "settings.json");
            var s1 = new AppSettings(path);

            int wmEvents = 0;
            bool? lastTrayState = null;
            s1.WatermarkChanged += () => wmEvents++;
            s1.TrayVisibilityChanged += visible => lastTrayState = visible;

            s1.SolidMosaicMode = true;
            s1.ShowMainWindowOnLaunch = false;
            s1.ShowTrayIcon = false;
            s1.Watermark.EnabledForScreenshot = true;
            s1.Watermark.Kind = WatermarkKind.Emoji;
            s1.Watermark.Emoji = "🚀";
            s1.NotifyWatermarkChanged();

            Assert.Equal(1, wmEvents);
            Assert.False(lastTrayState);

            var s2 = new AppSettings(path);
            Assert.True(s2.SolidMosaicMode);
            Assert.False(s2.ShowMainWindowOnLaunch);
            Assert.False(s2.ShowTrayIcon);
            Assert.True(s2.Watermark.EnabledForScreenshot);
            Assert.Equal(WatermarkKind.Emoji, s2.Watermark.Kind);
            Assert.Equal("🚀", s2.Watermark.Emoji);
        });
    }

    [Fact]
    public void CorruptJson_AndLegacyJsonWithoutStrokeFields_RecoverGracefully()
    {
        TestFixtures.WithTempDirectory(dir =>
        {
            var corruptPath = Path.Combine(dir, "corrupt.json");
            File.WriteAllText(corruptPath, "{not valid json!!!");
            var recovered = new AppSettings(corruptPath);
            Assert.False(recovered.SolidMosaicMode);
            Assert.True(recovered.ShowMainWindowOnLaunch);
            Assert.False(recovered.Watermark.EnabledForScreenshot);

            var legacyPath = Path.Combine(dir, "legacy.json");
            File.WriteAllText(legacyPath, """
            {
              "SolidMosaicMode": true,
              "Watermark": {
                "EnabledForScreenshot": true,
                "Kind": "Text",
                "Text": "LegacyWin"
              }
            }
            """);
            var legacy = new AppSettings(legacyPath);
            Assert.True(legacy.SolidMosaicMode);
            Assert.Equal("LegacyWin", legacy.Watermark.Text);
            Assert.True(legacy.Watermark.StrokeEnabled);
            Assert.Equal("#1F2329", legacy.Watermark.StrokeColorHex);
        });
    }

    [Fact]
    public void ValidJsonWithNullWatermark_DoesNotCrashStartupConsumers()
    {
        TestFixtures.WithTempDirectory(dir =>
        {
            var path = Path.Combine(dir, "null-watermark.json");
            File.WriteAllText(path, """{ "Watermark": null }""");
            var settings = new AppSettings(path);

            Assert.NotNull(settings.Watermark);
            Assert.Equal("WeSnap", settings.Watermark.Text);
            Assert.Equal(WatermarkKind.Text, settings.Watermark.Kind);
            Assert.False(settings.Watermark.EnabledForScreenshot);
        });
    }

    [Fact]
    public void Load_NormalizesInvalidWatermarkFieldsAndNumericRanges()
    {
        TestFixtures.WithTempDirectory(dir =>
        {
            var path = Path.Combine(dir, "normalize.json");
            File.WriteAllText(path, """
            {
              "Watermark": {
                "Kind": 999,
                "DefaultPosition": 999,
                "Text": null,
                "FontName": null,
                "TextColorHex": null,
                "StrokeColorHex": "not-a-color",
                "FontSize": 999,
                "StrokeWidth": -5,
                "Emoji": null,
                "EmojiSize": 999,
                "ImagePath": null,
                "ImageMaxDimension": 1,
                "Opacity": 5
              }
            }
            """);
            var settings = new AppSettings(path);
            var wm = settings.Watermark;

            Assert.Equal(WatermarkKind.Text, wm.Kind);
            Assert.Equal(WatermarkPosition.BottomRight, wm.DefaultPosition);
            Assert.Equal("WeSnap", wm.Text);
            Assert.Equal(WatermarkConfig.PresetFonts[0], wm.FontName);
            Assert.Equal("#FFFFFF", wm.TextColorHex);
            Assert.Equal("#1F2329", wm.StrokeColorHex);
            Assert.Equal(64f, wm.FontSize);
            Assert.Equal(0.5f, wm.StrokeWidth);
            Assert.Equal("✨", wm.Emoji);
            Assert.Equal(140f, wm.EmojiSize);
            Assert.Equal("", wm.ImagePath);
            Assert.Equal(32f, wm.ImageMaxDimension);
            Assert.Equal(1f, wm.Opacity);
        });
    }

    [Fact]
    public void CorruptJson_CreatesBackup_AndConcurrentReadsWritesStaySafe()
    {
        TestFixtures.WithTempDirectory(dir =>
        {
            var corruptPath = Path.Combine(dir, "corrupt_backup.json");
            File.WriteAllText(corruptPath, "{{broken");
            _ = new AppSettings(corruptPath);
            Assert.True(File.Exists(corruptPath + ".corrupt"));

            var path = Path.Combine(dir, "concurrent.json");
            var settings = new AppSettings(path);
            var tasks = Enumerable.Range(0, 8).Select(i => Task.Run(() =>
            {
                for (int step = 0; step < 10; step++)
                {
                    settings.SolidMosaicMode = ((i + step) & 1) == 0;
                    _ = settings.ShowMainWindowOnLaunch;
                    _ = settings.Watermark.Text;
                }
            })).ToArray();
            Task.WaitAll(tasks);

            var reloaded = new AppSettings(path);
            Assert.NotNull(reloaded.Watermark);
        });
    }
}
