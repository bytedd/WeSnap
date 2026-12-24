import Carbon
import Cocoa
import QuartzCore

/// Custom animated pill toggle view embedded in the macOS menu bar dropdown.
/// Uses Core Animation spring physics so the thumb slide and track tint animate smoothly
/// at 60/120Hz even inside `NSMenu`'s `.eventTracking` run loop mode.
final class MenuBarWatermarkToggleView: NSView {
    private(set) var isOn: Bool = false
    var onToggle: ((Bool) -> Void)?

    private let highlightLayer = CALayer()
    private let iconView = NSImageView()
    private let titleLabel = NSTextField(labelWithString: "开启水印")
    private let trackLayer = CALayer()
    private let thumbLayer = CALayer()
    private var trackingAreaRef: NSTrackingArea?
    private var isHovered = false

    private let trackWidth: CGFloat = 34
    private let trackHeight: CGFloat = 19
    private let thumbDiameter: CGFloat = 15

    override init(frame frameRect: NSRect) {
        super.init(frame: frameRect)
        wantsLayer = true
        setupSubviews()
    }

    required init?(coder: NSCoder) { fatalError() }

    private func setupSubviews() {
        highlightLayer.cornerRadius = 5
        highlightLayer.backgroundColor = NSColor.clear.cgColor
        layer?.addSublayer(highlightLayer)

        iconView.wantsLayer = true
        iconView.imageScaling = .scaleProportionallyDown
        addSubview(iconView)

        titleLabel.font = NSFont.menuFont(ofSize: 13.5)
        titleLabel.textColor = .labelColor
        titleLabel.isBezeled = false
        titleLabel.drawsBackground = false
        titleLabel.isEditable = false
        titleLabel.isSelectable = false
        addSubview(titleLabel)

        trackLayer.cornerRadius = trackHeight * 0.5
        trackLayer.borderWidth = 0.5
        trackLayer.borderColor = NSColor(calibratedWhite: 0.0, alpha: 0.08).cgColor
        layer?.addSublayer(trackLayer)

        thumbLayer.cornerRadius = thumbDiameter * 0.5
        thumbLayer.backgroundColor = NSColor.white.cgColor
        thumbLayer.shadowColor = NSColor.black.cgColor
        thumbLayer.shadowOpacity = 0.22
        thumbLayer.shadowRadius = 1.8
        thumbLayer.shadowOffset = CGSize(width: 0, height: -0.8)
        trackLayer.addSublayer(thumbLayer)

        layoutSublayersAndViews(animated: false)
        applyVisualState(animated: false)
    }

    override func layout() {
        super.layout()
        layoutSublayersAndViews(animated: false)
    }

    private func layoutSublayersAndViews(animated: Bool) {
        CATransaction.begin()
        CATransaction.setDisableActions(!animated)
        highlightLayer.frame = bounds.insetBy(dx: 5, dy: 2)

        let iconSize: CGFloat = 15
        iconView.frame = NSRect(x: 14, y: round((bounds.height - iconSize) * 0.5), width: iconSize, height: iconSize)

        let trackX = bounds.width - trackWidth - 14
        let trackY = round((bounds.height - trackHeight) * 0.5)
        trackLayer.frame = CGRect(x: trackX, y: trackY, width: trackWidth, height: trackHeight)

        let labelX = iconView.frame.maxX + 7
        let labelH: CGFloat = 18
        titleLabel.frame = NSRect(x: labelX, y: round((bounds.height - labelH) * 0.5), width: max(60, trackX - labelX - 8), height: labelH)

        let inset = (trackHeight - thumbDiameter) * 0.5
        let thumbX = isOn ? (trackWidth - thumbDiameter - inset) : inset
        thumbLayer.frame = CGRect(x: thumbX, y: inset, width: thumbDiameter, height: thumbDiameter)
        CATransaction.commit()
    }

    func setOn(_ on: Bool, animated: Bool) {
        let changed = (isOn != on)
        isOn = on
        applyVisualState(animated: animated && changed)
    }

