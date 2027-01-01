import Cocoa
import QuartzCore

extension CaptureOverlayView {
    // MARK: - 5-Layer GPU Scene Synchronization & Incremental Redraw

    func invalidateInteractiveOverlay() {
        interactiveOverlayView.needsDisplay = true
    }

    func syncSceneLayers(allowWatermarkRasterize: Bool) {
        CATransaction.begin()
        CATransaction.setDisableActions(true)

        let activeRect = (selectionRect ?? hoveredWindowRect)?.standardized
        let normalizedHole: CGRect? = (activeRect != nil && activeRect!.width > 1 && activeRect!.height > 1) ? activeRect : nil
        if normalizedHole != lastDimHoleRect || dimMaskLayer.path == nil {
            lastDimHoleRect = normalizedHole
            let path = CGMutablePath()
            path.addRect(bounds)
            if let hole = normalizedHole {
                path.addRect(hole)
            }
            dimMaskLayer.path = path
        }

        if let rect = selectionRect?.standardized, rect.width > 1, rect.height > 1 {
            selectionClipLayer.isHidden = false
            selectionClipLayer.frame = rect
            if !committedAnnotationsRect.isEmpty {
                committedAnnotationsLayer.frame = CGRect(
                    x: committedAnnotationsRect.minX - rect.minX,
                    y: committedAnnotationsRect.minY - rect.minY,
                    width: committedAnnotationsRect.width,
                    height: committedAnnotationsRect.height
                )
            }
            syncWatermarkLayerLocked(in: rect, allowRasterize: allowWatermarkRasterize)
        } else {
            selectionClipLayer.isHidden = true
            watermarkLayer.isHidden = true
        }

        CATransaction.commit()
    }

    func syncWatermarkLayer(allowRasterize: Bool) {
        guard let rect = selectionRect?.standardized, rect.width > 1, rect.height > 1 else {
            CATransaction.begin()
            CATransaction.setDisableActions(true)
            watermarkLayer.isHidden = true
            CATransaction.commit()
            return
        }
        CATransaction.begin()
        CATransaction.setDisableActions(true)
        syncWatermarkLayerLocked(in: rect, allowRasterize: allowRasterize)
        CATransaction.commit()
    }

    private func syncWatermarkLayerLocked(in rect: CGRect, allowRasterize: Bool) {
        guard shouldShowWatermarkInOverlay else {
            watermarkLayer.isHidden = true
            return
        }
        let wmCfg = AppSettings.shared.watermarkConfig
        let wmRect = WatermarkRenderer.resolvedRect(for: wmCfg, override: watermarkOverride, in: rect)
        guard wmRect.width >= 1, wmRect.height >= 1 else {
            watermarkLayer.isHidden = true
            return
        }

        let pad = watermarkRasterPadding
        let targetW = wmRect.width + pad * 2
        let targetH = wmRect.height + pad * 2
        let scale = captured.scaleFactor
        let key = WatermarkRasterKey(
            config: wmCfg,
            widthPx: max(1, Int((targetW * scale).rounded())),
            heightPx: max(1, Int((targetH * scale).rounded())),
            scaleFactor: scale
        )

        if watermarkLayer.contents == nil || (allowRasterize && key != watermarkRasterKey) {
            if let ctx = CGContext(
                data: nil,
                width: key.widthPx,
                height: key.heightPx,
                bitsPerComponent: 8,
                bytesPerRow: 0,
                space: WeSnapTheme.sRGBColorSpace,
                bitmapInfo: Self.bitmapInfo
            ) {
                ctx.interpolationQuality = .high
                ctx.scaleBy(x: scale, y: scale)
                ctx.translateBy(x: -wmRect.minX + pad, y: -wmRect.minY + pad)
                WatermarkRenderer.draw(config: wmCfg, override: watermarkOverride, in: ctx, canvasRect: rect)
                watermarkLayer.contents = ctx.makeImage()
                watermarkRasterKey = key
            }
        }

        watermarkLayer.isHidden = false
        watermarkLayer.frame = CGRect(
            x: wmRect.minX - rect.minX - pad,
            y: wmRect.minY - rect.minY - pad,
            width: targetW,
            height: targetH
        )
    }

    private func annotationPadding(for item: AnnotationItem) -> CGFloat {
        switch item {
        case .rectangle(_, _, let lw), .ellipse(_, _, let lw), .brush(_, _, let lw), .line(_, _, _, _, let lw), .polyline(_, _, let lw):
            return lw + 8
        case .arrow(_, _, _, let lw):
            return max(20, lw * 5)
        case .mosaic(_, let bw, _), .solidMask(_, let bw, _):
            return bw + 8
        case .text, .emoji, .image:
            return 12
        }
    }

