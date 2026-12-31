using System.Drawing;
using System.Drawing.Imaging;
using System.IO;
using System.Runtime.InteropServices;
using System.Windows;
using System.Windows.Controls;
using System.Windows.Input;
using System.Windows.Interop;
using System.Windows.Media;
using System.Windows.Media.Imaging;
using System.Windows.Shapes;
using WeSnap.Models;
using WeSnap.Services;
using WpfPoint = System.Windows.Point;
using WpfRect = System.Windows.Rect;

namespace WeSnap.UI;

public partial class CaptureOverlayWindow : Window
{
    private sealed record MaskMark(WpfRect Rect, bool IsSolid, System.Drawing.Color Color);

    private readonly Bitmap _frozenBitmap;
    private readonly int _physVirtualLeft;
    private readonly int _physVirtualTop;
    private readonly double _scaleX;
    private readonly double _scaleY;
    private readonly Action? _onOpenPreferences;

    private WpfPoint _dragStart;
    private WpfRect _selection = WpfRect.Empty;
    private bool _isSelecting;
    private int _ocrGeneration;
    private bool _isDrawingMask;
    private bool _isMovingWatermark;
    private bool _isResizingWatermark;
    private System.Drawing.PointF _wmInitialCenterNorm;
    private float _wmInitialScale = 1.0f;
    private WpfPoint _wmResizeCenter;
    private double _wmInitialDist = 20.0;

    private readonly List<MaskMark> _maskMarks = new();
    private System.Drawing.Color _solidMaskColor = System.Drawing.Color.FromArgb(255, 245, 66, 54);
    private WatermarkSessionOverride _wmOverride = new();
    private Bitmap? _cachedMaskedCrop;
    private bool _maskCacheDirty = true;
    private RecordingService? _activeRecorder;

    // Kept assigned through StopAsync, quality selection and ExportAsync; exit must
    // wait for the whole recording/export session, not only active frame capture.
    public bool HasActiveRecording => _activeRecorder != null;

    public void AbortActiveRecordingForExit()
    {
        // Best-effort cleanup for OS shutdown/session end paths that bypass RequestShutdown.
        _activeRecorder?.Dispose();
    }

    public CaptureOverlayWindow(Action? onOpenPreferences = null)
    {
        _onOpenPreferences = onOpenPreferences;
        InitializeComponent();

        // Capture physical virtual desktop in true Win32 device pixels (PerMonitorV2 safe)
        // while sizing the WPF overlay window in logical WPF DIPs and mapping explicitly between them.
        var physBounds = System.Windows.Forms.SystemInformation.VirtualScreen;
        _physVirtualLeft = physBounds.Left;
        _physVirtualTop = physBounds.Top;
        int physW = Math.Max(1, physBounds.Width);
        int physH = Math.Max(1, physBounds.Height);

        Left = SystemParameters.VirtualScreenLeft;
        Top = SystemParameters.VirtualScreenTop;
        Width = Math.Max(1, SystemParameters.VirtualScreenWidth);
        Height = Math.Max(1, SystemParameters.VirtualScreenHeight);

        _scaleX = physW / Width;
        _scaleY = physH / Height;

        Bitmap? captured = null;
        try
        {
            captured = new Bitmap(physW, physH, System.Drawing.Imaging.PixelFormat.Format32bppRgb);
            using (var g = Graphics.FromImage(captured))
            {
                g.CopyFromScreen(_physVirtualLeft, _physVirtualTop, 0, 0, new System.Drawing.Size(physW, physH), CopyPixelOperation.SourceCopy);
            }

            var hBmp = captured.GetHbitmap();
            try
            {
                FrozenImage.Source = Imaging.CreateBitmapSourceFromHBitmap(
                    hBmp, IntPtr.Zero, Int32Rect.Empty, BitmapSizeOptions.FromEmptyOptions());
            }
            finally
            {
                DeleteObject(hBmp);
            }
            _frozenBitmap = captured;
            captured = null;
        }
        finally
        {
            captured?.Dispose();
        }

        FrozenImage.Width = Width;
        FrozenImage.Height = Height;
        UpdateDimOverlay();
    }

