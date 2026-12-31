import Cocoa

final class WatermarkRenderer {
    private static let bitmapInfo: UInt32 =
        CGImageAlphaInfo.premultipliedFirst.rawValue | CGBitmapInfo.byteOrder32Little.rawValue

    static func loadWatermarkCGImage(path: String) -> CGImage? {
        WatermarkImageCache.shared.loadImage(path: path)
    }

    static func invalidateImageCache() {
        WatermarkImageCache.shared.invalidate()
    }

    /// Whether the currently selected watermark has real content, independent of format flags.
    /// A settings preview may use sample artwork; an actual capture must not.
    static func hasRenderableContent(for config: WatermarkConfig) -> Bool {
        switch config.kind {
        case .text:
            return !config.text.trimmingCharacters(in: .whitespacesAndNewlines).isEmpty
        case .emoji:
            return !config.emoji.trimmingCharacters(in: .whitespacesAndNewlines).isEmpty
        case .image:
            guard let image = loadWatermarkCGImage(path: config.imagePath) else { return false }
            return image.width > 0 && image.height > 0
        }
    }

    private static func clampedScaleMultiplier(_ raw: CGFloat) -> CGFloat {
        guard raw.isFinite else { return 1.0 }
        return max(0.35, min(4.0, raw))
    }

    /// Computes the natural size of the watermark in logical points before canvas clamping.
    static func intrinsicSize(for config: WatermarkConfig, scaleMultiplier: CGFloat = 1.0) -> CGSize {
        let clampedScale = clampedScaleMultiplier(scaleMultiplier)
        switch config.kind {
        case .text:
            let content = config.text.isEmpty ? "WeSnap" : config.text
            let attrs: [NSAttributedString.Key: Any] = [.font: config.resolvedFont(scaleMultiplier: clampedScale)]
            let sz = (content as NSString).size(withAttributes: attrs)
            let strokePad = config.strokeEnabled ? ceil(config.clampedStrokeWidth * clampedScale) * 2.0 : 0.0
            return CGSize(width: ceil(sz.width) + 8 + strokePad, height: ceil(sz.height) + 4 + strokePad)

        case .emoji:
            let content = config.emoji.isEmpty ? "✨" : config.emoji
            let fontSize = max(0.1, min(260, config.emojiSize * clampedScale))
            let attrs: [NSAttributedString.Key: Any] = [.font: NSFont.systemFont(ofSize: fontSize)]
            let sz = (content as NSString).size(withAttributes: attrs)
            let side = max(ceil(sz.width), ceil(sz.height))
            return CGSize(width: max(20, side + 4), height: max(20, side + 4))

        case .image:
            let maxDim = max(24, min(480, config.imageMaxDimension * clampedScale))
            if let cg = loadWatermarkCGImage(path: config.imagePath), cg.width > 0, cg.height > 0 {
                let aspect = CGFloat(cg.width) / CGFloat(cg.height)
                if aspect >= 1.0 {
                    return CGSize(width: maxDim, height: max(16, (maxDim / aspect).rounded()))
                } else {
                    return CGSize(width: max(16, (maxDim * aspect).rounded()), height: maxDim)
                }
            }
            return CGSize(width: maxDim * 0.8, height: maxDim * 0.45)
        }
    }

