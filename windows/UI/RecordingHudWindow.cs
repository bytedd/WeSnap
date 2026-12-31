using System.Runtime.InteropServices;
using System.Windows;
using System.Windows.Controls;
using System.Windows.Documents;
using System.Windows.Input;
using System.Windows.Interop;
using System.Windows.Media;
using System.Windows.Media.Animation;
using System.Windows.Media.Effects;
using System.Windows.Shapes;
using System.Windows.Threading;
using WeSnap.Models;
using WeSnap.Services;

namespace WeSnap.UI;

/// <summary>
/// Modern WeSnap 2.0 floating recording control bar placed strictly outside the active recording
/// rectangle so no modal dialog ever obstructs or gets recorded into the captured GIF/MP4.
/// </summary>
public sealed class RecordingHudWindow : Window
{
    private readonly DispatcherTimer _timer;
    private readonly System.Diagnostics.Stopwatch _clock = new();
    private readonly Run _timerPrimaryRun;
    private readonly RecordingFormat _format;
    private readonly Border? _gifProgressFill;
    private readonly Grid? _gifProgressTrack;
    private readonly Ellipse _pulseHalo;
    private readonly TaskCompletionSource<bool> _tcs = new(TaskCreationOptions.RunContinuationsAsynchronously);

    private readonly Rect _captureSelection;
    private readonly Rect _virtualBoundsDips;
    private bool _excludedFromCapture;

    public Task<bool> Completion => _tcs.Task;

    public bool IsSafeForCapture
    {
        get
        {
            UpdateLayout();
            RepositionForCurrentSize();
            return _excludedFromCapture || !new Rect(Left, Top, ActualWidth, ActualHeight).IntersectsWith(_captureSelection);
        }
    }

    [DllImport("user32.dll", SetLastError = true)]
    [return: MarshalAs(UnmanagedType.Bool)]
    private static extern bool SetWindowDisplayAffinity(IntPtr hWnd, uint affinity);

    private static readonly System.Windows.Media.Color GreenNormal = System.Windows.Media.Color.FromRgb(7, 193, 96);
    private static readonly System.Windows.Media.Color GreenHover = System.Windows.Media.Color.FromRgb(6, 173, 86);
    private static readonly System.Windows.Media.Color GreenPressed = System.Windows.Media.Color.FromRgb(5, 155, 77);
    private static readonly System.Windows.Media.Color AmberWarn = System.Windows.Media.Color.FromRgb(245, 158, 11);
    private static readonly System.Windows.Media.Color CoralRed = System.Windows.Media.Color.FromRgb(240, 68, 56);
    private static readonly System.Windows.Media.Color GrayNormal = System.Windows.Media.Color.FromRgb(240, 242, 245);
    private static readonly System.Windows.Media.Color GrayHover = System.Windows.Media.Color.FromRgb(230, 232, 236);
    private static readonly System.Windows.Media.Color GrayPressed = System.Windows.Media.Color.FromRgb(217, 221, 227);
    private static readonly System.Windows.Media.Color TextPrimary = System.Windows.Media.Color.FromRgb(29, 29, 31);
    private static readonly System.Windows.Media.Color TextSecondary = System.Windows.Media.Color.FromRgb(110, 114, 122);

