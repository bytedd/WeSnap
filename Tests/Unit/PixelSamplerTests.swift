import Cocoa

enum PixelSamplerTests {
    @MainActor
    static func registerAll() {
        let r = TestRunner.shared

        r.register(.unit, "FastPixelSampler: BGRA/RGBA fast paths, row padding, clamping & exotic format fallback") {
            let bgra = makeCanvas(width: 16, height: 16, fill: .black) { ctx in
                ctx.setFillColor(CGColor(colorSpace: WeSnapTheme.sRGBColorSpace, components: [0.2, 0.6, 0.8, 1.0])!)
                ctx.fill(CGRect(x: 4, y: 4, width: 8, height: 8))
            }
            let bgraSampler = FastPixelSampler(image: bgra)
            expectEqual(bgraSampler.hexColor(atPixelX: 0, pixelYTop: 0), "#000000")
            expectEqual(bgraSampler.hexColor(atPixelX: 8, pixelYTop: 8), "#3399CC")
            expectEqual(bgraSampler.hexColor(atPixelX: -50, pixelYTop: 999), "#000000", "Out-of-bounds coords must clamp safely")

            // Big-endian RGBA fast path
            var rgbaBytes: [UInt8] = [0xFF, 0x80, 0x10, 0xFF]
            let rgbaCtx = try require(CGContext(
                data: &rgbaBytes, width: 1, height: 1, bitsPerComponent: 8, bytesPerRow: 4,
                space: WeSnapTheme.sRGBColorSpace,
                bitmapInfo: CGImageAlphaInfo.premultipliedLast.rawValue | CGBitmapInfo.byteOrder32Big.rawValue
            ))
            let rgbaSampler = FastPixelSampler(image: try require(rgbaCtx.makeImage()))
            expectEqual(rgbaSampler.hexColor(atPixelX: 0, pixelYTop: 0), "#FF8010")

            // Non-trivial row stride padding (bytesPerRow = 32 for 3px width)
            let bpr = 32
            var padded = [UInt8](repeating: 0, count: 2 * bpr)
            // Row 1, pixel 2 in BGRA little-endian -> B=0x11, G=0x22, R=0x33, A=0xFF => #332211
            let off = 1 * bpr + 2 * 4
            padded[off] = 0x11
            padded[off + 1] = 0x22
            padded[off + 2] = 0x33
            padded[off + 3] = 0xFF
            let paddedProvider = try require(CGDataProvider(data: Data(padded) as CFData))
            let paddedImg = try require(CGImage(
                width: 3, height: 2, bitsPerComponent: 8, bitsPerPixel: 32, bytesPerRow: bpr,
                space: WeSnapTheme.sRGBColorSpace,
                bitmapInfo: CGBitmapInfo(rawValue: CGImageAlphaInfo.premultipliedFirst.rawValue | CGBitmapInfo.byteOrder32Little.rawValue),
                provider: paddedProvider, decode: nil, shouldInterpolate: false, intent: .defaultIntent
            ))
            expectEqual(FastPixelSampler(image: paddedImg).hexColor(atPixelX: 2, pixelYTop: 1), "#332211", "Padded BGRA stride must sample exact row/col")

            // Exotic 8-bit grayscale image triggers safe fallback path (bitsPerPixel == 8)
            var grayBytes: [UInt8] = [0x80, 0x80, 0x80, 0x80]
            let grayCS = CGColorSpaceCreateDeviceGray()
            let grayCtx = try require(CGContext(
                data: &grayBytes, width: 2, height: 2, bitsPerComponent: 8, bytesPerRow: 2,
                space: grayCS, bitmapInfo: CGImageAlphaInfo.none.rawValue
            ))
            let grayHex = FastPixelSampler(image: try require(grayCtx.makeImage())).hexColor(atPixelX: 1, pixelYTop: 1)
            expect(grayHex.hasPrefix("#") && grayHex.count == 7, "Exotic grayscale fallback must return valid #RRGGBB hex (got \(grayHex))")
            expectNotEqual(grayHex, "#000000", "Mid-gray pixel must not fall back to black")
        }
    }
}
