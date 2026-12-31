import Cocoa

/// O(1) pixel sampler backed directly by `CGImage.dataProvider?.data` for sRGB / Display P3 32-bit surfaces,
/// with color-space normalization (Display P3 -> sRGB), premultiplied-alpha un-premultiplication, and safe CGContext fallback.
final class FastPixelSampler {
    private enum FastColorSpace {
        case sRGB
        case displayP3
    }

    private let image: CGImage
    private let width: Int
    private let height: Int
    private let bytesPerRow: Int
    private let bytesPerPixel: Int
    private let isBGRA: Bool
    private let isPremultiplied: Bool
    private let fastColorSpace: FastColorSpace?
    private let pixelData: CFData?
    private let basePtr: UnsafePointer<UInt8>?

    private static let hexDigits: [UInt8] = Array("0123456789ABCDEF".utf8)

    init(image: CGImage) {
        self.image = image
        self.width = image.width
        self.height = image.height
        self.bytesPerRow = image.bytesPerRow
        self.bytesPerPixel = image.bitsPerPixel / 8

        let csName = image.colorSpace?.name
        let fastCS: FastColorSpace?
        if csName == CGColorSpace.sRGB || csName == nil {
            fastCS = .sRGB
        } else if csName == CGColorSpace.displayP3 {
            fastCS = .displayP3
        } else {
            fastCS = nil
        }

        let byteOrder = image.bitmapInfo.intersection(.byteOrderMask)
        let alphaInfo = image.alphaInfo
        let is32Little = (byteOrder == .byteOrder32Little) && (bytesPerPixel == 4) && (image.bitsPerComponent == 8)
        let is32Big = (byteOrder == .byteOrder32Big || byteOrder == .byteOrderDefault) && (bytesPerPixel == 4) && (image.bitsPerComponent == 8)

        if let fastCS, is32Little && (alphaInfo == .premultipliedFirst || alphaInfo == .noneSkipFirst || alphaInfo == .first) {
            self.isBGRA = true
            self.isPremultiplied = (alphaInfo == .premultipliedFirst)
            self.fastColorSpace = fastCS
            let data = image.dataProvider?.data
            self.pixelData = data
            self.basePtr = data.flatMap { CFDataGetBytePtr($0) }
        } else if let fastCS, is32Big && (alphaInfo == .premultipliedLast || alphaInfo == .noneSkipLast || alphaInfo == .last) {
            self.isBGRA = false
            self.isPremultiplied = (alphaInfo == .premultipliedLast)
            self.fastColorSpace = fastCS
            let data = image.dataProvider?.data
            self.pixelData = data
            self.basePtr = data.flatMap { CFDataGetBytePtr($0) }
        } else {
            self.isBGRA = false
            self.isPremultiplied = false
            self.fastColorSpace = nil
            self.pixelData = nil
            self.basePtr = nil
        }
    }

    /// Returns sRGB `#RRGGBB` at pixel coordinates `(px, pyTop)` in O(1) on fast paths.
    func hexColor(atPixelX px: Int, pixelYTop py: Int) -> String {
        guard width > 0, height > 0 else { return "#000000" }
        let cx = max(0, min(width - 1, px))
        let cy = max(0, min(height - 1, py))

        if let ptr = basePtr, let data = pixelData, let fastCS = fastColorSpace {
            let offset = cy * bytesPerRow + cx * bytesPerPixel
            if offset >= 0 && offset + 3 < CFDataGetLength(data) {
                var r: UInt8
                var g: UInt8
                var b: UInt8
                let a: UInt8
                if isBGRA {
                    b = ptr[offset]
                    g = ptr[offset + 1]
                    r = ptr[offset + 2]
                    a = ptr[offset + 3]
                } else {
                    r = ptr[offset]
                    g = ptr[offset + 1]
                    b = ptr[offset + 2]
                    a = ptr[offset + 3]
                }
                if isPremultiplied && a > 0 && a < 255 {
                    let aInt = Int(a)
                    r = UInt8(min(255, (Int(r) * 255 + (aInt >> 1)) / aInt))
                    g = UInt8(min(255, (Int(g) * 255 + (aInt >> 1)) / aInt))
                    b = UInt8(min(255, (Int(b) * 255 + (aInt >> 1)) / aInt))
                }
                if fastCS == .displayP3 {
                    (r, g, b) = Self.convertDisplayP3ToSRGB(r: r, g: g, b: b)
                }
                return Self.formatHex(r: r, g: g, b: b)
            }
        }

        // Safe fallback for exotic pixel formats (HDR, grayscale, wide-gamut non-P3, 16-bit, etc.)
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
        let a = rgba[3]
        if a > 0 && a < 255 {
            let aInt = Int(a)
            rgba[0] = UInt8(min(255, (Int(rgba[0]) * 255 + (aInt >> 1)) / aInt))
            rgba[1] = UInt8(min(255, (Int(rgba[1]) * 255 + (aInt >> 1)) / aInt))
            rgba[2] = UInt8(min(255, (Int(rgba[2]) * 255 + (aInt >> 1)) / aInt))
        }
        return Self.formatHex(r: rgba[0], g: rgba[1], b: rgba[2])
    }

    private static func formatHex(r: UInt8, g: UInt8, b: UInt8) -> String {
        let digits = hexDigits
        let bytes: [UInt8] = [
            0x23, // '#'
            digits[Int(r >> 4)], digits[Int(r & 0x0F)],
            digits[Int(g >> 4)], digits[Int(g & 0x0F)],
            digits[Int(b >> 4)], digits[Int(b & 0x0F)]
        ]
        return String(decoding: bytes, as: UTF8.self)
    }

    @inline(__always)
    private static func srgbTransferToLinear(_ c: Double) -> Double {
        return c <= 0.04045 ? (c / 12.92) : pow((c + 0.055) / 1.055, 2.4)
    }

    @inline(__always)
    private static func linearToSRGBTransfer(_ c: Double) -> Double {
        let clamped = max(0.0, min(1.0, c))
        return clamped <= 0.0031308 ? (12.92 * clamped) : (1.055 * pow(clamped, 1.0 / 2.4) - 0.055)
    }

    private static func convertDisplayP3ToSRGB(r: UInt8, g: UInt8, b: UInt8) -> (UInt8, UInt8, UInt8) {
        let lr = srgbTransferToLinear(Double(r) / 255.0)
        let lg = srgbTransferToLinear(Double(g) / 255.0)
        let lb = srgbTransferToLinear(Double(b) / 255.0)

        // Standard Display P3 (D65) -> linear sRGB (D65) 3x3 conversion matrix
        let sr =  1.2249401763 * lr - 0.2249401763 * lg
        let sg = -0.0420569547 * lr + 1.0420569547 * lg
        let sb = -0.0196375546 * lr - 0.0786360456 * lg + 1.0982736002 * lb

        return (
            UInt8((linearToSRGBTransfer(sr) * 255.0).rounded()),
            UInt8((linearToSRGBTransfer(sg) * 255.0).rounded()),
            UInt8((linearToSRGBTransfer(sb) * 255.0).rounded())
        )
    }
}
