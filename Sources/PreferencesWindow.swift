import AppKit
import SwiftUI

/// Window lifetime, native focus, and system panel bridging stay in AppKit.
/// The complete visible settings interface is hosted as one SwiftUI tree.
@MainActor
final class PreferencesWindow: NSWindow, NSWindowDelegate {
    private static var sharedWindow: PreferencesWindow?
    let settingsModel = PreferencesSettingsModel()
    var mediaSettingsModel: MediaSettingsModel { settingsModel.media }
    private let requestedVisibleFrame: NSRect?
    var onStartCapture: (() -> Void)?

    static func show(onStartCapture: @escaping () -> Void) {
        if let existing = sharedWindow {
            existing.onStartCapture = onStartCapture
            existing.settingsModel.refresh()
            if existing.isMiniaturized { existing.deminiaturize(nil) }
            NSApp.activate(ignoringOtherApps: true)
            existing.makeKeyAndOrderFront(nil)
            return
        }
        let win = PreferencesWindow(onStartCapture: onStartCapture)
        sharedWindow = win
        NSApp.activate(ignoringOtherApps: true)
        win.makeKeyAndOrderFront(nil)
    }

    static func closeIfOpen() { sharedWindow?.close() }

    var isShortcutRecording: Bool { settingsModel.recorder.isRecording }
    func beginShortcutRecordingForTesting() { settingsModel.recorder.startRecording() }

    init(onStartCapture: @escaping () -> Void, visibleFrame: NSRect? = nil) {
        self.onStartCapture = onStartCapture
        self.requestedVisibleFrame = visibleFrame
        let available = visibleFrame ?? ScreenCaptureEngine.activeScreenVisibleFrame()
        let size = Self.contentSize(tab: .general, available: available)
        super.init(
            contentRect: NSRect(x: available.midX - size.width / 2, y: available.midY - size.height / 2,
                                width: size.width, height: size.height),
            styleMask: [.titled, .closable, .miniaturizable],
            backing: .buffered,
            defer: false
        )

        title = "WeSnap 设置"
        appearance = WeSnapTheme.lightAppearance
        backgroundColor = WeSnapTheme.pageBg
        titlebarAppearsTransparent = false
        isReleasedWhenClosed = false
        delegate = self

        settingsModel.onTabChanged = { [weak self] in self?.resizeForCurrentTab() }
        settingsModel.onCapture = { [weak self] in self?.captureNow() }
        settingsModel.onQuit = { NSApp.terminate(nil) }

        let host = NSHostingView(rootView: PreferencesRootView(model: settingsModel))
        host.autoresizingMask = [.width, .height]
        host.sizingOptions = []
        host.setAccessibilityIdentifier("prefs.swiftUIRoot")
        contentView = host
        setContentSize(size)
        centerWithin(available)

        NotificationCenter.default.addObserver(
            self, selector: #selector(appDidBecomeActive),
            name: NSApplication.didBecomeActiveNotification, object: nil
        )
        NotificationCenter.default.addObserver(
            self, selector: #selector(watermarkConfigExternallyChanged),
            name: AppSettings.watermarkConfigDidChangeNotification, object: nil
        )
    }

    deinit { NotificationCenter.default.removeObserver(self) }

    private static func contentSize(tab: PreferencesTab, available: NSRect) -> NSSize {
        let width = max(360, min(680, available.width - 32))
        let desiredHeight: CGFloat = tab == .media ? 760 : 620
        let height = max(320, min(desiredHeight, available.height - 60))
        return NSSize(width: width, height: height)
    }

    private func centerWithin(_ available: NSRect) {
        let size = frame.size
        setFrameOrigin(NSPoint(
            x: (available.midX - size.width / 2).rounded(),
            y: (available.midY - size.height / 2).rounded()
        ))
    }

    private func resizeForCurrentTab() {
        let available = requestedVisibleFrame ?? screen?.visibleFrame ?? ScreenCaptureEngine.activeScreenVisibleFrame()
        let before = frame
        setContentSize(Self.contentSize(tab: settingsModel.selectedTab, available: available))
        let size = frame.size
        setFrameOrigin(NSPoint(
            x: max(available.minX, min(available.maxX - size.width, before.midX - size.width / 2)).rounded(),
            y: max(available.minY, min(available.maxY - size.height, before.maxY - size.height)).rounded()
        ))
        contentView?.layoutSubtreeIfNeeded()
    }

    @objc private func appDidBecomeActive() {
        if isVisible { settingsModel.refresh() }
    }

    // AppSettings can post from any thread; move UI updates to MainActor.
    @objc nonisolated private func watermarkConfigExternallyChanged() {
        Task { @MainActor [weak self] in self?.mediaSettingsModel.refresh() }
    }

    private func captureNow() {
        settingsModel.recorder.stopRecording(restorePrevious: true)
        orderOut(nil)
        DispatchQueue.main.asyncAfter(deadline: .now() + 0.12) { [weak self] in
            self?.onStartCapture?()
        }
    }

    func windowDidResignKey(_ notification: Notification) {
        settingsModel.recorder.stopRecording(restorePrevious: true)
    }

    func windowWillClose(_ notification: Notification) {
        settingsModel.recorder.stopRecording(restorePrevious: true)
        if NSColorPanel.sharedColorPanelExists { NSColorPanel.shared.orderOut(nil) }
    }
}
