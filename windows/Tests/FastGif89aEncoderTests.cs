using System.Drawing;
using System.Drawing.Imaging;
using System.IO;
using System.Text;
using WeSnap.Models;
using WeSnap.Services;
using Xunit;

namespace WeSnap.Tests;

public sealed class FastGif89aEncoderTests
{
    [Fact]
    public void Export_OriginalBalancedCompact_DecodesExactFramesDimensionsAndCompression()
    {
        int w = 160, h = 120;
        var f1 = TestFixtures.MakeSolidBgra(w, h, 240, 240, 240);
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

        TestFixtures.WithTempDirectory(dir =>
        {
            var origPath = Path.Combine(dir, "orig.gif");
            var balPath = Path.Combine(dir, "bal.gif");
            var cmpPath = Path.Combine(dir, "cmp.gif");

            Assert.True(enc.Export(origPath, ExportCompressionPreset.Original));
            Assert.True(enc.Export(balPath, ExportCompressionPreset.Balanced));
            Assert.True(enc.Export(cmpPath, ExportCompressionPreset.Compact));

            var origBytes = File.ReadAllBytes(origPath);
            var cmpBytes = File.ReadAllBytes(cmpPath);
            Assert.Equal("GIF89a", Encoding.ASCII.GetString(origBytes, 0, 6));
            Assert.Equal((byte)0x3B, origBytes[^1]);
            Assert.True(cmpBytes.Length < origBytes.Length, "Compact GIF must be smaller than Original GIF");

            var origMeta = TestFixtures.DecodeGifMetadata(origPath);
            Assert.Equal((3, 160, 120), origMeta);

            var balMeta = TestFixtures.DecodeGifMetadata(balPath);
            Assert.Equal((3, 120, 90), balMeta);

            var cmpMeta = TestFixtures.DecodeGifMetadata(cmpPath);
            Assert.Equal((2, 80, 60), cmpMeta);

            var leftovers = Directory.GetFiles(dir, ".WeSnap_gif_stage_*");
            Assert.Empty(leftovers);
        });
    }

    [Fact]
    public void OddWidthBottomRightChange_DecodesChangedCornerPixel()
    {
        int w = 101, h = 77;
        var f1 = TestFixtures.MakeSolidBgra(w, h, 240, 240, 240);
        var f2 = (byte[])f1.Clone();
        int off = ((h - 1) * w + (w - 1)) * 4;
        f2[off] = 10; f2[off + 1] = 20; f2[off + 2] = 240; f2[off + 3] = 255;

        using var enc = new FastGif89aEncoder(maxFrames: 20);
        enc.AppendBgraFrame(f1, w, h, 83, 1);
        enc.AppendBgraFrame(f2, w, h, 83, 2);
        Assert.Equal(2, enc.FrameCount);

        TestFixtures.WithTempDirectory(dir =>
        {
            var path = Path.Combine(dir, "odd.gif");
            Assert.True(enc.Export(path, ExportCompressionPreset.Original));

            using var img = Image.FromFile(path);
            var dim = new FrameDimension(img.FrameDimensionsList[0]);
            Assert.Equal(2, img.GetFrameCount(dim));

            img.SelectActiveFrame(dim, 1);
            using var frame1Bmp = new Bitmap(img);
            var corner = frame1Bmp.GetPixel(w - 1, h - 1);
            Assert.True(corner.R > 180 && corner.B < 60, $"Decoded bottom-right pixel should be red, got {corner}");
        });
    }