    public RecordingHudWindow(
        RecordingFormat format,
        Rect selectionInVirtualDips,
        Rect virtualBoundsDips,
        bool captureSystemAudio = false)
    {
        _format = format;
        _captureSelection = selectionInVirtualDips;
        _virtualBoundsDips = virtualBoundsDips;

        WindowStyle = WindowStyle.None;
        AllowsTransparency = true;
        Background = System.Windows.Media.Brushes.Transparent;
        Topmost = true;
        ShowInTaskbar = false;
        ResizeMode = ResizeMode.NoResize;
        SizeToContent = SizeToContent.WidthAndHeight;

        bool isGif = format == RecordingFormat.Gif;
        // Initial placement includes shadow host margins (24 horizontal, 24 vertical).
        PositionOutsideSelection(estW: 474, estH: 82);

        // 1. 6-dot drag grip handle
        var grip = CreateDragGrip();

        // 2. Pulsing red recording indicator with soft halo
        var (pulseDot, pulseHalo) = CreatePulseDot();
        _pulseHalo = pulseHalo;

        // 3. Soft pill badge ("GIF" / "MP4")
        var badge = new Border
        {
            Background = new SolidColorBrush(System.Windows.Media.Color.FromRgb(240, 242, 245)),
            CornerRadius = new CornerRadius(7),
            Padding = new Thickness(9, 4, 9, 4),
            VerticalAlignment = VerticalAlignment.Center,
            Margin = new Thickness(8, 0, 0, 0),
            Child = new TextBlock
            {
                Text = isGif ? "GIF" : "MP4",
                FontSize = 12.5,
                FontWeight = FontWeights.Bold,
                Foreground = new SolidColorBrush(TextPrimary),
                VerticalAlignment = VerticalAlignment.Center
            }
        };

        // 4. Optional MP4 audio indicator (speaker icon + 有声/静音)
        UIElement? audioStatus = isGif ? null : CreateAudioStatus(captureSystemAudio);

        // 5. Crisp monospaced timer ("00:00 / 01:00" for GIF, "00:00" for MP4)
        _timerPrimaryRun = new Run("00:00")
        {
            FontSize = 17.5,
            FontWeight = FontWeights.SemiBold,
            Foreground = new SolidColorBrush(TextPrimary)
        };
        var timerBlock = new TextBlock
        {
            FontFamily = new System.Windows.Media.FontFamily("Consolas, Cascadia Mono, Segoe UI"),
            VerticalAlignment = VerticalAlignment.Center,
            Margin = new Thickness(isGif ? 12 : 14, 0, 0, 0)
        };
        timerBlock.Inlines.Add(_timerPrimaryRun);
        if (isGif)
        {
            timerBlock.Inlines.Add(new Run($" / {RecordingService.GifMaxDurationSeconds / 60:D2}:{RecordingService.GifMaxDurationSeconds % 60:D2}")
            {
                FontSize = 15,
                FontWeight = FontWeights.Regular,
                Foreground = new SolidColorBrush(TextSecondary)
            });
        }

        // 6. Hairline vertical divider
        var divider = new Border
        {
            Width = 1,
            Height = 24,
            Background = new SolidColorBrush(System.Windows.Media.Color.FromArgb(26, 0, 0, 0)),
            VerticalAlignment = VerticalAlignment.Center,
            Margin = new Thickness(14, 0, 14, 0)
        };

        // 7. Primary green pill button ("■ 停止保存")
        var stopBtn = CreateStyledButton(
            title: "停止保存",
            isPrimary: true,
            showsStopSquare: true,
            minWidth: 108);
        stopBtn.Click += (_, _) => Finish(save: true);

        // 8. Secondary light-gray pill button ("取消")
        var cancelBtn = CreateStyledButton(
            title: "取消",
            isPrimary: false,
            showsStopSquare: false,
            minWidth: 62);
        cancelBtn.Margin = new Thickness(8, 0, 0, 0);
        cancelBtn.Click += (_, _) => Finish(save: false);

        var row = new StackPanel
        {
            Orientation = System.Windows.Controls.Orientation.Horizontal,
            VerticalAlignment = VerticalAlignment.Center,
            Margin = new Thickness(13, isGif ? 9 : 10, 13, isGif ? 12 : 10)
        };
        row.Children.Add(grip);
        row.Children.Add(pulseDot);
        row.Children.Add(badge);
        if (audioStatus != null) row.Children.Add(audioStatus);
        row.Children.Add(timerBlock);
        row.Children.Add(divider);
        row.Children.Add(stopBtn);
        row.Children.Add(cancelBtn);

        var cardContent = new Grid();
        cardContent.Children.Add(row);

        // 9. Bottom 60-second progress bar for GIF mode
        if (isGif)
        {
            _gifProgressFill = new Border
            {
                HorizontalAlignment = System.Windows.HorizontalAlignment.Left,
                Width = 0,
                Height = 3.5,
                Background = new SolidColorBrush(GreenNormal),
                CornerRadius = new CornerRadius(0, 2, 2, 0)
            };
            _gifProgressTrack = new Grid
            {
                Height = 3.5,
                VerticalAlignment = VerticalAlignment.Bottom,
                Background = new SolidColorBrush(System.Windows.Media.Color.FromRgb(235, 238, 243))
            };
            _gifProgressTrack.Children.Add(_gifProgressFill);
            cardContent.Children.Add(_gifProgressTrack);
        }

        // Outer border provides crisp drop shadow; inner border clips bottom progress bar cleanly to rounded corners
        var innerClip = new Border
        {
            Background = new SolidColorBrush(System.Windows.Media.Color.FromArgb(250, 253, 253, 254)),
            BorderBrush = new SolidColorBrush(System.Windows.Media.Color.FromRgb(214, 218, 226)),
            BorderThickness = new Thickness(1),
            CornerRadius = new CornerRadius(16),
            ClipToBounds = true,
            MinHeight = 58,
            Child = cardContent
        };

        innerClip.SizeChanged += (_, _) =>
        {
            innerClip.Clip = new RectangleGeometry(
                new Rect(0, 0, innerClip.ActualWidth, innerClip.ActualHeight),
                16, 16);
        };

        var shadowHost = new Border
        {
            Margin = new Thickness(12, 8, 12, 16),
            Background = System.Windows.Media.Brushes.Transparent,
            Effect = new DropShadowEffect
            {
                BlurRadius = 18,
                ShadowDepth = 4,
                Opacity = 0.16,
                Color = Colors.Black
            },
            Child = innerClip
        };

        shadowHost.MouseLeftButtonDown += (_, e) =>
        {
            if (e.ButtonState == MouseButtonState.Pressed && _excludedFromCapture)
            {
                try { DragMove(); } catch { }
            }
        };

        Content = shadowHost;
        SourceInitialized += (_, _) => _excludedFromCapture =
            SetWindowDisplayAffinity(new WindowInteropHelper(this).Handle, 0x11);
        Loaded += (_, _) => RepositionForCurrentSize();

        _timer = new DispatcherTimer { Interval = TimeSpan.FromMilliseconds(150) };
        _timer.Tick += (_, _) => UpdateTimerAndProgress();
    }

