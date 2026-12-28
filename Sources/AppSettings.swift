import Cocoa
import ServiceManagement

/// Per-format watermark selection remembered while the global menu-bar toggle is off.
struct WatermarkFormatMask: Codable, Equatable {
    var screenshot: Bool
    var gif: Bool
    var video: Bool
}

/// Persistent user preferences for WeSnap's system-level background, recording & watermark behavior.
/// Thread-safe in-memory cache backed by `UserDefaults` so 120 Hz overlay loops never hit disk or JSONDecoder.
final class AppSettings: @unchecked Sendable {
    static let shared = AppSettings()

    private static let showMainWindowKey = "WeSnap.ShowMainWindowOnLaunch"
    private static let showMenuBarIconKey = "WeSnap.ShowMenuBarIcon"
    private static let launchAtLoginKey = "WeSnap.LaunchAtLogin"
    private static let annotationDragEnabledKey = "WeSnap.AnnotationDragEnabled"
    private static let recordSystemAudioKey = "WeSnap.RecordSystemAudio"
    private static let solidMosaicModeKey = "WeSnap.SolidMosaicMode"
    private static let watermarkConfigKey = "WeSnap.WatermarkConfig"
    private static let rememberedWatermarkFormatsKey = "WeSnap.WatermarkFormatsBeforeDisable"

    static let watermarkConfigDidChangeNotification = Notification.Name("WeSnap.WatermarkConfigDidChange")

    // The callback is registered/read under the settings lock and invoked on MainActor.
    // Explicit @Sendable is required by Swift 5 compilers when captured by Task.
    private var menuBarVisibilityCallback: (@MainActor @Sendable (Bool) -> Void)?
    var onMenuBarVisibilityChanged: (@MainActor @Sendable (Bool) -> Void)? {
        get { lock.withLock { menuBarVisibilityCallback } }
        set { lock.withLock { menuBarVisibilityCallback = newValue } }
    }

    private let lock = NSLock()
    private var defaults: UserDefaults = .standard
    private var cachedAnnotationDragEnabled: Bool = true
    private var cachedRecordSystemAudio: Bool = false
    private var cachedSolidMosaicMode: Bool = false
    private var cachedShowMainWindowOnLaunch: Bool = true
    private var cachedShowMenuBarIcon: Bool = true
    private var cachedWatermarkConfig: WatermarkConfig = .default

    private init() {
        registerDefaults(on: defaults)
        reloadCacheLocked()
    }

    /// Redirects persistence to an ephemeral `UserDefaults` suite for isolated automated testing.
    func configureStorageForTesting(_ testDefaults: UserDefaults) {
        lock.lock()
        defaults = testDefaults
        registerDefaults(on: testDefaults)
        reloadCacheLocked()
        lock.unlock()
    }

    private func registerDefaults(on store: UserDefaults) {
        store.register(defaults: [
            Self.showMainWindowKey: true,
            Self.showMenuBarIconKey: true,
            Self.launchAtLoginKey: false,
            Self.annotationDragEnabledKey: true,
            Self.recordSystemAudioKey: false,
            Self.solidMosaicModeKey: false
        ])
    }

    private func reloadCacheLocked() {
        cachedAnnotationDragEnabled = defaults.bool(forKey: Self.annotationDragEnabledKey)
        cachedRecordSystemAudio = defaults.bool(forKey: Self.recordSystemAudioKey)
        cachedSolidMosaicMode = defaults.bool(forKey: Self.solidMosaicModeKey)
        cachedShowMainWindowOnLaunch = defaults.bool(forKey: Self.showMainWindowKey)
        cachedShowMenuBarIcon = defaults.bool(forKey: Self.showMenuBarIconKey)
        if let data = defaults.data(forKey: Self.watermarkConfigKey),
           let decoded = try? JSONDecoder().decode(WatermarkConfig.self, from: data) {
            cachedWatermarkConfig = decoded
        } else {
            cachedWatermarkConfig = .default
        }
    }

    /// Whether hovering & dragging existing annotations inside the capture overlay is enabled.
    var isAnnotationDragEnabled: Bool {
        get { lock.withLock { cachedAnnotationDragEnabled } }
        set {
            lock.withLock {
                cachedAnnotationDragEnabled = newValue
                defaults.set(newValue, forKey: Self.annotationDragEnabledKey)
            }
        }
    }

