using System.Drawing;
using System.Drawing.Imaging;
using System.IO;
using System.Windows;
using System.Windows.Controls;
using System.Windows.Media.Imaging;
using System.Windows.Threading;
using Forms = System.Windows.Forms;
using WeSnap.Models;
using WeSnap.Services;

namespace WeSnap.UI;

public partial class PreferencesWindow : Window
{
    private readonly Action _onStartCapture;
    private readonly DispatcherTimer _saveDebounceTimer;
    private bool _hasPendingWatermarkSave;
    private bool _loading = true;

    public PreferencesWindow(Action onStartCapture)
    {
        _onStartCapture = onStartCapture;
        _saveDebounceTimer = new DispatcherTimer { Interval = TimeSpan.FromMilliseconds(150) };
        _saveDebounceTimer.Tick += (_, _) => FlushPendingWatermarkSave();

        InitializeComponent();

        foreach (var font in WatermarkConfig.PresetFonts)
        {
            WmFontCombo.Items.Add(font);
        }
        foreach (var emoji in WatermarkConfig.PresetEmojis)
        {
            var btn = new System.Windows.Controls.Button
            {
                Content = emoji,
                Padding = new Thickness(6, 2, 6, 2),
                Margin = new Thickness(0, 0, 4, 0)
            };
            btn.Click += (_, _) =>
            {
                WmEmojiBox.Text = emoji;
            };
            EmojiPresetPanel.Children.Add(btn);
        }

        AppSettings.Shared.WatermarkChanged += OnExternalWatermarkChanged;
        LoadSettings();
    }

    private void OnExternalWatermarkChanged()
    {
        if (_loading || App.IsShuttingDown) return;
        Dispatcher.BeginInvoke(new Action(() =>
        {
            if (!App.IsShuttingDown && IsLoaded) SyncFromSettings();
        }));
    }

    public void SyncFromSettings()
    {
        FlushPendingWatermarkSave();
        LoadSettings();
    }

    private void LoadSettings()
    {
        _loading = true;
        var s = AppSettings.Shared;

        LaunchAtLoginCheck.IsChecked = s.LaunchAtLogin;
        ShowMainOnLaunchCheck.IsChecked = s.ShowMainWindowOnLaunch;
        ShowTrayIconCheck.IsChecked = s.ShowTrayIcon;

        RecordAudioCheck.IsChecked = false;
        SolidMosaicCheck.IsChecked = s.SolidMosaicMode;

        var wm = s.Watermark;
        WmScreenshotCheck.IsChecked = wm.EnabledForScreenshot;
        WmGifCheck.IsChecked = wm.EnabledForGif;
        WmVideoCheck.IsChecked = wm.EnabledForVideo;

        WmKindCombo.SelectedIndex = (int)wm.Kind;
        WmTextBox.Text = wm.Text;
        WmColorHexBox.Text = wm.TextColorHex;
        WmFontCombo.SelectedItem = WatermarkConfig.PresetFonts.Contains(wm.FontName)
            ? wm.FontName
            : WatermarkConfig.PresetFonts[0];
        WmFontSizeSlider.Value = wm.FontSize;
        WmFontSizeText.Text = $"{Math.Round(wm.FontSize)} px";
        WmStrokeCheck.IsChecked = wm.StrokeEnabled;
        WmStrokeColorHexBox.Text = wm.StrokeColorHex;
        WmStrokeColorHexBox.IsEnabled = wm.StrokeEnabled;
        WmPickStrokeColorBtn.IsEnabled = wm.StrokeEnabled;
        WmStrokeWidthSlider.Value = wm.ClampedStrokeWidth;
        WmStrokeWidthSlider.IsEnabled = wm.StrokeEnabled;
        WmStrokeWidthText.Text = $"{wm.ClampedStrokeWidth:0.0} px";

        WmEmojiBox.Text = wm.Emoji;
        WmEmojiSizeSlider.Value = wm.EmojiSize;
        WmEmojiSizeText.Text = $"{Math.Round(wm.EmojiSize)} px";

        WmImagePathText.Text = string.IsNullOrEmpty(wm.ImagePath) ? "未选择图片" : Path.GetFileName(wm.ImagePath);
        WmImageSizeSlider.Value = wm.ImageMaxDimension;
        WmImageSizeText.Text = $"{Math.Round(wm.ImageMaxDimension)} px";

        WmOpacitySlider.Value = Math.Round(wm.Opacity * 100);
        WmOpacityText.Text = $"{Math.Round(wm.Opacity * 100)}%";
        WmPositionCombo.SelectedIndex = (int)wm.DefaultPosition;

        UpdateKindPanels(wm.Kind);
        _loading = false;
        RefreshWatermarkPreview();
    }