    /// <summary>
    /// Starts the wall-clock HUD timer and progress bar right when frame capture actually begins.
    /// </summary>
    public void BeginTiming()
    {
        _clock.Restart();
        UpdateTimerAndProgress();
        _timer.Start();
    }

    private void RepositionForCurrentSize()
    {
        if (ActualWidth > 1 && ActualHeight > 1)
        {
            PositionOutsideSelection(ActualWidth, ActualHeight);
        }
    }

    private void PositionOutsideSelection(double estW, double estH)
    {
        const double gap = 8;
        double x = Math.Clamp(
            _captureSelection.X + (_captureSelection.Width - estW) * 0.5,
            _virtualBoundsDips.Left + 4,
            Math.Max(_virtualBoundsDips.Left + 4, _virtualBoundsDips.Right - estW - 4));

        double yBelow = _captureSelection.Bottom + gap;
        double yAbove = _captureSelection.Top - estH - gap;
        double y;
        if (yBelow + estH <= _virtualBoundsDips.Bottom - 4)
        {
            y = yBelow;
        }
        else if (yAbove >= _virtualBoundsDips.Top + 4)
        {
            y = yAbove;
        }
        else
        {
            y = Math.Clamp(yBelow, _virtualBoundsDips.Top + 4, Math.Max(_virtualBoundsDips.Top + 4, _virtualBoundsDips.Bottom - estH - 4));
        }

        Left = x;
        Top = y;
    }

    private void UpdateTimerAndProgress()
    {
        double elapsedSeconds = Math.Max(0, _clock.Elapsed.TotalSeconds);
        int elapsed = (int)elapsedSeconds;
        _timerPrimaryRun.Text = $"{elapsed / 60:D2}:{elapsed % 60:D2}";

        if (_format == RecordingFormat.Gif && _gifProgressFill != null && _gifProgressTrack != null)
        {
            double ratio = Math.Clamp(elapsedSeconds / RecordingService.GifMaxDurationSeconds, 0.0, 1.0);
            double trackW = _gifProgressTrack.ActualWidth;
            if (trackW > 0)
            {
                _gifProgressFill.Width = trackW * ratio;
            }
            System.Windows.Media.Color barColor = elapsedSeconds >= RecordingService.GifMaxDurationSeconds - 8
                ? CoralRed
                : elapsedSeconds >= RecordingService.GifMaxDurationSeconds - 15
                    ? AmberWarn
                    : GreenNormal;
            if (_gifProgressFill.Background is SolidColorBrush b && b.Color != barColor)
            {
                _gifProgressFill.Background = new SolidColorBrush(barColor);
            }
        }
    }

