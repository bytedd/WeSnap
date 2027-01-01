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
    private static let doubleClickCompletesCaptureKey = "WeSnap.DoubleClickCompletesCapture"
    private static let returnCompletesCaptureKey = "WeSnap.ReturnCompletesCapture"
    private static let annotationDragEnabledKey = "WeSnap.AnnotationDragEnabled"
    private static let recordSystemAudioKey = "WeSnap.RecordSystemAudio"
    private static let recordMicrophoneKey = "WeSnap.RecordMicrophone"
    private static let microphoneDeviceIDKey = "WeSnap.MicrophoneDeviceID"
    private static let solidMosaicModeKey = "WeSnap.SolidMosaicMode"
    private static let watermarkConfigKey = "WeSnap.WatermarkConfig"
    private static let rememberedWatermarkFormatsKey = "WeSnap.WatermarkFormatsBeforeDisable"

    static let captureCompletionDidChangeNotification = Notification.Name("WeSnap.CaptureCompletionDidChange")
    static let recordingAudioDidChangeNotification = Notification.Name("WeSnap.RecordingAudioDidChange")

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
    private var cachedDoubleClickCompletesCapture = true
    private var cachedReturnCompletesCapture = true
    private var cachedAnnotationDragEnabled: Bool = true
    private var cachedRecordSystemAudio: Bool = false
    private var cachedRecordMicrophone: Bool = false
    private var cachedMicrophoneDeviceID: String?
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
            Self.doubleClickCompletesCaptureKey: true,
            Self.returnCompletesCaptureKey: true,
            Self.annotationDragEnabledKey: true,
            Self.recordSystemAudioKey: false,
            Self.recordMicrophoneKey: false,
            Self.solidMosaicModeKey: false
        ])
    }

    private func reloadCacheLocked() {
        cachedDoubleClickCompletesCapture = defaults.bool(forKey: Self.doubleClickCompletesCaptureKey)
        cachedReturnCompletesCapture = defaults.bool(forKey: Self.returnCompletesCaptureKey)
        cachedAnnotationDragEnabled = defaults.bool(forKey: Self.annotationDragEnabledKey)
        cachedRecordSystemAudio = defaults.bool(forKey: Self.recordSystemAudioKey)
        cachedRecordMicrophone = defaults.bool(forKey: Self.recordMicrophoneKey)
        cachedMicrophoneDeviceID = defaults.string(forKey: Self.microphoneDeviceIDKey)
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

    /// Double-clicking an unoccupied part of the capture region completes & copies it.
    /// Does not affect text, OCR, annotation handles or polyline completion.
    var doubleClickCompletesCapture: Bool {
        get { lock.withLock { cachedDoubleClickCompletesCapture } }
        set {
            let changed = lock.withLock {
                guard cachedDoubleClickCompletesCapture != newValue else { return false }
                cachedDoubleClickCompletesCapture = newValue
                defaults.set(newValue, forKey: Self.doubleClickCompletesCaptureKey)
                return true
            }
            if changed { NotificationCenter.default.post(name: Self.captureCompletionDidChangeNotification, object: nil) }
        }
    }

    /// Unmodified Return or keypad Enter completes & copies an established selection.
    /// Text editing and active polyline drafting keep their own key semantics.
    var returnCompletesCapture: Bool {
        get { lock.withLock { cachedReturnCompletesCapture } }
        set {
            let changed = lock.withLock {
                guard cachedReturnCompletesCapture != newValue else { return false }
                cachedReturnCompletesCapture = newValue
                defaults.set(newValue, forKey: Self.returnCompletesCaptureKey)
                return true
            }
            if changed { NotificationCenter.default.post(name: Self.captureCompletionDidChangeNotification, object: nil) }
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
            NotificationCenter.default.post(name: Self.recordingAudioDidChangeNotification, object: nil)
        }
    }

    var recordMicrophone: Bool {
        get { lock.withLock { cachedRecordMicrophone } }
        set {
            lock.withLock {
                cachedRecordMicrophone = newValue
                defaults.set(newValue, forKey: Self.recordMicrophoneKey)
            }
            NotificationCenter.default.post(name: Self.recordingAudioDidChangeNotification, object: nil)
        }
    }

    /// nil follows the system's default input device. An unavailable explicit
    /// selection is never silently replaced by another microphone.
    var microphoneDeviceID: String? {
        get { lock.withLock { cachedMicrophoneDeviceID } }
        set {
            lock.withLock {
                cachedMicrophoneDeviceID = newValue
                if let newValue { defaults.set(newValue, forKey: Self.microphoneDeviceIDKey) }
                else { defaults.removeObject(forKey: Self.microphoneDeviceIDKey) }
            }
            NotificationCenter.default.post(name: Self.recordingAudioDidChangeNotification, object: nil)
        }
    }

    var recordingAudioSelection: RecordingAudioSelection {
        lock.withLock { RecordingAudioSelection(system: cachedRecordSystemAudio, microphone: cachedRecordMicrophone) }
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
            let normalized = newValue.normalized()
            lock.withLock {
                cachedWatermarkConfig = normalized
                if let data = try? JSONEncoder().encode(normalized) {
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
            lock.withLock {
                if let newValue {
                    if let encoded = try? JSONEncoder().encode(newValue) {
                        defaults.set(encoded, forKey: Self.rememberedWatermarkFormatsKey)
                    }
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
                    MainActor.assumeIsolated { callback(self.showMenuBarIcon) }
                } else {
                    Task { @MainActor in callback(self.showMenuBarIcon) }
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
            return (true, nil)
        } catch {
            if enabled && SMAppService.mainApp.status == .requiresApproval {
                return (true, "请在「系统设置 → 通用 → 登录项」中允许 WeSnap 开机启动")
            }
            if !enabled && (SMAppService.mainApp.status == .notRegistered || SMAppService.mainApp.status == .notFound) {
                return (true, nil)
            }
            return (false, "设置开机启动失败：请确保 WeSnap.app 位于「应用程序」文件夹中（\(error.localizedDescription)）")
        }
    }
}
