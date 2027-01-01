import Carbon
import Cocoa
import SwiftUI

/// Pure state policy that remembers the user's granular per-format watermark selection
/// when toggling the global menu bar watermark switch OFF and back ON.
struct WatermarkTogglePolicy {
    private(set) var savedFormatMask: (screenshot: Bool, gif: Bool, video: Bool)?

    init(savedFormatMask: (screenshot: Bool, gif: Bool, video: Bool)? = nil) {
        self.savedFormatMask = savedFormatMask
    }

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
final class AppDelegate: NSObject, NSApplicationDelegate, NSPopoverDelegate {
    private var statusItem: NSStatusItem?
    private var statusPopover: NSPopover?
    private var popoverOutsideClickMonitor: Any?
    private let menuPanelModel = MenuBarPanelModel()
    private var overlayWindow: CaptureOverlayWindow?
    private var captureTask: Task<Void, Never>?
    private var isCapturing = false
    private var captureRequestID = UUID()

    func applicationDidFinishLaunching(_ notification: Notification) {
        setupMainMenu()
        NotificationCenter.default.addObserver(
            self, selector: #selector(statusWatermarkConfigDidChange),
            name: AppSettings.watermarkConfigDidChangeNotification, object: nil
        )
        NotificationCenter.default.addObserver(
            self, selector: #selector(statusCaptureCompletionDidChange),
            name: AppSettings.captureCompletionDidChangeNotification, object: nil
        )
        NotificationCenter.default.addObserver(
            self, selector: #selector(statusWatermarkConfigDidChange),
            name: AppSettings.recordingAudioDidChangeNotification, object: nil
        )
        AppSettings.shared.onMenuBarVisibilityChanged = { [weak self] visible in
            self?.setMenuBarVisible(visible)
        }
        setMenuBarVisible(AppSettings.shared.showMenuBarIcon)

        HotKeyManager.shared.onTrigger = { [weak self] in
            self?.startScreenshot()
        }
        HotKeyManager.shared.onComboChanged = { [weak self] _ in
            self?.menuPanelModel.refresh()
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
            }
        }
    }

    /// Triggered when the user clicks WeSnap.app in /Applications, Finder, or Spotlight while it is already running in the background.
    func applicationShouldHandleReopen(_ sender: NSApplication, hasVisibleWindows flag: Bool) -> Bool {
        openPreferences()
        return true
    }

    /// Quitting during an active recording or while a recording is being saved/exported
    /// must not silently discard the session. Let the user finish or cancel it first.
    func applicationShouldTerminate(_ sender: NSApplication) -> NSApplication.TerminateReply {
        guard ScreenRecordingController.isRecording else { return .terminateNow }
        let alert = NSAlert()
        alert.messageText = "正在录制或处理录制文件"
        alert.informativeText = "请先在录制控制栏点击“停止并保存”，完成导出，或点击“取消”后再退出 WeSnap。"
        alert.alertStyle = .informational
        alert.addButton(withTitle: "好")
        alert.window.level = NSWindow.Level(rawValue: NSWindow.Level.floating.rawValue + 2)
        NSApp.activate(ignoringOtherApps: true)
        alert.runModal()
        return .terminateCancel
    }