    /// Resolves the watermark's rect inside `canvasRect` (AppKit bottom-left origin).
    static func resolvedRect(
        for config: WatermarkConfig,
        override: WatermarkSessionOverride?,
        in canvasRect: CGRect
    ) -> CGRect {
        let scale = clampedScaleMultiplier(override?.scaleMultiplier ?? 1.0)
        var size = intrinsicSize(for: config, scaleMultiplier: scale)

        // Never exceed 90% of the canvas
        let maxW = max(1, min(canvasRect.width, canvasRect.width * 0.9))
        let maxH = max(1, min(canvasRect.height, canvasRect.height * 0.9))
        if size.width > maxW || size.height > maxH {
            let ratio = min(maxW / max(1, size.width), maxH / max(1, size.height))
            size = CGSize(width: max(1, size.width * ratio), height: max(1, size.height * ratio))
        }

        let margin: CGFloat = min(14, max(6, min(canvasRect.width, canvasRect.height) * 0.03))
        var origin: CGPoint

        if let norm = override?.customCenterNormalized {
            let cx = canvasRect.minX + norm.x * canvasRect.width
            let cy = canvasRect.minY + norm.y * canvasRect.height
            origin = CGPoint(x: cx - size.width * 0.5, y: cy - size.height * 0.5)
        } else {
            switch config.defaultPosition {
            case .bottomRight:
                origin = CGPoint(x: canvasRect.maxX - size.width - margin, y: canvasRect.minY + margin)
            case .bottomLeft:
                origin = CGPoint(x: canvasRect.minX + margin, y: canvasRect.minY + margin)
            case .topRight:
                origin = CGPoint(x: canvasRect.maxX - size.width - margin, y: canvasRect.maxY - size.height - margin)
            case .topLeft:
                origin = CGPoint(x: canvasRect.minX + margin, y: canvasRect.maxY - size.height - margin)
            case .center:
                origin = CGPoint(x: canvasRect.midX - size.width * 0.5, y: canvasRect.midY - size.height * 0.5)
            }
        }

        // Clamp strictly inside canvasRect
        let clampedX = max(canvasRect.minX, min(canvasRect.maxX - size.width, origin.x))
        let clampedY = max(canvasRect.minY, min(canvasRect.maxY - size.height, origin.y))
        return CGRect(origin: CGPoint(x: clampedX, y: clampedY), size: size)
    }

    /// Corner handles (TL, TR, BR, BL) for interactive drag-resizing in the capture overlay.
    static func cornerHandles(for rect: CGRect) -> [CGPoint] {
        [
            CGPoint(x: rect.minX, y: rect.maxY),
            CGPoint(x: rect.maxX, y: rect.maxY),
            CGPoint(x: rect.maxX, y: rect.minY),
            CGPoint(x: rect.minX, y: rect.minY)
        ]
    }

    static func hitTest(point: CGPoint, watermarkRect: CGRect, allowResize: Bool) -> WatermarkHitPart? {
        if allowResize {
            for (idx, corner) in cornerHandles(for: watermarkRect).enumerated() {
                if hypot(point.x - corner.x, point.y - corner.y) <= 9.0 {
                    return .cornerHandle(index: idx)
                }
            }
        }
        if watermarkRect.insetBy(dx: -6, dy: -6).contains(point) {
            return .body
        }
        return nil
    }