    private void UpdateKindPanels(WatermarkKind kind)
    {
        WmTextPanel.Visibility = kind == WatermarkKind.Text ? Visibility.Visible : Visibility.Collapsed;
        WmEmojiPanel.Visibility = kind == WatermarkKind.Emoji ? Visibility.Visible : Visibility.Collapsed;
        WmImagePanel.Visibility = kind == WatermarkKind.Image ? Visibility.Visible : Visibility.Collapsed;
        WmPreviewBorder.Height = kind == WatermarkKind.Text ? 64 : 136;
    }

    private void CaptureNow_Click(object sender, RoutedEventArgs e)
    {
        FlushPendingWatermarkSave();
        Hide();
        _onStartCapture();
    }

    private void QuitApp_Click(object sender, RoutedEventArgs e)
    {
        FlushPendingWatermarkSave();
        if (System.Windows.Application.Current is App app)
        {
            app.RequestShutdown();
        }
        else
        {
            System.Windows.Application.Current.Shutdown();
        }
    }

    private void GeneralChanged(object sender, RoutedEventArgs e)
    {
        if (_loading) return;
        var s = AppSettings.Shared;
        if (ReferenceEquals(sender, LaunchAtLoginCheck))
        {
            try { s.LaunchAtLogin = LaunchAtLoginCheck.IsChecked == true; }
            catch (Exception ex)
            {
                _loading = true;
                LaunchAtLoginCheck.IsChecked = s.LaunchAtLogin;
                _loading = false;
                System.Windows.MessageBox.Show(ex.Message, "WeSnap");
            }
        }
        else if (ReferenceEquals(sender, ShowMainOnLaunchCheck))
            s.ShowMainWindowOnLaunch = ShowMainOnLaunchCheck.IsChecked == true;
        else if (ReferenceEquals(sender, ShowTrayIconCheck))
            s.ShowTrayIcon = ShowTrayIconCheck.IsChecked == true;
    }

    private void MediaChanged(object sender, RoutedEventArgs e)
    {
        if (_loading) return;
        var s = AppSettings.Shared;
        s.SolidMosaicMode = SolidMosaicCheck.IsChecked == true;
    }

    private void WmKindCombo_SelectionChanged(object sender, SelectionChangedEventArgs e)
    {
        if (_loading) return;
        var kind = (WatermarkKind)Math.Clamp(WmKindCombo.SelectedIndex, 0, 2);
        UpdateKindPanels(kind);
        SaveWatermark(debounced: false);
    }

    private void WatermarkChanged(object sender, RoutedEventArgs e) => SaveWatermark(debounced: false);
    private void WatermarkTextChanged(object sender, TextChangedEventArgs e) => SaveWatermark(debounced: true);
    private void WatermarkComboChanged(object sender, SelectionChangedEventArgs e) => SaveWatermark(debounced: false);

    private void WatermarkSliderChanged(object sender, RoutedPropertyChangedEventArgs<double> e)
    {
        if (_loading) return;
        WmFontSizeText.Text = $"{Math.Round(WmFontSizeSlider.Value)} px";
        WmStrokeWidthText.Text = $"{Math.Round(WmStrokeWidthSlider.Value * 2.0) / 2.0:0.0} px";
        WmEmojiSizeText.Text = $"{Math.Round(WmEmojiSizeSlider.Value)} px";
        WmImageSizeText.Text = $"{Math.Round(WmImageSizeSlider.Value)} px";
        WmOpacityText.Text = $"{Math.Round(WmOpacitySlider.Value)}%";
        SaveWatermark(debounced: true);
    }

    private void PickColor_Click(object sender, RoutedEventArgs e)
    {
        using var dlg = new Forms.ColorDialog { FullOpen = true };
        if (dlg.ShowDialog() == Forms.DialogResult.OK)
        {
            WmColorHexBox.Text = $"#{dlg.Color.R:X2}{dlg.Color.G:X2}{dlg.Color.B:X2}";
        }
    }

    private void PickStrokeColor_Click(object sender, RoutedEventArgs e)
    {
        using var dlg = new Forms.ColorDialog { FullOpen = true };
        if (dlg.ShowDialog() == Forms.DialogResult.OK)
        {
            WmStrokeColorHexBox.Text = $"#{dlg.Color.R:X2}{dlg.Color.G:X2}{dlg.Color.B:X2}";
        }
    }

    private void PickImage_Click(object sender, RoutedEventArgs e)
    {
        var dlg = new Microsoft.Win32.OpenFileDialog
        {
            Filter = "图片文件|*.png;*.jpg;*.jpeg;*.bmp;*.gif",
            Title = "选择水印图片"
        };
        if (dlg.ShowDialog() == true)
        {
            AppSettings.Shared.Watermark.ImagePath = dlg.FileName;
            WmImagePathText.Text = Path.GetFileName(dlg.FileName);
            FlushPendingWatermarkSave();
            AppSettings.Shared.Save();
            RefreshWatermarkPreview();
        }
    }

