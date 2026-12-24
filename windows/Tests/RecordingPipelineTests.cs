using System.Drawing;
using WeSnap.Models;
using WeSnap.Services;
using Xunit;

namespace WeSnap.Tests;

public sealed class RecordingPipelineTests
{
    [Fact]
    public void RecordingOptions_IsWatermarkActive_RespectsFormatAndSessionOverride()
    {
        var wm = new WatermarkConfig { EnabledForGif = true, EnabledForVideo = false };
        var gifOpts = new RecordingOptions { Format = RecordingFormat.Gif, Watermark = wm };
        var mp4Opts = new RecordingOptions { Format = RecordingFormat.Mp4, Watermark = wm };
        var forcedMp4 = new RecordingOptions
        {
            Format = RecordingFormat.Mp4,
            Watermark = wm,
            WatermarkOverride = new WatermarkSessionOverride { ForceEnabledForSession = true }
        };

        Assert.True(gifOpts.IsWatermarkActive);
        Assert.False(mp4Opts.IsWatermarkActive);
        Assert.False(forcedMp4.IsWatermarkActive);
        Assert.False(RecordingService.ShouldStopForDuration(RecordingFormat.Gif, 59_999));
        Assert.True(RecordingService.ShouldStopForDuration(RecordingFormat.Gif, 60_000));
        Assert.False(RecordingService.ShouldStopForDuration(RecordingFormat.Mp4, long.MaxValue));
    }

    [Fact]
    public void ThinMask_IsRoundedOutward()
    {
        var opts = new RecordingOptions
        {
            MaskRegions = { new RecordingMaskRegion(new RectangleF(0.96f, 0.96f, 0.04f, 0.04f), true, Color.Black) }
        };
        var regions = RecordingService.ComputePixelMaskRegions(16, 16, opts);
        Assert.NotNull(regions);
        Assert.Equal(new Rectangle(15, 15, 1, 1), Assert.Single(regions).Bounds);
    }

    [Theory]
    [InlineData(3840, 2160, ExportCompressionPreset.Original, 3840u, 2160u)]
    [InlineData(3840, 2160, ExportCompressionPreset.Balanced, 1080u, 608u)]
    [InlineData(1000, 600, ExportCompressionPreset.Compact, 550u, 330u)]
    [InlineData(10, 10, ExportCompressionPreset.Compact, 16u, 16u)]
    public void ComputeMp4TargetDimensions_EnforcesEvenSizingMaxCapAndPresetScale(
        int srcW,
        int srcH,
        ExportCompressionPreset preset,
        uint expectedW,
        uint expectedH)
    {
        var (w, h) = RecordingService.ComputeMp4TargetDimensions(srcW, srcH, preset);
        Assert.Equal(expectedW, w);
        Assert.Equal(expectedH, h);
        Assert.True(w % 2 == 0 && h % 2 == 0);
    }

    [Fact]
    public void ShouldSkipStaticMp4Frame_SkipsIdenticalWithin1s_AndKeepsHeartbeat()
    {
        var f1 = TestFixtures.MakeSolidBgra(16, 16, 100, 100, 100);
        var f1Copy = (byte[])f1.Clone();
        var f2 = (byte[])f1.Clone();
        f2[0] = 250;

        Assert.False(RecordingService.ShouldSkipStaticMp4Frame(f1, f1Copy, 100, existingFrameCount: 0));
        Assert.True(RecordingService.ShouldSkipStaticMp4Frame(f1, f1Copy, 500, existingFrameCount: 1));
        Assert.False(RecordingService.ShouldSkipStaticMp4Frame(f1, f1Copy, 1000, existingFrameCount: 1));
        Assert.False(RecordingService.ShouldSkipStaticMp4Frame(f2, f1Copy, 200, existingFrameCount: 1));
    }

    [Fact]
    public void ComputePixelMaskRegions_AndBlendPremultipliedRoiBgra_PreserveMosaicBeforeWatermarkOrder()
    {
        var opts = new RecordingOptions
        {
            MaskRegions =
            {
                new RecordingMaskRegion(new RectangleF(0.0f, 0.0f, 1.0f, 1.0f), IsSolid: true, Color.FromArgb(255, 0, 200, 0), BlockSize: 16)
            }
        };
        var regions = RecordingService.ComputePixelMaskRegions(40, 20, opts);
        Assert.NotNull(regions);
        Assert.Single(regions);
        Assert.Equal(new Rectangle(0, 0, 40, 20), regions[0].Bounds);

        var frame = TestFixtures.MakeSolidBgra(40, 20, 255, 255, 255);
        MosaicProcessor.ApplyMaskRegionsInPlaceBgra(frame, 40, 20, regions);

        // 4x4 premultiplied ROI watermark: pixel (0,0) transparent, pixel (1,0) opaque white, pixel (2,0) 50% red.
        var roi = new byte[4 * 4 * 4];
        // (1,0) opaque white
        roi[4] = 255; roi[5] = 255; roi[6] = 255; roi[7] = 255;
        // (2,0) premultiplied 50% pure red (B=0, G=0, R=128, A=128)
        roi[8] = 0; roi[9] = 0; roi[10] = 128; roi[11] = 128;

        RecordingService.BlendPremultipliedRoiBgra(frame, 40, 20, roi, new Rectangle(10, 5, 4, 4));

        // Transparent watermark pixel leaves solid green mask untouched
        int off0 = (5 * 40 + 10) * 4;
        Assert.Equal(0, frame[off0]);
        Assert.Equal(200, frame[off0 + 1]);
        Assert.Equal(0, frame[off0 + 2]);

        // Opaque white pixel renders cleanly on top of mask
        int off1 = (5 * 40 + 11) * 4;
        Assert.Equal(255, frame[off1]);
        Assert.Equal(255, frame[off1 + 1]);
        Assert.Equal(255, frame[off1 + 2]);

        // Semi-transparent red blends cleanly over green mask
        int off2 = (5 * 40 + 12) * 4;
        Assert.InRange((int)frame[off2 + 1], 95, 105);
        Assert.InRange((int)frame[off2 + 2], 125, 132);
        Assert.Equal(255, frame[off2 + 3]);
    }
}