    /// Renders the watermark into a CGContext whose coordinate space matches logical view points (AppKit bottom-left origin).
    static func draw(
        config: WatermarkConfig,
        override: WatermarkSessionOverride?,
        in ctx: CGContext,
        canvasRect: CGRect,
        allowPreviewPlaceholder: Bool = false
    ) {
        guard allowPreviewPlaceholder || hasRenderableContent(for: config) else { return }
        let rect = resolvedRect(for: config, override: override, in: canvasRect)
        let alpha = max(0.05, min(1.0, config.opacity.isFinite ? config.opacity : 0.78))
        let baseScale = clampedScaleMultiplier(override?.scaleMultiplier ?? 1.0)

        ctx.saveGState()
        defer { ctx.restoreGState() }
        ctx.setAlpha(alpha)

        switch config.kind {
        case .text:
            let content = config.text.isEmpty ? "WeSnap" : config.text
            let baseStroke = config.strokeEnabled ? config.clampedStrokeWidth * baseScale : 0.0
            let usesShadow = !config.strokeEnabled && rect.width >= 12 && rect.height >= 12
            // Fit the actual glyph metrics (not just the nominal font size) inside the
            // already canvas-clamped rect. Iterate for ceil/rounding stability.
            var effectiveScale = baseScale
            var font = config.resolvedFont(scaleMultiplier: effectiveScale)
            var effectiveStroke = baseStroke
            var textSize = (content as NSString).size(withAttributes: [.font: font])
            for _ in 0..<3 {
                // Shadow-blurred fill (stroke disabled) extends a few points beyond glyph
                // metrics; reserve that halo so the painted ROI stays inside the rect.
                let pad = effectiveStroke > 0 ? ceil(effectiveStroke) : (usesShadow ? 4.0 : 0.0)
                let blockW = ceil(textSize.width) + pad * 2
                let blockH = ceil(textSize.height) + pad * 2
                let fit = min(1.0, rect.width / max(1, blockW), rect.height / max(1, blockH))
                guard fit < 0.999 else { break }
                effectiveScale *= fit
                font = config.resolvedFont(scaleMultiplier: effectiveScale)
                effectiveStroke = config.strokeEnabled ? config.clampedStrokeWidth * effectiveScale : 0.0
                textSize = (content as NSString).size(withAttributes: [.font: font])
            }
            let drawPt = CGPoint(
                x: rect.midX - textSize.width * 0.5,
                y: rect.midY - textSize.height * 0.5
            )

            // Composite stroke + fill atomically inside a transparency layer when alpha < 1.0
            // so the inner half of the centered stroke never bleeds darkly through the semi-transparent fill.
            let useTransparencyLayer = effectiveStroke > 0 && alpha < 0.999
            if useTransparencyLayer {
                ctx.beginTransparencyLayer(auxiliaryInfo: nil)
            }
            defer {
                if useTransparencyLayer {
                    ctx.endTransparencyLayer()
                }
            }

            NSGraphicsContext.saveGraphicsState()
            NSGraphicsContext.current = NSGraphicsContext(cgContext: ctx, flipped: false)
            if effectiveStroke > 0 {
                ctx.setLineJoin(.round)
                ctx.setLineCap(.round)
                let strokePct = (effectiveStroke * 2.0 / max(1.0, font.pointSize)) * 100.0
                let strokeAttrs: [NSAttributedString.Key: Any] = [
                    .font: font,
                    .strokeColor: config.strokeColor,
                    .strokeWidth: NSNumber(value: Double(strokePct))
                ]
                (content as NSString).draw(at: drawPt, withAttributes: strokeAttrs)

                let fillAttrs: [NSAttributedString.Key: Any] = [
                    .font: font,
                    .foregroundColor: config.textColor
                ]
                (content as NSString).draw(at: drawPt, withAttributes: fillAttrs)
            } else {
                var attrs: [NSAttributedString.Key: Any] = [
                    .font: font,
                    .foregroundColor: config.textColor
                ]
                if usesShadow {
                    let shadow = NSShadow()
                    shadow.shadowColor = NSColor(srgbRed: 0.0, green: 0.0, blue: 0.0, alpha: 0.45)
                    shadow.shadowOffset = NSSize(width: 0, height: -1)
                    shadow.shadowBlurRadius = 3.0
                    attrs[.shadow] = shadow
                }
                (content as NSString).draw(at: drawPt, withAttributes: attrs)
            }
            NSGraphicsContext.restoreGraphicsState()

        case .emoji:
            let content = config.emoji.isEmpty ? "✨" : config.emoji
            var effectiveScale = baseScale
            var fontSize = max(0.1, min(260, config.emojiSize * effectiveScale))
            var sz = (content as NSString).size(withAttributes: [.font: NSFont.systemFont(ofSize: fontSize)])
            for _ in 0..<2 {
                let fit = min(1.0, rect.width / max(1, sz.width), rect.height / max(1, sz.height))
                guard fit < 0.999 else { break }
                effectiveScale *= fit
                fontSize = max(0.1, min(260, config.emojiSize * effectiveScale))
                sz = (content as NSString).size(withAttributes: [.font: NSFont.systemFont(ofSize: fontSize)])
            }
            let attrs: [NSAttributedString.Key: Any] = [
                .font: NSFont.systemFont(ofSize: fontSize)
            ]
            let drawPt = CGPoint(x: rect.midX - sz.width * 0.5, y: rect.midY - sz.height * 0.5)
            NSGraphicsContext.saveGraphicsState()
            NSGraphicsContext.current = NSGraphicsContext(cgContext: ctx, flipped: false)
            (content as NSString).draw(at: drawPt, withAttributes: attrs)
            NSGraphicsContext.restoreGraphicsState()

        case .image:
            if let cg = loadWatermarkCGImage(path: config.imagePath) {
                ctx.interpolationQuality = .high
                ctx.draw(cg, in: rect)
            } else if allowPreviewPlaceholder {
                // A placeholder is only appropriate in the settings preview, never a real capture.
                ctx.setFillColor(NSColor(srgbRed: 0.0, green: 0.0, blue: 0.0, alpha: 0.35).cgColor)
                let path = CGPath(roundedRect: rect, cornerWidth: 6, cornerHeight: 6, transform: nil)
                ctx.addPath(path)
                ctx.fillPath()
                let attrs: [NSAttributedString.Key: Any] = [
                    .font: NSFont.systemFont(ofSize: 11, weight: .medium),
                    .foregroundColor: NSColor.white
                ]
                let label = "未选择图片" as NSString
                let sz = label.size(withAttributes: attrs)
                NSGraphicsContext.saveGraphicsState()
                NSGraphicsContext.current = NSGraphicsContext(cgContext: ctx, flipped: false)
                label.draw(at: CGPoint(x: rect.midX - sz.width * 0.5, y: rect.midY - sz.height * 0.5), withAttributes: attrs)
                NSGraphicsContext.restoreGraphicsState()
            }
        }
    }

