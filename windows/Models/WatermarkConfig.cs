using System.Drawing;

namespace WeSnap.Models;

public enum WatermarkKind
{
    Text,
    Emoji,
    Image
}

public enum WatermarkPosition
{
    BottomRight,
    BottomLeft,
    TopRight,
    TopLeft,
    Center
}

public enum RecordingFormat
{
    Gif,
    Mp4
}

public enum ExportCompressionPreset
{
    Original = 0, // 原画
    Balanced = 1, // 均衡
    Compact = 2   // 高压缩
}

/// <summary>
/// Persistent watermark configuration. All three format toggles default to false; default position is BottomRight.
/// </summary>
public sealed class WatermarkConfig
{
    public bool EnabledForScreenshot { get; set; } = false;
    public bool EnabledForGif { get; set; } = false;
    public bool EnabledForVideo { get; set; } = false;

    public WatermarkKind Kind { get; set; } = WatermarkKind.Text;

    // Text watermark properties
    public string Text { get; set; } = "WeSnap";
    public string FontName { get; set; } = "Microsoft YaHei UI";
    public float FontSize { get; set; } = 20f;
    public string TextColorHex { get; set; } = "#FFFFFF";
    public bool StrokeEnabled { get; set; } = true;
    public string StrokeColorHex { get; set; } = "#1F2329";
    public float StrokeWidth { get; set; } = 2.0f;

    // Emoji watermark properties
    public string Emoji { get; set; } = "✨";
    public float EmojiSize { get; set; } = 44f;

    // Image watermark properties
    public string ImagePath { get; set; } = "";
    public float ImageMaxDimension { get; set; } = 96f;

    // Shared properties
    public float Opacity { get; set; } = 0.78f;
    public WatermarkPosition DefaultPosition { get; set; } = WatermarkPosition.BottomRight;

    public static readonly string[] PresetFonts =
    {
        "Microsoft YaHei UI",
        "Segoe UI",
        "Consolas",
        "SimSun",
        "KaiTi"
    };

    public static readonly string[] PresetEmojis =
    {
        "✨", "🔥", "📌", "©️", "🔒", "🚀", "💡", "🐾"
    };

    public Color GetTextColor() =>
        TryParseStrictHex(TextColorHex, out var color) ? color : Color.White;

    public Color GetStrokeColor() =>
        TryParseStrictHex(StrokeColorHex, out var color) ? color : Color.FromArgb(0x1F, 0x23, 0x29);

    public float ClampedStrokeWidth =>
        float.IsFinite(StrokeWidth) ? Math.Clamp(StrokeWidth, 0.5f, 8.0f) : 2.0f;

    public WatermarkConfig Clone() => (WatermarkConfig)MemberwiseClone();

    /// <summary>
    /// Repairs nullable/corrupt JSON values and clamps numeric settings to the ranges
    /// exposed by the preferences UI so preview and output always use the same values.
    /// </summary>
    public WatermarkConfig Normalize()
    {
        if (!Enum.IsDefined(typeof(WatermarkKind), Kind)) Kind = WatermarkKind.Text;
        if (!Enum.IsDefined(typeof(WatermarkPosition), DefaultPosition)) DefaultPosition = WatermarkPosition.BottomRight;

        Text ??= "WeSnap";
        Emoji ??= "✨";
        ImagePath ??= "";
        if (string.IsNullOrWhiteSpace(FontName) || !PresetFonts.Contains(FontName))
            FontName = PresetFonts[0];
        TextColorHex = NormalizeHex(TextColorHex, "#FFFFFF");
        StrokeColorHex = NormalizeHex(StrokeColorHex, "#1F2329");

        FontSize = NormalizeFinite(FontSize, 20f, 12f, 64f);
        StrokeWidth = NormalizeFinite(StrokeWidth, 2f, 0.5f, 8f);
        EmojiSize = NormalizeFinite(EmojiSize, 44f, 20f, 140f);
        ImageMaxDimension = NormalizeFinite(ImageMaxDimension, 96f, 32f, 240f);
        Opacity = NormalizeFinite(Opacity, 0.78f, 0.15f, 1f);
        return this;
    }

