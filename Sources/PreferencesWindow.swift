import Cocoa
import ServiceManagement

/// Persistent user preferences for WeSnap's system-level background & startup behavior.
final class AppSettings {
    static let shared = AppSettings()

    private static let showMainWindowKey = "WeSnap.ShowMainWindowOnLaunch"
    private static let showMenuBarIconKey = "WeSnap.ShowMenuBarIcon"
    private static let launchAtLoginKey = "WeSnap.LaunchAtLogin"
    private static let annotationDragEnabledKey = "WeSnap.AnnotationDragEnabled"

    var onMenuBarVisibilityChanged: ((Bool) -> Void)?

    private init() {
        UserDefaults.standard.register(defaults: [
            Self.showMainWindowKey: true,
            Self.showMenuBarIconKey: true,
            Self.launchAtLoginKey: false,
            Self.annotationDragEnabledKey: true
        ])
    }

    /// Whether hovering & dragging existing annotations inside the capture overlay is enabled.
    var isAnnotationDragEnabled: Bool {
        get { UserDefaults.standard.bool(forKey: Self.annotationDragEnabledKey) }
        set { UserDefaults.standard.set(newValue, forKey: Self.annotationDragEnabledKey) }
    }

    /// Whether to show the Preferences/Main window when auto-launched at login.
    var showMainWindowOnLaunch: Bool {
        get { UserDefaults.standard.bool(forKey: Self.showMainWindowKey) }
        set { UserDefaults.standard.set(newValue, forKey: Self.showMainWindowKey) }
    }

    /// Whether to display the scissors icon in the macOS top menu bar.
    /// When disabled, WeSnap runs invisibly like a native system utility; click WeSnap in /Applications or Spotlight to open settings.
    var showMenuBarIcon: Bool {
        get { UserDefaults.standard.bool(forKey: Self.showMenuBarIconKey) }
        set {
            UserDefaults.standard.set(newValue, forKey: Self.showMenuBarIconKey)
            onMenuBarVisibilityChanged?(newValue)
        }
    }

    /// Live Launch-at-Login state backed by native macOS 13+ `SMAppService.mainApp`.
    var launchAtLogin: Bool {
        let status = SMAppService.mainApp.status
        if status == .enabled { return true }
        if status == .notRegistered || status == .notFound { return false }
        return UserDefaults.standard.bool(forKey: Self.launchAtLoginKey)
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
            UserDefaults.standard.set(enabled, forKey: Self.launchAtLoginKey)
            return (true, nil)
        } catch {
            // Check if approval is pending in System Settings -> Login Items
            if enabled && SMAppService.mainApp.status == .requiresApproval {
                UserDefaults.standard.set(true, forKey: Self.launchAtLoginKey)
                return (true, "请在「系统设置 → 通用 → 登录项」中允许 WeSnap 开机启动")
            }
            return (false, "设置开机启动失败：请确保 WeSnap.app 位于「应用程序」文件夹中（\(error.localizedDescription)）")
        }
    }
}

/// Modern macOS System-Settings-style click-to-record shortcut field.
final class ShortcutRecorderView: NSView {
    var onShortcutChanged: ((HotKeyCombo?) -> Void)?

    private var isRecording = false { didSet { refreshUI() } }
    private var currentCombo: HotKeyCombo? = HotKeyManager.shared.currentCombo
    private var localKeyMonitor: Any?

    private let label = NSTextField(labelWithString: "")
    private let clearBtn = NSButton(frame: .zero)
    private var labelTrailingConstraint: NSLayoutConstraint!
    private let weChatGreen = WeSnapTheme.green