    /// Draws the interactive WeChat-green edit frame & corner handles when watermark drag mode is active.
    static func drawInteractiveFrame(for rect: CGRect, allowResize: Bool, in ctx: CGContext) {
        ctx.saveGState()
        defer { ctx.restoreGState() }

        let padded = rect.insetBy(dx: -3, dy: -3)
        ctx.setStrokeColor(WeSnapTheme.green.cgColor)
        ctx.setLineWidth(1.5)
        ctx.setLineDash(phase: 0, lengths: [4, 3])
        ctx.stroke(padded)
        ctx.setLineDash(phase: 0, lengths: [])

        if allowResize {
            for pt in cornerHandles(for: padded) {
                let r = CGRect(x: pt.x - 4.5, y: pt.y - 4.5, width: 9, height: 9)
                ctx.setFillColor(NSColor.white.cgColor)
                ctx.fillEllipse(in: r)
                ctx.setStrokeColor(WeSnapTheme.green.cgColor)
                ctx.setLineWidth(1.6)
                ctx.strokeEllipse(in: r)
            }
        }
    }

    /// Pure-CPU pre-rendered premultiplied BGRA watermark buffer storing ONLY the tight non-transparent ROI
    /// (~12 KB instead of 33 MB at 4K) for <0.05 ms in-place alpha blending without any GPU/CoreImage overhead.
    struct CachedBGRAOverlay: Sendable {
        /// Tightly packed BGRA pixels of dimensions `roiWidth × roiHeight` (row stride = `roiWidth * 4`).
        let bytes: [UInt8]
        let width: Int
        let height: Int
        let roiX0: Int
        let roiY0: Int
        let roiX1: Int
        let roiY1: Int

        var roiWidth: Int { max(0, roiX1 - roiX0) }
        var roiHeight: Int { max(0, roiY1 - roiY0) }
    }

