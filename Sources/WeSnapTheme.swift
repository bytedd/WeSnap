import Cocoa

/// Single source of truth for WeSnap's unified WeChat-inspired light macOS design system
/// and shared CoreGraphics resources.
enum WeSnapTheme {
    static var lightAppearance: NSAppearance? { NSAppearance(named: .aqua) }
    static let sRGBColorSpace = CGColorSpace(name: CGColorSpace.sRGB)!

    // Brand & Accent Colors (sRGB)
    static let green = NSColor(srgbRed: 0.03, green: 0.76, blue: 0.38, alpha: 1.0)
    static let greenText = NSColor(srgbRed: 0.02, green: 0.43, blue: 0.24, alpha: 1.0)
    static let primaryActionGreen = NSColor(srgbRed: 0.0, green: 0.51, blue: 0.26, alpha: 1.0)
    static let cancelRed = NSColor(srgbRed: 0.96, green: 0.33, blue: 0.33, alpha: 1.0)

    // Surfaces & Borders (sRGB)
    static let floatingCardBg = NSColor(srgbRed: 0.985, green: 0.985, blue: 0.985, alpha: 0.97)
    static let floatingCardBorder = NSColor(srgbRed: 0.0, green: 0.0, blue: 0.0, alpha: 0.10)
    static let pageBg = NSColor(srgbRed: 0.965, green: 0.965, blue: 0.965, alpha: 1.0)
    static let groupedCardBg = NSColor(srgbRed: 1.0, green: 1.0, blue: 1.0, alpha: 1.0)
    static let groupedCardBorder = NSColor(srgbRed: 0.0, green: 0.0, blue: 0.0, alpha: 0.08)
    static let controlFill = NSColor(srgbRed: 0.96, green: 0.96, blue: 0.96, alpha: 1.0)

    // Typography & Icons (sRGB)
    static let textPrimary = NSColor(srgbRed: 0.14, green: 0.14, blue: 0.14, alpha: 1.0)
    static let textSecondary = NSColor(srgbRed: 0.48, green: 0.48, blue: 0.48, alpha: 1.0)
    static let iconNormal = NSColor(srgbRed: 0.30, green: 0.30, blue: 0.30, alpha: 1.0)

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
            s.shadowColor = NSColor(srgbRed: 0.0, green: 0.0, blue: 0.0, alpha: 0.22)
            view.shadow = s
        }
    }
}
