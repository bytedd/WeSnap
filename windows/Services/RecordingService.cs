using System.Drawing;
using System.Drawing.Imaging;
using System.IO;
using System.IO.Compression;
using System.Runtime.InteropServices;
using System.Runtime.InteropServices.WindowsRuntime;
using Windows.Media.Core;
using Windows.Media.MediaProperties;
using Windows.Media.Transcoding;
using Windows.Storage;
using WeSnap.Models;

namespace WeSnap.Services;

public readonly record struct RecordingMaskRegion(RectangleF RectNormalized, bool IsSolid, Color SolidColor, int BlockSize = 18);

public sealed class RecordingOptions
{
    public RecordingFormat Format { get; init; } = RecordingFormat.Gif;
    public bool CaptureSystemAudio { get; init; } = false;
    public Rectangle CaptureBoundsScreen { get; init; }
    public List<RectangleF> MosaicNormalizedRects { get; init; } = new();
    public List<RecordingMaskRegion> MaskRegions { get; init; } = new();
    public bool SolidRedaction { get; init; } = false;
    /// Optional pre-rendered premultiplied BGRA annotation overlay preserved from capture.
    public byte[]? OverlayAnnotationBgra { get; init; }
    public Rectangle OverlayAnnotationRoi { get; init; }
    public WatermarkConfig Watermark { get; init; } = new();
    public WatermarkSessionOverride? WatermarkOverride { get; init; }

    public bool IsWatermarkActive =>
        (Format == RecordingFormat.Gif ? Watermark.EnabledForGif : Watermark.EnabledForVideo)
        && WatermarkRenderer.HasRenderableContent(Watermark);
}

/// <summary>
/// Pure-software regional GIF &amp; MP4 screen recorder:
/// - Reusable capture bitmap + cached BGRA watermark ROI (zero per-frame PNG encoding/decoding)
/// - 64-pt BGRA stride hash static-frame dedup &amp; VFR timestamp skipping
/// - In-place CPU ROI Anti-Depix mosaic / solid redaction
/// - Streaming multi-core GIF89a dirty-rect encoder (<25 MB RAM, instant original export)
/// - Pure-software MediaStreamSource + MediaTranscoder (HardwareAccelerationEnabled = false) streaming MP4
///   from a single sequential compressed frame spool (zero 900-PNG temp disk writes, 100% VM/RDP compatible).
/// </summary>
public sealed class RecordingService : IDisposable
{
    private readonly RecordingOptions _options;
    private readonly object _syncLock = new();

    private FastGif89aEncoder? _gifEncoder;

    // Pure-software MP4 sequential frame spool (keeps RAM <25 MB, zero per-frame PNG files on disk)
    private sealed record Mp4FrameMeta(long Offset, int CompressedLength, long TimestampMs, int DurationMs);
    private readonly List<Mp4FrameMeta> _mp4Frames = new();
    private string? _mp4SpoolPath;
    private FileStream? _mp4SpoolStream;
    private int _mp4Width;
    private int _mp4Height;
    private long _mp4ElapsedMs;
    private byte[]? _prevMp4Bgra;
    private long _lastMp4EncodedMs;

    // Reusable capture buffers (allocated once per recording session)
    private Bitmap? _captureBmp;
    private Graphics? _captureGraphics;
    private byte[]? _workBgra;
    // The newest captured frame is held until the next frame (or Stop) reveals its
    // true display duration. This keeps interval attribution on the previous frame.
    private byte[]? _pendingBgra;
    private long _pendingTimestampMs = -1;
    private long _recordingStartWallMs = -1;
    private readonly System.Diagnostics.Stopwatch _wallClock = new();
    private List<MosaicProcessor.MaskRegion>? _cachedMaskRegions;
    private byte[]? _cachedWatermarkRoiBgra;
    private Rectangle _cachedWatermarkRoi;

    private CancellationTokenSource? _cts;
    private Task? _captureTask;
    private volatile bool _isRecording;

    public int FrameCount
    {
        get
        {
            lock (_syncLock)
            {
                return _options.Format == RecordingFormat.Gif
                    ? (_gifEncoder?.FrameCount ?? 0)
                    : _mp4Frames.Count;
            }
        }
    }

    public bool IsRecording => _isRecording;
    public Task CaptureCompletion => _captureTask ?? Task.CompletedTask;
    public string? StopReason { get; private set; }