    private static UIElement CreateDragGrip()
    {
        var canvas = new Canvas
        {
            Width = 8,
            Height = 16,
            VerticalAlignment = VerticalAlignment.Center,
            Margin = new Thickness(0, 0, 9, 0),
            Cursor = System.Windows.Input.Cursors.SizeAll
        };
        var brush = new SolidColorBrush(System.Windows.Media.Color.FromRgb(184, 190, 200));
        double[] cols = { 1.0, 5.2 };
        double[] rows = { 2.0, 6.8, 11.6 };
        foreach (var cx in cols)
        {
            foreach (var ry in rows)
            {
                var dot = new Ellipse { Width = 2.4, Height = 2.4, Fill = brush };
                Canvas.SetLeft(dot, cx);
                Canvas.SetTop(dot, ry);
                canvas.Children.Add(dot);
            }
        }
        return canvas;
    }

    private static (UIElement Container, Ellipse Halo) CreatePulseDot()
    {
        var grid = new Grid
        {
            Width = 20,
            Height = 20,
            VerticalAlignment = VerticalAlignment.Center
        };
        var halo = new Ellipse
        {
            Width = 20,
            Height = 20,
            Fill = new SolidColorBrush(System.Windows.Media.Color.FromArgb(52, 240, 68, 56))
        };
        var pulse = new DoubleAnimation
        {
            From = 1.0,
            To = 0.35,
            Duration = TimeSpan.FromMilliseconds(900),
            AutoReverse = true,
            RepeatBehavior = RepeatBehavior.Forever
        };
        halo.BeginAnimation(UIElement.OpacityProperty, pulse);

        var core = new Ellipse
        {
            Width = 10,
            Height = 10,
            Fill = new SolidColorBrush(CoralRed)
        };
        grid.Children.Add(halo);
        grid.Children.Add(core);
        return (grid, halo);
    }

    private static UIElement CreateAudioStatus(bool audioOn)
    {
        var panel = new StackPanel
        {
            Orientation = System.Windows.Controls.Orientation.Horizontal,
            VerticalAlignment = VerticalAlignment.Center,
            Margin = new Thickness(10, 0, 0, 0)
        };

        var iconBrush = new SolidColorBrush(System.Windows.Media.Color.FromRgb(92, 99, 112));
        var iconPath = new System.Windows.Shapes.Path
        {
            Width = 14,
            Height = 14,
            Stretch = Stretch.Uniform,
            Fill = iconBrush,
            VerticalAlignment = VerticalAlignment.Center,
            Margin = new Thickness(0, 0, 4, 0),
            Data = Geometry.Parse(audioOn
                ? "M3,9 L3,15 L7,15 L12,20 L12,4 L7,9 Z M16.5,12 C16.5,10.23 15.48,8.71 14,7.97 L14,16.02 C15.48,15.29 16.5,13.77 16.5,12 Z M14,3.23 L14,5.29 C16.89,6.15 19,8.83 19,12 C19,15.17 16.89,17.85 14,18.71 L14,20.77 C18.01,19.86 21,16.28 21,12 C21,7.72 18.01,4.14 14,3.23 Z"
                : "M16.5,12 C16.5,10.23 15.48,8.71 14,7.97 L14,10.18 L16.45,12.63 C16.48,12.43 16.5,12.22 16.5,12 Z M19,12 C19,12.94 18.8,13.82 18.46,14.64 L19.97,16.15 C20.63,14.91 21,13.5 21,12 C21,7.72 18.01,4.14 14,3.23 L14,5.29 C16.89,6.15 19,8.83 19,12 Z M4.27,3 L3,4.27 L7.73,9 L3,9 L3,15 L7,15 L12,20 L12,13.27 L16.25,17.53 C15.58,18.04 14.83,18.46 14,18.7 L14,20.77 C15.38,20.45 16.63,19.82 17.68,18.96 L19.73,21 L21,19.73 L12,10.73 L4.27,3 Z M12,4 L9.91,6.09 L12,8.18 L12,4 Z")
        };

        var text = new TextBlock
        {
            Text = audioOn ? "有声" : "静音",
            FontSize = 13,
            FontWeight = FontWeights.Medium,
            Foreground = iconBrush,
            VerticalAlignment = VerticalAlignment.Center
        };

        panel.Children.Add(iconPath);
        panel.Children.Add(text);
        return panel;
    }

