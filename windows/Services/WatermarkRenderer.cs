using System.Drawing;
using System.Drawing.Drawing2D;
using System.Drawing.Imaging;
using System.Drawing.Text;
using System.IO;
using WeSnap.Models;

namespace WeSnap.Services;

/// <summary>
/// Renders Text, Emoji, and Image watermarks onto GDI+ Bitmaps for screenshots, GIFs, and MP4 frames.
/// Caches decoded image watermarks by (path, mtimeUtc, fileLength) with EXIF orientation normalization.
/// </summary>
public static class WatermarkRenderer
{
    private const int ExifOrientationPropertyId = 0x0112;
    private const int MaxDecodedImageDimension = 1024;

    private sealed class CachedImageEntry : IDisposable
    {
        public required string Path { get; init; }
        public required DateTime LastWriteUtc { get; init; }
        public required long FileLength { get; init; }
        public required Bitmap Bitmap { get; init; }
        public int Width => Bitmap.Width;
        public int Height => Bitmap.Height;

        public void Dispose() => Bitmap.Dispose();
    }

    private static readonly object ImageCacheLock = new();
    private static CachedImageEntry? _cachedImage;

    public static void InvalidateImageCache()
    {
        lock (ImageCacheLock)
        {
            _cachedImage?.Dispose();
            _cachedImage = null;
        }
    }

    public static bool HasRenderableContent(WatermarkConfig config)
    {
        if (config.Kind == WatermarkKind.Text) return !string.IsNullOrWhiteSpace(config.Text);
        if (config.Kind == WatermarkKind.Emoji) return !string.IsNullOrWhiteSpace(config.Emoji);
        if (config.Kind != WatermarkKind.Image) return false;
        return TryGetCachedImageSize(config.ImagePath, out int w, out int h) && w > 0 && h > 0;
    }

    public static RectangleF ResolveRect(
        WatermarkConfig config,
        WatermarkSessionOverride? sessionOverride,
        RectangleF canvasRect,
        Graphics graphics)
    {
        var scale = NormalizeScale(sessionOverride?.ScaleMultiplier ?? 1.0f);
        var size = MeasureIntrinsicSize(config, scale, graphics);
        return ResolveRectForNaturalSize(config, sessionOverride, canvasRect, size);
    }

    private static RectangleF ResolveRectForNaturalSize(
        WatermarkConfig config,
        WatermarkSessionOverride? sessionOverride,
        RectangleF canvasRect,
        SizeF size)
    {
        var maxW = Math.Max(1f, Math.Min(canvasRect.Width, canvasRect.Width * 0.9f));
        var maxH = Math.Max(1f, Math.Min(canvasRect.Height, canvasRect.Height * 0.9f));
        if (size.Width > maxW || size.Height > maxH)
        {
            var ratio = Math.Min(maxW / Math.Max(1f, size.Width), maxH / Math.Max(1f, size.Height));
            size = new SizeF(Math.Max(1f, size.Width * ratio), Math.Max(1f, size.Height * ratio));
        }

        var margin = Math.Clamp(Math.Min(canvasRect.Width, canvasRect.Height) * 0.03f, 6f, 14f);
        float x, y;

        if (sessionOverride?.CustomCenterNormalized is PointF norm)
        {
            x = canvasRect.Left + norm.X * canvasRect.Width - size.Width * 0.5f;
            y = canvasRect.Top + norm.Y * canvasRect.Height - size.Height * 0.5f;
        }
        else
        {
            switch (config.DefaultPosition)
            {
                case WatermarkPosition.BottomLeft:
                    x = canvasRect.Left + margin;
                    y = canvasRect.Bottom - size.Height - margin;
                    break;
                case WatermarkPosition.TopRight:
                    x = canvasRect.Right - size.Width - margin;
                    y = canvasRect.Top + margin;
                    break;
                case WatermarkPosition.TopLeft:
                    x = canvasRect.Left + margin;
                    y = canvasRect.Top + margin;
                    break;
                case WatermarkPosition.Center:
                    x = canvasRect.Left + (canvasRect.Width - size.Width) * 0.5f;
                    y = canvasRect.Top + (canvasRect.Height - size.Height) * 0.5f;
                    break;
                case WatermarkPosition.BottomRight:
                default:
                    x = canvasRect.Right - size.Width - margin;
                    y = canvasRect.Bottom - size.Height - margin;
                    break;
            }
        }

        x = Math.Clamp(x, canvasRect.Left, Math.Max(canvasRect.Left, canvasRect.Right - size.Width));
        y = Math.Clamp(y, canvasRect.Top, Math.Max(canvasRect.Top, canvasRect.Bottom - size.Height));
        return new RectangleF(x, y, size.Width, size.Height);
    }

