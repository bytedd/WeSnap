import Cocoa
import ScreenCaptureKit

struct CapturedScreen: Sendable {
    let screenFrame: CGRect
    let displayID: CGDirectDisplayID
    let cgImage: CGImage
    let scaleFactor: CGFloat
    let windowRects: [CGRect] // In screen-local AppKit coordinates (origin bottom-left of this screen)

    init(screen: NSScreen, displayID: CGDirectDisplayID, cgImage: CGImage, scaleFactor: CGFloat, windowRects: [CGRect]) {
        self.screenFrame = screen.frame
        self.displayID = displayID
        self.cgImage = cgImage
        self.scaleFactor = scaleFactor
        self.windowRects = windowRects
    }

    init(screenFrame: CGRect, displayID: CGDirectDisplayID, cgImage: CGImage, scaleFactor: CGFloat, windowRects: [CGRect]) {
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
        if let containing = NSScreen.screens.first(where: { NSMouseInRect(mouseLocation, $0.frame, false) }) {
            return containing
        }
        // Handle exact right/top screen edges where NSMouseInRect treats maxX/maxY as exclusive.
        if let nearest = NSScreen.screens.min(by: { a, b in
            Self.squaredDistance(from: mouseLocation, to: a.frame) < Self.squaredDistance(from: mouseLocation, to: b.frame)
        }) {
            return nearest
        }
        return NSScreen.main ?? NSScreen.screens.first
    }

    private static func squaredDistance(from point: NSPoint, to rect: NSRect) -> CGFloat {
        let dx = point.x < rect.minX ? rect.minX - point.x : (point.x > rect.maxX ? point.x - rect.maxX : 0)
        let dy = point.y < rect.minY ? rect.minY - point.y : (point.y > rect.maxY ? point.y - rect.maxY : 0)
        return dx * dx + dy * dy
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
        let screenFrame = screen.frame
        let targetDisplayID = Self.displayID(for: screen)
        let scale = screen.backingScaleFactor
        let primaryHeight = NSScreen.screens.first(where: { $0.frame.origin == .zero })?.frame.height
            ?? NSScreen.main?.frame.height
            ?? screenFrame.height

        async let windowRectsTask = Task.detached(priority: .userInitiated) {
            Self.visibleWindowRects(screenFrame: screenFrame, primaryHeight: primaryHeight)
        }.value
        let cgImage = try await Self.captureDisplayImage(displayID: targetDisplayID, scale: scale)
        let windowRects = await windowRectsTask

        return CapturedScreen(
            screenFrame: screenFrame,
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

        do {
            return try await SCScreenshotManager.captureImage(contentFilter: filter, configuration: config)
        } catch {
            if !Self.hasScreenRecordingPermission() {
                throw ScreenCaptureError.permissionDenied
            }
            throw ScreenCaptureError.captureFailed(error.localizedDescription)
        }
    }

    /// Returns visible on-screen window rects converted into `screen`'s local AppKit coordinates (origin bottom-left).
    @MainActor
    static func visibleWindowRects(on screen: NSScreen) -> [CGRect] {
        let primaryHeight = NSScreen.screens.first(where: { $0.frame.origin == .zero })?.frame.height
            ?? NSScreen.main?.frame.height
            ?? screen.frame.height
        return visibleWindowRects(screenFrame: screen.frame, primaryHeight: primaryHeight)
    }

    nonisolated static func visibleWindowRects(screenFrame: CGRect, primaryHeight: CGFloat) -> [CGRect] {
        guard let list = CGWindowListCopyWindowInfo([.optionOnScreenOnly, .excludeDesktopElements], kCGNullWindowID) as? [[String: Any]] else {
            return []
        }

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

            let clipped = appKitGlobal.intersection(screenFrame)
            if !clipped.isNull, clipped.width >= 20, clipped.height >= 20 {
                let local = CGRect(
                    x: clipped.origin.x - screenFrame.origin.x,
                    y: clipped.origin.y - screenFrame.origin.y,
                    width: clipped.width,
                    height: clipped.height
                )
                results.append(local)
            }
        }
        return results
    }
}