    private static System.Windows.Controls.Button CreateStyledButton(
        string title,
        bool isPrimary,
        bool showsStopSquare,
        double minWidth)
    {
        var normalBg = isPrimary ? GreenNormal : GrayNormal;
        var hoverBg = isPrimary ? GreenHover : GrayHover;
        var pressedBg = isPrimary ? GreenPressed : GrayPressed;
        var fg = isPrimary
            ? System.Windows.Media.Brushes.White
            : new SolidColorBrush(System.Windows.Media.Color.FromRgb(58, 61, 69));

        var contentPanel = new StackPanel
        {
            Orientation = System.Windows.Controls.Orientation.Horizontal,
            HorizontalAlignment = System.Windows.HorizontalAlignment.Center,
            VerticalAlignment = VerticalAlignment.Center
        };
        if (showsStopSquare)
        {
            contentPanel.Children.Add(new Border
            {
                Width = 10,
                Height = 10,
                CornerRadius = new CornerRadius(2.2),
                Background = System.Windows.Media.Brushes.White,
                VerticalAlignment = VerticalAlignment.Center,
                Margin = new Thickness(0, 0, 7, 0)
            });
        }
        contentPanel.Children.Add(new TextBlock
        {
            Text = title,
            FontSize = 13.5,
            FontWeight = isPrimary ? FontWeights.SemiBold : FontWeights.Medium,
            Foreground = fg,
            VerticalAlignment = VerticalAlignment.Center
        });

        var template = new ControlTemplate(typeof(System.Windows.Controls.Button));
        var borderFactory = new FrameworkElementFactory(typeof(Border), "PART_Border");
        borderFactory.SetValue(Border.BackgroundProperty, new SolidColorBrush(normalBg));
        borderFactory.SetValue(Border.CornerRadiusProperty, new CornerRadius(10));
        borderFactory.SetValue(Border.PaddingProperty, new Thickness(12, 0, 12, 0));

        var presenterFactory = new FrameworkElementFactory(typeof(ContentPresenter));
        presenterFactory.SetValue(ContentPresenter.HorizontalAlignmentProperty, System.Windows.HorizontalAlignment.Center);
        presenterFactory.SetValue(ContentPresenter.VerticalAlignmentProperty, VerticalAlignment.Center);
        borderFactory.AppendChild(presenterFactory);
        template.VisualTree = borderFactory;

        var hoverTrigger = new Trigger { Property = UIElement.IsMouseOverProperty, Value = true };
        hoverTrigger.Setters.Add(new Setter(Border.BackgroundProperty, new SolidColorBrush(hoverBg), "PART_Border"));
        template.Triggers.Add(hoverTrigger);

        var pressTrigger = new Trigger { Property = System.Windows.Controls.Primitives.ButtonBase.IsPressedProperty, Value = true };
        pressTrigger.Setters.Add(new Setter(Border.BackgroundProperty, new SolidColorBrush(pressedBg), "PART_Border"));
        template.Triggers.Add(pressTrigger);

        return new System.Windows.Controls.Button
        {
            Content = contentPanel,
            Template = template,
            MinWidth = minWidth,
            Height = 36,
            Cursor = System.Windows.Input.Cursors.Hand,
            Focusable = false
        };
    }

    public void Finish(bool save)
    {
        _timer.Stop();
        if (_tcs.TrySetResult(save)) Close();
    }

    protected override void OnClosed(EventArgs e)
    {
        _timer.Stop();
        _clock.Stop();
        _pulseHalo.BeginAnimation(UIElement.OpacityProperty, null);
        _tcs.TrySetResult(false);
        base.OnClosed(e);
    }
}