    [Fact]
    public void HighEntropyFrames_ExerciseLzw4096ClearResetAndBalancedReencode()
    {
        int w = 160, h = 120;
        var f1 = TestFixtures.MakeHighEntropyBgra(w, h, seed: 101);
        var f2 = TestFixtures.MakeHighEntropyBgra(w, h, seed: 202);

        // Paint deterministic bottom-right marker AFTER >16,000 high-entropy pixels so any LZW
        // 4096-table clearCode desync corrupts the marker and fails pixel-fidelity verification.
        for (int y = h - 16; y < h; y++)
        {
            for (int x = w - 20; x < w; x++)
            {
                int off = (y * w + x) * 4;
                f1[off] = 0; f1[off + 1] = 0; f1[off + 2] = 255; f1[off + 3] = 255; // pure red
                f2[off] = 0; f2[off + 1] = 255; f2[off + 2] = 0; f2[off + 3] = 255; // pure green
            }
        }

        using var enc = new FastGif89aEncoder(maxFrames: 20);
        enc.AppendBgraFrame(f1, w, h, 83, FastGif89aEncoder.ComputeStrideHash64(f1, w, h));
        enc.AppendBgraFrame(f2, w, h, 83, FastGif89aEncoder.ComputeStrideHash64(f2, w, h));
        Assert.Equal(2, enc.FrameCount);

        TestFixtures.WithTempDirectory(dir =>
        {
            var origPath = Path.Combine(dir, "hi_orig.gif");
            var balPath = Path.Combine(dir, "hi_bal.gif");
            Assert.True(enc.Export(origPath, ExportCompressionPreset.Original));
            Assert.True(enc.Export(balPath, ExportCompressionPreset.Balanced));

            Assert.Equal((2, 160, 120), TestFixtures.DecodeGifMetadata(origPath));
            Assert.Equal((2, 120, 90), TestFixtures.DecodeGifMetadata(balPath));

            foreach (var p in new[] { origPath, balPath })
            {
                using var img = Image.FromFile(p);
                var dim = new FrameDimension(img.FrameDimensionsList[0]);
                img.SelectActiveFrame(dim, 0);
                using var b0 = new Bitmap(img);
                var c0 = b0.GetPixel(b0.Width - 6, b0.Height - 6);
                Assert.True(c0.R > 220 && c0.G < 30 && c0.B < 30, $"Post-4096-reset marker in frame 0 ({p}) must stay red, got {c0}");

                img.SelectActiveFrame(dim, 1);
                using var b1 = new Bitmap(img);
                var c1 = b1.GetPixel(b1.Width - 6, b1.Height - 6);
                Assert.True(c1.G > 220 && c1.R < 30 && c1.B < 30, $"Post-4096-reset marker in frame 1 ({p}) must stay green, got {c1}");
            }
        });
    }

    [Fact]
    public void AlphaOnlyDelta_DimensionMismatch_MaxFrames_AndAppendAfterExport_AreHandledSafely()
    {
        int w = 80, h = 60;
        var f1 = TestFixtures.MakeSolidBgra(w, h, 200, 200, 200, 255);
        var f1AlphaOnly = TestFixtures.MakeSolidBgra(w, h, 200, 200, 200, 128);
        var wrongSize = TestFixtures.MakeSolidBgra(40, 40, 10, 10, 10, 255);
        var f2 = TestFixtures.MakeSolidBgra(w, h, 20, 200, 20, 255);
        var f3 = TestFixtures.MakeSolidBgra(w, h, 20, 20, 220, 255);
        var f4Overflow = TestFixtures.MakeSolidBgra(w, h, 220, 20, 220, 255);

        using var enc = new FastGif89aEncoder(maxFrames: 3);
        enc.AppendBgraFrame(f1, w, h, 83, 1);
        enc.AppendBgraFrame(f1AlphaOnly, w, h, 83, 2); // alpha-only noise must merge
        enc.AppendBgraFrame(wrongSize, 40, 40, 83, 3); // mismatched dimensions ignored
        Assert.Equal(1, enc.FrameCount);

        enc.AppendBgraFrame(f2, w, h, 83, 4);
        Assert.Equal(2, enc.FrameCount);

        TestFixtures.WithTempDirectory(dir =>
        {
            var firstExport = Path.Combine(dir, "first.gif");
            Assert.True(enc.Export(firstExport, ExportCompressionPreset.Original));
            Assert.Equal((2, w, h), TestFixtures.DecodeGifMetadata(firstExport));

            // Append after export rewinds 0x3B trailer cleanly.
            enc.AppendBgraFrame(f3, w, h, 83, 5);
            enc.AppendBgraFrame(f4Overflow, w, h, 83, 6); // capped by maxFrames = 3
            Assert.Equal(3, enc.FrameCount);

            var secondExport = Path.Combine(dir, "second.gif");
            Assert.True(enc.Export(secondExport, ExportCompressionPreset.Original));
            Assert.Equal((3, w, h), TestFixtures.DecodeGifMetadata(secondExport));
        });
    }