    private func applyVisualState(animated: Bool) {
        let targetTrackColor = isOn
            ? WeSnapTheme.green.cgColor
            : NSColor(calibratedWhite: 0.72, alpha: 0.55).cgColor
        let inset = (trackHeight - thumbDiameter) * 0.5
        let targetThumbX = isOn ? (trackWidth - thumbDiameter - inset) : inset
        let targetCenterX = targetThumbX + thumbDiameter * 0.5

        if animated {
            let colorAnim = CABasicAnimation(keyPath: "backgroundColor")
            colorAnim.fromValue = trackLayer.presentation()?.backgroundColor ?? trackLayer.backgroundColor
            colorAnim.toValue = targetTrackColor
            colorAnim.duration = 0.22
            colorAnim.timingFunction = CAMediaTimingFunction(name: .easeInEaseOut)
            trackLayer.add(colorAnim, forKey: "trackColor")

            let slideAnim = CASpringAnimation(keyPath: "position.x")
            slideAnim.fromValue = thumbLayer.presentation()?.position.x ?? thumbLayer.position.x
            slideAnim.toValue = targetCenterX
            slideAnim.mass = 0.85
            slideAnim.stiffness = 380
            slideAnim.damping = 24
            slideAnim.duration = slideAnim.settlingDuration
            thumbLayer.add(slideAnim, forKey: "thumbSlide")

            let pulseAnim = CAKeyframeAnimation(keyPath: "transform.scale")
            pulseAnim.values = [1.0, 1.18, 0.96, 1.0]
            pulseAnim.keyTimes = [0, 0.35, 0.72, 1.0]
            pulseAnim.duration = 0.26
            iconView.layer?.add(pulseAnim, forKey: "iconPulse")
        }

        CATransaction.begin()
        CATransaction.setDisableActions(true)
        trackLayer.backgroundColor = targetTrackColor
        thumbLayer.frame = CGRect(x: targetThumbX, y: inset, width: thumbDiameter, height: thumbDiameter)
        CATransaction.commit()

        let symbolName = isOn ? "seal.fill" : "seal"
        if let img = NSImage(systemSymbolName: symbolName, accessibilityDescription: "水印开关") {
            iconView.image = img.withSymbolConfiguration(.init(pointSize: 13.5, weight: .medium))
        }
        iconView.contentTintColor = isOn ? WeSnapTheme.green : .secondaryLabelColor
        titleLabel.stringValue = isOn ? "水印已开启" : "开启水印"
    }

    override func updateTrackingAreas() {
        super.updateTrackingAreas()
        if let existing = trackingAreaRef { removeTrackingArea(existing) }
        let area = NSTrackingArea(rect: bounds, options: [.mouseEnteredAndExited, .activeAlways, .inVisibleRect], owner: self, userInfo: nil)
        addTrackingArea(area)
        trackingAreaRef = area
    }

    override func mouseEntered(with event: NSEvent) {
        isHovered = true
        CATransaction.begin()
        CATransaction.setDisableActions(true)
        highlightLayer.backgroundColor = NSColor.selectedContentBackgroundColor.withAlphaComponent(0.14).cgColor
        CATransaction.commit()
    }

    override func mouseExited(with event: NSEvent) {
        isHovered = false
        CATransaction.begin()
        CATransaction.setDisableActions(true)
        highlightLayer.backgroundColor = NSColor.clear.cgColor
        CATransaction.commit()
    }

    override func mouseUp(with event: NSEvent) {
        let pt = convert(event.locationInWindow, from: nil)
        guard bounds.contains(pt) else { return }
        let next = !isOn
        setOn(next, animated: true)
        onToggle?(next)
    }
}

/// Pure state policy that remembers the user's granular per-format watermark selection
/// when toggling the global menu bar watermark switch OFF and back ON.
struct WatermarkTogglePolicy {
    private(set) var savedFormatMask: (screenshot: Bool, gif: Bool, video: Bool)?