    override init(frame frameRect: NSRect) {
        super.init(frame: frameRect)
        appearance = WeSnapTheme.lightAppearance
        wantsLayer = true
        layer?.cornerRadius = 7
        layer?.borderWidth = 1.0

        label.alignment = .center
        label.font = NSFont.monospacedSystemFont(ofSize: 13, weight: .semibold)
        label.translatesAutoresizingMaskIntoConstraints = false
        addSubview(label)

        clearBtn.isBordered = false
        clearBtn.title = ""
        clearBtn.toolTip = "清除快捷键"
        clearBtn.target = self
        clearBtn.action = #selector(clearClicked)
        if let img = NSImage(systemSymbolName: "xmark.circle.fill", accessibilityDescription: "清除") {
            clearBtn.image = img.withSymbolConfiguration(.init(pointSize: 12, weight: .regular))
        }
        clearBtn.contentTintColor = NSColor(calibratedWhite: 0.58, alpha: 1.0)
        clearBtn.translatesAutoresizingMaskIntoConstraints = false
        addSubview(clearBtn)

        labelTrailingConstraint = label.trailingAnchor.constraint(equalTo: trailingAnchor, constant: -10)
        NSLayoutConstraint.activate([
            label.leadingAnchor.constraint(equalTo: leadingAnchor, constant: 10),
            labelTrailingConstraint,
            label.centerYAnchor.constraint(equalTo: centerYAnchor),

            clearBtn.trailingAnchor.constraint(equalTo: trailingAnchor, constant: -6),
            clearBtn.centerYAnchor.constraint(equalTo: centerYAnchor),
            clearBtn.widthAnchor.constraint(equalToConstant: 16),
            clearBtn.heightAnchor.constraint(equalToConstant: 16)
        ])

        refreshUI()
    }

    required init?(coder: NSCoder) { fatalError() }

    deinit {
        stopRecording(restorePrevious: false)
    }

    override var acceptsFirstResponder: Bool { true }

    func setCombo(_ combo: HotKeyCombo?) {
        currentCombo = combo
        if isRecording {
            stopRecording(restorePrevious: false)
        } else {
            refreshUI()
        }
    }

    override func mouseDown(with event: NSEvent) {
        if isRecording {
            stopRecording(restorePrevious: true)
        } else {
            startRecording()
        }
    }

    func startRecording() {
        guard !isRecording else { return }
        isRecording = true
        window?.makeFirstResponder(self)
        HotKeyManager.shared.suspendForRecording()

        localKeyMonitor = NSEvent.addLocalMonitorForEvents(matching: .keyDown) { [weak self] event in
            guard let self = self, self.isRecording else { return event }
            return self.handleRecordedKeyEvent(event)
        }
    }

    func stopRecording(restorePrevious: Bool) {
        guard isRecording else { return }
        isRecording = false
        if let monitor = localKeyMonitor {
            NSEvent.removeMonitor(monitor)
            localKeyMonitor = nil
        }
        if restorePrevious {
            HotKeyManager.shared.resumeAfterRecording()
        }
        refreshUI()
    }

    @objc private func clearClicked() {
        stopRecording(restorePrevious: false)
        HotKeyManager.shared.clearShortcut()
        currentCombo = nil
        refreshUI()
        onShortcutChanged?(nil)
        ToastHUD.show("已清除截图快捷键")
    }

    private func handleRecordedKeyEvent(_ event: NSEvent) -> NSEvent? {
        // Esc cancels recording
        if event.keyCode == 53 {
            stopRecording(restorePrevious: true)
            return nil
        }
        // Delete / Backspace without modifiers clears shortcut
        let mods = HotKeyCombo.carbonModifiers(from: event.modifierFlags)
        if (event.keyCode == 51 || event.keyCode == 117) && mods == 0 {
            clearClicked()
            return nil
        }

        let keyCode = UInt32(event.keyCode)
        guard HotKeyCombo.isValidShortcut(keyCode: keyCode, modifiers: mods) else {
            NSSound.beep()
            ToastHUD.show("请搭配 ⌘ / ⌃ / ⌥ 修饰键或使用 F1–F12")
            return nil
        }

        let newCombo = HotKeyCombo(keyCode: keyCode, modifiers: mods)
        stopRecording(restorePrevious: false)
        if HotKeyManager.shared.register(combo: newCombo, persist: true) {
            currentCombo = newCombo
            refreshUI()
            onShortcutChanged?(newCombo)
            ToastHUD.show("截图快捷键已设为 \(newCombo.displayString)")
        } else {
            HotKeyManager.shared.resumeAfterRecording()
            refreshUI()
            ToastHUD.show("快捷键 \(newCombo.displayString) 已被其他应用占用")
        }
        return nil
    }