    private void InvalidateMaskPreviewCache()
    {
        _maskCacheDirty = true;
        _cachedMaskedCrop?.Dispose();
        _cachedMaskedCrop = null;
    }

    private WpfPoint ClampToCanvas(WpfPoint pt) => new(
        Math.Clamp(pt.X, 0, Math.Max(0, Width)),
        Math.Clamp(pt.Y, 0, Math.Max(0, Height)));

    private System.Drawing.Rectangle ViewRectToBitmapRect(WpfRect viewRect)
    {
        int x = Math.Clamp((int)Math.Round(viewRect.X * _scaleX), 0, Math.Max(0, _frozenBitmap.Width - 1));
        int y = Math.Clamp((int)Math.Round(viewRect.Y * _scaleY), 0, Math.Max(0, _frozenBitmap.Height - 1));
        int maxW = Math.Max(1, _frozenBitmap.Width - x);
        int maxH = Math.Max(1, _frozenBitmap.Height - y);
        int w = Math.Clamp((int)Math.Round(viewRect.Width * _scaleX), 1, maxW);
        int h = Math.Clamp((int)Math.Round(viewRect.Height * _scaleY), 1, maxH);
        return new System.Drawing.Rectangle(x, y, w, h);
    }

    private System.Drawing.Rectangle ViewRectToPhysicalScreenRect(WpfRect viewRect)
    {
        var bmpRect = ViewRectToBitmapRect(viewRect);
        return new System.Drawing.Rectangle(
            _physVirtualLeft + bmpRect.X,
            _physVirtualTop + bmpRect.Y,
            bmpRect.Width,
            bmpRect.Height);
    }

    private bool WatermarkAvailable => WatermarkRenderer.HasRenderableContent(AppSettings.Shared.Watermark) &&
        (AppSettings.Shared.Watermark.EnabledForScreenshot || AppSettings.Shared.Watermark.EnabledForGif || AppSettings.Shared.Watermark.EnabledForVideo);
    private bool ShouldShowWatermark => WatermarkAvailable && AppSettings.Shared.Watermark.EnabledForScreenshot;
    private bool ShouldPreviewWatermark => ShouldShowWatermark || (WatermarkAvailable && WatermarkEditToggle.IsChecked == true);

    private void ResetSelectionTools()
    {
        _ocrGeneration++;
        _maskMarks.Clear();
        InvalidateMaskPreviewCache();
        _wmOverride = new WatermarkSessionOverride();
        WatermarkEditToggle.IsChecked = false;
        MosaicToggle.IsChecked = false;
        SolidMaskToggle.IsChecked = false;
        SolidMaskColorBar.Visibility = Visibility.Collapsed;
        OverlayMarksCanvas.Children.Clear();
    }

    private void RefreshWatermarkAvailability()
    {
        WatermarkEditToggle.IsEnabled = WatermarkAvailable;
        WatermarkEditToggle.ToolTip = WatermarkEditToggle.IsEnabled ? "调整已启用格式的水印位置及大小" : "请先启用并配置有效水印";
        if (!WatermarkEditToggle.IsEnabled)
        {
            WatermarkEditToggle.IsChecked = false;
            _wmOverride = new WatermarkSessionOverride();
        }
    }

    private void Window_KeyDown(object sender, System.Windows.Input.KeyEventArgs e)
    {
        if (e.Key == Key.Escape && Keyboard.Modifiers == ModifierKeys.None)
        {
            Close();
        }
    }

