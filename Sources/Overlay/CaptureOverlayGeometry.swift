import Cocoa

enum ResizeHandle: CaseIterable {
    case topLeft, top, topRight, right, bottomRight, bottom, bottomLeft, left
}

/// Pure geometry & conversion helpers extracted from `CaptureOverlayView` for deterministic testing.
enum CaptureOverlayGeometry {
    static func resizedRect(from orig: CGRect, handle: ResizeHandle, to pt: CGPoint, bounds: CGRect, minSide: CGFloat = 12) -> CGRect {
        let clampedPt = CGPoint(
            x: max(bounds.minX, min(bounds.maxX, pt.x)),
            y: max(bounds.minY, min(bounds.maxY, pt.y))
        )
        var minX = orig.minX, maxX = orig.maxX, minY = orig.minY, maxY = orig.maxY
        switch handle {
        case .topLeft:
            minX = min(clampedPt.x, maxX - minSide)
            maxY = max(clampedPt.y, minY + minSide)
        case .top:
            maxY = max(clampedPt.y, minY + minSide)
        case .topRight:
            maxX = max(clampedPt.x, minX + minSide)
            maxY = max(clampedPt.y, minY + minSide)
        case .right:
            maxX = max(clampedPt.x, minX + minSide)
        case .bottomRight:
            maxX = max(clampedPt.x, minX + minSide)
            minY = min(clampedPt.y, maxY - minSide)
        case .bottom:
            minY = min(clampedPt.y, maxY - minSide)
        case .bottomLeft:
            minX = min(clampedPt.x, maxX - minSide)
            minY = min(clampedPt.y, maxY - minSide)
        case .left:
            minX = min(clampedPt.x, maxX - minSide)
        }
        return CGRect(x: minX, y: minY, width: maxX - minX, height: maxY - minY).intersection(bounds)
    }

    static func buildRecordingMaskRegions(
        from annotations: [AnnotationItem],
        selectionRect: CGRect,
        solidMosaicMode: Bool
    ) -> [RecordingMaskRegion] {
        let rect = selectionRect.standardized
        guard rect.width >= 16, rect.height >= 16 else { return [] }
        var maskRegions: [RecordingMaskRegion] = []
        for item in annotations {
            switch item {
            case .mosaic(let points, let bw, let bs):
                for clipped in brushStrokeBoundingRects(points: points, brushWidth: bw, clipping: rect) {
                    maskRegions.append(RecordingMaskRegion(
                        rectNormalized: normalize(clipped, in: rect),
                        isSolid: solidMosaicMode,
                        blockSize: bs
                    ))
                }
            case .solidMask(let points, let bw, let color):
                let srgb = color.usingColorSpace(.sRGB) ?? color.usingColorSpace(.deviceRGB)
                let b = UInt8(max(0, min(255, Int(((srgb?.blueComponent ?? 0.12) * 255).rounded()))))
                let g = UInt8(max(0, min(255, Int(((srgb?.greenComponent ?? 0.11) * 255).rounded()))))
                let r = UInt8(max(0, min(255, Int(((srgb?.redComponent ?? 0.11) * 255).rounded()))))
                for clipped in brushStrokeBoundingRects(points: points, brushWidth: bw, clipping: rect) {
                    maskRegions.append(RecordingMaskRegion(
                        rectNormalized: normalize(clipped, in: rect),
                        isSolid: true,
                        solidBGRA: (b, g, r, 255)
                    ))
                }
            default:
                break
            }
        }
        return maskRegions
    }

    /// Extracts non-mask annotations (rectangle, ellipse, arrow, brush, text, emoji, image) translated into
    /// selection-local view coordinates so they remain visible and composited during GIF/MP4 recording.
    static func buildRecordingOverlayAnnotations(
        from annotations: [AnnotationItem],
        selectionRect: CGRect
    ) -> [AnnotationItem] {
        let rect = selectionRect.standardized
        guard rect.width >= 16, rect.height >= 16 else { return [] }
        return annotations.compactMap { item in
            switch item {
            case .mosaic, .solidMask:
                return nil
            default:
                return item.translated(by: -rect.minX, dy: -rect.minY)
            }
        }
    }

    private static func normalize(_ rect: CGRect, in selection: CGRect) -> CGRect {
        CGRect(
            x: (rect.minX - selection.minX) / selection.width,
            y: (rect.minY - selection.minY) / selection.height,
            width: rect.width / selection.width,
            height: rect.height / selection.height
        )
    }

    private static func brushStrokeBoundingRects(
        points: [CGPoint], brushWidth: CGFloat, clipping selection: CGRect
    ) -> [CGRect] {
        guard !points.isEmpty, brushWidth > 0 else { return [] }
        let radius = brushWidth * 0.5

        func clipped(_ rect: CGRect) -> CGRect {
            rect.intersection(selection)
        }

        if points.count == 1 {
            let p = points[0]
            let rect = clipped(CGRect(x: p.x - radius, y: p.y - radius, width: brushWidth, height: brushWidth))
            return (!rect.isNull && rect.width >= 1 && rect.height >= 1) ? [rect] : []
        }

        var result: [CGRect] = []
        let maxChunk = max(8, brushWidth * 2)
        for index in 1..<points.count {
            let start = points[index - 1]
            let end = points[index]
            let dx = end.x - start.x
            let dy = end.y - start.y
            let length = hypot(dx, dy)
            if length < 0.001 {
                let rect = clipped(CGRect(x: start.x - radius, y: start.y - radius, width: brushWidth, height: brushWidth))
                if !rect.isNull, rect.width >= 1, rect.height >= 1 { result.append(rect) }
                continue
            }
            let steps = max(1, Int(ceil(length / maxChunk)))
            for step in 0..<steps {
                let t0 = CGFloat(step) / CGFloat(steps)
                let t1 = CGFloat(step + 1) / CGFloat(steps)
                let ax = start.x + dx * t0
                let ay = start.y + dy * t0
                let bx = start.x + dx * t1
                let by = start.y + dy * t1
                let rect = clipped(CGRect(
                    x: min(ax, bx) - radius,
                    y: min(ay, by) - radius,
                    width: abs(bx - ax) + brushWidth,
                    height: abs(by - ay) + brushWidth
                ))
                if !rect.isNull, rect.width >= 1, rect.height >= 1 {
                    result.append(rect)
                }
            }
        }
        return result
    }