    static func makeOverlayBGRA(
        config: WatermarkConfig,
        override: WatermarkSessionOverride?,
        pixelSize: CGSize,
        scaleFactor: CGFloat
    ) -> CachedBGRAOverlay? {
        let w = max(1, Int(pixelSize.width.rounded()))
        let h = max(1, Int(pixelSize.height.rounded()))
        guard hasRenderableContent(for: config) else {
            return CachedBGRAOverlay(bytes: [], width: w, height: h, roiX0: 0, roiY0: 0, roiX1: 0, roiY1: 0)
        }

        let safeScale = max(1.0, scaleFactor.isFinite ? scaleFactor : 1.0)
        let logicalBounds = CGRect(x: 0, y: 0, width: CGFloat(w) / safeScale, height: CGFloat(h) / safeScale)
        let wmRect = resolvedRect(for: config, override: override, in: logicalBounds)

        // Render strictly into a padded tight staging rect around `wmRect` (~64 KB instead of 33 MB at 4K).
        let baseScale = clampedScaleMultiplier(override?.scaleMultiplier ?? 1.0)
        let extraPadPt: CGFloat = max(12.0, config.clampedStrokeWidth * baseScale + 8.0)
        let padPx = Int(ceil(extraPadPt * safeScale))

        let stageCol0 = max(0, Int(floor(wmRect.minX * safeScale)) - padPx)
        let stageCol1 = min(w, Int(ceil(wmRect.maxX * safeScale)) + padPx)
        let stageRow0 = max(0, h - Int(ceil(wmRect.maxY * safeScale)) - padPx)
        let stageRow1 = min(h, h - Int(floor(wmRect.minY * safeScale)) + padPx)

        let stageW = stageCol1 - stageCol0
        let stageH = stageRow1 - stageRow0
        guard stageW > 0, stageH > 0 else {
            return CachedBGRAOverlay(bytes: [], width: w, height: h, roiX0: 0, roiY0: 0, roiX1: 0, roiY1: 0)
        }

        let stageBottomUserY = CGFloat(h - stageRow1)
        var stageBytes = [UInt8](repeating: 0, count: stageW * stageH * 4)
        let rendered: Bool = stageBytes.withUnsafeMutableBytes { rawBuf in
            guard let base = rawBuf.baseAddress,
                  let ctx = CGContext(
                    data: base,
                    width: stageW,
                    height: stageH,
                    bitsPerComponent: 8,
                    bytesPerRow: stageW * 4,
                    space: WeSnapTheme.sRGBColorSpace,
                    bitmapInfo: bitmapInfo
                  ) else { return false }
            ctx.translateBy(x: -CGFloat(stageCol0), y: -stageBottomUserY)
            ctx.scaleBy(x: safeScale, y: safeScale)
            draw(config: config, override: override, in: ctx, canvasRect: logicalBounds)
            return true
        }
        guard rendered else { return nil }

        // Trim staging buffer to the exact tight non-transparent bounding box.
        var minX = stageW, minY = stageH, maxX = -1, maxY = -1
        stageBytes.withUnsafeBufferPointer { buf in
            guard let ptr = buf.baseAddress else { return }
            for y in 0..<stageH {
                let rowOff = y * stageW * 4
                for x in 0..<stageW {
                    if ptr[rowOff + x * 4 + 3] != 0 {
                        if x < minX { minX = x }
                        if x > maxX { maxX = x }
                        if y < minY { minY = y }
                        if y > maxY { maxY = y }
                    }
                }
            }
        }
        if maxX < minX || maxY < minY {
            return CachedBGRAOverlay(bytes: [], width: w, height: h, roiX0: 0, roiY0: 0, roiX1: 0, roiY1: 0)
        }
        let roiW = maxX - minX + 1
        let roiH = maxY - minY + 1
        let roiRowBytes = roiW * 4
        let stageRowBytes = stageW * 4
        var compact = [UInt8](repeating: 0, count: roiH * roiRowBytes)
        stageBytes.withUnsafeBytes { srcRaw in
            compact.withUnsafeMutableBytes { dstRaw in
                guard let sPtr = srcRaw.baseAddress, let dPtr = dstRaw.baseAddress else { return }
                for dy in 0..<roiH {
                    let srcOff = (minY + dy) * stageRowBytes + minX * 4
                    let dstOff = dy * roiRowBytes
                    memcpy(dPtr + dstOff, sPtr + srcOff, roiRowBytes)
                }
            }
        }
        return CachedBGRAOverlay(
            bytes: compact,
            width: w,
            height: h,
            roiX0: stageCol0 + minX,
            roiY0: stageRow0 + minY,
            roiX1: stageCol0 + maxX + 1,
            roiY1: stageRow0 + maxY + 1
        )
    }
}