    /// Re-rasterizes committed annotations (excluding any currently dragged item) into a tight offscreen CGImage.
    /// Runs ONLY on annotation commit/undo/redo/move-finish — NEVER during 120Hz cursor movement or drafting.
    func rebuildCommittedAnnotationsLayer(excludingIndex: Int? = nil) {
        let items = annotationStore.annotations
        let cache = annotationStore.boundsCache
        var unionRect = CGRect.null
        for (idx, item) in items.enumerated() {
            if idx == excludingIndex { continue }
            let pad = annotationPadding(for: item)
            let b = (cache.indices.contains(idx) ? cache[idx] : item.boundingRect())
                .insetBy(dx: -pad, dy: -pad)
            unionRect = unionRect.isNull ? b : unionRect.union(b)
        }

        let clipped = unionRect.isNull ? .zero : unionRect.integral.intersection(bounds)
        guard !clipped.isNull, clipped.width >= 1, clipped.height >= 1 else {
            committedAnnotationsRect = .zero
            CATransaction.begin()
            CATransaction.setDisableActions(true)
            committedAnnotationsLayer.contents = nil
            committedAnnotationsLayer.frame = .zero
            CATransaction.commit()
            return
        }

        let scale = captured.scaleFactor
        let pxW = max(1, Int((clipped.width * scale).rounded()))
        let pxH = max(1, Int((clipped.height * scale).rounded()))
        guard let ctx = CGContext(
            data: nil,
            width: pxW,
            height: pxH,
            bitsPerComponent: 8,
            bytesPerRow: 0,
            space: WeSnapTheme.sRGBColorSpace,
            bitmapInfo: Self.bitmapInfo
        ) else { return }

        ctx.interpolationQuality = .high
        ctx.scaleBy(x: scale, y: scale)
        ctx.translateBy(x: -clipped.minX, y: -clipped.minY)
        let visibleItems: [AnnotationItem] = items.enumerated().compactMap { idx, item in
            idx == excludingIndex ? nil : item
        }
        let previewCache = effectivePreviewPixelatedCache()
        AnnotationRenderer.drawAnnotations(visibleItems, in: ctx, viewBounds: bounds, pixelatedCache: previewCache)

        committedAnnotationsRect = clipped
        CATransaction.begin()
        CATransaction.setDisableActions(true)
        committedAnnotationsLayer.contents = ctx.makeImage()
        if let rect = selectionRect?.standardized {
            committedAnnotationsLayer.frame = CGRect(
                x: clipped.minX - rect.minX,
                y: clipped.minY - rect.minY,
                width: clipped.width,
                height: clipped.height
            )
        }
        CATransaction.commit()
    }

    // MARK: - Layer 5: Lightweight Interactive Overlay Drawing

