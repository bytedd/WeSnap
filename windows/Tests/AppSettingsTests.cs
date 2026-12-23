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
}