    /// Whether MP4 screen recordings capture system audio (defaults to `false`).
    var recordSystemAudio: Bool {
        get { lock.withLock { cachedRecordSystemAudio } }
        set {
            lock.withLock {
                cachedRecordSystemAudio = newValue
                defaults.set(newValue, forKey: Self.recordSystemAudioKey)
            }
        }
    }

    /// When enabled, mosaic uses 100% opaque solid redaction (zero entropy, mathematically irreversible).
    var solidMosaicMode: Bool {
        get { lock.withLock { cachedSolidMosaicMode } }
        set {
            lock.withLock {
                cachedSolidMosaicMode = newValue
                defaults.set(newValue, forKey: Self.solidMosaicModeKey)
            }
        }
    }

    /// Persistent watermark configuration (all 3 format toggles default to `false`, default position `.bottomRight`).
    var watermarkConfig: WatermarkConfig {
        get { lock.withLock { cachedWatermarkConfig } }
        set {
            let encoded = try? JSONEncoder().encode(newValue)
            lock.withLock {
                cachedWatermarkConfig = newValue
                if let data = encoded {
                    defaults.set(data, forKey: Self.watermarkConfigKey)
                }
            }
            NotificationCenter.default.post(name: Self.watermarkConfigDidChangeNotification, object: nil)
        }
    }

    /// The format selection restored when the global watermark switch is turned back on.
    /// Persisted separately from the live config so turning the switch off does not erase it on restart.
    var rememberedWatermarkFormatMask: WatermarkFormatMask? {
        get {
            lock.withLock {
                guard let data = defaults.data(forKey: Self.rememberedWatermarkFormatsKey) else { return nil }
                return try? JSONDecoder().decode(WatermarkFormatMask.self, from: data)
            }
        }
        set {
            let encoded = newValue.flatMap { try? JSONEncoder().encode($0) }
            lock.withLock {
                if let encoded {
                    defaults.set(encoded, forKey: Self.rememberedWatermarkFormatsKey)
                } else {
                    defaults.removeObject(forKey: Self.rememberedWatermarkFormatsKey)
                }
            }
        }
    }

    /// Whether to show the Preferences/Main window when launched.
    var showMainWindowOnLaunch: Bool {
        get { lock.withLock { cachedShowMainWindowOnLaunch } }
        set {
            lock.withLock {
                cachedShowMainWindowOnLaunch = newValue
                defaults.set(newValue, forKey: Self.showMainWindowKey)
            }
        }
    }

    /// Whether to display the scissors icon in the macOS top menu bar.
    /// When disabled, WeSnap runs invisibly like a native system utility; click WeSnap in /Applications or Spotlight to open settings.
    var showMenuBarIcon: Bool {
        get { lock.withLock { cachedShowMenuBarIcon } }
        set {
            let callback = lock.withLock {
                cachedShowMenuBarIcon = newValue
                defaults.set(newValue, forKey: Self.showMenuBarIconKey)
                return menuBarVisibilityCallback
            }
            if let callback = callback {
                if Thread.isMainThread {
                    MainActor.assumeIsolated { callback(newValue) }
                } else {
                    Task { @MainActor in callback(newValue) }
                }
            }
        }
    }

    /// Live Launch-at-Login state backed by native macOS 13+ `SMAppService.mainApp`.
    var launchAtLogin: Bool {
        SMAppService.mainApp.status == .enabled
    }

    var launchAtLoginRequiresApproval: Bool {
        SMAppService.mainApp.status == .requiresApproval
    }

    /// Enables or disables Launch at Login via `SMAppService.mainApp`.
    /// Returns `(success, optionalWarningMessage)`.
    func setLaunchAtLogin(_ enabled: Bool) -> (Bool, String?) {
        do {
            if enabled {
                try SMAppService.mainApp.register()
            } else {
                try SMAppService.mainApp.unregister()
            }
            lock.withLock {
                defaults.set(enabled, forKey: Self.launchAtLoginKey)
            }
            return (true, nil)
        } catch {
            if enabled && SMAppService.mainApp.status == .requiresApproval {
                lock.withLock {
                    defaults.set(true, forKey: Self.launchAtLoginKey)
                }
                return (true, "请在「系统设置 → 通用 → 登录项」中允许 WeSnap 开机启动")
            }
            if !enabled && (SMAppService.mainApp.status == .notRegistered || SMAppService.mainApp.status == .notFound) {
                lock.withLock {
                    defaults.set(false, forKey: Self.launchAtLoginKey)
                }
                return (true, nil)
            }
            return (false, "设置开机启动失败：请确保 WeSnap.app 位于「应用程序」文件夹中（\(error.localizedDescription)）")
        }
    }
}
