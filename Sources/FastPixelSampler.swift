import Cocoa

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