    [Fact]
    public void FrameDelays_UseCumulativeQuantization_ToAvoidSystematicShortening()
    {
        int w = 80, h = 60;
        using var enc = new FastGif89aEncoder(maxFrames: 200);
        for (int i = 0; i < 61; i++)
        {
            var frame = TestFixtures.MakeHighEntropyBgra(w, h, seed: (ulong)i + 1);
            enc.AppendBgraFrame(frame, w, h, 83, FastGif89aEncoder.ComputeStrideHash64(frame, w, h));
        }
        Assert.Equal(61, enc.FrameCount);

        TestFixtures.WithTempDirectory(dir =>
        {
            var path = Path.Combine(dir, "timing.gif");
            Assert.True(enc.Export(path, ExportCompressionPreset.Original));
            using var img = Image.FromFile(path);
            var dim = new FrameDimension(img.FrameDimensionsList[0]);
            AssertFrameCount(img, dim, 61);
            int totalCs = SumFrameDelaysCs(img, 61);
            // 61 * 83ms = 5063ms. Cumulative rounding should land on 506cs (5060ms),
            // not 61 independently-rounded 8cs delays (4880ms).
            Assert.InRange(totalCs, 505, 507);
        });
    }

    [Fact]
    public void FrameDelays_AreHardCappedByMaxDuration()
    {
        int w = 80, h = 60;
        using var enc = new FastGif89aEncoder(maxFrames: 1000, maxDurationMs: 1000);
        for (int i = 0; i < 30; i++)
        {
            var frame = TestFixtures.MakeHighEntropyBgra(w, h, seed: (ulong)i + 101);
            enc.AppendBgraFrame(frame, w, h, 100, FastGif89aEncoder.ComputeStrideHash64(frame, w, h));
        }
        Assert.Equal(10, enc.FrameCount);

        TestFixtures.WithTempDirectory(dir =>
        {
            var path = Path.Combine(dir, "capped.gif");
            Assert.True(enc.Export(path, ExportCompressionPreset.Original));
            using var img = Image.FromFile(path);
            var dim = new FrameDimension(img.FrameDimensionsList[0]);
            AssertFrameCount(img, dim, 10);
            int totalCs = SumFrameDelaysCs(img, 10);
            Assert.Equal(100, totalCs);
        });
    }

    [Fact]
    public void SkippedShortFrame_DoesNotAdvanceDeduplicationReference()
    {
        int w = 16, h = 16;
        var first = TestFixtures.MakeSolidBgra(w, h, 0, 0, 0, 255);
        var skipped = (byte[])first.Clone();
        skipped[0] = 255; skipped[1] = 0; skipped[2] = 0; skipped[3] = 255; // pixel (0,0) blue
        var last = (byte[])skipped.Clone();
        last[4] = 0; last[5] = 0; last[6] = 255; last[7] = 255; // pixel (1,0) red

        using var enc = new FastGif89aEncoder(maxFrames: 10);
        enc.AppendBgraFrame(first, w, h, 100, FastGif89aEncoder.ComputeStrideHash64(first, w, h));
        // 1ms cannot advance the cumulative GIF timeline, so this frame is not emitted.
        enc.AppendBgraFrame(skipped, w, h, 1, FastGif89aEncoder.ComputeStrideHash64(skipped, w, h));
        enc.AppendBgraFrame(last, w, h, 100, FastGif89aEncoder.ComputeStrideHash64(last, w, h));
        Assert.Equal(2, enc.FrameCount);

        TestFixtures.WithTempDirectory(dir =>
        {
            var path = Path.Combine(dir, "skipped.gif");
            Assert.True(enc.Export(path, ExportCompressionPreset.Original));
            using var img = Image.FromFile(path);
            var dim = new FrameDimension(img.FrameDimensionsList[0]);
            img.SelectActiveFrame(dim, 1);
            using var bmp = new Bitmap(img);
            var blue = bmp.GetPixel(0, 0);
            var red = bmp.GetPixel(1, 0);
            Assert.True(blue.B > 220 && blue.R < 30,
                $"Change from a skipped frame must be included in the next emitted frame, got {blue}");
            Assert.True(red.R > 220 && red.B < 30, $"New change in the emitted frame must be present, got {red}");
        });
    }