    private void Canvas_MouseDown(object sender, MouseButtonEventArgs e)
    {
        var pt = e.GetPosition(RootCanvas);
        if (FloatingToolbar.Visibility == Visibility.Visible)
        {
            var tbRect = new WpfRect(Canvas.GetLeft(FloatingToolbar), Canvas.GetTop(FloatingToolbar),
                FloatingToolbar.ActualWidth, FloatingToolbar.ActualHeight);
            if (tbRect.Contains(pt)) return;
        }

        if (!_selection.IsEmpty && WatermarkEditToggle.IsChecked == true && ShouldPreviewWatermark)
        {
            var wmRect = CurrentWatermarkRectInView();
            if (!wmRect.IsEmpty)
            {
                var corners = new[]
                {
                    wmRect.TopLeft, wmRect.TopRight, wmRect.BottomRight, wmRect.BottomLeft
                };
                foreach (var c in corners)
                {
                    if ((pt - c).Length <= 10.0)
                    {
                        _isResizingWatermark = true;
                        _wmInitialScale = _wmOverride.ScaleMultiplier;
                        _wmResizeCenter = new WpfPoint(wmRect.X + wmRect.Width / 2, wmRect.Y + wmRect.Height / 2);
                        _wmInitialDist = Math.Max(8.0, (pt - _wmResizeCenter).Length);
                        RootCanvas.CaptureMouse();
                        return;
                    }
                }
                if (wmRect.Contains(pt))
                {
                    _isMovingWatermark = true;
                    _dragStart = pt;
                    _wmInitialCenterNorm = new System.Drawing.PointF(
                        (float)((wmRect.X + wmRect.Width / 2 - _selection.X) / Math.Max(1, _selection.Width)),
                        (float)((wmRect.Y + wmRect.Height / 2 - _selection.Y) / Math.Max(1, _selection.Height)));
                    RootCanvas.CaptureMouse();
                    return;
                }
            }
        }

        if (!_selection.IsEmpty && (MosaicToggle.IsChecked == true || SolidMaskToggle.IsChecked == true) && _selection.Contains(pt))
        {
            _isDrawingMask = true;
            _dragStart = pt;
            bool isSolid = SolidMaskToggle.IsChecked == true;
            _maskMarks.Add(new MaskMark(new WpfRect(pt, new System.Windows.Size(2, 2)), isSolid, _solidMaskColor));
            InvalidateMaskPreviewCache();
            RootCanvas.CaptureMouse();
            RedrawMarks();
            return;
        }

        _isSelecting = true;
        _dragStart = pt;
        _selection = new WpfRect(pt, new System.Windows.Size(0, 0));
        ResetSelectionTools();
        FloatingToolbar.Visibility = Visibility.Collapsed;
        RootCanvas.CaptureMouse();
    }

    private void Canvas_MouseMove(object sender, System.Windows.Input.MouseEventArgs e)
    {
        var pt = e.GetPosition(RootCanvas);

        if (_isMovingWatermark && !_selection.IsEmpty)
        {
            float dx = (float)((pt.X - _dragStart.X) / Math.Max(1, _selection.Width));
            float dy = (float)((pt.Y - _dragStart.Y) / Math.Max(1, _selection.Height));
            _wmOverride.CustomCenterNormalized = new System.Drawing.PointF(
                Math.Clamp(_wmInitialCenterNorm.X + dx, 0.02f, 0.98f),
                Math.Clamp(_wmInitialCenterNorm.Y + dy, 0.02f, 0.98f));
            RedrawMarks();
            return;
        }

        if (_isResizingWatermark)
        {
            double dist = Math.Max(6.0, (pt - _wmResizeCenter).Length);
            _wmOverride.ScaleMultiplier = (float)(_wmInitialScale * (dist / _wmInitialDist));
            _wmOverride.ClampScale();
            RedrawMarks();
            return;
        }

        if (_isDrawingMask && _maskMarks.Count > 0)
        {
            var clamped = ClampToCanvas(pt);
            var r = new WpfRect(
                Math.Min(_dragStart.X, clamped.X),
                Math.Min(_dragStart.Y, clamped.Y),
                Math.Abs(clamped.X - _dragStart.X),
                Math.Abs(clamped.Y - _dragStart.Y));
            r.Intersect(_selection);
            if (!r.IsEmpty)
            {
                var prev = _maskMarks[^1];
                _maskMarks[^1] = prev with { Rect = r };
                InvalidateMaskPreviewCache();
                RedrawMarks();
            }
            return;
        }

        if (_isSelecting)
        {
            var clamped = ClampToCanvas(pt);
            _selection = new WpfRect(
                Math.Min(_dragStart.X, clamped.X),
                Math.Min(_dragStart.Y, clamped.Y),
                Math.Abs(clamped.X - _dragStart.X),
                Math.Abs(clamped.Y - _dragStart.Y));
            UpdateSelectionChrome();
        }
    }

