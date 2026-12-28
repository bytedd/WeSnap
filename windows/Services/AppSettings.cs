using System.IO;
using System.Text.Json;
using System.Text.Json.Serialization;
using Microsoft.Win32;
using WeSnap.Models;

namespace WeSnap.Services;

public sealed class AppSettingsData
{
    public bool LaunchAtLogin { get; set; } = false;
    public bool ShowMainWindowOnLaunch { get; set; } = true;
    public bool ShowTrayIcon { get; set; } = true;
    public bool RecordSystemAudio { get; set; } = false;
    public bool SolidMosaicMode { get; set; } = false;
    public string HotKeyDisplay { get; set; } = "Ctrl+Alt+A";
    public WatermarkConfig Watermark { get; set; } = new();

    public void Normalize()
    {
        HotKeyDisplay = string.IsNullOrWhiteSpace(HotKeyDisplay) ? "Ctrl+Alt+A" : HotKeyDisplay;
        Watermark ??= new WatermarkConfig();
        Watermark.Normalize();
    }
}

/// <summary>
/// Local JSON persistence in %AppData%\WeSnap\settings.json + Registry Run key for Launch-at-Login.
/// Uses atomic temp-file replacement to prevent settings corruption on crash or power loss.
/// </summary>
public sealed class AppSettings
{
    private static readonly JsonSerializerOptions JsonOptions = new()
    {
        WriteIndented = true,
        Converters = { new JsonStringEnumConverter(allowIntegerValues: true) }
    };

    public static AppSettings Shared { get; } = new();

    private readonly object _ioLock = new();
    private readonly string _settingsPath;
    private AppSettingsData _data;

    public event Action<bool>? TrayVisibilityChanged;
    public event Action? WatermarkChanged;
    public event Action? PersistenceFailed;

    private AppSettings()
        : this(Path.Combine(
            Environment.GetFolderPath(Environment.SpecialFolder.ApplicationData),
            "WeSnap",
            "settings.json"))
    {
    }

    public AppSettings(string settingsPath)
    {
        _settingsPath = Path.GetFullPath(settingsPath);
        var dir = Path.GetDirectoryName(_settingsPath);
        if (!string.IsNullOrEmpty(dir))
        {
            Directory.CreateDirectory(dir);
        }
        _data = Load();
    }

    public bool LaunchAtLogin
    {
        get => _data.LaunchAtLogin;
        set
        {
            if (_data.LaunchAtLogin == value) return;
            ApplyRegistryStartup(value);
            _data.LaunchAtLogin = value;
            Save();
        }
    }

    public bool ShowMainWindowOnLaunch
    {
        get => _data.ShowMainWindowOnLaunch;
        set
        {
            if (_data.ShowMainWindowOnLaunch == value) return;
            _data.ShowMainWindowOnLaunch = value;
            Save();
        }
    }

    public bool ShowTrayIcon
    {
        get => _data.ShowTrayIcon;
        set
        {
            if (_data.ShowTrayIcon == value) return;
            _data.ShowTrayIcon = value;
            Save();
            TrayVisibilityChanged?.Invoke(value);
        }
    }

    public bool RecordSystemAudio
    {
        get => _data.RecordSystemAudio;
        set
        {
            if (_data.RecordSystemAudio == value) return;
            _data.RecordSystemAudio = value;
            Save();
        }
    }

    public bool SolidMosaicMode
    {
        get => _data.SolidMosaicMode;
        set
        {
            if (_data.SolidMosaicMode == value) return;
            _data.SolidMosaicMode = value;
            Save();
        }
    }

    public WatermarkConfig Watermark
    {
        get => _data.Watermark;
        set
        {
            _data.Watermark = (value ?? new WatermarkConfig()).Normalize();
            Save();
            WatermarkChanged?.Invoke();
        }
    }

    public void NotifyWatermarkChanged()
    {
        _data.Watermark.Normalize();
        Save();
        WatermarkChanged?.Invoke();
    }

    public void Save()
    {
        bool failed = false;
        lock (_ioLock)
        {
            string tempPath = _settingsPath + $".{Guid.NewGuid():N}.tmp";
            try
            {
                var dir = Path.GetDirectoryName(_settingsPath);
                if (!string.IsNullOrEmpty(dir)) Directory.CreateDirectory(dir);
                var json = JsonSerializer.Serialize(_data, JsonOptions);
                File.WriteAllText(tempPath, json);
                File.Move(tempPath, _settingsPath, overwrite: true);
            }
            catch
            {
                failed = true;
                try { if (File.Exists(tempPath)) File.Delete(tempPath); } catch { }
            }
        }
        if (failed) PersistenceFailed?.Invoke();
    }

    private AppSettingsData Load()
    {
        lock (_ioLock)
        {
            try
            {
                if (File.Exists(_settingsPath))
                {
                    var json = File.ReadAllText(_settingsPath);
                    var loaded = JsonSerializer.Deserialize<AppSettingsData>(json, JsonOptions) ?? new AppSettingsData();
                    loaded.Normalize();
                    return loaded;
                }
            }
            catch
            {
                // Fall back to clean defaults if settings file is corrupted
            }
            return new AppSettingsData();
        }
    }

    /// <summary>
    /// Reconciles the persisted launch-at-login choice with the actual Run registration.
    /// This repairs deleted/stale entries after an executable move and removes orphaned
    /// registrations when settings say the option is disabled.
    /// </summary>
    public void ReconcileLaunchAtLogin()
    {
        bool shouldEnable;
        lock (_ioLock)
        {
            shouldEnable = _data.LaunchAtLogin;
        }

        try
        {
            if (shouldEnable)
            {
                // Always rewrite so the registered executable and arguments are current.
                ApplyRegistryStartup(true);
            }
            else
            {
                using var key = Registry.CurrentUser.OpenSubKey(
                    @"SOFTWARE\Microsoft\Windows\CurrentVersion\Run", writable: true);
                key?.DeleteValue("WeSnap", throwOnMissingValue: false);
            }
        }
        catch
        {
            if (shouldEnable)
            {
                // Keep UI state truthful when the registry cannot be repaired.
                lock (_ioLock)
                {
                    _data.LaunchAtLogin = false;
                }
                Save();
            }
        }
    }

    private static void ApplyRegistryStartup(bool enabled)
    {
        try
        {
            using var key = Registry.CurrentUser.OpenSubKey(
                @"SOFTWARE\Microsoft\Windows\CurrentVersion\Run", writable: true);
            if (key == null) throw new InvalidOperationException("无法访问系统启动项");
            if (enabled)
            {
                var exePath = Environment.ProcessPath;
                if (string.IsNullOrEmpty(exePath)) throw new InvalidOperationException("无法找到程序路径");
                key.SetValue("WeSnap", $"\"{exePath}\" --background");
            }
            else
            {
                key.DeleteValue("WeSnap", throwOnMissingValue: false);
            }
        }
        catch (Exception ex)
        {
            throw new InvalidOperationException("开机启动设置失败", ex);
        }
    }
}