    func drawInteractiveOverlay(in ctx: CGContext) {
        if let rect = selectionRect?.standardized {
            let previewCache = effectivePreviewPixelatedCache(extraDraft: draftAnnotation)
            ctx.saveGState()
            ctx.clip(to: rect)
            if !liveTextHighlightRects.isEmpty {
                ctx.setFillColor(Self.liveTextHighlightFillCGColor)
                ctx.setStrokeColor(Self.liveTextHighlightStrokeCGColor)
                ctx.setLineWidth(1.0)
                for hRect in liveTextHighlightRects {
                    let padded = hRect.insetBy(dx: -1.5, dy: -1.5)
                    let p = CGPath(roundedRect: padded, cornerWidth: 3, cornerHeight: 3, transform: nil)
                    ctx.addPath(p)
                    ctx.fillPath()
                    ctx.addPath(p)
                    ctx.strokePath()
                }
            }
            if let movingIdx = movingAnnotationIndex, annotationStore.indices.contains(movingIdx) {
                let moving = annotationStore[movingIdx]
                AnnotationRenderer.draw(item: moving, in: ctx, viewBounds: bounds, pixelatedCache: previewCache)
                if case .mosaic = moving {
                    for solid in annotationStore.solidMasks {
                        AnnotationRenderer.draw(item: solid, in: ctx, viewBounds: bounds, pixelatedCache: previewCache)
                    }
                }
            }
            if let draft = draftAnnotation {
                AnnotationRenderer.draw(item: draft, in: ctx, viewBounds: bounds, pixelatedCache: previewCache)
                if case .emoji(let emojiRect, _) = draft {
                    drawEmojiPlacementOutline(for: emojiRect.standardized, in: ctx)
                }
                if case .mosaic = draft {
                    for solid in annotationStore.solidMasks {
                        AnnotationRenderer.draw(item: solid, in: ctx, viewBounds: bounds, pixelatedCache: previewCache)
                    }
                }
            }
            if isShowingEmojiGhost, activeTool == .emoji, draftAnnotation == nil {
                drawEmojiGhostPreview(in: ctx, selectionRect: rect)
            }
            if !polylineDraftPoints.isEmpty {
                drawActivePolylineDraft(in: ctx)
            }
            if let hoverIdx = hoveredAnnotationIndex,
               annotationStore.indices.contains(hoverIdx),
               draftAnnotation == nil,
               polylineDraftPoints.isEmpty,
               activeTextView == nil {
                drawAnnotationHoverOverlay(for: annotationStore[hoverIdx], hoveredHandle: hoveredAnnotationHandle, in: ctx)
            }
            if shouldShowWatermarkInOverlay && isWatermarkEditMode {
                let wmCfg = AppSettings.shared.watermarkConfig
                let wmRect = WatermarkRenderer.resolvedRect(for: wmCfg, override: watermarkOverride, in: rect)
                WatermarkRenderer.drawInteractiveFrame(for: wmRect, allowResize: true, in: ctx)
            }
            ctx.restoreGState()

            drawSelectionChrome(in: ctx, rect: rect, isFinalized: true)
            let badgeRect = drawDimensionBadge(for: rect)
            if activeTool == .emoji && draftAnnotation == nil {
                drawEmojiPlacementHint(in: rect, avoiding: badgeRect)
            }
        } else if let hover = hoveredWindowRect?.standardized {
            drawSelectionChrome(in: ctx, rect: hover, isFinalized: false)
            drawDimensionBadge(for: hover)
        }

        let showMagnifier: Bool
        switch dragMode {
        case .creatingSelection, .resizingSelection: showMagnifier = true
        case .none: showMagnifier = (selectionRect == nil)
        default: showMagnifier = false
        }
        if showMagnifier && privacyMasks.isEmpty {
            drawMagnifier(in: ctx, at: currentMousePoint)
        }
    }

    private func drawSelectionChrome(in ctx: CGContext, rect: CGRect, isFinalized: Bool) {
        ctx.saveGState()
        ctx.setStrokeColor(weChatGreen.cgColor)
        ctx.setLineWidth(isFinalized ? 1.5 : 2.5)
        ctx.stroke(rect)

        if isFinalized && activeTool == .none {
            for handle in ResizeHandle.allCases {
                let pt = point(for: handle, in: rect)
                let hRect = CGRect(x: pt.x - handleSize / 2, y: pt.y - handleSize / 2, width: handleSize, height: handleSize)
                ctx.setFillColor(NSColor.white.cgColor)
                ctx.fillEllipse(in: hRect)
                ctx.setStrokeColor(weChatGreen.cgColor)
                ctx.setLineWidth(1.5)
                ctx.strokeEllipse(in: hRect)
            }
        }
        ctx.restoreGState()
    }

    private func drawAnnotationHoverOverlay(for item: AnnotationItem, hoveredHandle: AnnotationHandle?, in ctx: CGContext) {
        ctx.saveGState()
        let selectionBox: CGRect?
        switch item {
        case .text: selectionBox = item.boundingRect().insetBy(dx: -4, dy: -2)
        case .emoji, .image: selectionBox = item.boundingRect()
        default: selectionBox = nil
        }
        if let box = selectionBox {
            let dashed = CGPath(roundedRect: box, cornerWidth: 4, cornerHeight: 4, transform: nil)
            ctx.addPath(dashed)
            ctx.setStrokeColor(weChatGreen.withAlphaComponent(0.85).cgColor)
            ctx.setLineWidth(1.2)
            ctx.setLineDash(phase: 0, lengths: [4, 3])
            ctx.strokePath()
            ctx.setLineDash(phase: 0, lengths: [])
        }

        let editable = item.editableHandles()
        if !editable.isEmpty {
            for entry in editable {
                let isHot = (hoveredHandle == entry.handle)
                let dotR: CGFloat = isHot ? 5.5 : 4.5
                let dotRect = CGRect(x: entry.point.x - dotR, y: entry.point.y - dotR, width: dotR * 2, height: dotR * 2)
                ctx.setFillColor((isHot ? weChatGreen : NSColor.white).cgColor)
                ctx.fillEllipse(in: dotRect)
                ctx.setStrokeColor((isHot ? NSColor.white : weChatGreen).cgColor)
                ctx.setLineWidth(1.8)
                ctx.strokeEllipse(in: dotRect)
            }
        } else {
            let dotR: CGFloat = 4.5
            for pt in item.hoverHandles() {
                let dotRect = CGRect(x: pt.x - dotR, y: pt.y - dotR, width: dotR * 2, height: dotR * 2)
                ctx.setFillColor(NSColor.white.cgColor)
                ctx.fillEllipse(in: dotRect)
                ctx.setStrokeColor(weChatGreen.cgColor)
                ctx.setLineWidth(1.8)
                ctx.strokeEllipse(in: dotRect)
            }
        }
        ctx.restoreGState()
    }