    mutating func applyToggle(enabled: Bool, to config: inout WatermarkConfig) {
        if !enabled {
            if config.isAnyEnabled {
                savedFormatMask = (config.enabledForScreenshot, config.enabledForGIF, config.enabledForVideo)
            }
            config.enabledForScreenshot = false
            config.enabledForGIF = false
            config.enabledForVideo = false
        } else if let saved = savedFormatMask,
                  saved.screenshot || saved.gif || saved.video {
            config.enabledForScreenshot = saved.screenshot
            config.enabledForGIF = saved.gif
            config.enabledForVideo = saved.video
        } else {
            config.enabledForScreenshot = true
            config.enabledForGIF = true
            config.enabledForVideo = true
        }
    }
}

@MainActor
final class AppDelegate: NSObject, NSApplicationDelegate, NSMenuDelegate {
    private var statusItem: NSStatusItem?
    private var shortcutInfoItem: NSMenuItem?
    private var watermarkToggleView: MenuBarWatermarkToggleView?
    private var overlayWindow: CaptureOverlayWindow?
    private var captureTask: Task<Void, Never>?
    private var isCapturing = false
    private var captureRequestID = UUID()
    private var watermarkTogglePolicy = WatermarkTogglePolicy()

    func applicationDidFinishLaunching(_ notification: Notification) {
        setupMainMenu()
        AppSettings.shared.onMenuBarVisibilityChanged = { [weak self] visible in
            self?.setMenuBarVisible(visible)
        }
        setMenuBarVisible(AppSettings.shared.showMenuBarIcon)

        HotKeyManager.shared.onTrigger = { [weak self] in
            self?.startScreenshot()
        }
        HotKeyManager.shared.onComboChanged = { [weak self] combo in
            let text = combo?.displayString ?? "未设置"
            self?.shortcutInfoItem?.title = "快捷键：\(text)（点击设置...）"
        }
        HotKeyManager.shared.registerSavedIfPresent()

        // macOS system-level resilience: dismiss any active frozen capture overlay if display topology
        // changes (external monitor plugged/unplugged, resolution change) or system goes to sleep.
        NotificationCenter.default.addObserver(
            self,
            selector: #selector(handleEnvironmentInvalidation),
            name: NSApplication.didChangeScreenParametersNotification,
            object: nil
        )
        NSWorkspace.shared.notificationCenter.addObserver(
            self,
            selector: #selector(handleEnvironmentInvalidation),
            name: NSWorkspace.willSleepNotification,
            object: nil
        )

        if !ScreenCaptureEngine.hasScreenRecordingPermission() {
            ScreenCaptureEngine.requestScreenRecordingPermission()
        }

        let launchedAtLogin = isLaunchedAsLoginItem()
        if launchedAtLogin {
            if AppSettings.shared.showMainWindowOnLaunch {
                openPreferences()
            }
        } else {
            // Manual launch (from /Applications or Spotlight): open Settings when menu bar icon is hidden
            // or when "show main window on launch" is enabled so the user always gets a clear entry point.
            if !AppSettings.shared.showMenuBarIcon || AppSettings.shared.showMainWindowOnLaunch {
                openPreferences()
            } else {
                let sc = HotKeyManager.shared.currentCombo?.displayString ?? "未设置"
                ToastHUD.show("WeSnap 已启动 · 快捷键 \(sc)", duration: 2.2)
            }
        }
    }

    /// Triggered when the user clicks WeSnap.app in /Applications, Finder, or Spotlight while it is already running in the background.
    func applicationShouldHandleReopen(_ sender: NSApplication, hasVisibleWindows flag: Bool) -> Bool {
        openPreferences()
        return true
    }