    public const int GifMaxDurationSeconds = 60;
    public const long MinimumFreeBytes = 256L * 1024 * 1024;

    public static bool HasRecordingDiskSpace(int width, int height)
    {
        string tempPath = Path.GetTempPath();
        string? root = Path.GetPathRoot(tempPath);
        if (string.IsNullOrEmpty(root)) return true;
        // DriveInfo only accepts drive-letter roots. A UNC or redirected temp
        // location cannot be queried safely here, so treat it as unknown rather
        // than throwing from the recording start path.
        if (root.StartsWith(@"\\", StringComparison.Ordinal)) return true;
        // Reserve enough space for several worst-case raw frames as well as finalization.
        long reserve = Math.Max(MinimumFreeBytes, (long)width * height * 4 * 8);
        try
        {
            if (root.Length < 2 || root[1] != ':') return true;
            return new DriveInfo(root).AvailableFreeSpace >= reserve;
        }
        catch (Exception ex) when (ex is IOException || ex is UnauthorizedAccessException || ex is ArgumentException)
        {
            return true;
        }
    }

    public static bool ShouldStopForDuration(RecordingFormat format, long elapsedMs) =>
        format == RecordingFormat.Gif && elapsedMs >= GifMaxDurationSeconds * 1000L;

    public RecordingService(RecordingOptions options)
    {
        _options = options;
    }

    public void Start()
    {
        if (IsRecording) return;
        if (_captureTask is { IsCompleted: false }) return;
        ResetSessionResources();
        var rect = _options.CaptureBoundsScreen;
        if (rect.Width < 16 || rect.Height < 16) return;

        // Ensure even dimensions for H.264 compatibility
        int capW = Math.Max(16, rect.Width & ~1);
        int capH = Math.Max(16, rect.Height & ~1);

        if (!HasRecordingDiskSpace(capW, capH))
            throw new IOException("临时目录磁盘空间不足，无法开始录制。");

        _captureBmp = new Bitmap(capW, capH, PixelFormat.Format32bppArgb);
        _captureGraphics = Graphics.FromImage(_captureBmp);
        _workBgra = new byte[capW * capH * 4];
        _pendingBgra = new byte[capW * capH * 4];
        _pendingTimestampMs = -1;
        _recordingStartWallMs = -1;

        _cachedMaskRegions = ComputePixelMaskRegions(capW, capH, _options);

        if (_options.IsWatermarkActive)
        {
            BuildCachedWatermarkBgra(capW, capH);
        }

        if (_options.Format == RecordingFormat.Gif)
        {
            _gifEncoder = new FastGif89aEncoder(
                maxFrames: (GifMaxDurationSeconds + 1) * 12,
                maxDurationMs: GifMaxDurationSeconds * 1000);
        }
        else
        {
            _mp4Width = capW;
            _mp4Height = capH;
            _mp4SpoolPath = Path.Combine(Path.GetTempPath(), $"WeSnap_mp4_spool_{Guid.NewGuid():N}.bin");
            _mp4SpoolStream = new FileStream(_mp4SpoolPath, FileMode.Create, FileAccess.ReadWrite, FileShare.Read, 65536);
        }

        _isRecording = true;
        _cts = new CancellationTokenSource();
        var token = _cts.Token;
        _wallClock.Restart();

        int fps = _options.Format == RecordingFormat.Gif ? 12 : 24;
        int intervalMs = Math.Max(33, 1000 / fps);

        _captureTask = Task.Run(async () =>
        {
            long lastSuccessMs = 0;
            long nextDiskCheckMs = 0;
            while (!token.IsCancellationRequested)
            {
                if (ShouldStopForDuration(_options.Format, _wallClock.ElapsedMilliseconds))
                {
                    StopReason = "GIF 已录制 60 秒，自动停止并保存。";
                    break;
                }
                if (_wallClock.ElapsedMilliseconds >= nextDiskCheckMs)
                {
                    nextDiskCheckMs = _wallClock.ElapsedMilliseconds + 1000;
                    if (!HasRecordingDiskSpace(capW, capH))
                    {
                        StopReason = "临时目录磁盘空间不足，自动停止；请保存已录制内容。";
                        break;
                    }
                }
                long frameStartMs = _wallClock.ElapsedMilliseconds;
                try
                {
                    CaptureScreenToWorkBuffer(rect.Left, rect.Top, capW, capH);
                    if (_workBgra == null || _pendingBgra == null)
                        throw new ObjectDisposedException(nameof(RecordingService));
                    lock (_syncLock)
                    {
                        // The previous frame has now been visible for exactly the
                        // wall-clock interval up to this capture.
                        EmitPendingFrameLocked(frameStartMs);
                        Buffer.BlockCopy(_workBgra, 0, _pendingBgra, 0, _workBgra.Length);
                        _pendingTimestampMs = frameStartMs;
                        if (_recordingStartWallMs < 0) _recordingStartWallMs = frameStartMs;
                    }
                    lastSuccessMs = _wallClock.ElapsedMilliseconds;
                }
                catch (Exception ex)
                {
                    if (_wallClock.ElapsedMilliseconds - lastSuccessMs >= 3000 || ex is IOException)
                    {
                        StopReason = $"录制中断：{ex.Message}。可保存已录制的内容。";
                        break;
                    }
                }
                long elapsed = _wallClock.ElapsedMilliseconds - frameStartMs;
                int wait = Math.Max(4, intervalMs - (int)elapsed);
                try { await Task.Delay(wait, token); } catch (TaskCanceledException) { break; }
            }
        }, token);
    }