    private func drawEmojiPlacementOutline(for emojiRect: CGRect, in ctx: CGContext) {
        ctx.saveGState()
        let path = CGPath(roundedRect: emojiRect, cornerWidth: 6, cornerHeight: 6, transform: nil)
        ctx.addPath(path)
        ctx.setFillColor(weChatGreen.withAlphaComponent(0.06).cgColor)
        ctx.fillPath()
        ctx.addPath(path)
        ctx.setStrokeColor(weChatGreen.withAlphaComponent(0.88).cgColor)
        ctx.setLineWidth(1.4)
        ctx.setLineDash(phase: 0, lengths: [4, 3])
        ctx.strokePath()
        ctx.restoreGState()
    }

    private func drawEmojiGhostPreview(in ctx: CGContext, selectionRect rect: CGRect) {
        let symbol = toolbar.selectedEmoji
        guard !symbol.isEmpty else { return }
        let ghostRect = defaultEmojiPlacementRect(centeredAt: currentMousePoint, in: rect)
        guard ghostRect.width >= 2, ghostRect.height >= 2 else { return }
        drawEmojiPlacementOutline(for: ghostRect, in: ctx)
        ctx.saveGState()
        ctx.setAlpha(0.76)
        AnnotationRenderer.draw(
            item: .emoji(rect: ghostRect, symbol: symbol),
            in: ctx,
            viewBounds: bounds,
            pixelatedCache: [:]
        )
        ctx.restoreGState()
    }

    private func drawEmojiPlacementHint(in rect: CGRect, avoiding badgeRect: CGRect) {
        let text = "已选 \(toolbar.selectedEmoji) · 单击选区放置，按住拖拽可定大小" as NSString
        let textSize = text.size(withAttributes: Self.emojiHintAttrs)
        let padX: CGFloat = 12
        let padY: CGFloat = 5
        let pillW = ceil(textSize.width + padX * 2)
        let pillH = ceil(textSize.height + padY * 2)
        guard rect.width >= pillW + 16, rect.height >= pillH + 24 else { return }

        var px = rect.midX - pillW * 0.5
        var py = rect.maxY - pillH - 10
        var pillRect = CGRect(x: px.rounded(), y: py.rounded(), width: pillW, height: pillH)
        if pillRect.intersects(badgeRect.insetBy(dx: -6, dy: -4)) {
            py = badgeRect.minY - pillH - 8
            guard py >= rect.minY + 8 else { return }
            pillRect = CGRect(x: px.rounded(), y: py.rounded(), width: pillW, height: pillH)
        }
        px = max(rect.minX + 8, min(pillRect.minX, rect.maxX - pillW - 8))
        pillRect.origin.x = px.rounded()

        let path = NSBezierPath(roundedRect: pillRect, xRadius: pillH * 0.5, yRadius: pillH * 0.5)
        Self.badgeFillColor.setFill()
        path.fill()
        weChatGreen.withAlphaComponent(0.35).setStroke()
        path.lineWidth = 1.0
        path.stroke()
        text.draw(
            at: NSPoint(x: pillRect.minX + padX, y: pillRect.minY + padY),
            withAttributes: Self.emojiHintAttrs
        )
    }