    private void Canvas_MouseUp(object sender, MouseButtonEventArgs e)
    {
        if (_isMovingWatermark || _isResizingWatermark || _isDrawingMask)
        {
            _isMovingWatermark = false;
            _isResizingWatermark = false;
            _isDrawingMask = false;
            RootCanvas.ReleaseMouseCapture();
            RedrawMarks();
            return;
        }

        if (_isSelecting)
        {
            _isSelecting = false;
            RootCanvas.ReleaseMouseCapture();
            if (_selection.Width >= 10 && _selection.Height >= 10)
            {
                ShowToolbarBelowSelection();
                RedrawMarks();
            }
            else
            {
                _selection = WpfRect.Empty;
                ResetSelectionTools();
                UpdateSelectionChrome();
            }
        }
    }

    private void UpdateDimOverlay()
    {
        var full = new RectangleGeometry(new WpfRect(0, 0, Width, Height));
        if (_selection.IsEmpty || _selection.Width < 2 || _selection.Height < 2)
        {
            DimOverlay.Data = full;
        }
        else
        {
            DimOverlay.Data = new CombinedGeometry(GeometryCombineMode.Exclude, full, new RectangleGeometry(_selection));
        }
    }

    private void UpdateSelectionChrome()
    {
        UpdateDimOverlay();
        if (_selection.IsEmpty || _selection.Width < 2 || _selection.Height < 2)
        {
            SelectionBorder.Visibility = Visibility.Collapsed;
            return;
        }
        SelectionBorder.Visibility = Visibility.Visible;
        Canvas.SetLeft(SelectionBorder, _selection.X);
        Canvas.SetTop(SelectionBorder, _selection.Y);
        SelectionBorder.Width = _selection.Width;
        SelectionBorder.Height = _selection.Height;
    }

    private void ShowToolbarBelowSelection()
    {
        RefreshWatermarkAvailability();
        FloatingToolbar.Visibility = Visibility.Visible;
        FloatingToolbar.Measure(new System.Windows.Size(double.PositiveInfinity, double.PositiveInfinity));
        double tw = FloatingToolbar.DesiredSize.Width;
        double th = FloatingToolbar.DesiredSize.Height;
        double tx = Math.Clamp(_selection.Right - tw, 10, Math.Max(10, Width - tw - 10));
        double ty = _selection.Bottom + 10;
        if (ty + th > Height - 10) ty = Math.Max(10, _selection.Top - th - 10);
        Canvas.SetLeft(FloatingToolbar, tx);
        Canvas.SetTop(FloatingToolbar, ty);
    }

    private WpfRect CurrentWatermarkRectInView()
    {
        if (_selection.IsEmpty) return WpfRect.Empty;
        var crop = ViewRectToBitmapRect(_selection);
        using var g = Graphics.FromImage(_frozenBitmap);
        var rf = WatermarkRenderer.ResolveRect(AppSettings.Shared.Watermark, _wmOverride,
            new RectangleF(0, 0, crop.Width, crop.Height), g);
        return new WpfRect(_selection.X + rf.X / _scaleX, _selection.Y + rf.Y / _scaleY,
            rf.Width / _scaleX, rf.Height / _scaleY);
    }

