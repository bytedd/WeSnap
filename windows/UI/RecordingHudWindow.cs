using System.Windows;
using System.Runtime.InteropServices;
using System.Windows.Interop;
using System.Windows.Controls;
using System.Windows.Media;
using System.Windows.Media.Effects;
using System.Windows.Shapes;
using System.Windows.Threading;
using WeSnap.Models;

namespace WeSnap.UI;

/// <summary>
/// Non-blocking floating mini control bar placed strictly outside the active recording rectangle
/// so no modal dialog ever obstructs or gets recorded into the captured GIF/MP4.
/// </summary>
public sealed class RecordingHudWindow : Window
{
    private readonly DispatcherTimer _timer;
    private readonly System.Diagnostics.Stopwatch _clock = System.Diagnostics.Stopwatch.StartNew();
    private readonly TextBlock _timerText;
    private readonly TaskCompletionSource<bool> _tcs = new(TaskCreationOptions.RunContinuationsAsynchronously);

    public Task<bool> Completion => _tcs.Task;
    public bool IsSafeForCapture
    {
        get
        {
            UpdateLayout();
            return _excludedFromCapture || !new Rect(Left, Top, ActualWidth, ActualHeight).IntersectsWith(_captureSelection);
        }
    }
    private readonly Rect _captureSelection;
    private bool _excludedFromCapture;
    [DllImport("user32.dll", SetLastError = true)]
    [return: MarshalAs(UnmanagedType.Bool)]
    private static extern bool SetWindowDisplayAffinity(IntPtr hWnd, uint affinity);

    public RecordingHudWindow(RecordingFormat format, Rect selectionInVirtualDips, Rect virtualBoundsDips)
    {
        _captureSelection = selectionInVirtualDips;

        WindowStyle = WindowStyle.None;
        AllowsTransparency = true;
        Background = System.Windows.Media.Brushes.Transparent;
        Topmost = true;
        ShowInTaskbar = false;
        ResizeMode = ResizeMode.NoResize;
        SizeToContent = SizeToContent.WidthAndHeight;

        const double estW = 280;
        const double estH = 44;
        const double margin = 12;

        double x = Math.Clamp(
            selectionInVirtualDips.X + (selectionInVirtualDips.Width - estW) * 0.5,
            virtualBoundsDips.Left + 8,
            Math.Max(virtualBoundsDips.Left + 8, virtualBoundsDips.Right - estW - 8));
        double y = selectionInVirtualDips.Bottom + margin;
        if (y + estH > virtualBoundsDips.Bottom - 8)
        {
            y = Math.Max(virtualBoundsDips.Top + 8, selectionInVirtualDips.Top - estH - margin);
        }
        Left = x;
        Top = y;

        var dot = new Ellipse
        {
            Width = 9,
            Height = 9,
            Fill = new SolidColorBrush(System.Windows.Media.Color.FromRgb(230, 67, 64)),
            VerticalAlignment = VerticalAlignment.Center,
            Margin = new Thickness(0, 0, 7, 0)
        };

        var badge = new TextBlock
        {
            Text = format == RecordingFormat.Gif ? "GIF · 最长60秒" : "MP4 录制中",
            FontSize = 12.5,
            FontWeight = FontWeights.SemiBold,
            Foreground = new SolidColorBrush(System.Windows.Media.Color.FromRgb(29, 29, 31)),
            VerticalAlignment = VerticalAlignment.Center,
            Margin = new Thickness(0, 0, 8, 0)
        };

        _timerText = new TextBlock
        {
            Text = "00:00",
            FontSize = 12.5,
            FontFamily = new System.Windows.Media.FontFamily("Consolas"),
            Foreground = new SolidColorBrush(System.Windows.Media.Color.FromRgb(110, 110, 115)),
            VerticalAlignment = VerticalAlignment.Center,
            Margin = new Thickness(0, 0, 12, 0)
        };

        var stopBtn = new System.Windows.Controls.Button
        {
            Content = "停止并保存",
            Padding = new Thickness(10, 4, 10, 4),
            Margin = new Thickness(0, 0, 6, 0),
            Background = new SolidColorBrush(System.Windows.Media.Color.FromRgb(7, 193, 96)),
            Foreground = System.Windows.Media.Brushes.White,
            BorderThickness = new Thickness(0),
            FontWeight = FontWeights.SemiBold
        };
        stopBtn.Click += (_, _) => Finish(save: true);

        var cancelBtn = new System.Windows.Controls.Button
        {
            Content = "取消",
            Padding = new Thickness(8, 4, 8, 4),
            Background = System.Windows.Media.Brushes.White,
            BorderBrush = new SolidColorBrush(System.Windows.Media.Color.FromRgb(210, 210, 215)),
            BorderThickness = new Thickness(1)
        };
        cancelBtn.Click += (_, _) => Finish(save: false);

        var row = new StackPanel { Orientation = System.Windows.Controls.Orientation.Horizontal };
        row.Children.Add(dot);
        row.Children.Add(badge);
        row.Children.Add(_timerText);
        row.Children.Add(stopBtn);
        row.Children.Add(cancelBtn);

        var card = new Border
        {
            Background = new SolidColorBrush(System.Windows.Media.Color.FromRgb(252, 252, 252)),
            BorderBrush = new SolidColorBrush(System.Windows.Media.Color.FromRgb(209, 209, 214)),
            BorderThickness = new Thickness(1),
            CornerRadius = new CornerRadius(10),
            Padding = new Thickness(12, 7, 12, 7),
            Effect = new DropShadowEffect { BlurRadius = 12, ShadowDepth = 2, Opacity = 0.22, Color = Colors.Black },
            Child = row
        };
        card.MouseLeftButtonDown += (_, _) =>
        {
            if (_excludedFromCapture) { try { DragMove(); } catch { } }
        };
        Content = card;
        SourceInitialized += (_, _) => _excludedFromCapture =
            SetWindowDisplayAffinity(new WindowInteropHelper(this).Handle, 0x11);
        _timer = new DispatcherTimer { Interval = TimeSpan.FromMilliseconds(250) };
        _timer.Tick += (_, _) =>
        {
            var elapsed = (int)_clock.Elapsed.TotalSeconds;
            _timerText.Text = $"{elapsed / 60:D2}:{elapsed % 60:D2}";
        };
        _timer.Start();
    }

    public void Finish(bool save)
    {
        _timer.Stop();
        if (_tcs.TrySetResult(save)) Close();
    }

    protected override void OnClosed(EventArgs e)
    {
        _timer.Stop();
        _tcs.TrySetResult(false);
        base.OnClosed(e);
    }
}