    func applicationWillTerminate(_ notification: Notification) {
        captureTask?.cancel()
        captureTask = nil
        isCapturing = false
        ImageExportHelper.flushPendingClipboardIfNeeded()
        NotificationCenter.default.removeObserver(self)
        NSWorkspace.shared.notificationCenter.removeObserver(self)
        ScreenRecordingController.stopIfActive()
        overlayWindow?.dismissOverlay()
        overlayWindow = nil
        PinnedWindow.closeAll()
        OCRResultPanel.closeAll()
        PreferencesWindow.closeIfOpen()
        HotKeyManager.shared.shutdown()
    }

    @objc private func handleEnvironmentInvalidation() {
        captureRequestID = UUID()
        captureTask?.cancel()
        captureTask = nil
        isCapturing = false
        ScreenRecordingController.finishIfActive()
        if let overlay = overlayWindow {
            overlay.dismissOverlay()
            overlayWindow = nil
        }
    }

    private func isLaunchedAsLoginItem() -> Bool {
        guard let event = NSAppleEventManager.shared().currentAppleEvent,
              event.eventID == kAEOpenApplication,
              let prop = event.paramDescriptor(forKeyword: keyAEPropData) else {
            return false
        }
        return prop.enumCodeValue == keyAELaunchedAsLogInItem
    }

    private func setMenuBarVisible(_ visible: Bool) {
        if visible {
            if statusItem == nil {
                setupMenuBar()
            }
        } else if let existing = statusItem {
            NSStatusBar.system.removeStatusItem(existing)
            statusItem = nil
            shortcutInfoItem = nil
            watermarkToggleView = nil
        }
    }

