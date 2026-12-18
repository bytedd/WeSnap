import Carbon
import Cocoa

final class AppDelegate: NSObject, NSApplicationDelegate {
    private var statusItem: NSStatusItem?
    private var shortcutInfoItem: NSMenuItem?
    private var overlayWindow: CaptureOverlayWindow?
    private var isCapturing = false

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
        NotificationCenter.default.removeObserver(self)
        NSWorkspace.shared.notificationCenter.removeObserver(self)
        HotKeyManager.shared.unregister()
        overlayWindow?.dismissOverlay()
        overlayWindow = nil
        PinnedWindow.closeAll()
        OCRResultPanel.closeAll()
        PreferencesWindow.closeIfOpen()
    }

    @objc private func handleEnvironmentInvalidation() {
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

    /// Standard macOS application menu providing ONLY Command+Q quit when main window is active.
    private func setupMainMenu() {
        let mainMenu = NSMenu()
        let appMenuItem = NSMenuItem()
        mainMenu.addItem(appMenuItem)

        let appMenu = NSMenu(title: "WeSnap")
        let quitItem = NSMenuItem(title: "退出 WeSnap", action: #selector(quitApp), keyEquivalent: "q")
        quitItem.target = self
        appMenu.addItem(quitItem)
        appMenuItem.submenu = appMenu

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

        Task {
            do {
                let captured = try await ScreenCaptureEngine.shared.captureActiveDisplay()
                await MainActor.run {
                    self.isCapturing = false
                    guard self.overlayWindow == nil else { return }
                    let win = CaptureOverlayWindow(captured: captured)
                    win.onDismiss = { [weak self] in
                        self?.overlayWindow = nil
                    }
                    self.overlayWindow = win
                    win.present()
                }
            } catch {
                await MainActor.run {
                    self.isCapturing = false
                    self.showPermissionAlert(message: error.localizedDescription)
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
