using System.Drawing;
using System.Drawing.Imaging;
using System.IO;
using System.Runtime.InteropServices;
using WeSnap.Models;

namespace WeSnap.Services;

/// <summary>
/// Pure-software regional GIF &amp; MP4 screen recorder:
/// - Reusable capture bitmap + cached BGRA watermark ROI (zero per-frame PNG encoding/decoding)
/// - Deterministic-per-session Anti-Depix CPU mosaic / solid redaction
/// - Streaming GIF89a dirty-rect encoder (&lt;25 MB RAM, instant original export)
/// - Pure-software MediaStreamSource + MediaTranscoder MP4 spool encoder (zero 900-PNG temp files)
/// </summary>
public sealed class RecordingService : IDisposable
{
    private readonly RecordingOptions _options;
    private readonly object _syncLock = new();

    private FastGif89aEncoder? _gifEncoder;
    private SoftwareMp4SpoolEncoder? _mp4Encoder;
    private ulong _sessionMosaicSeed;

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
                    : (_mp4Encoder?.FrameCount ?? 0);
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
        if (root.StartsWith(@"\\", StringComparison.Ordinal)) return true;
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
        StopReason = null;
        var rect = _options.CaptureBoundsScreen;
        if (rect.Width < 16 || rect.Height < 16) return;

        // Ensure even dimensions for H.264 compatibility
        int capW = Math.Max(16, rect.Width & ~1);
        int capH = Math.Max(16, rect.Height & ~1);

        if (!HasRecordingDiskSpace(capW, capH))
            throw new IOException("临时目录磁盘空间不足，无法开始录制。");

        _captureBmp = new Bitmap(capW, capH, PixelFormat.Format32bppRgb);
        _captureGraphics = Graphics.FromImage(_captureBmp);
        _workBgra = new byte[capW * capH * 4];
        _pendingBgra = new byte[capW * capH * 4];
        _pendingTimestampMs = -1;
        _recordingStartWallMs = -1;
        _sessionMosaicSeed = MosaicProcessor.GenerateSessionSeed();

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
            _mp4Encoder = new SoftwareMp4SpoolEncoder();
            _mp4Encoder.Open(capW, capH);
        }

        _isRecording = true;
        _cts = new CancellationTokenSource();
        var token = _cts.Token;
        _wallClock.Restart();

        int fps = _options.Format == RecordingFormat.Gif ? 12 : 24;
        int intervalMs = Math.Max(33, 1000 / fps);

        _captureTask = Task.Run(async () =>
        {
            try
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
            }
            finally
            {
                _isRecording = false;
            }
        }, token);
    }

    public async Task StopAsync()
    {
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
            _mp4Encoder?.Flush();
        }
    }

    private void CaptureScreenToWorkBuffer(int left, int top, int width, int height)
    {
        if (_captureBmp == null || _captureGraphics == null || _workBgra == null) return;

        // 1. Capture directly into reusable Bitmap (zero per-frame Bitmap/Graphics allocation)
        _captureGraphics.CopyFromScreen(left, top, 0, 0, new Size(width, height), CopyPixelOperation.SourceCopy);

        // 2. Copy raw BGRA into reusable work buffer and force opaque alpha = 255
        // so GDI+ alpha garbage never defeats static-frame deduplication or MP4 blending.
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

        const ulong alphaOpaqueMask64 = 0xFF00_0000_FF00_0000UL;
        var span64 = MemoryMarshal.Cast<byte, ulong>(_workBgra.AsSpan(0, (width * height * 4) & ~7));
        for (int i = 0; i < span64.Length; i++)
        {
            span64[i] |= alphaOpaqueMask64;
        }
        if (((width * height) & 1) != 0)
        {
            _workBgra[width * height * 4 - 1] = 255;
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
            ApplyInPlaceMosaicAndWatermark(bgra, width, height);
            _gifEncoder?.AppendBgraFrame(bgra, width, height, clampedDelayMs, 0UL);
            return;
        }

        _mp4Encoder?.AppendRawOrProcessedFrame(
            bgra,
            clampedDelayMs,
            frame => ApplyInPlaceMosaicAndWatermark(frame, width, height));
    }

    private void ApplyInPlaceMosaicAndWatermark(byte[] bgra, int width, int height)
    {
        // 1. In-place ROI deterministic-per-session Anti-Depix pixel mosaic & customizable colored solid mask
        if (_cachedMaskRegions != null && _cachedMaskRegions.Count > 0)
        {
            MosaicProcessor.ApplyMaskRegionsInPlaceBgra(bgra, width, height, _cachedMaskRegions, _sessionMosaicSeed);
        }

        // 2. Preserved non-mask annotation overlay (drawn above masks, below watermark)
        if (_options.OverlayAnnotationBgra != null && _options.OverlayAnnotationRoi.Width > 0 && _options.OverlayAnnotationRoi.Height > 0)
        {
            BlendPremultipliedRoiBgra(bgra, width, height, _options.OverlayAnnotationBgra, _options.OverlayAnnotationRoi);
        }

        // 3. Compact tight-ROI premultiplied alpha blend for watermark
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

    public async Task<bool> ExportAsync(
        string outputPath,
        ExportCompressionPreset preset,
        CancellationToken cancellationToken = default)
    {
        if (FrameCount == 0) return false;
        if (_options.Format == RecordingFormat.Gif)
        {
            return await Task.Run(() =>
            {
                lock (_syncLock) { return _gifEncoder?.Export(outputPath, preset) ?? false; }
            }, cancellationToken);
        }
        return _mp4Encoder != null
            && await _mp4Encoder.ExportAsync(outputPath, preset, _syncLock, cancellationToken);
    }

    public void Dispose()
    {
        _isRecording = false;
        _cts?.Cancel();
        var task = _captureTask;
        _captureTask = null;
        if (task != null)
        {
            bool exited;
            try { exited = task.Wait(TimeSpan.FromSeconds(2)); } catch { exited = true; }
            if (!exited)
            {
                // Defer resource cleanup until the stuck capture thread exits so we never
                // race on GDI+ handles OR permanently leak temp spool files.
                _ = task.ContinueWith(_ => ResetSessionResources(), TaskScheduler.Default);
                return;
            }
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

            _mp4Encoder?.Dispose();
            _mp4Encoder = null;

            _captureGraphics?.Dispose();
            _captureGraphics = null;
            _captureBmp?.Dispose();
            _captureBmp = null;
            _workBgra = null;
            _pendingBgra = null;
            _pendingTimestampMs = -1;
            _recordingStartWallMs = -1;
            _cachedMaskRegions = null;
            _cachedWatermarkRoiBgra = null;
            _cachedWatermarkRoi = Rectangle.Empty;
        }
    }
}