    func applicationWillTerminate(_ notification: Notification) {
        captureTask?.cancel()
        captureTask = nil
        isCapturing = false
        removePopoverOutsideClickMonitor()
        ImageExportHelper.flushPendingClipboardIfNeeded()
        NotificationCenter.default.removeObserver(self)
        NSWorkspace.shared.notificationCenter.removeObserver(self)
        ScreenRecordingController.stopIfActive()
        overlayWindow?.dismissOverlay()
        overlayWindow = nil
        PinnedWindow.closeAll()
        OCRResultPanel.closeAll()
        statusPopover?.close()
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
            removePopoverOutsideClickMonitor()
            statusPopover?.close()
            statusPopover = nil
            NSStatusBar.system.removeStatusItem(existing)
            statusItem = nil
        }
    }

    private func setupMenuBar() {
        let item = NSStatusBar.system.statusItem(withLength: NSStatusItem.squareLength)
        if let button = item.button {
            if let image = NSImage(systemSymbolName: "scissors", accessibilityDescription: "WeSnap") {
                image.isTemplate = true
                button.image = image
            } else {
                button.title = "✂"
            }
            button.toolTip = "WeSnap 截图工具"
            button.target = self
            button.action = #selector(toggleStatusPanel)
            _ = button.sendAction(on: [.leftMouseUp, .rightMouseUp])
        }

        menuPanelModel.onCapture = { [weak self] in
            self?.statusPopover?.close()
            self?.startScreenshot()
        }
        menuPanelModel.onOpenPreferences = { [weak self] in
            self?.statusPopover?.close()
            self?.openPreferences()
        }
        menuPanelModel.onOpenPermissions = { [weak self] in
            self?.statusPopover?.close()
            self?.openScreenRecordingPrefs()
        }
        menuPanelModel.onQuit = { [weak self] in
            self?.statusPopover?.close()
            self?.quitApp()
        }

        let host = NSHostingController(rootView: MenuBarPanelView(model: menuPanelModel))
        let popover = NSPopover()
        popover.appearance = WeSnapTheme.lightAppearance
        popover.behavior = .transient
        popover.delegate = self
        popover.contentViewController = host
        // SwiftUI fixed-size panel owns its ideal height; the popover remains
        // a native status-item anchor, not a custom floating menu window.
        statusPopover = popover
        statusItem = item
    }

    @objc nonisolated private func statusWatermarkConfigDidChange() {
        Task { @MainActor [weak self] in self?.menuPanelModel.refresh() }
    }

    @objc nonisolated private func statusCaptureCompletionDidChange() {
        Task { @MainActor [weak self] in self?.menuPanelModel.refreshCaptureCompletion() }
    }

    @objc private func toggleStatusPanel() {
        guard let button = statusItem?.button, let popover = statusPopover else { return }
        if popover.isShown {
            popover.close()
            return
        }
        menuPanelModel.refresh()
        if let view = popover.contentViewController?.view {
            view.layoutSubtreeIfNeeded()
            let size = view.fittingSize
            popover.contentSize = NSSize(width: 254, height: size.height > 0 ? size.height : 278)
        }
        popover.show(relativeTo: button.bounds, of: button, preferredEdge: .minY)
        popover.contentViewController?.view.window?.makeKey()
        installPopoverOutsideClickMonitor()
    }

    private func installPopoverOutsideClickMonitor() {
        removePopoverOutsideClickMonitor()
        popoverOutsideClickMonitor = NSEvent.addGlobalMonitorForEvents(matching: [.leftMouseDown, .rightMouseDown]) { [weak self] _ in
            Task { @MainActor [weak self] in
                guard let self, let popover = self.statusPopover, popover.isShown else { return }
                popover.close()
            }
        }
    }

    private func removePopoverOutsideClickMonitor() {
        if let monitor = popoverOutsideClickMonitor {
            NSEvent.removeMonitor(monitor)
            popoverOutsideClickMonitor = nil
        }
    }

    func popoverDidClose(_ notification: Notification) {
        removePopoverOutsideClickMonitor()
    }

    /// Standard macOS application menu providing Command+Q quit and standard responder-chain Edit
    /// actions (Cut/Copy/Paste/Select All) so NSTextView / NSTextField editing works natively.
    private func setupMainMenu() {
        NSApp.mainMenu = Self.makeMainMenu()
    }

    static func makeMainMenu() -> NSMenu {
        let mainMenu = NSMenu()
        let appMenuItem = NSMenuItem()
        mainMenu.addItem(appMenuItem)

        let appMenu = NSMenu(title: "WeSnap")
        let quitItem = NSMenuItem(
            title: "退出 WeSnap",
            action: #selector(NSApplication.terminate(_:)),
            keyEquivalent: "q"
        )
        quitItem.target = nil
        appMenu.addItem(quitItem)
        appMenuItem.submenu = appMenu

        let fileMenuItem = NSMenuItem(title: "窗口", action: nil, keyEquivalent: "")
        mainMenu.addItem(fileMenuItem)
        let fileMenu = NSMenu(title: "窗口")
        fileMenu.addItem(withTitle: "关闭窗口", action: #selector(NSWindow.performClose(_:)), keyEquivalent: "w")
        fileMenuItem.submenu = fileMenu

        let editMenuItem = NSMenuItem(title: "编辑", action: nil, keyEquivalent: "")
        mainMenu.addItem(editMenuItem)
        let editMenu = NSMenu(title: "编辑")
        let undoItem = NSMenuItem(title: "撤销", action: NSSelectorFromString("undo:"), keyEquivalent: "z")
        undoItem.keyEquivalentModifierMask = [.command]
        editMenu.addItem(undoItem)
        let redoItem = NSMenuItem(title: "重做", action: NSSelectorFromString("redo:"), keyEquivalent: "z")
        redoItem.keyEquivalentModifierMask = [.command, .shift]
        editMenu.addItem(redoItem)
        editMenu.addItem(.separator())
        editMenu.addItem(withTitle: "剪切", action: #selector(NSText.cut(_:)), keyEquivalent: "x")
        editMenu.addItem(withTitle: "拷贝", action: #selector(NSText.copy(_:)), keyEquivalent: "c")
        editMenu.addItem(withTitle: "粘贴", action: #selector(NSText.paste(_:)), keyEquivalent: "v")
        editMenu.addItem(withTitle: "全选", action: #selector(NSText.selectAll(_:)), keyEquivalent: "a")
        editMenuItem.submenu = editMenu

        return mainMenu
    }

    @objc func openPreferences() {
        PreferencesWindow.show { [weak self] in
            self?.startScreenshot()
        }
    }

    @objc func startScreenshot() {
        statusPopover?.close()
        guard overlayWindow == nil,
              !isCapturing,
              !ScreenRecordingController.isRecording,
              NSApp.modalWindow == nil else {
            return
        }
        isCapturing = true
        captureRequestID = UUID()
        let requestID = captureRequestID
        captureTask?.cancel()
        captureTask = Task {
            do {
                let captured = try await ScreenCaptureEngine.shared.captureActiveDisplay()
                guard self.captureRequestID == requestID else { return }
                self.isCapturing = false
                self.captureTask = nil
                guard !Task.isCancelled,
                      self.overlayWindow == nil,
                      !ScreenRecordingController.isRecording,
                      NSApp.modalWindow == nil else {
                    return
                }
                let win = CaptureOverlayWindow(captured: captured)
                win.onDismiss = { [weak self] in
                    self?.overlayWindow = nil
                }
                win.onOpenPreferences = { [weak self] in
                    self?.openPreferences()
                }
                self.overlayWindow = win
                win.present()
            } catch {
                guard self.captureRequestID == requestID else { return }
                self.isCapturing = false
                self.captureTask = nil
                guard !Task.isCancelled else { return }
                if case ScreenCaptureError.permissionDenied = error {
                    self.showPermissionAlert(message: error.localizedDescription)
                } else {
                    self.showCaptureFailureAlert(message: error.localizedDescription)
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

    private func showCaptureFailureAlert(message: String) {
        let alert = NSAlert()
        alert.messageText = "截图失败"
        alert.informativeText = message
        alert.alertStyle = .warning
        alert.addButton(withTitle: "好")
        NSApp.activate(ignoringOtherApps: true)
        alert.runModal()
    }

    @objc private func quitApp() {
        NSApp.terminate(nil)
    }
}