    private func refreshUI() {
        if isRecording {
            label.stringValue = "请按下快捷键..."
            label.font = NSFont.systemFont(ofSize: 12, weight: .medium)
            label.textColor = weChatGreen
            clearBtn.isHidden = true
            labelTrailingConstraint.constant = -10
            layer?.backgroundColor = weChatGreen.withAlphaComponent(0.08).cgColor
            layer?.borderColor = weChatGreen.cgColor
            layer?.borderWidth = 1.5
        } else if let combo = currentCombo {
            label.stringValue = combo.displayString
            label.font = NSFont.monospacedSystemFont(ofSize: 13.5, weight: .semibold)
            label.textColor = NSColor(calibratedWhite: 0.16, alpha: 1.0)
            clearBtn.isHidden = false
            labelTrailingConstraint.constant = -26
            layer?.backgroundColor = NSColor(calibratedWhite: 0.96, alpha: 1.0).cgColor
            layer?.borderColor = NSColor(calibratedWhite: 0.0, alpha: 0.14).cgColor
            layer?.borderWidth = 1.0
        } else {
            label.stringValue = "未设置"
            label.font = NSFont.systemFont(ofSize: 12.5, weight: .regular)
            label.textColor = NSColor(calibratedWhite: 0.55, alpha: 1.0)
            clearBtn.isHidden = true
            labelTrailingConstraint.constant = -10
            layer?.backgroundColor = NSColor(calibratedWhite: 0.96, alpha: 1.0).cgColor
            layer?.borderColor = NSColor(calibratedWhite: 0.0, alpha: 0.12).cgColor
            layer?.borderWidth = 1.0
        }
    }
}

/// Unified WeChat-style light Settings & Control Panel window.
final class PreferencesWindow: NSWindow, NSWindowDelegate {
    private static var sharedWindow: PreferencesWindow?

    private let weChatGreen = WeSnapTheme.green
    private let pageBg = WeSnapTheme.pageBg
    private let cardBg = WeSnapTheme.groupedCardBg
    private let cardBorder = WeSnapTheme.groupedCardBorder
    private let textPrimary = WeSnapTheme.textPrimary
    private let textSecondary = WeSnapTheme.textSecondary

    private let launchSwitch = NSSwitch()
    private let showMainSwitch = NSSwitch()
    private let showMenuBarSwitch = NSSwitch()
    private let shortcutRecorder = ShortcutRecorderView()
    private let defaultShortcutBtn = NSButton()
    private let screenPermBadge = NSTextField(labelWithString: "")

    var onStartCapture: (() -> Void)?

    static func show(onStartCapture: @escaping () -> Void) {
        if let existing = sharedWindow {
            existing.onStartCapture = onStartCapture
            existing.refreshStates()
            if existing.isMiniaturized {
                existing.deminiaturize(nil)
            }
            NSApp.activate(ignoringOtherApps: true)
            existing.makeKeyAndOrderFront(nil)
            return
        }
        let win = PreferencesWindow(onStartCapture: onStartCapture)
        sharedWindow = win
        NSApp.activate(ignoringOtherApps: true)
        win.makeKeyAndOrderFront(nil)
    }

    static func closeIfOpen() {
        sharedWindow?.close()
    }

    init(onStartCapture: @escaping () -> Void) {
        self.onStartCapture = onStartCapture

        let width: CGFloat = 460
        let initialHeight: CGFloat = 532
        let visibleFrame = ScreenCaptureEngine.activeScreenVisibleFrame()
        let rect = NSRect(
            x: visibleFrame.midX - width / 2,
            y: visibleFrame.midY - initialHeight / 2,
            width: width,
            height: initialHeight
        )

        super.init(
            contentRect: rect,
            styleMask: [.titled, .closable, .miniaturizable],
            backing: .buffered,
            defer: false
        )

        self.title = "WeSnap 设置"
        self.appearance = WeSnapTheme.lightAppearance
        self.backgroundColor = pageBg
        self.titlebarAppearsTransparent = false
        self.isReleasedWhenClosed = false
        self.delegate = self

        setupUI()
        refreshStates()
        sizeToFitContent(width: width, visibleFrame: visibleFrame)

        NotificationCenter.default.addObserver(
            self,
            selector: #selector(appDidBecomeActive),
            name: NSApplication.didBecomeActiveNotification,
            object: nil
        )
    }

