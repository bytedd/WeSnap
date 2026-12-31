using System.Drawing;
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
    /// <summary>Optional pre-rendered premultiplied BGRA annotation overlay preserved from capture.</summary>
    public byte[]? OverlayAnnotationBgra { get; init; }
    public Rectangle OverlayAnnotationRoi { get; init; }
    public WatermarkConfig Watermark { get; init; } = new();
    public WatermarkSessionOverride? WatermarkOverride { get; init; }

    public bool IsWatermarkActive =>
        (Format == RecordingFormat.Gif ? Watermark.EnabledForGif : Watermark.EnabledForVideo)
        && WatermarkRenderer.HasRenderableContent(Watermark);
}
