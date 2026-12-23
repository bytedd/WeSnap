using System.Drawing;
using System.Threading;
using System.Windows;
using Forms = System.Windows.Forms;
using WeSnap.Services;
using WeSnap.UI;

namespace WeSnap;

public partial class App : System.Windows.Application
{
    public static bool IsShuttingDown { get; private set; }

    private Mutex? _singleInstanceMutex;
    private Forms.NotifyIcon? _trayIcon;
    private Forms.ContextMenuStrip? _trayMenu;
    private HotKeyService? _hotKeyService;
    private PreferencesWindow? _prefsWindow;
    private CaptureOverlayWindow? _activeOverlay;
    private (bool Screenshot, bool Gif, bool Video)? _savedWatermarkMask;

    protected override void OnStartup(StartupEventArgs e)
    {
        base.OnStartup(e);

        _singleInstanceMutex = new Mutex(true, @"Local\WeSnap.Windows.SingleInstance", out bool createdNew);
        if (!createdNew)
        {
            _singleInstanceMutex.Dispose();
            _singleInstanceMutex = null;
            System.Windows.MessageBox.Show(
                "WeSnap 已在后台运行，请点击系统托盘图标或按 Ctrl + Alt + A 开始截图。",
                "WeSnap 已运行",
                MessageBoxButton.OK,
                MessageBoxImage.Information);
            Shutdown();
            return;
        }

        SessionEnding += (_, _) => IsShuttingDown = true;

        var settings = AppSettings.Shared;
        settings.TrayVisibilityChanged += visible =>
        {
            if (_trayIcon != null) _trayIcon.Visible = visible;
        };

        SetupTrayIcon(settings.ShowTrayIcon);

        _hotKeyService = new HotKeyService();
        _hotKeyService.HotKeyPressed += () => Dispatcher.Invoke(StartCapture);
        if (!_hotKeyService.Register())
        {
            _trayIcon?.ShowBalloonTip(
                3500,
                "WeSnap 快捷键冲突",
                "全局快捷键 Ctrl + Alt + A 已被其他应用占用，您仍可通过系统托盘菜单或主界面发起截图。",
                Forms.ToolTipIcon.Warning);
        }

        bool isBackground = e.Args.Any(a => a.Equals("--background", StringComparison.OrdinalIgnoreCase));
        if (!isBackground || settings.ShowMainWindowOnLaunch)
        {
            ShowPreferences();
        }
    }

    private void SetupTrayIcon(bool visible)
    {
        _trayIcon = new Forms.NotifyIcon
        {
            Text = "WeSnap 截图与录屏",
            Icon = SystemIcons.Application,
            Visible = visible
        };

        var menu = new Forms.ContextMenuStrip();
        menu.Items.Add("立即截图 (Ctrl+Alt+A)", null, (_, _) => Dispatcher.Invoke(StartCapture));
        menu.Items.Add("偏好设置...", null, (_, _) => Dispatcher.Invoke(ShowPreferences));
        menu.Items.Add(new Forms.ToolStripSeparator());

        var wmToggleItem = new Forms.ToolStripMenuItem("开启水印") { CheckOnClick = true };
        wmToggleItem.Click += (_, _) => Dispatcher.Invoke(() =>
        {
            bool enabled = wmToggleItem.Checked;
            var wm = AppSettings.Shared.Watermark;
            if (!enabled)
            {
                if (wm.EnabledForScreenshot || wm.EnabledForGif || wm.EnabledForVideo)
                {
                    _savedWatermarkMask = (wm.EnabledForScreenshot, wm.EnabledForGif, wm.EnabledForVideo);
                }
                wm.EnabledForScreenshot = false;
                wm.EnabledForGif = false;
                wm.EnabledForVideo = false;
            }
            else if (_savedWatermarkMask is { } mask && (mask.Screenshot || mask.Gif || mask.Video))
            {
                wm.EnabledForScreenshot = mask.Screenshot;
                wm.EnabledForGif = mask.Gif;
                wm.EnabledForVideo = mask.Video;
            }
            else
            {
                wm.EnabledForScreenshot = true;
                wm.EnabledForGif = true;
                wm.EnabledForVideo = true;
            }
            AppSettings.Shared.NotifyWatermarkChanged();
            wmToggleItem.Text = enabled ? "水印已开启" : "开启水印";
        });
        menu.Opening += (_, _) =>
        {
            var wm = AppSettings.Shared.Watermark;
            bool anyOn = wm.EnabledForScreenshot || wm.EnabledForGif || wm.EnabledForVideo;
            wmToggleItem.Checked = anyOn;
            wmToggleItem.Text = anyOn ? "水印已开启" : "开启水印";
        };
        menu.Items.Add(wmToggleItem);

        menu.Items.Add(new Forms.ToolStripSeparator());
        menu.Items.Add("退出 WeSnap", null, (_, _) => Dispatcher.Invoke(RequestShutdown));

        _trayMenu = menu;
        _trayIcon.ContextMenuStrip = menu;
        _trayIcon.DoubleClick += (_, _) => Dispatcher.Invoke(ShowPreferences);
    }

    public void ShowPreferences()
    {
        if (_prefsWindow == null || !_prefsWindow.IsLoaded)
        {
            _prefsWindow = new PreferencesWindow(StartCapture);
        }
        _prefsWindow.SyncFromSettings();
        _prefsWindow.Show();
        if (_prefsWindow.WindowState == WindowState.Minimized)
        {
            _prefsWindow.WindowState = WindowState.Normal;
        }
        _prefsWindow.Activate();
    }

    public void StartCapture()
    {
        if (_activeOverlay != null) return;
        _prefsWindow?.Hide();

        var overlay = new CaptureOverlayWindow(() => Dispatcher.BeginInvoke(ShowPreferences));
        overlay.Closed += (_, _) => _activeOverlay = null;
        _activeOverlay = overlay;
        overlay.Show();
        overlay.Activate();
    }

    public void RequestShutdown()
    {
        IsShuttingDown = true;
        Shutdown();
    }

    protected override void OnExit(ExitEventArgs e)
    {
        IsShuttingDown = true;
        try { _activeOverlay?.Close(); } catch { }
        _activeOverlay = null;
        _hotKeyService?.Dispose();
        _hotKeyService = null;
        if (_trayIcon != null)
        {
            _trayIcon.Visible = false;
            _trayIcon.ContextMenuStrip = null;
            _trayIcon.Dispose();
            _trayIcon = null;
        }
        _trayMenu?.Dispose();
        _trayMenu = null;
        if (_singleInstanceMutex != null)
        {
            try { _singleInstanceMutex.ReleaseMutex(); } catch { }
            _singleInstanceMutex.Dispose();
            _singleInstanceMutex = null;
        }
        base.OnExit(e);
    }
}