    private static float NormalizeScale(float raw) =>
        float.IsFinite(raw) ? Math.Clamp(raw, 0.35f, 4.0f) : 1.0f;

    private static bool TryGetCachedImageSize(string? path, out int width, out int height)
    {
        width = 0;
        height = 0;
        if (string.IsNullOrWhiteSpace(path)) return false;
        lock (ImageCacheLock)
        {
            var entry = EnsureCachedImageLocked(path);
            if (entry == null) return false;
            width = entry.Width;
            height = entry.Height;
            return width > 0 && height > 0;
        }
    }

    private static Bitmap? TryCloneCachedImage(string? path)
    {
        if (string.IsNullOrWhiteSpace(path)) return null;
        lock (ImageCacheLock)
        {
            var entry = EnsureCachedImageLocked(path);
            if (entry == null) return null;
            return new Bitmap(entry.Bitmap);
        }
    }

    private static CachedImageEntry? EnsureCachedImageLocked(string path)
    {
        FileInfo fi;
        try
        {
            fi = new FileInfo(path);
            if (!fi.Exists || fi.Length <= 0)
            {
                if (_cachedImage != null && string.Equals(_cachedImage.Path, path, StringComparison.OrdinalIgnoreCase))
                {
                    _cachedImage.Dispose();
                    _cachedImage = null;
                }
                return null;
            }
        }
        catch
        {
            return null;
        }

        if (_cachedImage != null
            && string.Equals(_cachedImage.Path, path, StringComparison.OrdinalIgnoreCase)
            && _cachedImage.LastWriteUtc == fi.LastWriteTimeUtc
            && _cachedImage.FileLength == fi.Length)
        {
            return _cachedImage;
        }

        var decoded = TryLoadImageUnlocked(path);
        if (decoded == null)
        {
            if (_cachedImage != null && string.Equals(_cachedImage.Path, path, StringComparison.OrdinalIgnoreCase))
            {
                _cachedImage.Dispose();
                _cachedImage = null;
            }
            return null;
        }

        _cachedImage?.Dispose();
        _cachedImage = new CachedImageEntry
        {
            Path = path,
            LastWriteUtc = fi.LastWriteTimeUtc,
            FileLength = fi.Length,
            Bitmap = decoded
        };
        return _cachedImage;
    }

    private static Bitmap? TryLoadImageUnlocked(string? path)
    {
        if (string.IsNullOrEmpty(path) || !File.Exists(path)) return null;
        try
        {
            var bytes = File.ReadAllBytes(path);
            using var ms = new MemoryStream(bytes);
            using var temp = Image.FromStream(ms);
            ApplyExifOrientation(temp);
            if (temp.Width <= 0 || temp.Height <= 0) return null;

            int targetW = temp.Width;
            int targetH = temp.Height;
            int longest = Math.Max(targetW, targetH);
            if (longest > MaxDecodedImageDimension)
            {
                double ratio = (double)MaxDecodedImageDimension / longest;
                targetW = Math.Max(1, (int)Math.Round(targetW * ratio));
                targetH = Math.Max(1, (int)Math.Round(targetH * ratio));
            }

            var normalized = new Bitmap(targetW, targetH, PixelFormat.Format32bppArgb);
            using (var g = Graphics.FromImage(normalized))
            {
                g.InterpolationMode = InterpolationMode.HighQualityBicubic;
                g.DrawImage(temp, 0, 0, targetW, targetH);
            }
            return normalized;
        }
        catch
        {
            return null;
        }
    }