    public async Task StopAsync()
    {
        if (!_isRecording) return;
        _isRecording = false;
        _cts?.Cancel();
        if (_captureTask != null)
        {
            try { await _captureTask; } catch { }
            _captureTask = null;
        }
        lock (_syncLock)
        {
            // Attribute the final frame's actual hold time up to StopAsync.
            EmitPendingFrameLocked(_wallClock.ElapsedMilliseconds);
            _mp4SpoolStream?.Flush();
        }
    }

    private void CaptureScreenToWorkBuffer(int left, int top, int width, int height)
    {
        if (_captureBmp == null || _captureGraphics == null || _workBgra == null) return;

        // 1. Capture directly into reusable Bitmap (zero per-frame Bitmap/Graphics allocation)
        _captureGraphics.CopyFromScreen(left, top, 0, 0, new Size(width, height), CopyPixelOperation.SourceCopy);

        // 2. Copy raw BGRA into reusable work buffer (zero PNG encoding!)
        var data = _captureBmp.LockBits(new Rectangle(0, 0, width, height), ImageLockMode.ReadOnly, PixelFormat.Format32bppArgb);
        try
        {
            int stride = data.Stride;
            int rowBytes = width * 4;
            if (stride == rowBytes)
            {
                Marshal.Copy(data.Scan0, _workBgra, 0, rowBytes * height);
            }
            else
            {
                for (int y = 0; y < height; y++)
                {
                    Marshal.Copy(IntPtr.Add(data.Scan0, y * stride), _workBgra, y * rowBytes, rowBytes);
                }
            }
        }
        finally
        {
            _captureBmp.UnlockBits(data);
        }
    }

    private void EmitPendingFrameLocked(long untilWallMs)
    {
        if (_pendingBgra == null || _pendingTimestampMs < 0) return;
        long startMs = _pendingTimestampMs;
        _pendingTimestampMs = -1;
        long effectiveUntil = untilWallMs;
        if (_options.Format == RecordingFormat.Gif && _recordingStartWallMs >= 0)
        {
            effectiveUntil = Math.Min(effectiveUntil, _recordingStartWallMs + GifMaxDurationSeconds * 1000L);
        }
        long duration = effectiveUntil - startMs;
        if (duration <= 0) return;
        // GIF decoders clamp very short delays; dropping a sub-20ms tail avoids
        // pushing the already-complete recording past its hard 60s limit.
        if (_options.Format == RecordingFormat.Gif && duration < 20) return;

        int width = _captureBmp?.Width ?? 0;
        int height = _captureBmp?.Height ?? 0;
        if (width <= 0 || height <= 0) return;
        EmitFrameLocked(_pendingBgra, width, height, duration);
    }

