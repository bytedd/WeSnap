using System.IO;
using System.IO.Compression;
using System.Runtime.InteropServices.WindowsRuntime;
using Windows.Media.Core;
using Windows.Media.MediaProperties;
using Windows.Media.Transcoding;
using WeSnap.Models;

namespace WeSnap.Services;

/// <summary>
/// Pure-software MP4 sequential Deflate frame spool &amp; WinRT MediaStreamSource + MediaTranscoder exporter.
/// Keeps RAM &lt;25 MB with zero per-frame PNG disk writes and 100% VM/RDP compatibility.
/// </summary>
internal sealed class SoftwareMp4SpoolEncoder : IDisposable
{
    private sealed record Mp4FrameMeta(long Offset, int CompressedLength, long TimestampMs, int DurationMs);

    private readonly List<Mp4FrameMeta> _frames = new();
    private string? _spoolPath;
    private FileStream? _spoolStream;
    private int _width;
    private int _height;
    private long _elapsedMs;
    private byte[]? _prevBgra;
    private long _lastEncodedMs;

    internal int FrameCount => _frames.Count;

    internal void Open(int width, int height)
    {
        Dispose();
        _width = width;
        _height = height;
        _spoolPath = Path.Combine(Path.GetTempPath(), $"WeSnap_mp4_spool_{Guid.NewGuid():N}.bin");
        _spoolStream = new FileStream(_spoolPath, FileMode.Create, FileAccess.ReadWrite, FileShare.Read, 65536);
    }

    internal void AppendRawOrProcessedFrame(
        byte[] bgra,
        int clampedDelayMs,
        Action<byte[]> applyMasksAndWatermark)
    {
        long tsMs = _elapsedMs;
        _elapsedMs += clampedDelayMs;

        if (_prevBgra != null
            && RecordingService.ShouldSkipStaticMp4Frame(bgra, _prevBgra, tsMs - _lastEncodedMs, _frames.Count))
        {
            var prev = _frames[^1];
            _frames[^1] = prev with { DurationMs = prev.DurationMs + clampedDelayMs };
            return;
        }

        if (_prevBgra == null || _prevBgra.Length != bgra.Length)
            _prevBgra = new byte[bgra.Length];
        Buffer.BlockCopy(bgra, 0, _prevBgra, 0, bgra.Length);

        applyMasksAndWatermark(bgra);
        WriteCompressedFrame(bgra, tsMs, clampedDelayMs);
        _lastEncodedMs = tsMs;
    }

    internal void Flush()
    {
        _spoolStream?.Flush();
        _prevBgra = null;
    }

    private void WriteCompressedFrame(byte[] bgra, long tsMs, int durationMs)
    {
        if (_spoolStream == null) return;
        long offset = _spoolStream.Position;
        using (var deflate = new DeflateStream(_spoolStream, CompressionLevel.Fastest, leaveOpen: true))
        {
            deflate.Write(bgra, 0, bgra.Length);
        }
        int compLen = (int)(_spoolStream.Position - offset);
        _frames.Add(new Mp4FrameMeta(offset, compLen, tsMs, durationMs));
    }

    internal async Task<bool> ExportAsync(
        string outputPath,
        ExportCompressionPreset preset,
        object syncLock,
        CancellationToken cancellationToken = default)
    {
        List<Mp4FrameMeta> snapshot;
        long totalDurationMs;
        string? spoolPath;
        int width;
        int height;

        lock (syncLock)
        {
            if (_spoolPath == null || _frames.Count == 0) return false;
            _spoolStream?.Flush();
            snapshot = new List<Mp4FrameMeta>(_frames);
            totalDurationMs = _elapsedMs;
            spoolPath = _spoolPath;
            width = _width;
            height = _height;
        }

        if (snapshot.Count == 0 || string.IsNullOrEmpty(spoolPath)) return false;

        var (outW, outH) = RecordingService.ComputeMp4TargetDimensions(width, height, preset);

        var videoProps = VideoEncodingProperties.CreateUncompressed(MediaEncodingSubtypes.Bgra8, (uint)width, (uint)height);
        videoProps.FrameRate.Numerator = 24;
        videoProps.FrameRate.Denominator = 1;
        videoProps.PixelAspectRatio.Numerator = 1;
        videoProps.PixelAspectRatio.Denominator = 1;

        var videoDesc = new VideoStreamDescriptor(videoProps);
        var mss = new MediaStreamSource(videoDesc)
        {
            IsLive = false,
            Duration = TimeSpan.FromMilliseconds(Math.Max(100, totalDurationMs))
        };

        var sampleLock = new object();
        int frameIndex = 0;
        int frameByteLength = width * height * 4;
        using var readStream = new FileStream(spoolPath, FileMode.Open, FileAccess.Read, FileShare.ReadWrite, 65536);

        int sampleReadFailed = 0;
        mss.Starting += (_, args) =>
        {
            lock (sampleLock)
            {
                frameIndex = 0;
                args.Request.SetActualStartPosition(TimeSpan.Zero);
            }
        };

        mss.SampleRequested += (_, args) =>
        {
            try
            {
                Mp4FrameMeta meta;
                byte[] compBytes;
                lock (sampleLock)
                {
                    if (cancellationToken.IsCancellationRequested || frameIndex >= snapshot.Count)
                    {
                        args.Request.Sample = null;
                        return;
                    }
                    meta = snapshot[frameIndex++];
                    readStream.Seek(meta.Offset, SeekOrigin.Begin);
                    compBytes = new byte[meta.CompressedLength];
                    readStream.ReadExactly(compBytes, 0, compBytes.Length);
                }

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
                sample.Duration = TimeSpan.FromMilliseconds(Math.Max(1, meta.DurationMs));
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
            // Open directly via FileStream.AsRandomAccessStream() to avoid StorageFolder failures
            // on UNC shares, symlinks, and restricted/OneDrive paths.
            using (var destFs = new FileStream(stagePath, FileMode.Create, FileAccess.ReadWrite, FileShare.None, 65536))
            using (var destStream = destFs.AsRandomAccessStream())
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
                    // Explicitly force 100% pure-software encoding for maximum driver/VM/RDP compatibility.
                    HardwareAccelerationEnabled = false
                };

                var prep = await transcoder.PrepareMediaStreamSourceTranscodeAsync(mss, destStream, profile).AsTask(cancellationToken);
                if (!prep.CanTranscode) return false;
                await prep.TranscodeAsync().AsTask(cancellationToken);
            }
            if (cancellationToken.IsCancellationRequested || Volatile.Read(ref sampleReadFailed) != 0) return false;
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
        try { _spoolStream?.Dispose(); } catch { }
        _spoolStream = null;
        if (_spoolPath != null)
        {
            try { File.Delete(_spoolPath); } catch { }
            _spoolPath = null;
        }
        _frames.Clear();
        _width = 0;
        _height = 0;
        _elapsedMs = 0;
        _lastEncodedMs = 0;
        _prevBgra = null;
    }
}
