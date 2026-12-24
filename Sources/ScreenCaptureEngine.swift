import Cocoa
import ScreenCaptureKit

struct CapturedScreen: @unchecked Sendable {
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

final class ScreenCaptureEngine: @unchecked Sendable {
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

        let cgImage = try await Self.captureDisplayImage(displayID: targetDisplayID, scale: scale)

        return CapturedScreen(
            screen: screen,
            displayID: targetDisplayID,
            cgImage: cgImage,
            scaleFactor: scale,
            windowRects: windowRects
        )
    }

    /// Keep non-Sendable ScreenCaptureKit objects inside the nonisolated capture operation.
    /// Only the immutable CGImage crosses back to the main actor.
    private nonisolated static func captureDisplayImage(displayID targetDisplayID: CGDirectDisplayID, scale: CGFloat) async throws -> CGImage {
        let content: SCShareableContent
        do {
            content = try await SCShareableContent.excludingDesktopWindows(false, onScreenWindowsOnly: true)
        } catch {
            if !Self.hasScreenRecordingPermission() {
                throw ScreenCaptureError.permissionDenied
            }
            throw ScreenCaptureError.captureFailed(error.localizedDescription)
        }

        guard let scDisplay = content.displays.first(where: { $0.displayID == targetDisplayID }) else {
            throw ScreenCaptureError.displayNotFound
        }

        let ownPID = ProcessInfo.processInfo.processIdentifier
        let ownWindows = content.windows.filter { $0.owningApplication?.processID == ownPID }
        let filter = SCContentFilter(display: scDisplay, excludingWindows: ownWindows)

        let config = SCStreamConfiguration()
        config.width = max(1, Int((CGFloat(scDisplay.width) * scale).rounded()))
        config.height = max(1, Int((CGFloat(scDisplay.height) * scale).rounded()))
        config.showsCursor = false
        config.scalesToFit = false
        config.pixelFormat = kCVPixelFormatType_32BGRA

        return try await SCScreenshotManager.captureImage(contentFilter: filter, configuration: config)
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