    private func setupMenuBar() {
        let item = NSStatusBar.system.statusItem(withLength: NSStatusItem.squareLength)
        if let button = item.button {
            if let img = NSImage(systemSymbolName: "scissors", accessibilityDescription: "WeSnap") {
                img.isTemplate = true
                button.image = img
            } else {
                button.title = "✂"
            }
            button.toolTip = "WeSnap 截图工具"
        }

        let menu = NSMenu()
        menu.delegate = self

        let captureItem = NSMenuItem(title: "立即截图", action: #selector(startScreenshot), keyEquivalent: "")
        captureItem.target = self
        menu.addItem(captureItem)

        let mainWindowItem = NSMenuItem(title: "展开主界面", action: #selector(openPreferences), keyEquivalent: "")
        mainWindowItem.target = self
        menu.addItem(mainWindowItem)

        let scLabel = HotKeyManager.shared.currentCombo?.displayString ?? "未设置"
        let scItem = NSMenuItem(
            title: "快捷键：\(scLabel)（点击设置...）",
            action: #selector(openPreferences),
            keyEquivalent: ""
        )
        scItem.target = self
        menu.addItem(scItem)
        self.shortcutInfoItem = scItem

        menu.addItem(NSMenuItem.separator())

        let wmMenuItem = NSMenuItem()
        let wmToggleView = MenuBarWatermarkToggleView(frame: NSRect(x: 0, y: 0, width: 224, height: 30))
        wmToggleView.setOn(AppSettings.shared.watermarkConfig.isAnyEnabled, animated: false)
        wmToggleView.onToggle = { [weak self] enabled in
            guard let self = self else { return }
            var cfg = AppSettings.shared.watermarkConfig
            self.watermarkTogglePolicy.applyToggle(enabled: enabled, to: &cfg)
            AppSettings.shared.watermarkConfig = cfg
        }
        wmMenuItem.view = wmToggleView
        menu.addItem(wmMenuItem)
        self.watermarkToggleView = wmToggleView

        menu.addItem(NSMenuItem.separator())

        let srItem = NSMenuItem(title: "屏幕录制权限设置...", action: #selector(openScreenRecordingPrefs), keyEquivalent: "")
        srItem.target = self
        menu.addItem(srItem)

        menu.addItem(NSMenuItem.separator())

        let quitItem = NSMenuItem(title: "退出", action: #selector(quitApp), keyEquivalent: "q")
        quitItem.target = self
        menu.addItem(quitItem)

        item.menu = menu
        self.statusItem = item
    }

    func menuWillOpen(_ menu: NSMenu) {
        watermarkToggleView?.setOn(AppSettings.shared.watermarkConfig.isAnyEnabled, animated: false)
    }

    /// Standard macOS application menu providing Command+Q quit and standard responder-chain Edit
    /// actions (Cut/Copy/Paste/Select All) so NSTextView / NSTextField editing works natively.
    private func setupMainMenu() {
        let mainMenu = NSMenu()
        let appMenuItem = NSMenuItem()
        mainMenu.addItem(appMenuItem)

        let appMenu = NSMenu(title: "WeSnap")
        let quitItem = NSMenuItem(title: "退出 WeSnap", action: #selector(quitApp), keyEquivalent: "q")
        quitItem.target = self
        appMenu.addItem(quitItem)
        appMenuItem.submenu = appMenu

        let editMenuItem = NSMenuItem()
        mainMenu.addItem(editMenuItem)
        let editMenu = NSMenu(title: "编辑")
        editMenu.addItem(withTitle: "剪切", action: #selector(NSText.cut(_:)), keyEquivalent: "x")
        editMenu.addItem(withTitle: "拷贝", action: #selector(NSText.copy(_:)), keyEquivalent: "c")
        editMenu.addItem(withTitle: "粘贴", action: #selector(NSText.paste(_:)), keyEquivalent: "v")
        editMenu.addItem(withTitle: "全选", action: #selector(NSText.selectAll(_:)), keyEquivalent: "a")
        editMenuItem.submenu = editMenu

        NSApp.mainMenu = mainMenu
    }

    @objc func openPreferences() {
        PreferencesWindow.show { [weak self] in
            self?.startScreenshot()
        }
    }

    @objc func startScreenshot() {
        guard overlayWindow == nil, !isCapturing else {
            return
        }
        isCapturing = true
        captureRequestID = UUID()
        let requestID = captureRequestID
        captureTask?.cancel()
        captureTask = Task {
            do {
                let captured = try await ScreenCaptureEngine.shared.captureActiveDisplay()
                if Task.isCancelled {
                    await MainActor.run {
                        guard self.captureRequestID == requestID else { return }
                        self.isCapturing = false
                        self.captureTask = nil
                    }
                    return
                }
                await MainActor.run {
                    guard self.captureRequestID == requestID else { return }
                    self.isCapturing = false
                    self.captureTask = nil
                    guard self.overlayWindow == nil else { return }
                    let win = CaptureOverlayWindow(captured: captured)
                    win.onDismiss = { [weak self] in
                        self?.overlayWindow = nil
                    }
                    win.onOpenPreferences = { [weak self] in
                        self?.openPreferences()
                    }
                    self.overlayWindow = win
                    win.present()
                }
            } catch {
                await MainActor.run {
                    guard self.captureRequestID == requestID, !Task.isCancelled else { return }
                    self.isCapturing = false
                    self.captureTask = nil
                    if case ScreenCaptureError.permissionDenied = error {
                        self.showPermissionAlert(message: error.localizedDescription)
                    } else {
                        ToastHUD.show(error.localizedDescription, duration: 2.6)
                    }
                }
            }
        }
    }

    @objc private func openScreenRecordingPrefs() {
        if let url = URL(string: "x-apple.systempreferences:com.apple.preference.security?Privacy_ScreenCapture") {
            NSWorkspace.shared.open(url)
        }
    }

    private func showPermissionAlert(message: String) {
        let alert = NSAlert()
        alert.messageText = "需要系统权限"
        alert.informativeText = message
        alert.alertStyle = .informational
        alert.addButton(withTitle: "打开系统设置")
        alert.addButton(withTitle: "取消")
        NSApp.activate(ignoringOtherApps: true)
        if alert.runModal() == .alertFirstButtonReturn {
            openScreenRecordingPrefs()
        }
    }

    @objc private func quitApp() {
        NSApp.terminate(nil)
    }
}