    [Fact]
    public void CompactPreset_EvenFrameCount_PreservesFinalFrameState()
    {
        int w = 80, h = 60;
        var f0 = TestFixtures.MakeSolidBgra(w, h, 240, 240, 240);
        var f1 = TestFixtures.MakeSolidBgra(w, h, 40, 180, 40);
        var f2 = TestFixtures.MakeSolidBgra(w, h, 200, 40, 40);
        var f3 = TestFixtures.MakeSolidBgra(w, h, 20, 40, 230); // Final frame (index 3, odd index)

        using var enc = new FastGif89aEncoder(maxFrames: 20);
        enc.AppendBgraFrame(f0, w, h, 80, 0);
        enc.AppendBgraFrame(f1, w, h, 80, 0);
        enc.AppendBgraFrame(f2, w, h, 80, 0);
        enc.AppendBgraFrame(f3, w, h, 80, 0);
        Assert.Equal(4, enc.FrameCount);

        TestFixtures.WithTempDirectory(dir =>
        {
            var path = Path.Combine(dir, "compact_even.gif");
            Assert.True(enc.Export(path, ExportCompressionPreset.Compact));
            using var img = Image.FromFile(path);
            var dim = new FrameDimension(img.FrameDimensionsList[0]);
            int frames = img.GetFrameCount(dim);
            Assert.Equal(3, frames); // indices 0, 2, 3

            img.SelectActiveFrame(dim, frames - 1);
            using var lastBmp = new Bitmap(img);
            var px = lastBmp.GetPixel(lastBmp.Width / 2, lastBmp.Height / 2);
            Assert.True(px.R > 180 && px.B < 60, $"Compact export must preserve final frame color, got {px}");
        });
    }

    [Fact]
    public void UndersizedBuffer_AndZeroDelayFirstFrame_DoNotCorruptEncoderState()
    {
        int w = 32, h = 24;
        var valid = TestFixtures.MakeSolidBgra(w, h, 50, 180, 80);
        var undersized = new byte[16];

        using var enc = new FastGif89aEncoder(maxFrames: 10);
        enc.AppendBgraFrame(undersized, w, h, 80, 0);
        Assert.Equal(0, enc.FrameCount);

        // Zero-delay initial frame cannot emit, and must leave encoder clean for a valid frame.
        enc.AppendBgraFrame(valid, w, h, 0, 0);
        Assert.Equal(0, enc.FrameCount);

        enc.AppendBgraFrame(valid, w, h, 80, 0);
        Assert.Equal(1, enc.FrameCount);
    }

    private static int SumFrameDelaysCs(Image img, int frameCount)
    {
        // GIF FrameDelay (0x5100) is an array of 32-bit centisecond values, one per frame.
        var item = img.GetPropertyItem(0x5100)
            ?? throw new InvalidDataException("GIF frame delay metadata is missing.");
        var delays = item.Value
            ?? throw new InvalidDataException("GIF frame delay metadata has no value.");
        Assert.Equal(frameCount * sizeof(int), delays.Length);

        int totalCs = 0;
        for (int i = 0; i < frameCount; i++)
            totalCs += BitConverter.ToInt32(delays, i * sizeof(int));
        return totalCs;
    }

    private static void AssertFrameCount(Image img, FrameDimension dim, int expected)
    {
        Assert.Equal(expected, img.GetFrameCount(dim));
    }
}
