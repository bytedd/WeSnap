import Cocoa

final class AnnotationRenderer {
    static let bitmapInfo: UInt32 =
        CGImageAlphaInfo.premultipliedFirst.rawValue | CGBitmapInfo.byteOrder32Little.rawValue

    /// Generates a compact downscaled anti-Depix mosaic source image (`~30-80 KB` instead of a full-screen 35 MB buffer).
    /// Applies per-block cryptographic random color jitter (destroying deterministic RGB averages targeted by Depix attacks)
    /// or 100% opaque solid redaction (zero entropy, mathematically irreversible) when `solidRedaction` is enabled.
    static func makePixelatedImage(
        from baseImage: CGImage,
        blockSize: CGFloat,
        scaleFactor: CGFloat,
        solidRedaction: Bool = false
    ) -> CGImage? {
        let w = baseImage.width
        let h = baseImage.height
        guard w > 0, h > 0 else { return nil }
        let effectiveBlock = max(12.0, blockSize)
        let step = max(6, Int((effectiveBlock * scaleFactor).rounded()))
        let smallW = max(1, (w + step - 1) / step)
        let smallH = max(1, (h + step - 1) / step)

        guard let smallCtx = CGContext(
            data: nil,
            width: smallW,
            height: smallH,
            bitsPerComponent: 8,
            bytesPerRow: 0,
            space: WeSnapTheme.sRGBColorSpace,
            bitmapInfo: bitmapInfo
        ) else { return nil }

        if solidRedaction {
            smallCtx.setFillColor(NSColor(srgbRed: 0.11, green: 0.11, blue: 0.12, alpha: 1.0).cgColor)
            smallCtx.fill(CGRect(x: 0, y: 0, width: smallW, height: smallH))
            return smallCtx.makeImage()
        }

        smallCtx.interpolationQuality = .medium
        smallCtx.draw(baseImage, in: CGRect(x: 0, y: 0, width: smallW, height: smallH))

        // Anti-Depix hardening: perturb each mosaic block's RGB channels independently with cryptographic random jitter (±22)
        // so deterministic pixel-average dictionary attacks cannot invert obscured text and tiles stay visibly distinct.
        var rng = SystemRandomNumberGenerator()
        guard let data = smallCtx.data else { return nil }
        let pixels = data.assumingMemoryBound(to: UInt8.self)
        for y in 0..<smallH {
            for x in 0..<smallW {
                let offset = y * smallCtx.bytesPerRow + x * 4
                for channel in 0..<3 {
                    let jitter = Int.random(in: -22...22, using: &rng)
                    pixels[offset + channel] = UInt8(clamping: Int(pixels[offset + channel]) + jitter)
                }
                pixels[offset + 3] = 255
            }
        }
        return smallCtx.makeImage()
    }

    /// Returns a source image with solid privacy masks already painted.
    /// Mosaic blocks that cross a solid-mask boundary must never average pixels
    /// hidden beneath that mask; sampling this sanitized source only sees the
    /// known cover colour, while the caller still paints the exact solid layer last.
    static func makeSanitizedMosaicSource(
        from baseImage: CGImage,
        viewSize: CGSize,
        solidMasks: [AnnotationItem]
    ) -> CGImage? {
        guard !solidMasks.isEmpty, baseImage.width > 0, baseImage.height > 0,
              viewSize.width > 0, viewSize.height > 0 else { return baseImage }
        guard let ctx = CGContext(
            data: nil,
            width: baseImage.width,
            height: baseImage.height,
            bitsPerComponent: 8,
            bytesPerRow: 0,
            space: WeSnapTheme.sRGBColorSpace,
            bitmapInfo: bitmapInfo
        ) else { return nil }
        let viewBounds = CGRect(origin: .zero, size: viewSize)
        ctx.scaleBy(x: CGFloat(baseImage.width) / viewSize.width,
                    y: CGFloat(baseImage.height) / viewSize.height)
        ctx.draw(baseImage, in: viewBounds)
        for mask in solidMasks {
            draw(item: mask, in: ctx, viewBounds: viewBounds, pixelatedCache: [:])
        }
        return ctx.makeImage()
    }

