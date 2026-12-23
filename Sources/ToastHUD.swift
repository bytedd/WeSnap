import Cocoa

/// Lightweight floating HUD toast matching WeSnap's unified light card theme.
@MainActor
final class ToastHUD {
    private static var currentPanel: NSPanel?
    private static var dismissWorkItem: DispatchWorkItem?

    /// Pure layout helper that anchors the toast centered near the bottom of `anchorFrame` (when present),
    /// or centered near the bottom of `visibleFrame` when no specific window is active, always clamped on-screen.
    nonisolated static func computeFrame(size: NSSize, anchorFrame: NSRect?, visibleFrame: NSRect) -> NSRect {
        let margin: CGFloat = 12
        let rawX: CGFloat
        let rawY: CGFloat
        if let anchor = anchorFrame {
            rawX = anchor.midX - size.width / 2
            rawY = anchor.minY + 22
        } else {
            rawX = visibleFrame.midX - size.width / 2
            rawY = visibleFrame.minY + 80
        }
        let clampedX = max(visibleFrame.minX + margin, min(rawX, visibleFrame.maxX - size.width - margin))
        let clampedY = max(visibleFrame.minY + margin, min(rawY, visibleFrame.maxY - size.height - margin))
        return NSRect(x: clampedX.rounded(), y: clampedY.rounded(), width: size.width, height: size.height)
    }

    @MainActor
    static func dismissImmediately() {
        dismissWorkItem?.cancel()
        dismissWorkItem = nil
        currentPanel?.orderOut(nil)
        currentPanel?.close()
        currentPanel = nil
    }

    nonisolated static func show(_ message: String, duration: TimeInterval = 1.6, in anchorWindow: NSWindow? = nil) {
        if let win = anchorWindow {
            Task { @MainActor in
                showOnMain(message, duration: duration, in: win)
            }
        } else {
            Task { @MainActor in
                showOnMain(message, duration: duration, in: nil)
            }
        }
    }

    private static func showOnMain(_ message: String, duration: TimeInterval, in anchorWindow: NSWindow?) {
        dismissWorkItem?.cancel()
        dismissWorkItem = nil
        currentPanel?.close()

        let targetWindow: NSWindow? = {
            if let explicit = anchorWindow, explicit.isVisible {
                return explicit
            }
            if let keyWin = NSApp.keyWindow,
               keyWin.isVisible,
               keyWin.level != .screenSaver,
               keyWin.frame.width >= 200,
               keyWin.frame.height >= 120 {
                return keyWin
            }
            return nil
        }()

        let visibleFrame = targetWindow?.screen?.visibleFrame ?? ScreenCaptureEngine.activeScreenVisibleFrame()

        let dot = NSView(frame: NSRect(x: 14, y: 0, width: 8, height: 8))
        dot.wantsLayer = true
        dot.layer?.backgroundColor = WeSnapTheme.green.cgColor
        dot.layer?.cornerRadius = 4

        let maxBaseW: CGFloat = targetWindow.map { max(260, min(480, $0.frame.width - 36)) } ?? 480
        let maxLabelW = min(maxBaseW - 50, max(180, visibleFrame.width - 100))

        let label = NSTextField(wrappingLabelWithString: message)
        label.font = NSFont.systemFont(ofSize: 13, weight: .medium)
        label.textColor = WeSnapTheme.textPrimary
        label.alignment = .left
        label.preferredMaxLayoutWidth = maxLabelW
        label.sizeToFit()
        let labelW = min(ceil(label.frame.width), maxLabelW)
        let labelH = ceil(label.frame.height)

        let paddingLeft: CGFloat = 30
        let paddingRight: CGFloat = 18
        let paddingY: CGFloat = 10
        let width = max(140, paddingLeft + labelW + paddingRight)
        let height = labelH + paddingY * 2

        let frame = computeFrame(
            size: NSSize(width: width, height: height),
            anchorFrame: targetWindow?.frame,
            visibleFrame: visibleFrame
        )

        let panel = NSPanel(
            contentRect: frame,
            styleMask: [.borderless, .nonactivatingPanel],
            backing: .buffered,
            defer: false
        )
        panel.level = NSWindow.Level(rawValue: NSWindow.Level.screenSaver.rawValue + 2)
        panel.backgroundColor = .clear
        panel.isOpaque = false
        panel.hasShadow = true
        panel.isReleasedWhenClosed = false
        panel.ignoresMouseEvents = true
        panel.appearance = WeSnapTheme.lightAppearance
        panel.collectionBehavior = [.canJoinAllSpaces, .fullScreenAuxiliary, .transient]

        let container = NSView(frame: NSRect(x: 0, y: 0, width: width, height: height))
        WeSnapTheme.applyFloatingCardStyle(to: container, cornerRadius: 10, withShadow: false)

        dot.frame.origin.y = ((height - 8) / 2).rounded()
        label.frame = NSRect(x: paddingLeft, y: paddingY, width: labelW, height: labelH)
        container.addSubview(dot)
        container.addSubview(label)
        panel.contentView = container

        panel.alphaValue = 0
        panel.orderFrontRegardless()
        currentPanel = panel

        NSAnimationContext.runAnimationGroup { ctx in
            ctx.duration = 0.16
            panel.animator().alphaValue = 1.0
        }

        let work = DispatchWorkItem {
            MainActor.assumeIsolated {
                guard currentPanel === panel else { return }
                NSAnimationContext.runAnimationGroup({ ctx in
                    ctx.duration = 0.25
                    panel.animator().alphaValue = 0.0
                }, completionHandler: {
                    Task { @MainActor in
                        panel.close()
                        if currentPanel === panel {
                            currentPanel = nil
                        }
                    }
                })
            }
        }
        dismissWorkItem = work
        DispatchQueue.main.asyncAfter(deadline: .now() + duration, execute: work)
    }
}