    private void EmitFrameLocked(byte[] bgra, int width, int height, long delayMs)
    {
        int clampedDelayMs = (int)Math.Clamp(delayMs, 0L, int.MaxValue);
        if (_options.Format == RecordingFormat.Gif)
        {
            // Apply privacy masks and watermark before hashing so only encoded content
            // participates in frame de-duplication, then keep the real interval on this frame.
            ApplyInPlaceMosaicAndWatermark(bgra, width, height);
            ulong sig = FastGif89aEncoder.ComputeStrideHash64(bgra, width, height);
            _gifEncoder?.AppendBgraFrame(bgra, width, height, clampedDelayMs, sig);
            return;
        }

        // MP4 pure-software VFR path: exact full-frame comparison (zero dropped cursor/typing frames).
        // Caller holds _syncLock; delayMs is this frame's real display duration, and its
        // timestamp is the accumulated duration of all previously emitted frames.
        {
            long tsMs = _mp4ElapsedMs;
            _mp4ElapsedMs += clampedDelayMs;
            if (_prevMp4Bgra != null
                && ShouldSkipStaticMp4Frame(bgra, _prevMp4Bgra, tsMs - _lastMp4EncodedMs, _mp4Frames.Count))
            {
                var prev = _mp4Frames[^1];
                _mp4Frames[^1] = prev with { DurationMs = prev.DurationMs + clampedDelayMs };
                return;
            }

            if (_prevMp4Bgra == null || _prevMp4Bgra.Length != bgra.Length)
                _prevMp4Bgra = new byte[bgra.Length];
            Buffer.BlockCopy(bgra, 0, _prevMp4Bgra, 0, bgra.Length);

            ApplyInPlaceMosaicAndWatermark(bgra, width, height);
            WriteCompressedMp4SpoolFrame(bgra, tsMs, clampedDelayMs);
            _lastMp4EncodedMs = tsMs;
        }
    }

    private void ApplyInPlaceMosaicAndWatermark(byte[] bgra, int width, int height)
    {
        // 1. In-place ROI Anti-Depix pixel mosaic & customizable colored solid mask
        if (_cachedMaskRegions != null && _cachedMaskRegions.Count > 0)
        {
            MosaicProcessor.ApplyMaskRegionsInPlaceBgra(bgra, width, height, _cachedMaskRegions);
        }

        // 2. Preserved non-mask annotation overlay (drawn above masks, below watermark)
        if (_options.OverlayAnnotationBgra != null && _options.OverlayAnnotationRoi.Width > 0 && _options.OverlayAnnotationRoi.Height > 0)
        {
            BlendPremultipliedRoiBgra(bgra, width, height, _options.OverlayAnnotationBgra, _options.OverlayAnnotationRoi);
        }

        // 3. Compact tight-ROI premultiplied alpha blend for watermark (stores only non-empty ROI bytes)
        if (_cachedWatermarkRoiBgra != null && _cachedWatermarkRoi.Width > 0 && _cachedWatermarkRoi.Height > 0)
        {
            BlendPremultipliedRoiBgra(bgra, width, height, _cachedWatermarkRoiBgra, _cachedWatermarkRoi);
        }
    }

    private static Rectangle ToPixelMask(RectangleF rect, int width, int height)
    {
        int left = Math.Clamp((int)Math.Floor(rect.Left * width), 0, width);
        int top = Math.Clamp((int)Math.Floor(rect.Top * height), 0, height);
        int right = Math.Clamp((int)Math.Ceiling(rect.Right * width), left, width);
        int bottom = Math.Clamp((int)Math.Ceiling(rect.Bottom * height), top, height);
        return Rectangle.FromLTRB(left, top, right, bottom);
    }

    public static List<MosaicProcessor.MaskRegion>? ComputePixelMaskRegions(int capW, int capH, RecordingOptions options)
    {
        if (options.MaskRegions.Count > 0)
        {
            return options.MaskRegions.Select(m => new MosaicProcessor.MaskRegion(
                ToPixelMask(m.RectNormalized, capW, capH),
                m.IsSolid, m.SolidColor, m.BlockSize)).OrderBy(m => m.IsSolid).ToList();
        }
        if (options.MosaicNormalizedRects.Count > 0)
        {
            var defaultSolid = Color.FromArgb(255, 28, 28, 30);
            return options.MosaicNormalizedRects.Select(n => new MosaicProcessor.MaskRegion(
                ToPixelMask(n, capW, capH), options.SolidRedaction, defaultSolid, 18)).ToList();
        }
        return null;
    }

    public static bool ShouldSkipStaticMp4Frame(
        ReadOnlySpan<byte> current,
        ReadOnlySpan<byte> previous,
        long elapsedSinceLastEncodedMs,
        int existingFrameCount)
    {
        return existingFrameCount > 0
            && elapsedSinceLastEncodedMs < 1000
            && current.SequenceEqual(previous);
    }