    private void RedrawMarks()
    {
        _ocrGeneration++;
        OverlayMarksCanvas.Children.Clear();
        if (_selection.IsEmpty) return;

        RefreshWatermarkAvailability();
        if (_maskMarks.Count > 0 || ShouldPreviewWatermark)
        {
            using var preview = RenderPreviewBitmap(previewWatermark: ShouldPreviewWatermark);
            var hBmp = preview.GetHbitmap();
            try
            {
                var img = new System.Windows.Controls.Image
                {
                    Width = _selection.Width, Height = _selection.Height, Stretch = Stretch.Fill,
                    Source = Imaging.CreateBitmapSourceFromHBitmap(hBmp, IntPtr.Zero, Int32Rect.Empty, BitmapSizeOptions.FromEmptyOptions())
                };
                Canvas.SetLeft(img, _selection.X);
                Canvas.SetTop(img, _selection.Y);
                OverlayMarksCanvas.Children.Add(img);
            }
            finally { DeleteObject(hBmp); }
        }
        if (ShouldPreviewWatermark)
        {
            var wmRect = CurrentWatermarkRectInView();
            if (!wmRect.IsEmpty && WatermarkEditToggle.IsChecked == true)
            {
                var box = new System.Windows.Shapes.Rectangle
                {
                    Width = wmRect.Width,
                    Height = wmRect.Height,
                    Stroke = new SolidColorBrush(System.Windows.Media.Color.FromRgb(7, 193, 96)),
                    StrokeThickness = 1.5,
                    StrokeDashArray = new DoubleCollection { 4, 3 }
                };
                Canvas.SetLeft(box, wmRect.X);
                Canvas.SetTop(box, wmRect.Y);
                OverlayMarksCanvas.Children.Add(box);

                foreach (var c in new[] { wmRect.TopLeft, wmRect.TopRight, wmRect.BottomRight, wmRect.BottomLeft })
                {
                    var dot = new Ellipse
                    {
                        Width = 9,
                        Height = 9,
                        Fill = System.Windows.Media.Brushes.White,
                        Stroke = new SolidColorBrush(System.Windows.Media.Color.FromRgb(7, 193, 96)),
                        StrokeThickness = 1.5
                    };
                    Canvas.SetLeft(dot, c.X - 4.5);
                    Canvas.SetTop(dot, c.Y - 4.5);
                    OverlayMarksCanvas.Children.Add(dot);
                }
            }
        }
    }

    private Bitmap RenderPreviewBitmap(bool previewWatermark)
    {
        if (_maskCacheDirty || _cachedMaskedCrop == null)
        {
            _cachedMaskedCrop?.Dispose();
            _cachedMaskedCrop = RenderFinalCroppedBitmap(
                includeMarks: true,
                previewWatermark: false,
                includeWatermark: false,
                forceSolidMasks: false);
            _maskCacheDirty = false;
        }
        var composite = (Bitmap)_cachedMaskedCrop.Clone();
        if (previewWatermark)
        {
            using var g = Graphics.FromImage(composite);
            WatermarkRenderer.Draw(g, AppSettings.Shared.Watermark, _wmOverride, new RectangleF(0, 0, composite.Width, composite.Height));
        }
        return composite;
    }

    private Bitmap RenderFinalCroppedBitmap(
        bool includeMarks,
        bool previewWatermark = false,
        bool includeWatermark = true,
        bool forceSolidMasks = false)
    {
        var crop = ViewRectToBitmapRect(_selection);
        var result = _frozenBitmap.Clone(crop, System.Drawing.Imaging.PixelFormat.Format32bppArgb);
        if (includeMarks)
        {
            if (_maskMarks.Count > 0)
            {
                bool forceSolid = AppSettings.Shared.SolidMosaicMode || forceSolidMasks;
                var defaultSolidColor = System.Drawing.Color.FromArgb(255, 28, 28, 30);
                var relRegions = _maskMarks.Select(m =>
                {
                    var bmpMark = ViewRectToBitmapRect(m.Rect);
                    return new MosaicProcessor.MaskRegion(
                        new System.Drawing.Rectangle(
                            bmpMark.X - crop.X,
                            bmpMark.Y - crop.Y,
                            bmpMark.Width,
                            bmpMark.Height),
                        m.IsSolid || forceSolid,
                        m.IsSolid ? m.Color : defaultSolidColor,
                        BlockSize: 16);
                });
                MosaicProcessor.ApplyMaskRegions(result, relRegions);
            }
            if (includeWatermark && (ShouldShowWatermark || previewWatermark))
            {
                using var g = Graphics.FromImage(result);
                WatermarkRenderer.Draw(g, AppSettings.Shared.Watermark, _wmOverride, new RectangleF(0, 0, result.Width, result.Height));
            }
        }
        return result;
    }