    static func drawAnnotations(
        _ items: [AnnotationItem], in ctx: CGContext,
        viewBounds: CGRect, pixelatedCache: [Int: CGImage]
    ) {
        // Privacy masks must not be weakened by later mosaic strokes.
        // Keep the relative order of each class; ordinary annotations may safely cover masks.
        for item in items {
            if case .mosaic = item {
                draw(item: item, in: ctx, viewBounds: viewBounds, pixelatedCache: pixelatedCache)
            }
        }
        for item in items {
            if case .solidMask = item {
                draw(item: item, in: ctx, viewBounds: viewBounds, pixelatedCache: pixelatedCache)
            }
        }
        for item in items {
            switch item {
            case .mosaic, .solidMask: continue
            default: draw(item: item, in: ctx, viewBounds: viewBounds, pixelatedCache: pixelatedCache)
            }
        }
    }

    /// Draws an annotation item inside a CGContext whose coordinate space matches view points (origin bottom-left).
    static func draw(
        item: AnnotationItem,
        in ctx: CGContext,
        viewBounds: CGRect,
        pixelatedCache: [Int: CGImage]
    ) {
        ctx.saveGState()
        defer { ctx.restoreGState() }

        switch item {
        case .rectangle(let rect, let color, let lineWidth):
            ctx.setStrokeColor(color.cgColor)
            ctx.setLineWidth(lineWidth)
            ctx.setLineJoin(.round)
            ctx.stroke(rect.standardized)

        case .ellipse(let rect, let color, let lineWidth):
            ctx.setStrokeColor(color.cgColor)
            ctx.setLineWidth(lineWidth)
            ctx.strokeEllipse(in: rect.standardized)

        case .arrow(let start, let end, let color, let lineWidth):
            drawWeChatArrow(in: ctx, start: start, end: end, color: color, lineWidth: lineWidth)

        case .line(let start, let end, _, let color, let lineWidth):
            guard hypot(end.x - start.x, end.y - start.y) >= 2 else { return }
            ctx.setStrokeColor(color.cgColor)
            ctx.setLineWidth(lineWidth)
            ctx.setLineCap(.round)
            ctx.beginPath()
            ctx.move(to: start)
            ctx.addLine(to: end)
            ctx.strokePath()

        case .polyline(let points, let color, let lineWidth):
            guard points.count >= 2 else { return }
            ctx.setStrokeColor(color.cgColor)
            ctx.setLineWidth(lineWidth)
            ctx.setLineCap(.round)
            ctx.setLineJoin(.round)
            ctx.beginPath()
            ctx.move(to: points[0])
            for pt in points.dropFirst() {
                ctx.addLine(to: pt)
            }
            ctx.strokePath()

        case .brush(let points, let color, let lineWidth):
            guard points.count >= 2 else {
                if let p = points.first {
                    ctx.setFillColor(color.cgColor)
                    ctx.fillEllipse(in: CGRect(x: p.x - lineWidth / 2, y: p.y - lineWidth / 2, width: lineWidth, height: lineWidth))
                }
                return
            }
            ctx.setStrokeColor(color.cgColor)
            ctx.setLineWidth(lineWidth)
            ctx.setLineCap(.round)
            ctx.setLineJoin(.round)
            ctx.beginPath()
            ctx.move(to: points[0])
            for i in 1..<points.count {
                let prev = points[i - 1]
                let curr = points[i]
                let mid = CGPoint(x: (prev.x + curr.x) / 2, y: (prev.y + curr.y) / 2)
                ctx.addQuadCurve(to: mid, control: prev)
            }
            if let last = points.last {
                ctx.addLine(to: last)
            }
            ctx.strokePath()

        case .mosaic(let points, let brushWidth, let blockSize):
            guard !points.isEmpty else { return }
            let key = Int(blockSize.rounded())

            let path = CGMutablePath()
            if points.count == 1 {
                let p = points[0]
                path.addEllipse(in: CGRect(x: p.x - brushWidth / 2, y: p.y - brushWidth / 2, width: brushWidth, height: brushWidth))
            } else {
                path.move(to: points[0])
                for p in points.dropFirst() {
                    path.addLine(to: p)
                }
            }
            let stroked = points.count == 1
                ? path
                : path.copy(strokingWithWidth: brushWidth, lineCap: .round, lineJoin: .round, miterLimit: 2)
            ctx.addPath(stroked)
            ctx.clip()
            if let pixImage = pixelatedCache[key] {
                ctx.interpolationQuality = .none
                ctx.draw(pixImage, in: viewBounds)
            } else {
                // Fail-closed privacy fallback: never leak unredacted pixels if mosaic cache is missing.
                ctx.setFillColor(CGColor(colorSpace: WeSnapTheme.sRGBColorSpace, components: [30.0 / 255.0, 28.0 / 255.0, 28.0 / 255.0, 1.0])!)
                ctx.fill(viewBounds)
            }

        case .solidMask(let points, let brushWidth, let color):
            guard !points.isEmpty else { return }
            if points.count == 1 {
                let p = points[0]
                ctx.setFillColor(color.cgColor)
                ctx.fillEllipse(in: CGRect(x: p.x - brushWidth / 2, y: p.y - brushWidth / 2, width: brushWidth, height: brushWidth))
            } else {
                ctx.setStrokeColor(color.cgColor)
                ctx.setLineWidth(brushWidth)
                ctx.setLineCap(.round)
                ctx.setLineJoin(.round)
                ctx.beginPath()
                ctx.move(to: points[0])
                for p in points.dropFirst() {
                    ctx.addLine(to: p)
                }
                ctx.strokePath()
            }

        case .emoji(let rawRect, let symbol):
            let rect = rawRect.standardized
            guard !symbol.isEmpty, rect.width > 0, rect.height > 0 else { return }
            let font = NSFont(name: "AppleColorEmoji", size: rect.height) ?? NSFont.systemFont(ofSize: rect.height)
            let attrs: [NSAttributedString.Key: Any] = [.font: font]
            let glyph = symbol as NSString
            let measured = glyph.size(withAttributes: attrs)
            guard measured.width > 0, measured.height > 0 else { return }
            let scale = min(rect.width / measured.width, rect.height / measured.height)
            ctx.translateBy(x: rect.midX - measured.width * scale / 2,
                            y: rect.midY - measured.height * scale / 2)
            ctx.scaleBy(x: scale, y: scale)
            NSGraphicsContext.saveGraphicsState()
            NSGraphicsContext.current = NSGraphicsContext(cgContext: ctx, flipped: false)
            glyph.draw(at: .zero, withAttributes: attrs)
            NSGraphicsContext.restoreGraphicsState()

        case .image(let rawRect, let asset):
            let rect = rawRect.standardized
            guard rect.width > 0, rect.height > 0 else { return }
            ctx.interpolationQuality = .high
            ctx.draw(asset.cgImage, in: rect)

        case .text(let origin, let text, let color, let fontSize):
            guard !text.isEmpty else { return }
            let attrs: [NSAttributedString.Key: Any] = [
                .font: NSFont.systemFont(ofSize: fontSize, weight: .semibold),
                .foregroundColor: color
            ]
            NSGraphicsContext.saveGraphicsState()
            NSGraphicsContext.current = NSGraphicsContext(cgContext: ctx, flipped: false)
            (text as NSString).draw(at: origin, withAttributes: attrs)
            NSGraphicsContext.restoreGraphicsState()
        }
    }