    private static void ApplyExifOrientation(Image image)
    {
        try
        {
            if (!image.PropertyIdList.Contains(ExifOrientationPropertyId)) return;
            var prop = image.GetPropertyItem(ExifOrientationPropertyId);
            if (prop?.Value == null || prop.Value.Length < 2) return;
            ushort orientation = BitConverter.ToUInt16(prop.Value, 0);
            var flip = orientation switch
            {
                2 => RotateFlipType.RotateNoneFlipX,
                3 => RotateFlipType.Rotate180FlipNone,
                4 => RotateFlipType.Rotate180FlipX,
                5 => RotateFlipType.Rotate90FlipX,
                6 => RotateFlipType.Rotate90FlipNone,
                7 => RotateFlipType.Rotate270FlipX,
                8 => RotateFlipType.Rotate270FlipNone,
                _ => RotateFlipType.RotateNoneFlipNone
            };
            if (flip != RotateFlipType.RotateNoneFlipNone)
            {
                image.RotateFlip(flip);
            }
        }
        catch
        {
            // Ignore malformed EXIF metadata; draw image as-is.
        }
    }

    public static SizeF MeasureIntrinsicSize(WatermarkConfig config, float scaleMultiplier, Graphics g)
    {
        switch (config.Kind)
        {
            case WatermarkKind.Text:
            {
                var content = string.IsNullOrEmpty(config.Text) ? "WeSnap" : config.Text;
                var ptSize = Math.Clamp(config.FontSize * scaleMultiplier, 10f, 180f);
                using var font = new Font(config.FontName, ptSize, FontStyle.Bold, GraphicsUnit.Pixel);
                var sz = g.MeasureString(content, font);
                var strokePad = config.StrokeEnabled ? MathF.Ceiling(config.ClampedStrokeWidth * scaleMultiplier) * 2f : 0f;
                return new SizeF(MathF.Ceiling(sz.Width) + 8f + strokePad, MathF.Ceiling(sz.Height) + 4f + strokePad);
            }
            case WatermarkKind.Emoji:
            {
                var content = string.IsNullOrEmpty(config.Emoji) ? "✨" : config.Emoji;
                var ptSize = Math.Clamp(config.EmojiSize * scaleMultiplier, 16f, 260f);
                using var font = new Font("Segoe UI Emoji", ptSize, FontStyle.Regular, GraphicsUnit.Pixel);
                var sz = g.MeasureString(content, font);
                var side = Math.Max(20f, Math.Max(MathF.Ceiling(sz.Width), MathF.Ceiling(sz.Height)) + 4f);
                return new SizeF(side, side);
            }
            case WatermarkKind.Image:
            {
                var maxDim = Math.Clamp(config.ImageMaxDimension * scaleMultiplier, 24f, 480f);
                if (TryGetCachedImageSize(config.ImagePath, out int imgW, out int imgH) && imgW > 0 && imgH > 0)
                {
                    var aspect = (float)imgW / imgH;
                    return aspect >= 1f
                        ? new SizeF(maxDim, Math.Max(16f, maxDim / aspect))
                        : new SizeF(Math.Max(16f, maxDim * aspect), maxDim);
                }
                return new SizeF(maxDim * 0.8f, maxDim * 0.45f);
            }
            default:
                return new SizeF(80f, 28f);
        }
    }