    private void MosaicToggle_Click(object sender, RoutedEventArgs e)
    {
        if (MosaicToggle.IsChecked == true)
        {
            SolidMaskToggle.IsChecked = false;
            WatermarkEditToggle.IsChecked = false;
        }
        SolidMaskColorBar.Visibility = Visibility.Collapsed;
        ShowToolbarBelowSelection();
        RedrawMarks();
    }

    private void SolidMaskToggle_Click(object sender, RoutedEventArgs e)
    {
        if (SolidMaskToggle.IsChecked == true)
        {
            MosaicToggle.IsChecked = false;
            WatermarkEditToggle.IsChecked = false;
            SolidMaskColorBar.Visibility = Visibility.Visible;
        }
        else
        {
            SolidMaskColorBar.Visibility = Visibility.Collapsed;
        }
        ShowToolbarBelowSelection();
        RedrawMarks();
    }

    private void SolidColorSwatch_Click(object sender, RoutedEventArgs e)
    {
        if (sender is not System.Windows.Controls.Button btn || btn.Tag is not string hex) return;
        try
        {
            _solidMaskColor = ColorTranslator.FromHtml(hex);
            foreach (var child in SolidMaskColorBar.Children)
            {
                if (child is System.Windows.Controls.Button sw)
                {
                    bool selected = ReferenceEquals(sw, btn);
                    sw.BorderBrush = selected
                        ? new SolidColorBrush(System.Windows.Media.Color.FromRgb(7, 193, 96))
                        : new SolidColorBrush(System.Windows.Media.Color.FromArgb(51, 0, 0, 0));
                    sw.BorderThickness = new Thickness(selected ? 2 : 1);
                }
            }
        }
        catch { }
    }

    private void WatermarkEditToggle_Click(object sender, RoutedEventArgs e)
    {
        RefreshWatermarkAvailability();
        if (WatermarkEditToggle.IsChecked == true)
        {
            MosaicToggle.IsChecked = false;
            SolidMaskToggle.IsChecked = false;
            SolidMaskColorBar.Visibility = Visibility.Collapsed;
            ShowToolbarBelowSelection();
        }
        RedrawMarks();
    }

    private async void RecordGif_Click(object sender, RoutedEventArgs e)
    {
        try { await StartRegionalRecordingAsync(RecordingFormat.Gif); }
        catch (Exception ex)
        {
            System.Windows.MessageBox.Show($"GIF 录制失败：{ex.Message}", "WeSnap 录制错误", MessageBoxButton.OK, MessageBoxImage.Error);
            Close();
        }
    }

    private async void RecordMp4_Click(object sender, RoutedEventArgs e)
    {
        try { await StartRegionalRecordingAsync(RecordingFormat.Mp4); }
        catch (Exception ex)
        {
            System.Windows.MessageBox.Show($"MP4 录制失败：{ex.Message}", "WeSnap 录制错误", MessageBoxButton.OK, MessageBoxImage.Error);
            Close();
        }
    }