    private void SaveWatermark(bool debounced)
    {
        if (_loading) return;
        var wm = AppSettings.Shared.Watermark;
        wm.EnabledForScreenshot = WmScreenshotCheck.IsChecked == true;
        wm.EnabledForGif = WmGifCheck.IsChecked == true;
        wm.EnabledForVideo = WmVideoCheck.IsChecked == true;
        wm.Kind = (WatermarkKind)Math.Clamp(WmKindCombo.SelectedIndex, 0, 2);
        wm.Text = WmTextBox.Text;
        wm.FontName = WmFontCombo.SelectedItem?.ToString() ?? WatermarkConfig.PresetFonts[0];
        wm.FontSize = (float)Math.Round(WmFontSizeSlider.Value);
        wm.TextColorHex = WmColorHexBox.Text;
        wm.StrokeEnabled = WmStrokeCheck.IsChecked == true;
        wm.StrokeColorHex = WmStrokeColorHexBox.Text;
        wm.StrokeWidth = (float)(Math.Round(WmStrokeWidthSlider.Value * 2.0) / 2.0);
        WmStrokeColorHexBox.IsEnabled = wm.StrokeEnabled;
        WmPickStrokeColorBtn.IsEnabled = wm.StrokeEnabled;
        WmStrokeWidthSlider.IsEnabled = wm.StrokeEnabled;
        wm.Emoji = WmEmojiBox.Text;
        wm.EmojiSize = (float)Math.Round(WmEmojiSizeSlider.Value);
        wm.ImageMaxDimension = (float)Math.Round(WmImageSizeSlider.Value);
        wm.Opacity = (float)(Math.Round(WmOpacitySlider.Value) / 100.0);
        wm.DefaultPosition = (WatermarkPosition)Math.Clamp(WmPositionCombo.SelectedIndex, 0, 4);

        if (debounced)
        {
            _hasPendingWatermarkSave = true;
            _saveDebounceTimer.Stop();
            _saveDebounceTimer.Start();
        }
        else
        {
            _saveDebounceTimer.Stop();
            _hasPendingWatermarkSave = false;
            AppSettings.Shared.Save();
        }
        RefreshWatermarkPreview();
    }

    private void FlushPendingWatermarkSave()
    {
        _saveDebounceTimer.Stop();
        if (_hasPendingWatermarkSave)
        {
            _hasPendingWatermarkSave = false;
            AppSettings.Shared.Save();
        }
    }

    private void RefreshWatermarkPreview()
    {
        var previewCfg = AppSettings.Shared.Watermark.Clone();
        previewCfg.DefaultPosition = WatermarkPosition.Center;

        if (!WatermarkRenderer.HasRenderableContent(previewCfg))
        {
            WmPreviewImage.Source = null;
            WmPreviewHintBadge.Visibility = Visibility.Visible;
            return;
        }
        WmPreviewHintBadge.Visibility = Visibility.Collapsed;

        const int w = 420;
        int h = previewCfg.Kind == WatermarkKind.Text ? 60 : 130;
        using var bmp = new Bitmap(w, h, PixelFormat.Format32bppArgb);
        using (var g = Graphics.FromImage(bmp))
        {
            g.Clear(Color.Transparent);
            var natural = WatermarkRenderer.MeasureIntrinsicSize(previewCfg, 1.0f, g);
            var scale = Math.Min(1.0f, Math.Min((w - 18f) / Math.Max(1f, natural.Width), (h - 12f) / Math.Max(1f, natural.Height)));
            var ov = new WatermarkSessionOverride { ScaleMultiplier = scale };
            WatermarkRenderer.Draw(g, previewCfg, ov, new RectangleF(0, 0, w, h));
        }

        using var ms = new MemoryStream();
        bmp.Save(ms, ImageFormat.Png);
        ms.Position = 0;
        var bi = new BitmapImage();
        bi.BeginInit();
        bi.CacheOption = BitmapCacheOption.OnLoad;
        bi.StreamSource = ms;
        bi.EndInit();
        bi.Freeze();
        WmPreviewImage.Source = bi;
    }

    protected override void OnClosing(System.ComponentModel.CancelEventArgs e)
    {
        FlushPendingWatermarkSave();
        if (App.IsShuttingDown)
        {
            AppSettings.Shared.WatermarkChanged -= OnExternalWatermarkChanged;
            base.OnClosing(e);
            return;
        }
        // Closing settings hides window to background; use bottom-right Quit button to exit
        e.Cancel = true;
        Hide();
    }
}
