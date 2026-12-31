using System.Drawing;
using System.Threading;
using System.Windows;
using Forms = System.Windows.Forms;
using WeSnap.Models;
using WeSnap.Services;
using WeSnap.UI;

namespace WeSnap;

public partial class App : System.Windows.Application
{
    public static bool IsShuttingDown { get; private set; }

    private Mutex? _singleInstanceMutex;
    private EventWaitHandle? _reopenEvent;
    private RegisteredWaitHandle? _reopenWait;
    private Forms.NotifyIcon? _trayIcon;
    private Forms.ContextMenuStrip? _trayMenu;
    private HotKeyService? _hotKeyService;
    private PreferencesWindow? _prefsWindow;
    private CaptureOverlayWindow? _activeOverlay;
    private readonly WatermarkTogglePolicy _watermarkTogglePolicy = new();

    protected override void OnStartup(StartupEventArgs e)
    {
        base.OnStartup(e);

        _singleInstanceMutex = new Mutex(true, @"Local\WeSnap.Windows.SingleInstance", out bool createdNew);
        if (!createdNew)
        {
            _singleInstanceMutex.Dispose();
            _singleInstanceMutex = null;
            try
            {
                using var reopen = EventWaitHandle.OpenExisting(@"Local\WeSnap.Windows.Reopen");
                reopen.Set();
            }
            catch (WaitHandleCannotBeOpenedException)
            {
                System.Windows.MessageBox.Show("WeSnap 已在后台运行。", "WeSnap 已运行");
            }
            Shutdown();
            return;
        }

        _reopenEvent = new EventWaitHandle(false, EventResetMode.AutoReset, @"Local\WeSnap.Windows.Reopen");
        _reopenWait = ThreadPool.RegisterWaitForSingleObject(_reopenEvent, (_, _) =>
        {
            if (IsShuttingDown) return;
            Dispatcher.BeginInvoke(new Action(ShowPreferences));
        }, null, Timeout.Infinite, false);

        SessionEnding += (_, _) => IsShuttingDown = true;

        var settings = AppSettings.Shared;
        settings.ReconcileLaunchAtLogin();
        settings.TrayVisibilityChanged += visible =>
        {
            if (IsShuttingDown) return;
            Dispatcher.BeginInvoke(new Action(() =>
            {
                if (_trayIcon != null) _trayIcon.Visible = visible;
            }));
        };

        SetupTrayIcon(settings.ShowTrayIcon);
        int warnedPersistence = 0;
        settings.PersistenceFailed += () =>
        {
            if (IsShuttingDown || Interlocked.Exchange(ref warnedPersistence, 1) != 0) return;
            Dispatcher.BeginInvoke(new Action(() =>
            {
                try
                {
                    if (!IsShuttingDown)
                    {
                        System.Windows.MessageBox.Show("设置无法写入磁盘，本次运行有效但重启后可能丢失。", "WeSnap 设置保存失败");
                    }
                }
                finally
                {
                    Interlocked.Exchange(ref warnedPersistence, 0);
                }
            }));
        };

        _hotKeyService = new HotKeyService();
        _hotKeyService.HotKeyPressed += () =>
        {
            if (!IsShuttingDown) Dispatcher.BeginInvoke(new Action(StartCapture));
        };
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
        menu.Items.Add("立即截图 (Ctrl+Alt+A)", null, (_, _) => Dispatcher.BeginInvoke(new Action(StartCapture)));
        menu.Items.Add("偏好设置...", null, (_, _) => Dispatcher.BeginInvoke(new Action(ShowPreferences)));
        menu.Items.Add(new Forms.ToolStripSeparator());

        var wmToggleItem = new Forms.ToolStripMenuItem("开启水印") { CheckOnClick = true };
        wmToggleItem.Click += (_, _) =>
        {
            bool enabled = wmToggleItem.Checked;
            Dispatcher.BeginInvoke(new Action(() =>
            {
                if (IsShuttingDown) return;
                var wm = AppSettings.Shared.Watermark;
                _watermarkTogglePolicy.ApplyToggle(enabled, wm);
                AppSettings.Shared.NotifyWatermarkChanged();
                wmToggleItem.Text = enabled ? "水印已开启" : "开启水印";
            }));
        };
        menu.Opening += (_, _) =>
        {
            var wm = AppSettings.Shared.Watermark;
            bool anyOn = wm.EnabledForScreenshot || wm.EnabledForGif || wm.EnabledForVideo;
            wmToggleItem.Checked = anyOn;
            wmToggleItem.Text = anyOn ? "水印已开启" : "开启水印";
        };
        menu.Items.Add(wmToggleItem);

        menu.Items.Add(new Forms.ToolStripSeparator());
        menu.Items.Add("退出 WeSnap", null, (_, _) => Dispatcher.BeginInvoke(new Action(RequestShutdown)));

        _trayMenu = menu;
        _trayIcon.ContextMenuStrip = menu;
        _trayIcon.DoubleClick += (_, _) => Dispatcher.BeginInvoke(new Action(ShowPreferences));
    }

    public void ShowPreferences()
    {
        if (IsShuttingDown) return;
        if (_prefsWindow == null)
        {
            _prefsWindow = new PreferencesWindow(StartCapture);
            _prefsWindow.Closed += (_, _) => _prefsWindow = null;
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
        if (IsShuttingDown || _activeOverlay != null) return;
        _prefsWindow?.Hide();
        try
        {
            var overlay = new CaptureOverlayWindow(() => Dispatcher.BeginInvoke(new Action(ShowPreferences)));
            overlay.Closed += (_, _) => _activeOverlay = null;
            _activeOverlay = overlay;
            overlay.Show();
            overlay.Activate();
        }
        catch (Exception ex)
        {
            _activeOverlay = null;
            System.Windows.MessageBox.Show($"截图失败：{ex.Message}", "WeSnap");
        }
    }

    public void RequestShutdown()
    {
        if (_activeOverlay?.HasActiveRecording == true)
        {
            System.Windows.MessageBox.Show(
                "正在录制或导出。请先完成保存（或取消录制/导出）后再退出 WeSnap。",
                "WeSnap 正在录制或导出",
                MessageBoxButton.OK,
                MessageBoxImage.Information);
            return;
        }
        IsShuttingDown = true;
        Shutdown();
    }

    protected override void OnExit(ExitEventArgs e)
    {
        IsShuttingDown = true;
        try { _activeOverlay?.AbortActiveRecordingForExit(); } catch { }
        try { _activeOverlay?.Close(); } catch { }
        _activeOverlay = null;

        if (_reopenWait != null)
        {
            using var waitDone = new ManualResetEvent(false);
            if (_reopenWait.Unregister(waitDone))
            {
                waitDone.WaitOne(250);
            }
            _reopenWait = null;
        }
        _reopenEvent?.Dispose();
        _reopenEvent = null;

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