    private static float NormalizeFinite(float value, float fallback, float min, float max) =>
        float.IsFinite(value) ? Math.Clamp(value, min, max) : fallback;

    private static bool TryParseStrictHex(string? value, out Color color)
    {
        color = default;
        if (string.IsNullOrWhiteSpace(value)) return false;
        var trimmed = value.Trim();
        if (!trimmed.StartsWith('#')) return false;
        var hex = trimmed.AsSpan(1);
        if (hex.Length == 3)
        {
            if (!TryHexDigit(hex[0], out int r) || !TryHexDigit(hex[1], out int g) || !TryHexDigit(hex[2], out int b))
                return false;
            color = Color.FromArgb(255, (r << 4) | r, (g << 4) | g, (b << 4) | b);
            return true;
        }
        if (hex.Length == 6)
        {
            if (!TryHexByte(hex[0], hex[1], out int r)
                || !TryHexByte(hex[2], hex[3], out int g)
                || !TryHexByte(hex[4], hex[5], out int b))
                return false;
            color = Color.FromArgb(255, r, g, b);
            return true;
        }
        return false;
    }

    private static bool TryHexDigit(char c, out int val)
    {
        if (c >= '0' && c <= '9') { val = c - '0'; return true; }
        if (c >= 'a' && c <= 'f') { val = c - 'a' + 10; return true; }
        if (c >= 'A' && c <= 'F') { val = c - 'A' + 10; return true; }
        val = 0;
        return false;
    }

    private static bool TryHexByte(char hi, char lo, out int val)
    {
        if (TryHexDigit(hi, out int h) && TryHexDigit(lo, out int l))
        {
            val = (h << 4) | l;
            return true;
        }
        val = 0;
        return false;
    }

    private static string NormalizeHex(string? value, string fallback)
    {
        return TryParseStrictHex(value, out var color)
            ? $"#{color.R:X2}{color.G:X2}{color.B:X2}"
            : fallback;
    }
}

/// <summary>
/// Ephemeral per-capture/per-recording watermark placement and scale override.
/// Never persisted to AppSettings so dragging/resizing in the capture overlay never alters defaults.
/// </summary>
public sealed class WatermarkSessionOverride
{
    /// <summary>Normalized center (0..1, 0..1) inside the selection rect (top-left origin).</summary>
    public PointF? CustomCenterNormalized { get; set; }
    public float ScaleMultiplier { get; set; } = 1.0f;
    // Legacy flag; output always obeys the configured format switch.
    public bool ForceEnabledForSession { get; set; } = false;

    public void ClampScale()
    {
        ScaleMultiplier = float.IsFinite(ScaleMultiplier) ? Math.Clamp(ScaleMultiplier, 0.35f, 4.0f) : 1.0f;
    }
}

/// <summary>
/// Pure state policy remembering granular per-format watermark toggles across tray OFF/ON cycles.
/// Mirrors macOS WatermarkTogglePolicy so both platforms behave identically.
/// </summary>
public sealed class WatermarkTogglePolicy
{
    public (bool Screenshot, bool Gif, bool Video)? SavedMask { get; private set; }

    public void ApplyToggle(bool enabled, WatermarkConfig config)
    {
        if (!enabled)
        {
            if (config.EnabledForScreenshot || config.EnabledForGif || config.EnabledForVideo)
            {
                SavedMask = (config.EnabledForScreenshot, config.EnabledForGif, config.EnabledForVideo);
            }
            config.EnabledForScreenshot = false;
            config.EnabledForGif = false;
            config.EnabledForVideo = false;
        }
        else if (SavedMask is { } mask && (mask.Screenshot || mask.Gif || mask.Video))
        {
            config.EnabledForScreenshot = mask.Screenshot;
            config.EnabledForGif = mask.Gif;
            config.EnabledForVideo = mask.Video;
        }
        else
        {
            config.EnabledForScreenshot = true;
            config.EnabledForGif = true;
            config.EnabledForVideo = true;
        }
    }
}
