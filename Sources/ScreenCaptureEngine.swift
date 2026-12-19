import Cocoa
import ScreenCaptureKit

struct CapturedScreen {
    let screen: NSScreen?
    let screenFrame: CGRect
    let displayID: CGDirectDisplayID
    let cgImage: CGImage
    let scaleFactor: CGFloat
    let windowRects: [CGRect] // In screen-local AppKit coordinates (origin bottom-left of this screen)

    init(screen: NSScreen, displayID: CGDirectDisplayID, cgImage: CGImage, scaleFactor: CGFloat, windowRects: [CGRect]) {
        self.screen = screen
        self.screenFrame = screen.frame
        self.displayID = displayID
        self.cgImage = cgImage
        self.scaleFactor = scaleFactor
        self.windowRects = windowRects
    }

    init(screenFrame: CGRect, displayID: CGDirectDisplayID, cgImage: CGImage, scaleFactor: CGFloat, windowRects: [CGRect]) {
        self.screen = nil
        self.screenFrame = screenFrame
        self.displayID = displayID
        self.cgImage = cgImage
        self.scaleFactor = scaleFactor
        self.windowRects = windowRects
    }
}

enum ScreenCaptureError: LocalizedError {
    case permissionDenied
    case displayNotFound
    case captureFailed(String)

    var errorDescription: String? {
        switch self {
        case .permissionDenied:
            return "未授予「屏幕录制」权限。请在「系统设置 → 隐私与安全性 → 录屏与系统录音」中勾选 WeSnap 后重试。"
        case .displayNotFound:
            return "未能找到当前显示器。"
        case .captureFailed(let msg):
            return "截屏失败：\(msg)"
        }
    }
}

final class ScreenCaptureEngine {
    static let shared = ScreenCaptureEngine()

    private init() {}

    static func hasScreenRecordingPermission() -> Bool {
        return CGPreflightScreenCaptureAccess()
    }

    static func requestScreenRecordingPermission() {
        _ = CGRequestScreenCaptureAccess()
    }

    static func displayID(for screen: NSScreen) -> CGDirectDisplayID {
        if let num = screen.deviceDescription[NSDeviceDescriptionKey("NSScreenNumber")] as? NSNumber {
            return CGDirectDisplayID(num.uint32Value)
        }
        return CGMainDisplayID()
    }

    static func activeScreen() -> NSScreen? {
        let mouseLocation = NSEvent.mouseLocation
        return NSScreen.screens.first(where: { NSMouseInRect(mouseLocation, $0.frame, false) })
            ?? NSScreen.main
            ?? NSScreen.screens.first
    }

    static func activeScreenVisibleFrame() -> NSRect {
        return activeScreen()?.visibleFrame ?? NSRect(x: 0, y: 0, width: 1440, height: 900)
    }

    static func activeScreenFrame() -> NSRect {
        return activeScreen()?.frame ?? NSRect(x: 0, y: 0, width: 1440, height: 900)
    }

    /// Captures the full active display at native Retina resolution using ScreenCaptureKit.
    /// Runs on `@MainActor` so AppKit display/cursor queries stay main-thread safe while async ScreenCaptureKit calls suspend off-main.
    @MainActor
    func captureActiveDisplay() async throws -> CapturedScreen {
        guard let screen = Self.activeScreen() else {
            throw ScreenCaptureError.displayNotFound
        }
        let targetDisplayID = Self.displayID(for: screen)
        let scale = screen.backingScaleFactor
        let windowRects = Self.visibleWindowRects(on: screen)

        let content: SCShareableContent
        do {
            content = try await SCShareableContent.excludingDesktopWindows(false, onScreenWindowsOnly: true)
        } catch {
            if !Self.hasScreenRecordingPermission() {
                throw ScreenCaptureError.permissionDenied
            }
            throw ScreenCaptureError.captureFailed(error.localizedDescription)
        }

        guard let scDisplay = content.displays.first(where: { $0.displayID == targetDisplayID }) ?? content.displays.first else {
            throw ScreenCaptureError.displayNotFound
        }

        let ownPID = ProcessInfo.processInfo.processIdentifier
        let ownWindows = content.windows.filter { $0.owningApplication?.processID == ownPID }
        let filter = SCContentFilter(display: scDisplay, excludingWindows: ownWindows)

        let config = SCStreamConfiguration()
        config.width = Int(CGFloat(scDisplay.width) * scale)
        config.height = Int(CGFloat(scDisplay.height) * scale)
        config.showsCursor = false
        config.scalesToFit = false
        config.pixelFormat = kCVPixelFormatType_32BGRA

        let cgImage = try await SCScreenshotManager.captureImage(contentFilter: filter, configuration: config)

        return CapturedScreen(
            screen: screen,
            displayID: targetDisplayID,
            cgImage: cgImage,
            scaleFactor: scale,
            windowRects: windowRects
        )
    }

