using System.Drawing;
using System.Drawing.Drawing2D;
using System.Drawing.Imaging;
using System.Drawing.Text;
using System.IO;
using WeSnap.Models;

namespace WeSnap.Services;

/// <summary>
/// Renders Text, Emoji, and Image watermarks onto GDI+ Bitmaps for screenshots, GIFs, and MP4 frames.
/// </summary>
public static class WatermarkRenderer
{
    public static bool HasRenderableContent(WatermarkConfig config)
    {
        if (config.Kind == WatermarkKind.Text) return !string.IsNullOrWhiteSpace(config.Text);
        if (config.Kind == WatermarkKind.Emoji) return !string.IsNullOrWhiteSpace(config.Emoji);
        if (config.Kind != WatermarkKind.Image) return false;
        using var image = TryLoadImageUnlocked(config.ImagePath);
        return image != null && image.Width > 0 && image.Height > 0;
    }

    public static RectangleF ResolveRect(
        WatermarkConfig config,
        WatermarkSessionOverride? sessionOverride,
        RectangleF canvasRect,
        Graphics graphics)
    {
        var scale = Math.Clamp(sessionOverride?.ScaleMultiplier ?? 1.0f, 0.35f, 4.0f);
        var size = MeasureIntrinsicSize(config, scale, graphics);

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

    private static Image? TryLoadImageUnlocked(string? path)
    {
        if (string.IsNullOrEmpty(path) || !File.Exists(path)) return null;
        try
        {
            var bytes = File.ReadAllBytes(path);
            using var ms = new MemoryStream(bytes);
            using var temp = Image.FromStream(ms);
            return new Bitmap(temp);
        }
        catch
        {
            return null;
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
                using var img = TryLoadImageUnlocked(config.ImagePath);
                if (img != null && img.Width > 0 && img.Height > 0)
                {
                    var aspect = (float)img.Width / img.Height;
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
        var rect = ResolveRect(config, sessionOverride, canvasRect, g);
        var baseScale = Math.Clamp(sessionOverride?.ScaleMultiplier ?? 1.0f, 0.35f, 4.0f);
        var natural = MeasureIntrinsicSize(config, baseScale, g);
        var shrinkRatio = (natural.Width > 1f && natural.Height > 1f)
            ? Math.Min(1.0f, Math.Min(rect.Width / natural.Width, rect.Height / natural.Height))
            : 1.0f;
        var scale = baseScale * shrinkRatio;
        var alpha = (int)Math.Round(Math.Clamp(config.Opacity, 0.05f, 1.0f) * 255);

        g.SmoothingMode = SmoothingMode.AntiAlias;
        g.TextRenderingHint = TextRenderingHint.AntiAliasGridFit;

        switch (config.Kind)
        {
            case WatermarkKind.Text:
            {
                var content = string.IsNullOrEmpty(config.Text) ? "WeSnap" : config.Text;
                var ptSize = Math.Clamp(config.FontSize * scale, 0.5f, 180f);
                var effectiveStroke = config.StrokeEnabled ? config.ClampedStrokeWidth * scale : 0f;
                // Padding and stroke scale with the fitted rectangle; fixed padding would
                // push tiny watermarks outside their own rect and off the canvas.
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
                using var img = TryLoadImageUnlocked(config.ImagePath);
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
}