    deinit {
        NotificationCenter.default.removeObserver(self)
    }

    @objc private func appDidBecomeActive() {
        if isVisible {
            refreshStates()
        }
    }

    private func sizeToFitContent(width: CGFloat, visibleFrame: NSRect) {
        guard let root = contentView else { return }
        root.frame = NSRect(x: 0, y: 0, width: width, height: 1000)
        root.layoutSubtreeIfNeeded()
        let fittingH = ceil(root.fittingSize.height)
        let finalH = max(520, fittingH)
        setContentSize(NSSize(width: width, height: finalH))
        let winSize = frame.size
        setFrameOrigin(NSPoint(
            x: (visibleFrame.midX - winSize.width / 2).rounded(),
            y: (visibleFrame.midY - winSize.height / 2).rounded()
        ))
    }

    private func setupUI() {
        let root = NSView(frame: contentLayoutRect)
        root.autoresizingMask = [.width, .height]
        root.wantsLayer = true
        root.layer?.backgroundColor = pageBg.cgColor
        contentView = root

        // 1. Header: App Icon + Title + Version + Quick Capture button
        let headerCard = makeCard()
        let iconView = NSImageView()
        iconView.image = NSApp.applicationIconImage
        iconView.imageScaling = .scaleProportionallyUpOrDown
        iconView.translatesAutoresizingMaskIntoConstraints = false

        let version = Bundle.main.infoDictionary?["CFBundleShortVersionString"] as? String ?? "1.0.0"
        let titleLbl = NSTextField(labelWithString: "WeSnap")
        titleLbl.font = NSFont.systemFont(ofSize: 17, weight: .semibold)
        titleLbl.textColor = textPrimary
        titleLbl.translatesAutoresizingMaskIntoConstraints = false

        let subLbl = NSTextField(labelWithString: "v\(version) · macOS 系统级截图与离线 OCR")
        subLbl.font = NSFont.systemFont(ofSize: 12)
        subLbl.textColor = textSecondary
        subLbl.translatesAutoresizingMaskIntoConstraints = false

        let captureBtn = NSButton(title: "立即截图", target: self, action: #selector(captureNowTapped))
        captureBtn.bezelStyle = .rounded
        captureBtn.contentTintColor = weChatGreen
        captureBtn.translatesAutoresizingMaskIntoConstraints = false

        headerCard.addSubview(iconView)
        headerCard.addSubview(titleLbl)
        headerCard.addSubview(subLbl)
        headerCard.addSubview(captureBtn)

        NSLayoutConstraint.activate([
            iconView.leadingAnchor.constraint(equalTo: headerCard.leadingAnchor, constant: 16),
            iconView.centerYAnchor.constraint(equalTo: headerCard.centerYAnchor),
            iconView.widthAnchor.constraint(equalToConstant: 44),
            iconView.heightAnchor.constraint(equalToConstant: 44),

            titleLbl.leadingAnchor.constraint(equalTo: iconView.trailingAnchor, constant: 12),
            titleLbl.topAnchor.constraint(equalTo: headerCard.topAnchor, constant: 15),

            subLbl.leadingAnchor.constraint(equalTo: titleLbl.leadingAnchor),
            subLbl.topAnchor.constraint(equalTo: titleLbl.bottomAnchor, constant: 3),

            captureBtn.trailingAnchor.constraint(equalTo: headerCard.trailingAnchor, constant: -16),
            captureBtn.centerYAnchor.constraint(equalTo: headerCard.centerYAnchor)
        ])

        // 2. Startup & System-level Visibility Card
        let startupSectionLabel = makeSectionTitle("启动与显示")
        let startupCard = makeCard()

        launchSwitch.target = self
        launchSwitch.action = #selector(launchAtLoginToggled(_:))
        let row1 = makeToggleRow(
            title: "开机自动启动",
            subtitle: "登录 macOS 时自动在后台启动 WeSnap",
            toggle: launchSwitch
        )

        showMainSwitch.target = self
        showMainSwitch.action = #selector(showMainWindowToggled(_:))
        let row2 = makeToggleRow(
            title: "开机启动时展示主界面",
            subtitle: "关闭后开机静默运行；随时从「应用程序」点击 WeSnap 即可打开设置",
            toggle: showMainSwitch
        )

        showMenuBarSwitch.target = self
        showMenuBarSwitch.action = #selector(showMenuBarToggled(_:))
        let row3 = makeToggleRow(
            title: "在菜单栏显示图标",
            subtitle: "关闭后隐藏顶部菜单栏图标，作为系统级隐形截图工具运行",
            toggle: showMenuBarSwitch
        )

        let d1 = makeHairline()
        let d2 = makeHairline()
        for v in [row1, d1, row2, d2, row3] { startupCard.addSubview(v) }

        NSLayoutConstraint.activate([
            row1.topAnchor.constraint(equalTo: startupCard.topAnchor),
            row1.leadingAnchor.constraint(equalTo: startupCard.leadingAnchor),
            row1.trailingAnchor.constraint(equalTo: startupCard.trailingAnchor),
            row1.heightAnchor.constraint(equalToConstant: 56),

            d1.topAnchor.constraint(equalTo: row1.bottomAnchor),
            d1.leadingAnchor.constraint(equalTo: startupCard.leadingAnchor, constant: 16),
            d1.trailingAnchor.constraint(equalTo: startupCard.trailingAnchor, constant: -16),
            d1.heightAnchor.constraint(equalToConstant: 1),

            row2.topAnchor.constraint(equalTo: d1.bottomAnchor),
            row2.leadingAnchor.constraint(equalTo: startupCard.leadingAnchor),
            row2.trailingAnchor.constraint(equalTo: startupCard.trailingAnchor),
            row2.heightAnchor.constraint(equalToConstant: 62),

            d2.topAnchor.constraint(equalTo: row2.bottomAnchor),
            d2.leadingAnchor.constraint(equalTo: startupCard.leadingAnchor, constant: 16),
            d2.trailingAnchor.constraint(equalTo: startupCard.trailingAnchor, constant: -16),
            d2.heightAnchor.constraint(equalToConstant: 1),

            row3.topAnchor.constraint(equalTo: d2.bottomAnchor),
            row3.leadingAnchor.constraint(equalTo: startupCard.leadingAnchor),
            row3.trailingAnchor.constraint(equalTo: startupCard.trailingAnchor),
            row3.bottomAnchor.constraint(equalTo: startupCard.bottomAnchor),
            row3.heightAnchor.constraint(equalToConstant: 62)
        ])

        // 3. Shortcut Card (Modern click-to-record + one-click ⌃⌘A default)
        let shortcutSectionLabel = makeSectionTitle("全局截图快捷键")
        let shortcutCard = makeCard()

        let scTitle = NSTextField(labelWithString: "开始截图")
        scTitle.font = NSFont.systemFont(ofSize: 13.5, weight: .medium)
        scTitle.textColor = textPrimary
        scTitle.translatesAutoresizingMaskIntoConstraints = false

        let scHint = NSTextField(wrappingLabelWithString: "点击框内直接按键录制，或点右侧一键设为 ⌃⌘A")
        scHint.font = NSFont.systemFont(ofSize: 11.5)
        scHint.textColor = textSecondary
        scHint.preferredMaxLayoutWidth = 392
        scHint.translatesAutoresizingMaskIntoConstraints = false

        shortcutRecorder.translatesAutoresizingMaskIntoConstraints = false
        shortcutRecorder.onShortcutChanged = { [weak self] _ in
            self?.refreshDefaultButtonState()
        }

        defaultShortcutBtn.title = "设为 ⌃⌘A"
        defaultShortcutBtn.bezelStyle = .rounded
        defaultShortcutBtn.controlSize = .small
        defaultShortcutBtn.target = self
        defaultShortcutBtn.action = #selector(setWeChatDefaultTapped)
        defaultShortcutBtn.translatesAutoresizingMaskIntoConstraints = false

        shortcutCard.addSubview(scTitle)
        shortcutCard.addSubview(scHint)
        shortcutCard.addSubview(shortcutRecorder)
        shortcutCard.addSubview(defaultShortcutBtn)

        NSLayoutConstraint.activate([
            scTitle.leadingAnchor.constraint(equalTo: shortcutCard.leadingAnchor, constant: 16),
            scTitle.topAnchor.constraint(equalTo: shortcutCard.topAnchor, constant: 14),

            defaultShortcutBtn.trailingAnchor.constraint(equalTo: shortcutCard.trailingAnchor, constant: -14),
            defaultShortcutBtn.centerYAnchor.constraint(equalTo: scTitle.centerYAnchor),

            shortcutRecorder.trailingAnchor.constraint(equalTo: defaultShortcutBtn.leadingAnchor, constant: -8),
            shortcutRecorder.centerYAnchor.constraint(equalTo: scTitle.centerYAnchor),
            shortcutRecorder.widthAnchor.constraint(equalToConstant: 126),
            shortcutRecorder.heightAnchor.constraint(equalToConstant: 30),

            scHint.leadingAnchor.constraint(equalTo: scTitle.leadingAnchor),
            scHint.trailingAnchor.constraint(equalTo: shortcutCard.trailingAnchor, constant: -16),
            scHint.topAnchor.constraint(equalTo: shortcutRecorder.bottomAnchor, constant: 8),
            scHint.bottomAnchor.constraint(equalTo: shortcutCard.bottomAnchor, constant: -12)
        ])

        // 4. Permissions Status Card
        let permSectionLabel = makeSectionTitle("系统权限")
        let permCard = makeCard()

        let srRow = makePermissionRow(
            title: "屏幕录制权限（截图必需）",
            badge: screenPermBadge,
            action: #selector(openScreenRecordingPrefs)
        )
        permCard.addSubview(srRow)

        NSLayoutConstraint.activate([
            srRow.topAnchor.constraint(equalTo: permCard.topAnchor),
            srRow.leadingAnchor.constraint(equalTo: permCard.leadingAnchor),
            srRow.trailingAnchor.constraint(equalTo: permCard.trailingAnchor),
            srRow.bottomAnchor.constraint(equalTo: permCard.bottomAnchor),
            srRow.heightAnchor.constraint(equalToConstant: 46)
        ])

        // Assemble vertical layout
        for v in [headerCard, startupSectionLabel, startupCard, shortcutSectionLabel, shortcutCard, permSectionLabel, permCard] {
            root.addSubview(v)
        }

        NSLayoutConstraint.activate([
            headerCard.topAnchor.constraint(equalTo: root.topAnchor, constant: 16),
            headerCard.leadingAnchor.constraint(equalTo: root.leadingAnchor, constant: 18),
            headerCard.trailingAnchor.constraint(equalTo: root.trailingAnchor, constant: -18),
            headerCard.heightAnchor.constraint(equalToConstant: 68),

            startupSectionLabel.topAnchor.constraint(equalTo: headerCard.bottomAnchor, constant: 14),
            startupSectionLabel.leadingAnchor.constraint(equalTo: root.leadingAnchor, constant: 24),

            startupCard.topAnchor.constraint(equalTo: startupSectionLabel.bottomAnchor, constant: 6),
            startupCard.leadingAnchor.constraint(equalTo: root.leadingAnchor, constant: 18),
            startupCard.trailingAnchor.constraint(equalTo: root.trailingAnchor, constant: -18),

            shortcutSectionLabel.topAnchor.constraint(equalTo: startupCard.bottomAnchor, constant: 14),
            shortcutSectionLabel.leadingAnchor.constraint(equalTo: root.leadingAnchor, constant: 24),

            shortcutCard.topAnchor.constraint(equalTo: shortcutSectionLabel.bottomAnchor, constant: 6),
            shortcutCard.leadingAnchor.constraint(equalTo: root.leadingAnchor, constant: 18),
            shortcutCard.trailingAnchor.constraint(equalTo: root.trailingAnchor, constant: -18),

            permSectionLabel.topAnchor.constraint(equalTo: shortcutCard.bottomAnchor, constant: 14),
            permSectionLabel.leadingAnchor.constraint(equalTo: root.leadingAnchor, constant: 24),

            permCard.topAnchor.constraint(equalTo: permSectionLabel.bottomAnchor, constant: 6),
            permCard.leadingAnchor.constraint(equalTo: root.leadingAnchor, constant: 18),
            permCard.trailingAnchor.constraint(equalTo: root.trailingAnchor, constant: -18),
            permCard.bottomAnchor.constraint(equalTo: root.bottomAnchor, constant: -18)
        ])
    }

    private func makeCard() -> NSView {
        let v = NSView()
        v.wantsLayer = true
        v.layer?.backgroundColor = cardBg.cgColor
        v.layer?.cornerRadius = 10
        v.layer?.borderWidth = 0.75
        v.layer?.borderColor = cardBorder.cgColor
        v.translatesAutoresizingMaskIntoConstraints = false
        return v
    }

    private func makeSectionTitle(_ text: String) -> NSTextField {
        let l = NSTextField(labelWithString: text)
        l.font = NSFont.systemFont(ofSize: 12, weight: .semibold)
        l.textColor = textSecondary
        l.translatesAutoresizingMaskIntoConstraints = false
        return l
    }

    private func makeHairline() -> NSView {
        let v = NSView()
        v.wantsLayer = true
        v.layer?.backgroundColor = NSColor(calibratedWhite: 0.0, alpha: 0.06).cgColor
        v.translatesAutoresizingMaskIntoConstraints = false
        return v
    }

    private func makeToggleRow(title: String, subtitle: String, toggle: NSSwitch) -> NSView {
        let row = NSView()
        row.translatesAutoresizingMaskIntoConstraints = false

        let t = NSTextField(labelWithString: title)
        t.font = NSFont.systemFont(ofSize: 13.5, weight: .medium)
        t.textColor = textPrimary
        t.translatesAutoresizingMaskIntoConstraints = false

        let s = NSTextField(wrappingLabelWithString: subtitle)
        s.font = NSFont.systemFont(ofSize: 11.5)
        s.textColor = textSecondary
        s.translatesAutoresizingMaskIntoConstraints = false

        toggle.controlSize = .small
        toggle.translatesAutoresizingMaskIntoConstraints = false

        row.addSubview(t)
        row.addSubview(s)
        row.addSubview(toggle)

        NSLayoutConstraint.activate([
            t.leadingAnchor.constraint(equalTo: row.leadingAnchor, constant: 16),
            t.topAnchor.constraint(equalTo: row.topAnchor, constant: 10),
            t.trailingAnchor.constraint(lessThanOrEqualTo: toggle.leadingAnchor, constant: -12),

            s.leadingAnchor.constraint(equalTo: t.leadingAnchor),
            s.topAnchor.constraint(equalTo: t.bottomAnchor, constant: 2),
            s.trailingAnchor.constraint(equalTo: toggle.leadingAnchor, constant: -12),

            toggle.trailingAnchor.constraint(equalTo: row.trailingAnchor, constant: -16),
            toggle.centerYAnchor.constraint(equalTo: row.centerYAnchor)
        ])
        return row
    }

    private func makePermissionRow(title: String, badge: NSTextField, action: Selector) -> NSView {
        let row = NSView()
        row.translatesAutoresizingMaskIntoConstraints = false

        let t = NSTextField(labelWithString: title)
        t.font = NSFont.systemFont(ofSize: 13)
        t.textColor = textPrimary
        t.translatesAutoresizingMaskIntoConstraints = false

        badge.font = NSFont.systemFont(ofSize: 12, weight: .medium)
        badge.translatesAutoresizingMaskIntoConstraints = false

        let openBtn = NSButton(title: "前往设置", target: self, action: action)
        openBtn.bezelStyle = .rounded
        openBtn.controlSize = .small
        openBtn.translatesAutoresizingMaskIntoConstraints = false

        row.addSubview(t)
        row.addSubview(badge)
        row.addSubview(openBtn)

        NSLayoutConstraint.activate([
            t.leadingAnchor.constraint(equalTo: row.leadingAnchor, constant: 16),
            t.centerYAnchor.constraint(equalTo: row.centerYAnchor),

            openBtn.trailingAnchor.constraint(equalTo: row.trailingAnchor, constant: -14),
            openBtn.centerYAnchor.constraint(equalTo: row.centerYAnchor),

            badge.trailingAnchor.constraint(equalTo: openBtn.leadingAnchor, constant: -10),
            badge.centerYAnchor.constraint(equalTo: row.centerYAnchor)
        ])
        return row
    }

    func refreshStates() {
        let settings = AppSettings.shared
        launchSwitch.state = settings.launchAtLogin ? .on : .off
        showMainSwitch.state = settings.showMainWindowOnLaunch ? .on : .off
        showMainSwitch.isEnabled = settings.launchAtLogin
        showMenuBarSwitch.state = settings.showMenuBarIcon ? .on : .off

        shortcutRecorder.setCombo(HotKeyManager.shared.currentCombo)
        refreshDefaultButtonState()

        let hasSR = ScreenCaptureEngine.hasScreenRecordingPermission()
        screenPermBadge.stringValue = hasSR ? "已授权" : "未授权"
        screenPermBadge.textColor = hasSR ? weChatGreen : NSColor(calibratedRed: 0.90, green: 0.30, blue: 0.30, alpha: 1.0)
    }

    private func refreshDefaultButtonState() {
        let isWeChat = (HotKeyManager.shared.currentCombo?.isWeChatDefault == true)
        defaultShortcutBtn.isEnabled = !isWeChat
        defaultShortcutBtn.title = isWeChat ? "已设 ⌃⌘A" : "设为 ⌃⌘A"
    }

    // MARK: - Actions

    @objc private func captureNowTapped() {
        orderOut(nil)
        DispatchQueue.main.asyncAfter(deadline: .now() + 0.12) { [weak self] in
            self?.onStartCapture?()
        }
    }

    @objc private func launchAtLoginToggled(_ sender: NSSwitch) {
        let desired = (sender.state == .on)
        let (ok, msg) = AppSettings.shared.setLaunchAtLogin(desired)
        if !ok {
            sender.state = desired ? .off : .on
        }
        showMainSwitch.isEnabled = (sender.state == .on)
        if let msg = msg {
            ToastHUD.show(msg, duration: 2.6)
        } else {
            ToastHUD.show(desired ? "已开启开机自动启动" : "已关闭开机自动启动")
        }
    }

    @objc private func showMainWindowToggled(_ sender: NSSwitch) {
        let desired = (sender.state == .on)
        AppSettings.shared.showMainWindowOnLaunch = desired
        ToastHUD.show(desired ? "开机自启时将展示主界面" : "开机自启时将静默后台运行")
    }

    @objc private func showMenuBarToggled(_ sender: NSSwitch) {
        let desired = (sender.state == .on)
        AppSettings.shared.showMenuBarIcon = desired
        if !desired {
            ToastHUD.show("已隐藏菜单栏图标，随时可在「应用程序」点击 WeSnap 打开设置", duration: 2.6)
        } else {
            ToastHUD.show("已在菜单栏显示 WeSnap 图标")
        }
    }

    @objc private func setWeChatDefaultTapped() {
        if HotKeyManager.shared.setWeChatShortcut() {
            shortcutRecorder.setCombo(.weChatDefault)
            refreshDefaultButtonState()
            ToastHUD.show("已设为 ⌃⌘A（微信同款）")
        } else {
            ToastHUD.show("⌃⌘A 已被其他应用占用（如微信），请先在微信中修改或录制其他快捷键", duration: 2.8)
        }
    }

    @objc private func openScreenRecordingPrefs() {
        if let url = URL(string: "x-apple.systempreferences:com.apple.preference.security?Privacy_ScreenCapture") {
            NSWorkspace.shared.open(url)
        }
    }


    func windowDidResignKey(_ notification: Notification) {
        shortcutRecorder.stopRecording(restorePrevious: true)
    }

    func windowWillClose(_ notification: Notification) {
        shortcutRecorder.stopRecording(restorePrevious: true)
    }
}