    private async Task StartRegionalRecordingAsync(RecordingFormat format)
    {
        if (_selection.IsEmpty || _activeRecorder != null) return;

        var screenRect = ViewRectToPhysicalScreenRect(_selection);
        if (screenRect.Width < 16 || screenRect.Height < 16)
        {
            System.Windows.MessageBox.Show("录屏选区至少需要 16×16 像素，请重新选择。", "WeSnap");
            return;
        }
        bool forceSolid = AppSettings.Shared.SolidMosaicMode;
        var defaultSolidColor = System.Drawing.Color.FromArgb(255, 28, 28, 30);

        var maskRegions = _maskMarks
            .Where(m => m.Rect.Width > 0 && m.Rect.Height > 0)
            .Select(m => new RecordingMaskRegion(
                new RectangleF(
                    (float)((m.Rect.X - _selection.X) / Math.Max(1.0, _selection.Width)),
                    (float)((m.Rect.Y - _selection.Y) / Math.Max(1.0, _selection.Height)),
                    (float)(m.Rect.Width / Math.Max(1.0, _selection.Width)),
                    (float)(m.Rect.Height / Math.Max(1.0, _selection.Height))),
                m.IsSolid || forceSolid,
                m.IsSolid ? m.Color : defaultSolidColor,
                BlockSize: 16))
            .ToList();

        var options = new RecordingOptions
        {
            Format = format,
            CaptureSystemAudio = false,
            CaptureBoundsScreen = screenRect,
            MaskRegions = maskRegions,
            SolidRedaction = forceSolid,
            Watermark = AppSettings.Shared.Watermark.Clone(),
            WatermarkOverride = _wmOverride
        };

        Hide();
        try
        {
            using var recorder = new RecordingService(options);
            _activeRecorder = recorder;
            var selGlobalDips = new WpfRect(Left + _selection.X, Top + _selection.Y, _selection.Width, _selection.Height);
            var virtDips = new WpfRect(Left, Top, Width, Height);
            var hud = new RecordingHudWindow(format, selGlobalDips, virtDips, options.CaptureSystemAudio);
            hud.Show();
            if (!hud.IsSafeForCapture)
            {
                hud.Close();
                System.Windows.MessageBox.Show("无法安全排除录屏控制栏，请缩小录制区域后重试。", "WeSnap");
                Show();
                return;
            }
            try
            {
                recorder.Start();
                hud.BeginTiming();
            }
            catch
            {
                hud.Close();
                throw;
            }
            var completed = await Task.WhenAny(hud.Completion, recorder.CaptureCompletion);
            if (completed == recorder.CaptureCompletion && !hud.Completion.IsCompleted)
                hud.Finish(save: true);
            bool shouldSave = await hud.Completion;
            await recorder.StopAsync();
            if (!string.IsNullOrEmpty(recorder.StopReason))
                System.Windows.MessageBox.Show(recorder.StopReason, "WeSnap 录制结束");
            if (shouldSave && recorder.FrameCount == 0)
                System.Windows.MessageBox.Show("未捕获到有效帧。", "WeSnap");
            while (shouldSave && recorder.FrameCount > 0)
            {
                var preset = AskCompressionPreset();
                if (preset.HasValue)
                {
                    var ext = format == RecordingFormat.Gif ? "gif" : "mp4";
                    var dlg = new Microsoft.Win32.SaveFileDialog
                    {
                        FileName = $"WeSnap_{DateTime.Now:yyyyMMdd_HHmmss}.{ext}",
                        Filter = format == RecordingFormat.Gif ? "GIF 动图|*.gif" : "MP4 视频|*.mp4"
                    };
                    if (dlg.ShowDialog() == true)
                    {
                        bool exported = false;
                        string detail = "请检查目标目录权限和磁盘空间。";
                        try { exported = await recorder.ExportAsync(dlg.FileName, preset.Value); }
                        catch (Exception ex) { detail = ex.Message; }
                        if (exported) break;
                        var retry = System.Windows.MessageBox.Show($"导出失败：{detail}\n原录制内容仍保留，是否重试？", "WeSnap 导出失败", MessageBoxButton.YesNo, MessageBoxImage.Warning);
                        if (retry == MessageBoxResult.Yes) continue;
                    }
                }
                break;
            }
        }
        finally
        {
            _activeRecorder = null;
            if (!IsVisible) Close();
        }
    }

    private static ExportCompressionPreset? AskCompressionPreset()
    {
        var dialog = new Window
        {
            Title = "选择导出质量", SizeToContent = SizeToContent.WidthAndHeight,
            WindowStartupLocation = WindowStartupLocation.CenterScreen,
            ResizeMode = ResizeMode.NoResize, Topmost = true
        };
        var panel = new StackPanel { Margin = new Thickness(20) };
        var choices = new System.Windows.Controls.ComboBox { MinWidth = 210, SelectedIndex = 0 };
        choices.Items.Add("原画");
        choices.Items.Add("均衡");
        choices.Items.Add("高压缩");
        choices.SelectedIndex = 0;
        panel.Children.Add(choices);
        var buttons = new StackPanel { Orientation = System.Windows.Controls.Orientation.Horizontal, Margin = new Thickness(0, 12, 0, 0) };
        var save = new System.Windows.Controls.Button { Content = "继续保存", IsDefault = true, Padding = new Thickness(10, 4, 10, 4) };
        var cancel = new System.Windows.Controls.Button { Content = "取消", IsCancel = true, Padding = new Thickness(10, 4, 10, 4), Margin = new Thickness(8, 0, 0, 0) };
        save.Click += (_, _) => dialog.DialogResult = true;
        buttons.Children.Add(save);
        buttons.Children.Add(cancel);
        panel.Children.Add(buttons);
        dialog.Content = panel;
        return dialog.ShowDialog() == true ? (ExportCompressionPreset)choices.SelectedIndex : null;
    }

