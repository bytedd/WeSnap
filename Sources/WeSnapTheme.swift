import Cocoa

/// Single source of truth for WeSnap's unified WeChat-inspired light macOS design system
/// and shared CoreGraphics resources.
enum WeSnapTheme {
    static let lightAppearance = NSAppearance(named: .aqua)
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

    static func applyGroupedCardStyle(to view: NSView, cornerRadius: CGFloat = 10) {
        view.wantsLayer = true
        view.layer?.backgroundColor = groupedCardBg.cgColor
        view.layer?.cornerRadius = cornerRadius
        view.layer?.borderWidth = 0.75
        view.layer?.borderColor = groupedCardBorder.cgColor
    }
}

/// Zero-allocation O(1) pixel sampler backed directly by `CGImage.dataProvider?.data`.
/// Avoids creating a 1×1 `CGImage` + `CGContext` on every 120Hz magnifier mouse move.
final class FastPixelSampler {
    private let image: CGImage
    private let width: Int
    private let height: Int
    private let bytesPerRow: Int
    private let bytesPerPixel: Int
    private let isBGRA: Bool
    private let pixelData: CFData?
    private let basePtr: UnsafePointer<UInt8>?

    init(image: CGImage) {
        self.image = image
        self.width = image.width
        self.height = image.height
        self.bytesPerRow = image.bytesPerRow
        self.bytesPerPixel = image.bitsPerPixel / 8

        let byteOrder = image.bitmapInfo.intersection(.byteOrderMask)
        let alphaInfo = image.alphaInfo
        let is32Little = (byteOrder == .byteOrder32Little) && (bytesPerPixel == 4) && (image.bitsPerComponent == 8)
        let is32Big = (byteOrder == .byteOrder32Big || byteOrder == .byteOrderDefault) && (bytesPerPixel == 4) && (image.bitsPerComponent == 8)

        if is32Little && (alphaInfo == .premultipliedFirst || alphaInfo == .noneSkipFirst || alphaInfo == .first) {
            self.isBGRA = true
            let data = image.dataProvider?.data
            self.pixelData = data
            self.basePtr = data.flatMap { CFDataGetBytePtr($0) }
        } else if is32Big && (alphaInfo == .premultipliedLast || alphaInfo == .noneSkipLast || alphaInfo == .last) {
            self.isBGRA = false
            let data = image.dataProvider?.data
            self.pixelData = data
            self.basePtr = data.flatMap { CFDataGetBytePtr($0) }
        } else {
            self.isBGRA = false
            self.pixelData = nil
            self.basePtr = nil
        }
    }

    /// Returns `#RRGGBB` at pixel coordinates `(px, pyTop)` in O(1) with zero heap allocations on fast path.
    func hexColor(atPixelX px: Int, pixelYTop py: Int) -> String {
        guard width > 0, height > 0 else { return "#000000" }
        let cx = max(0, min(width - 1, px))
        let cy = max(0, min(height - 1, py))

        if let ptr = basePtr, let data = pixelData {
            let offset = cy * bytesPerRow + cx * bytesPerPixel
            if offset >= 0 && offset + 3 < CFDataGetLength(data) {
                if isBGRA {
                    let b = ptr[offset]
                    let g = ptr[offset + 1]
                    let r = ptr[offset + 2]
                    return String(format: "#%02X%02X%02X", r, g, b)
                } else {
                    let r = ptr[offset]
                    let g = ptr[offset + 1]
                    let b = ptr[offset + 2]
                    return String(format: "#%02X%02X%02X", r, g, b)
                }
            }
        }

        // Safe fallback for exotic pixel formats
        guard let onePx = image.cropping(to: CGRect(x: cx, y: cy, width: 1, height: 1)) else {
            return "#000000"
        }
        var rgba = [UInt8](repeating: 0, count: 4)
        guard let ctx = CGContext(
            data: &rgba, width: 1, height: 1, bitsPerComponent: 8, bytesPerRow: 4,
            space: WeSnapTheme.sRGBColorSpace,
            bitmapInfo: CGImageAlphaInfo.premultipliedLast.rawValue
        ) else {
            return "#000000"
        }
        ctx.draw(onePx, in: CGRect(x: 0, y: 0, width: 1, height: 1))
        return String(format: "#%02X%02X%02X", rgba[0], rgba[1], rgba[2])
    }
}