    private static func drawWeChatArrow(in ctx: CGContext, start: CGPoint, end: CGPoint, color: NSColor, lineWidth: CGFloat) {
        let dx = end.x - start.x
        let dy = end.y - start.y
        let length = hypot(dx, dy)
        guard length >= 2 else { return }

        let angle = atan2(dy, dx)
        let headLength = min(length * 0.45, max(14, lineWidth * 4.4))
        let headWidth = headLength * 0.72
        let tailWidth = max(1.6, lineWidth * 0.55)
        let neckWidth = max(3.0, lineWidth * 1.15)
        let shaftLength = max(0, length - headLength * 0.78)

        ctx.translateBy(x: start.x, y: start.y)
        ctx.rotate(by: angle)

        ctx.beginPath()
        ctx.move(to: CGPoint(x: 0, y: -tailWidth / 2))
        ctx.addLine(to: CGPoint(x: shaftLength, y: -neckWidth / 2))
        ctx.addLine(to: CGPoint(x: shaftLength - headLength * 0.14, y: -headWidth / 2))
        ctx.addLine(to: CGPoint(x: length, y: 0))
        ctx.addLine(to: CGPoint(x: shaftLength - headLength * 0.14, y: headWidth / 2))
        ctx.addLine(to: CGPoint(x: shaftLength, y: neckWidth / 2))
        ctx.addLine(to: CGPoint(x: 0, y: tailWidth / 2))
        ctx.closePath()

        ctx.setFillColor(color.cgColor)
        ctx.fillPath()
    }
}