    private async void Ocr_Click(object sender, RoutedEventArgs e)
    {
        if (_selection.IsEmpty) return;
        var originalSelection = _selection;
        int generation = ++_ocrGeneration;
        try
        {
            using var clean = RenderFinalCroppedBitmap(includeMarks: true, includeWatermark: false, forceSolidMasks: true);
            var text = await OcrService.RecognizeTextAsync(clean);
            if (!IsLoaded || !IsVisible || _selection != originalSelection || generation != _ocrGeneration) return;
            if (!string.IsNullOrWhiteSpace(text))
            {
                try
                {
                    System.Windows.Clipboard.SetText(text);
                    System.Windows.MessageBox.Show(text, "WeSnap 离线 OCR（已复制到剪贴板）");
                }
                catch
                {
                    System.Windows.MessageBox.Show(text, "WeSnap 离线 OCR（复制失败，请手动复制）");
                }
            }
            else
            {
                System.Windows.MessageBox.Show("未识别到文字内容。", "WeSnap OCR");
            }
        }
        catch (Exception ex)
        {
            if (!IsLoaded || !IsVisible || generation != _ocrGeneration) return;
            System.Windows.MessageBox.Show($"离线文字识别失败：{ex.Message}", "WeSnap OCR", MessageBoxButton.OK, MessageBoxImage.Warning);
        }
    }

    private void SavePng_Click(object sender, RoutedEventArgs e)
    {
        if (_selection.IsEmpty) return;
        try
        {
            using var bmp = RenderFinalCroppedBitmap(includeMarks: true);
            var dlg = new Microsoft.Win32.SaveFileDialog
            {
                FileName = $"WeSnap_{DateTime.Now:yyyyMMdd_HHmmss}.png",
                Filter = "PNG 图片|*.png"
            };
            if (dlg.ShowDialog() == true)
            {
                bmp.Save(dlg.FileName, ImageFormat.Png);
                Close();
            }
        }
        catch (Exception ex)
        {
            System.Windows.MessageBox.Show($"保存图片失败：{ex.Message}", "WeSnap 保存错误", MessageBoxButton.OK, MessageBoxImage.Error);
        }
    }

    private void Done_Click(object sender, RoutedEventArgs e)
    {
        if (_selection.IsEmpty) return;
        try
        {
            using var bmp = RenderFinalCroppedBitmap(includeMarks: true);
            var hBmp = bmp.GetHbitmap();
            try
            {
                var src = Imaging.CreateBitmapSourceFromHBitmap(
                    hBmp, IntPtr.Zero, Int32Rect.Empty, BitmapSizeOptions.FromEmptyOptions());
                System.Windows.Clipboard.SetImage(src);
            }
            finally
            {
                DeleteObject(hBmp);
            }
            Close();
        }
        catch (Exception ex)
        {
            System.Windows.MessageBox.Show($"复制到剪贴板失败：{ex.Message}", "WeSnap 错误", MessageBoxButton.OK, MessageBoxImage.Error);
        }
    }

    private void Cancel_Click(object sender, RoutedEventArgs e) => Close();

    private void OpenSettings_Click(object sender, RoutedEventArgs e)
    {
        Close();
        _onOpenPreferences?.Invoke();
    }

    protected override void OnClosed(EventArgs e)
    {
        InvalidateMaskPreviewCache();
        _frozenBitmap.Dispose();
        base.OnClosed(e);
    }

    [DllImport("gdi32.dll")]
    private static extern bool DeleteObject(IntPtr hObject);
}