    public static (uint Width, uint Height) ComputeMp4TargetDimensions(
        int srcWidth,
        int srcHeight,
        ExportCompressionPreset preset)
    {
        float scale = preset switch
        {
            ExportCompressionPreset.Balanced => 0.75f,
            ExportCompressionPreset.Compact => 0.55f,
            _ => 1.0f
        };
        int maxDim = preset switch
        {
            ExportCompressionPreset.Balanced => 1080,
            ExportCompressionPreset.Compact => 720,
            _ => 4096
        };

        double tw = srcWidth * scale;
        double th = srcHeight * scale;
        double longest = Math.Max(tw, th);
        if (longest > maxDim && longest > 0)
        {
            double r = maxDim / longest;
            tw *= r; th *= r;
        }
        uint outW = (uint)Math.Max(16, ((int)Math.Round(tw)) & ~1);
        uint outH = (uint)Math.Max(16, ((int)Math.Round(th)) & ~1);
        return (outW, outH);
    }

    public static void BlendPremultipliedRoiBgra(
        byte[] dstBgra,
        int width,
        int height,
        byte[] roiBgra,
        Rectangle roi)
    {
        if (width <= 0 || height <= 0 || roi.Width <= 0 || roi.Height <= 0) return;
        if ((long)width * height * 4 > dstBgra.Length) return;
        if ((long)roi.Width * roi.Height * 4 > roiBgra.Length) return;

        int dstStride = width * 4;
        int rx0 = roi.Left;
        int ry0 = roi.Top;
        int roiW = roi.Width;
        int roiH = roi.Height;
        int srcStride = roiW * 4;

        for (int dy = 0; dy < roiH; dy++)
        {
            int dstY = ry0 + dy;
            if (dstY < 0 || dstY >= height) continue;
            int dstRow = dstY * dstStride;
            int srcRow = dy * srcStride;
            for (int dx = 0; dx < roiW; dx++)
            {
                int dstX = rx0 + dx;
                if (dstX < 0 || dstX >= width) continue;
                int sOff = srcRow + dx * 4;
                int srcA = roiBgra[sOff + 3];
                if (srcA == 0) continue;
                int dOff = dstRow + dstX * 4;
                if (srcA == 255)
                {
                    dstBgra[dOff] = roiBgra[sOff];
                    dstBgra[dOff + 1] = roiBgra[sOff + 1];
                    dstBgra[dOff + 2] = roiBgra[sOff + 2];
                    dstBgra[dOff + 3] = 255;
                }
                else
                {
                    int invA = 255 - srcA;
                    dstBgra[dOff] = (byte)Math.Min(255, roiBgra[sOff] + (dstBgra[dOff] * invA + 127) / 255);
                    dstBgra[dOff + 1] = (byte)Math.Min(255, roiBgra[sOff + 1] + (dstBgra[dOff + 1] * invA + 127) / 255);
                    dstBgra[dOff + 2] = (byte)Math.Min(255, roiBgra[sOff + 2] + (dstBgra[dOff + 2] * invA + 127) / 255);
                    dstBgra[dOff + 3] = 255;
                }
            }
        }
    }

    private void BuildCachedWatermarkBgra(int width, int height)
    {
        using var wmBmp = new Bitmap(width, height, PixelFormat.Format32bppPArgb);
        using (var g = Graphics.FromImage(wmBmp))
        {
            g.Clear(Color.Transparent);
            WatermarkRenderer.Draw(g, _options.Watermark, _options.WatermarkOverride, new RectangleF(0, 0, width, height));
        }

        var fullBuf = new byte[width * height * 4];
        var data = wmBmp.LockBits(new Rectangle(0, 0, width, height), ImageLockMode.ReadOnly, PixelFormat.Format32bppPArgb);
        try
        {
            int stride = data.Stride;
            int rowBytes = width * 4;
            for (int y = 0; y < height; y++)
            {
                Marshal.Copy(IntPtr.Add(data.Scan0, y * stride), fullBuf, y * rowBytes, rowBytes);
            }
        }
        finally
        {
            wmBmp.UnlockBits(data);
        }

        int minX = width, minY = height, maxX = -1, maxY = -1;
        for (int y = 0; y < height; y++)
        {
            int row = y * width * 4;
            for (int x = 0; x < width; x++)
            {
                if (fullBuf[row + x * 4 + 3] != 0)
                {
                    if (x < minX) minX = x;
                    if (x > maxX) maxX = x;
                    if (y < minY) minY = y;
                    if (y > maxY) maxY = y;
                }
            }
        }
        if (maxX >= minX && maxY >= minY)
        {
            int roiW = maxX - minX + 1;
            int roiH = maxY - minY + 1;
            var compact = new byte[roiW * roiH * 4];
            int fullStride = width * 4;
            int roiStride = roiW * 4;
            for (int dy = 0; dy < roiH; dy++)
            {
                Buffer.BlockCopy(fullBuf, (minY + dy) * fullStride + minX * 4, compact, dy * roiStride, roiStride);
            }
            _cachedWatermarkRoiBgra = compact;
            _cachedWatermarkRoi = new Rectangle(minX, minY, roiW, roiH);
        }
        else
        {
            _cachedWatermarkRoiBgra = null;
            _cachedWatermarkRoi = Rectangle.Empty;
        }
    }

