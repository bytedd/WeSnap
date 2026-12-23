import Cocoa

/// Single source of truth for WeSnap's unified WeChat-inspired light macOS design system
/// and shared CoreGraphics resources.
enum WeSnapTheme {
    static var lightAppearance: NSAppearance? { NSAppearance(named: .aqua) }
    static let sRGBColorSpace = CGColorSpace(name: CGColorSpace.sRGB)!

    // Brand & Accent Colors
    static let green = NSColor(calibratedRed: 0.03, green: 0.76, blue: 0.38, alpha: 1.0)
    static let greenHover = NSColor(calibratedRed: 0.02, green: 0.68, blue: 0.34, alpha: 1.0)
    static let cancelRed = NSColor(calibratedRed: 0.96, green: 0.33, blue: 0.33, alpha: 1.0)

    // Surfaces & Borders
    static let floatingCardBg = NSColor(calibratedWhite: 0.985, alpha: 0.97)
    static let floatingCardBorder = NSColor(calibratedWhite: 0.0, alpha: 0.10)
    static let pageBg = NSColor(calibratedWhite: 0.965, alpha: 1.0)
    static let groupedCardBg = NSColor(calibratedWhite: 1.0, alpha: 1.0)
    static let groupedCardBorder = NSColor(calibratedWhite: 0.0, alpha: 0.08)
    static let canvasBg = NSColor(calibratedWhite: 0.95, alpha: 1.0)
    static let controlFill = NSColor(calibratedWhite: 0.96, alpha: 1.0)
    static let divider = NSColor(calibratedWhite: 0.0, alpha: 0.08)
    static let hairline = NSColor(calibratedWhite: 0.0, alpha: 0.06)

    // Typography & Icons
    static let textPrimary = NSColor(calibratedWhite: 0.14, alpha: 1.0)
    static let textSecondary = NSColor(calibratedWhite: 0.48, alpha: 1.0)
    static let iconNormal = NSColor(calibratedWhite: 0.30, alpha: 1.0)

    @MainActor
    static func applyFloatingCardStyle(to view: NSView, cornerRadius: CGFloat = 10, withShadow: Bool = true) {
        view.appearance = lightAppearance
        view.wantsLayer = true
        view.layer?.backgroundColor = floatingCardBg.cgColor
        view.layer?.cornerRadius = cornerRadius
        view.layer?.borderWidth = 0.75
        view.layer?.borderColor = floatingCardBorder.cgColor
        if withShadow {
            let s = NSShadow()
            s.shadowOffset = NSSize(width: 0, height: -2)
            s.shadowBlurRadius = 12
            s.shadowColor = NSColor(calibratedWhite: 0.0, alpha: 0.22)
            view.shadow = s
        }
    }

    @MainActor
    static func applyGroupedCardStyle(to view: NSView, cornerRadius: CGFloat = 10) {
        view.wantsLayer = true
        view.layer?.backgroundColor = groupedCardBg.cgColor
        view.layer?.cornerRadius = cornerRadius
        view.layer?.borderWidth = 0.75
        view.layer?.borderColor = groupedCardBorder.cgColor
    }
}
