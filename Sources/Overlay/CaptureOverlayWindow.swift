import Cocoa
import Carbon.HIToolbox

final class CaptureOverlayWindow: NSPanel {
    private let captureView: CaptureOverlayView
    var onDismiss: (() -> Void)?
    var onOpenPreferences: (() -> Void)? {
        get { captureView.onOpenPreferences }
        set { captureView.onOpenPreferences = newValue }
    }

    init(captured: CapturedScreen) {
        self.captureView = CaptureOverlayView(captured: captured)
        super.init(
            contentRect: captured.screenFrame,
            styleMask: [.borderless, .nonactivatingPanel],
            backing: .buffered,
            defer: false
        )

        self.level = .screenSaver
        self.isOpaque = true
        self.backgroundColor = .clear
        self.hasShadow = false
        self.collectionBehavior = [.canJoinAllSpaces, .fullScreenAuxiliary, .stationary]
        self.acceptsMouseMovedEvents = true
        self.isReleasedWhenClosed = false

        captureView.frame = NSRect(origin: .zero, size: captured.screenFrame.size)
        captureView.onFinish = { [weak self] in
            self?.dismissOverlay()
        }
        self.contentView = captureView
    }

    override var canBecomeKey: Bool { true }
    override var canBecomeMain: Bool { true }

    func present() {
        setFrame(captureView.captured.screenFrame, display: true)
        captureView.syncInitialMousePosition()
        captureView.startFullScreenBackgroundOCRIfNeeded()
        NSApp.activate(ignoringOtherApps: true)
        makeKeyAndOrderFront(nil)
        makeFirstResponder(captureView)
        NSCursor.crosshair.set()
    }

    override func cancelOperation(_ sender: Any?) {
        captureView.cancelOperation(sender)
    }

    override func performKeyEquivalent(with event: NSEvent) -> Bool {
        let modifiers = event.modifierFlags.intersection([.command, .control, .option, .shift])
        let isZKey = event.charactersIgnoringModifiers?.lowercased() == "z" || event.keyCode == UInt16(kVK_ANSI_Z)
        if isZKey, captureView.shouldInterceptUndoShortcut(for: firstResponder) {
            if modifiers == [.command] {
                captureView.handleUndoShortcut()
                return true
            }
            if modifiers == [.command, .shift] {
                captureView.handleRedoShortcut()
                return true
            }
        }
        return super.performKeyEquivalent(with: event)
    }

    @objc func undo(_ sender: Any?) {
        captureView.handleUndoShortcut()
    }

    @objc func redo(_ sender: Any?) {
        captureView.handleRedoShortcut()
    }

    func dismissOverlay() {
        let finishCallback = onDismiss
        onDismiss = nil
        captureView.onFinish = nil
        captureView.onOpenPreferences = nil
        captureView.releaseHeavyResources()
        NSCursor.arrow.set()
        orderOut(nil)
        contentView = nil
        close()
        finishCallback?()
    }
}