    private void WriteCompressedMp4SpoolFrame(byte[] bgra, long tsMs, int durationMs)
    {
        if (_mp4SpoolStream == null) return;
        long offset = _mp4SpoolStream.Position;
        using (var deflate = new DeflateStream(_mp4SpoolStream, CompressionLevel.Fastest, leaveOpen: true))
        {
            deflate.Write(bgra, 0, bgra.Length);
        }
        int compLen = (int)(_mp4SpoolStream.Position - offset);
        _mp4Frames.Add(new Mp4FrameMeta(offset, compLen, tsMs, durationMs));
    }

    public async Task<bool> ExportAsync(string outputPath, ExportCompressionPreset preset)
    {
        if (FrameCount == 0) return false;
        return _options.Format == RecordingFormat.Gif
            ? await Task.Run(() =>
            {
                lock (_syncLock) { return _gifEncoder?.Export(outputPath, preset) ?? false; }
            })
            : await ExportMp4PureSoftwareAsync(outputPath, preset);
    }

    /// <summary>
    /// Pure-software MP4 export via WinRT MediaStreamSource + MediaTranscoder(HardwareAccelerationEnabled = false).
    /// Streams BGRA frames directly from the single sequential spool file with VFR timestamps — zero PNG disk files!
    /// </summary>
    private async Task<bool> ExportMp4PureSoftwareAsync(string outputPath, ExportCompressionPreset preset)
    {
        if (_mp4SpoolPath == null || _mp4Frames.Count == 0) return false;
        _mp4SpoolStream?.Flush();

        List<Mp4FrameMeta> snapshot;
        long totalDurationMs;
        lock (_syncLock)
        {
            snapshot = new List<Mp4FrameMeta>(_mp4Frames);
            totalDurationMs = _mp4ElapsedMs;
        }
        if (snapshot.Count == 0) return false;

        var (outW, outH) = ComputeMp4TargetDimensions(_mp4Width, _mp4Height, preset);

        var videoProps = VideoEncodingProperties.CreateUncompressed(MediaEncodingSubtypes.Bgra8, (uint)_mp4Width, (uint)_mp4Height);
        var videoDesc = new VideoStreamDescriptor(videoProps);
        var mss = new MediaStreamSource(videoDesc)
        {
            IsLive = false,
            Duration = TimeSpan.FromMilliseconds(Math.Max(100, totalDurationMs))
        };

        int frameIndex = 0;
        int frameByteLength = _mp4Width * _mp4Height * 4;
        using var readStream = new FileStream(_mp4SpoolPath, FileMode.Open, FileAccess.Read, FileShare.ReadWrite, 65536);

        int sampleReadFailed = 0;
        mss.SampleRequested += (_, args) =>
        {
            try
            {
                if (frameIndex >= snapshot.Count)
                {
                    args.Request.Sample = null;
                    return;
                }
                var meta = snapshot[frameIndex++];
                readStream.Seek(meta.Offset, SeekOrigin.Begin);
                var compBytes = new byte[meta.CompressedLength];
                readStream.ReadExactly(compBytes, 0, compBytes.Length);
                // Allocate a dedicated buffer per sample so Media Foundation's async look-ahead pipeline
                // never reads memory overwritten by a subsequent SampleRequested callback.
                var sampleBuf = new byte[frameByteLength];
                using (var ms = new MemoryStream(compBytes))
                using (var inflate = new DeflateStream(ms, CompressionMode.Decompress))
                {
                    int totalRead = 0;
                    while (totalRead < sampleBuf.Length)
                    {
                        int n = inflate.Read(sampleBuf, totalRead, sampleBuf.Length - totalRead);
                        if (n <= 0) throw new EndOfStreamException("录制临时文件不完整");
                        totalRead += n;
                    }
                }
                var sample = MediaStreamSample.CreateFromBuffer(sampleBuf.AsBuffer(), TimeSpan.FromMilliseconds(meta.TimestampMs));
                sample.Duration = TimeSpan.FromMilliseconds(Math.Max(33, meta.DurationMs));
                args.Request.Sample = sample;
            }
            catch
            {
                Interlocked.Exchange(ref sampleReadFailed, 1);
                args.Request.Sample = null;
            }
        };

        string fullOutputPath = Path.GetFullPath(outputPath);
        var outDir = Path.GetDirectoryName(fullOutputPath) ?? Path.GetTempPath();
        string stageName = $".WeSnap_mp4_stage_{Guid.NewGuid():N}.mp4";
        string stagePath = Path.Combine(outDir, stageName);
        Directory.CreateDirectory(outDir);
        try
        {
            var folder = await StorageFolder.GetFolderFromPathAsync(outDir);
            var destFile = await folder.CreateFileAsync(stageName, CreationCollisionOption.FailIfExists);
            using (var destStream = await destFile.OpenAsync(FileAccessMode.ReadWrite))
            {
                var profile = MediaEncodingProfile.CreateMp4(VideoEncodingQuality.HD1080p);
                profile.Audio = null;
                profile.Video.Width = outW;
                profile.Video.Height = outH;
                profile.Video.Bitrate = preset switch
                {
                    ExportCompressionPreset.Balanced => Math.Max(1_200_000U, outW * outH * 3U),
                    ExportCompressionPreset.Compact => Math.Max(700_000U, outW * outH * 2U),
                    _ => Math.Max(2_500_000U, outW * outH * 5U)
                };

                var transcoder = new MediaTranscoder
                {
                    // Explicitly force 100% pure-software encoding for maximum driver/VM/RDP compatibility
                    HardwareAccelerationEnabled = false
                };

                var prep = await transcoder.PrepareMediaStreamSourceTranscodeAsync(mss, destStream, profile);
                if (!prep.CanTranscode) return false;
                await prep.TranscodeAsync();
            }
            if (Volatile.Read(ref sampleReadFailed) != 0) return false;
            File.Move(stagePath, fullOutputPath, overwrite: true);
            return true;
        }
        finally
        {
            try { if (File.Exists(stagePath)) File.Delete(stagePath); } catch { }
        }
    }