    @discardableResult
    private func drawDimensionBadge(for rect: CGRect) -> CGRect {
        let w = Int((rect.width * captured.scaleFactor).rounded())
        let h = Int((rect.height * captured.scaleFactor).rounded())
        let text = "\(w) × \(h)" as NSString
        let textSize = text.size(withAttributes: Self.dimensionBadgeAttrs)
        let badgeW = textSize.width + 16
        let badgeH = textSize.height + 8
        var bx = rect.minX
        var by = rect.maxY + 8
        if by + badgeH > bounds.maxY - 6 {
            by = rect.maxY - badgeH - 8
        }
        bx = max(6, min(bx, bounds.maxX - badgeW - 6))

        let bgRect = CGRect(x: bx, y: by, width: badgeW, height: badgeH)
        let path = NSBezierPath(roundedRect: bgRect, xRadius: 6, yRadius: 6)
        Self.badgeFillColor.setFill()
        path.fill()
        Self.badgeBorderColor.setStroke()
        path.lineWidth = 0.75
        path.stroke()
        text.draw(at: NSPoint(x: bx + 8, y: by + 4), withAttributes: Self.dimensionBadgeAttrs)
        return bgRect
    }

    private func drawMagnifier(in ctx: CGContext, at pt: CGPoint) {
        let loupeW: CGFloat = 128
        let loupeH: CGFloat = 96
        let infoH: CGFloat = 40
        let totalH = loupeH + infoH

        var ox = pt.x + 20
        var oy = pt.y - totalH - 20
        if ox + loupeW > bounds.maxX - 10 { ox = pt.x - loupeW - 20 }
        if oy < 10 { oy = pt.y + 20 }

        let cardRect = CGRect(x: ox, y: oy, width: loupeW, height: totalH)
        let imageRect = CGRect(x: ox, y: oy + infoH, width: loupeW, height: loupeH)

        ctx.saveGState()
        let rounded = CGPath(roundedRect: cardRect, cornerWidth: 8, cornerHeight: 8, transform: nil)
        ctx.addPath(rounded)
        ctx.clip()

        let scaleX = bounds.width > 0 ? CGFloat(captured.cgImage.width) / bounds.width : captured.scaleFactor
        let scaleY = bounds.height > 0 ? CGFloat(captured.cgImage.height) / bounds.height : captured.scaleFactor
        let px = max(0, min(captured.cgImage.width - 1, Int((pt.x * scaleX).rounded())))
        let pyTop = max(0, min(captured.cgImage.height - 1, Int(((bounds.height - pt.y) * scaleY).rounded())))
        let sampleW = min(24, max(1, captured.cgImage.width))
        let sampleH = min(18, max(1, captured.cgImage.height))
        let cropX = max(0, min(captured.cgImage.width - sampleW, px - sampleW / 2))
        let cropY = max(0, min(captured.cgImage.height - sampleH, pyTop - sampleH / 2))

        if let patch = captured.cgImage.cropping(to: CGRect(x: cropX, y: cropY, width: sampleW, height: sampleH)) {
            ctx.interpolationQuality = .none
            ctx.draw(patch, in: imageRect)
        }

        // Crosshair tracks exact cursor pixel even when crop clamps near screen edges.
        let relX = (CGFloat(px - cropX) + 0.5) / CGFloat(sampleW)
        let relYFromBottom = 1.0 - (CGFloat(pyTop - cropY) + 0.5) / CGFloat(sampleH)
        let crossX = imageRect.minX + relX * imageRect.width
        let crossY = imageRect.minY + relYFromBottom * imageRect.height

        ctx.setStrokeColor(weChatGreen.withAlphaComponent(0.9).cgColor)
        ctx.setLineWidth(1.5)
        ctx.move(to: CGPoint(x: crossX, y: imageRect.minY))
        ctx.addLine(to: CGPoint(x: crossX, y: imageRect.maxY))
        ctx.move(to: CGPoint(x: imageRect.minX, y: crossY))
        ctx.addLine(to: CGPoint(x: imageRect.maxX, y: crossY))
        ctx.strokePath()

        ctx.setFillColor(WeSnapTheme.floatingCardBg.cgColor)
        ctx.fill(CGRect(x: ox, y: oy, width: loupeW, height: infoH))
        ctx.setFillColor(WeSnapTheme.groupedCardBorder.cgColor)
        ctx.fill(CGRect(x: ox, y: oy + infoH - 0.75, width: loupeW, height: 0.75))

        let hex = sampledHexColor(atPixelX: px, pixelYTop: pyTop)
        (hex as NSString).draw(in: CGRect(x: ox + 4, y: oy + 12, width: loupeW - 8, height: infoH - 16), withAttributes: Self.magnifierHexAttrs)
        ctx.restoreGState()

        ctx.saveGState()
        ctx.addPath(rounded)
        ctx.setStrokeColor(Self.magnifierBorderCGColor)
        ctx.setLineWidth(1.0)
        ctx.strokePath()
        ctx.restoreGState()
    }
}
