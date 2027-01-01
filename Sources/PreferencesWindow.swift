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
            if !existing.isVisible {
                let available = existing.requestedVisibleFrame ?? ScreenCaptureEngine.activeScreenVisibleFrame()
                existing.setContentSize(Self.contentSize(available: available))
                existing.centerWithin(available)
            }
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

    static func closeIfOpen() {
        let win = sharedWindow
        sharedWindow = nil
        win?.close()
    }

    var isShortcutRecording: Bool { settingsModel.recorder.isRecording }
    func beginShortcutRecordingForTesting() { settingsModel.recorder.startRecording() }

    init(onStartCapture: @escaping () -> Void, visibleFrame: NSRect? = nil) {
        self.onStartCapture = onStartCapture
        self.requestedVisibleFrame = visibleFrame
        let available = visibleFrame ?? ScreenCaptureEngine.activeScreenVisibleFrame()
        let size = Self.contentSize(available: available)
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

        settingsModel.onTabChanged = { [weak self] in _ = self?.makeFirstResponder(nil) }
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
        NotificationCenter.default.addObserver(
            self, selector: #selector(captureCompletionExternallyChanged),
            name: AppSettings.captureCompletionDidChangeNotification, object: nil
        )
        NotificationCenter.default.addObserver(
            self, selector: #selector(watermarkConfigExternallyChanged),
            name: AppSettings.recordingAudioDidChangeNotification, object: nil
        )
    }

    deinit { NotificationCenter.default.removeObserver(self) }

    /// Keep an explicitly supplied available frame authoritative when AppKit orders the window front.
    /// Production passes `nil` and keeps the system's default screen constraint.
    override func constrainFrameRect(_ frameRect: NSRect, to screen: NSScreen?) -> NSRect {
        guard let available = requestedVisibleFrame else {
            return super.constrainFrameRect(frameRect, to: screen)
        }
        var rect = frameRect
        rect.origin.x = max(available.minX, min(rect.minX, available.maxX - rect.width))
        rect.origin.y = max(available.minY, min(rect.minY, available.maxY - rect.height))
        return rect
    }

    private static func contentSize(available: NSRect) -> NSSize {
        let width = max(360, min(680, available.width - 32))
        // Both pages share one stable viewport; the content scrolls on small screens.
        // Resizing here on every tab change caused synchronous AppKit/SwiftUI layout work.
        let height = max(320, min(760, available.height - 60))
        return NSSize(width: width, height: height)
    }

    private func centerWithin(_ available: NSRect) {
        let size = frame.size
        setFrameOrigin(NSPoint(
            x: (available.midX - size.width / 2).rounded(),
            y: (available.midY - size.height / 2).rounded()
        ))
    }

    @objc private func appDidBecomeActive() {
        if isVisible { settingsModel.refresh() }
    }

    // AppSettings can post from any thread; move UI updates to MainActor.
    @objc nonisolated private func watermarkConfigExternallyChanged() {
        Task { @MainActor [weak self] in
            guard let self, self.isVisible else { return }
            self.mediaSettingsModel.refresh()
        }
    }

    @objc nonisolated private func captureCompletionExternallyChanged() {
        Task { @MainActor [weak self] in self?.settingsModel.refreshCaptureCompletion() }
    }

    private func captureNow() {
        settingsModel.recorder.stopRecording(restorePrevious: true)
        if NSColorPanel.sharedColorPanelExists { NSColorPanel.shared.orderOut(nil) }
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
        if Self.sharedWindow === self {
            Self.sharedWindow = nil
        }
    }
}