    public void Dispose()
    {
        _isRecording = false;
        _cts?.Cancel();
        if (_captureTask != null)
        {
            // Ensure capture thread exits before disposing GDI+ Graphics/Bitmap & stream handles.
            bool exited = false;
            try { exited = _captureTask.Wait(TimeSpan.FromSeconds(2)); } catch { exited = true; }
            _captureTask = null;
            // Never free buffers while a stuck capture thread could still touch them.
            // This path is only reachable when Dispose is called without StopAsync.
            if (!exited) return;
        }
        ResetSessionResources();
    }

    private void ResetSessionResources()
    {
        _wallClock.Stop();
        _cts?.Dispose();
        _cts = null;

        lock (_syncLock)
        {
            _gifEncoder?.Dispose();
            _gifEncoder = null;

            try { _mp4SpoolStream?.Dispose(); } catch { }
            _mp4SpoolStream = null;
            if (_mp4SpoolPath != null)
            {
                try { File.Delete(_mp4SpoolPath); } catch { }
                _mp4SpoolPath = null;
            }
            _mp4Frames.Clear();
            _mp4Width = 0;
            _mp4Height = 0;
            _mp4ElapsedMs = 0;
            _lastMp4EncodedMs = 0;

            _captureGraphics?.Dispose();
            _captureGraphics = null;
            _captureBmp?.Dispose();
            _captureBmp = null;
            _workBgra = null;
            _pendingBgra = null;
            _pendingTimestampMs = -1;
            _recordingStartWallMs = -1;
            _prevMp4Bgra = null;
            _cachedMaskRegions = null;
            _cachedWatermarkRoiBgra = null;
            _cachedWatermarkRoi = Rectangle.Empty;
        }
    }
}