    static func textEditorFrame(
        at point: CGPoint,
        selectionRect: CGRect?,
        bounds: CGRect,
        fontSize: CGFloat
    ) -> CGRect {
        let selection = (selectionRect?.standardized ?? bounds)
        let inset: CGFloat = 4
        let availableWidth = max(1, selection.width - inset * 2)
        let minWidth = min(140, availableWidth)
        let x = max(selection.minX + inset, min(point.x, selection.maxX - inset - minWidth))
        let width = min(220, max(minWidth, selection.maxX - inset - x))
        let height = max(1, min(fontSize + 14, selection.height))
        let preferredY = min(point.y - fontSize - 8, selection.maxY - height)
        let y = max(selection.minY, preferredY)
        return NSRect(x: x, y: y, width: width, height: height)
    }

    @MainActor
    static func wrappedTextForStorage(from textView: NSTextView) -> String {
        let source = textView.string
        guard !source.isEmpty, let layoutManager = textView.layoutManager,
              let container = textView.textContainer else { return source }
        layoutManager.ensureLayout(for: container)
        let glyphCount = layoutManager.numberOfGlyphs
        guard glyphCount > 0 else { return source }
        let nsText = source as NSString
        var lines: [String] = []
        var glyphIndex = 0
        while glyphIndex < glyphCount {
            var effectiveGlyphRange = NSRange(location: 0, length: 0)
            _ = layoutManager.lineFragmentRect(forGlyphAt: glyphIndex, effectiveRange: &effectiveGlyphRange)
            guard effectiveGlyphRange.length > 0 else { break }
            let charRange = layoutManager.characterRange(forGlyphRange: effectiveGlyphRange, actualGlyphRange: nil)
            var line = charRange.location < nsText.length && NSMaxRange(charRange) <= nsText.length
                ? nsText.substring(with: charRange)
                : ""
            if line.hasSuffix("\r\n") {
                line.removeLast(2)
            } else if line.hasSuffix("\n") || line.hasSuffix("\r") {
                line.removeLast()
            }
            lines.append(line)
            glyphIndex = NSMaxRange(effectiveGlyphRange)
        }
        return lines.joined(separator: "\n")
    }

    static func toolbarPlacement(selectionRect: CGRect, toolbarSize: NSSize, bounds: CGRect) -> (frame: NSRect, styleBarBelow: Bool) {
        let rect = selectionRect.standardized
        var tx = rect.maxX - toolbarSize.width
        tx = max(10, min(tx, bounds.width - toolbarSize.width - 10))

        let margin: CGFloat = 10
        let tyBelow = rect.minY - toolbarSize.height - margin
        let styleBelow: Bool
        let ty: CGFloat
        if tyBelow >= 10 {
            ty = tyBelow
            styleBelow = true
        } else if rect.maxY + toolbarSize.height + margin <= bounds.height - 10 {
            ty = rect.maxY + margin
            styleBelow = false
        } else {
            ty = max(10, min(rect.minY + margin, bounds.height - toolbarSize.height - 10))
            styleBelow = true
        }
        return (NSRect(x: tx, y: ty, width: toolbarSize.width, height: toolbarSize.height), styleBelow)
    }

    static func ocrSidePanelFrame(
        beside rect: CGRect,
        bounds: CGRect,
        avoiding obstructions: [CGRect] = []
    ) -> NSRect {
        let panelW: CGFloat = min(380, max(300, bounds.width * 0.28))
        let panelH: CGFloat = min(bounds.height - 80, max(280, rect.height))
        let gap: CGFloat = 10

        let px: CGFloat
        if rect.maxX + gap + panelW <= bounds.width - 10 {
            px = rect.maxX + gap
        } else if rect.minX - gap - panelW >= 10 {
            px = rect.minX - gap - panelW
        } else {
            px = max(12, bounds.width - panelW - 16)
        }

        let preferredY = max(16, min(rect.maxY - panelH, bounds.height - panelH - 16))
        var candidates: [CGFloat] = [preferredY]
        for obstruction in obstructions {
            candidates.append(obstruction.minY - gap - panelH)
            candidates.append(obstruction.maxY + gap)
        }
        candidates.append(16)
        candidates.append(bounds.height - panelH - 16)
        var py = preferredY
        for candidate in candidates {
            let y = max(16, min(candidate, bounds.height - panelH - 16))
            let frame = NSRect(x: px, y: y, width: panelW, height: panelH)
            if !obstructions.contains(where: { frame.intersects($0) }) {
                py = y
                break
            }
        }
        return NSRect(x: px, y: py, width: panelW, height: panelH)
    }
}