    /// Returns visible on-screen window rects converted into `screen`'s local AppKit coordinates (origin bottom-left).
    static func visibleWindowRects(on screen: NSScreen) -> [CGRect] {
        guard let list = CGWindowListCopyWindowInfo([.optionOnScreenOnly, .excludeDesktopElements], kCGNullWindowID) as? [[String: Any]] else {
            return []
        }

        let primaryHeight = NSScreen.screens.first(where: { $0.frame.origin == .zero })?.frame.height
            ?? NSScreen.main?.frame.height
            ?? screen.frame.height

        let ownPID = ProcessInfo.processInfo.processIdentifier
        var results: [CGRect] = []

        for info in list {
            guard let layer = info[kCGWindowLayer as String] as? Int, layer == 0 else { continue }
            if let pid = info[kCGWindowOwnerPID as String] as? pid_t, pid == ownPID { continue }
            if let alpha = info[kCGWindowAlpha as String] as? Double, alpha <= 0.01 { continue }
            guard let boundsDict = info[kCGWindowBounds as String] as? [String: Any],
                  let cgRect = CGRect(dictionaryRepresentation: boundsDict as CFDictionary),
                  cgRect.width >= 30, cgRect.height >= 30 else {
                continue
            }

            let appKitGlobal = CGRect(
                x: cgRect.origin.x,
                y: primaryHeight - cgRect.origin.y - cgRect.height,
                width: cgRect.width,
                height: cgRect.height
            )

            let clipped = appKitGlobal.intersection(screen.frame)
            if !clipped.isNull, clipped.width >= 20, clipped.height >= 20 {
                let local = CGRect(
                    x: clipped.origin.x - screen.frame.origin.x,
                    y: clipped.origin.y - screen.frame.origin.y,
                    width: clipped.width,
                    height: clipped.height
                )
                results.append(local)
            }
        }
        return results
    }
}

/// Lightweight floating HUD toast matching WeSnap's unified light card theme.
final class ToastHUD {
    private static var currentPanel: NSPanel?
    private static var dismissWorkItem: DispatchWorkItem?

    /// Pure layout helper that anchors the toast centered near the bottom of `anchorFrame` (when present),
    /// or centered near the bottom of `visibleFrame` when no specific window is active, always clamped on-screen.
    static func computeFrame(size: NSSize, anchorFrame: NSRect?, visibleFrame: NSRect) -> NSRect {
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

    static func show(_ message: String, duration: TimeInterval = 1.6, in anchorWindow: NSWindow? = nil) {
        DispatchQueue.main.async {
            dismissWorkItem?.cancel()
            dismissWorkItem = nil
            currentPanel?.close()

            // Prefer explicit anchorWindow, otherwise automatically anchor to the active non-fullscreen window
            // (e.g. PreferencesWindow, OCRResultPanel, PinnedWindow) so toasts appear right where the user is looking.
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
            // Float above PreferencesWindow, floating panels, AND full-screen CaptureOverlayWindow (.screenSaver).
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
                guard currentPanel === panel else { return }
                NSAnimationContext.runAnimationGroup({ ctx in
                    ctx.duration = 0.25
                    panel.animator().alphaValue = 0.0
                }, completionHandler: {
                    panel.close()
                    if currentPanel === panel {
                        currentPanel = nil
                    }
                })
            }
            dismissWorkItem = work
            DispatchQueue.main.asyncAfter(deadline: .now() + duration, execute: work)
        }
    }
}