    public static void Draw(
        Graphics g,
        WatermarkConfig config,
        WatermarkSessionOverride? sessionOverride,
        RectangleF canvasRect)
    {
        if (!HasRenderableContent(config)) return;
        var baseScale = NormalizeScale(sessionOverride?.ScaleMultiplier ?? 1.0f);
        var natural = MeasureIntrinsicSize(config, baseScale, g);
        var rect = ResolveRectForNaturalSize(config, sessionOverride, canvasRect, natural);
        var shrinkRatio = (natural.Width > 1f && natural.Height > 1f)
            ? Math.Min(1.0f, Math.Min(rect.Width / natural.Width, rect.Height / natural.Height))
            : 1.0f;
        var scale = baseScale * shrinkRatio;
        var alpha = (int)Math.Round(Math.Clamp(config.Opacity, 0.05f, 1.0f) * 255);

        var savedState = g.Save();
        try
        {
            g.SmoothingMode = SmoothingMode.AntiAlias;
            g.TextRenderingHint = TextRenderingHint.AntiAliasGridFit;

            switch (config.Kind)
            {
                case WatermarkKind.Text:
                {
                    var content = string.IsNullOrEmpty(config.Text) ? "WeSnap" : config.Text;
                    var ptSize = Math.Clamp(config.FontSize * scale, 0.5f, 180f);
                    var effectiveStroke = config.StrokeEnabled ? config.ClampedStrokeWidth * scale : 0f;
                    var pad = effectiveStroke > 0f ? effectiveStroke : 0f;
                    var drawPt = new PointF(
                        rect.Left + 4f * shrinkRatio + pad,
                        rect.Top + 2f * shrinkRatio + pad);
                    var baseColor = config.GetTextColor();
                    using var fillBrush = new SolidBrush(Color.FromArgb(alpha, baseColor));

                    if (effectiveStroke > 0f)
                    {
                        using var font = new Font(config.FontName, ptSize, FontStyle.Bold, GraphicsUnit.Pixel);
                        using var path = new GraphicsPath();
                        path.AddString(content, font.FontFamily, (int)FontStyle.Bold, ptSize, drawPt, StringFormat.GenericDefault);
                        using var strokePen = new Pen(Color.FromArgb(alpha, config.GetStrokeColor()), effectiveStroke * 2f)
                        {
                            LineJoin = LineJoin.Round,
                            StartCap = LineCap.Round,
                            EndCap = LineCap.Round
                        };
                        g.DrawPath(strokePen, path);
                        g.FillPath(fillBrush, path);
                    }
                    else
                    {
                        using var font = new Font(config.FontName, ptSize, FontStyle.Bold, GraphicsUnit.Pixel);
                        using var shadowBrush = new SolidBrush(Color.FromArgb(Math.Min(120, alpha), 0, 0, 0));
                        g.DrawString(content, font, shadowBrush, drawPt.X + 1f, drawPt.Y + 1f);
                        g.DrawString(content, font, fillBrush, drawPt.X, drawPt.Y);
                    }
                    break;
                }
                case WatermarkKind.Emoji:
                {
                    var content = string.IsNullOrEmpty(config.Emoji) ? "✨" : config.Emoji;
                    var ptSize = Math.Clamp(config.EmojiSize * scale, 0.5f, 260f);
                    using var font = new Font("Segoe UI Emoji", ptSize, FontStyle.Regular, GraphicsUnit.Pixel);
                    using var brush = new SolidBrush(Color.FromArgb(alpha, Color.White));
                    using var sf = new StringFormat { Alignment = StringAlignment.Center, LineAlignment = StringAlignment.Center };
                    g.DrawString(content, font, brush, rect, sf);
                    break;
                }
                case WatermarkKind.Image:
                {
                    using var img = TryCloneCachedImage(config.ImagePath);
                    if (img != null)
                    {
                        var cm = new ColorMatrix { Matrix33 = Math.Clamp(config.Opacity, 0.05f, 1.0f) };
                        using var ia = new ImageAttributes();
                        ia.SetColorMatrix(cm, ColorMatrixFlag.Default, ColorAdjustType.Bitmap);
                        g.InterpolationMode = InterpolationMode.HighQualityBicubic;
                        g.DrawImage(
                            img,
                            Rectangle.Round(rect),
                            0, 0, img.Width, img.Height,
                            GraphicsUnit.Pixel,
                            ia);
                    }
                    break;
                }
            }
        }
        finally
        {
            g.Restore(savedState);
        }
    }
}
