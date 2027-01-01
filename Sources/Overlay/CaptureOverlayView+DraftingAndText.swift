import Cocoa

/// Inline text editor with its own isolated undo stack so ⌘Z while typing never
/// pops an unrelated canvas annotation (and vice versa once text is committed).
final class InlineAnnotationTextView: NSTextView {
    private let textUndoManager = UndoManager()
    override var undoManager: UndoManager? { textUndoManager }
}

extension CaptureOverlayView {
    // MARK: - Annotation Drafting & Inline Text

    func clampedToSelection(_ pt: CGPoint) -> CGPoint {
        guard let rect = selectionRect?.standardized else { return pt }
        return CGPoint(
            x: max(rect.minX, min(rect.maxX, pt.x)),
            y: max(rect.minY, min(rect.maxY, pt.y))
        )
    }

    func resolvedPolylinePoint(for pt: CGPoint, shiftPressed: Bool) -> CGPoint {
        let clamped = clampedToSelection(pt)
        guard shiftPressed, let anchor = polylineDraftPoints.last else { return clamped }
        let snapped = AnnotationItem.constrainedLinePoint(
            from: anchor,
            to: clamped,
            orientation: .polyline,
            snapAxis: true
        )
        return clampedToSelection(snapped)
    }

    func commitActivePolyline() {
        guard !polylineDraftPoints.isEmpty else { return }
        let pts = polylineDraftPoints
        polylineDraftPoints.removeAll()
        polylinePreviewPoint = nil
        let item = AnnotationItem.polyline(points: pts, color: style.color, lineWidth: style.lineWidth)
        if item.isMeaningful {
            annotationStore.commitNew(item)
            toolbar.setUndoRedoEnabled(canUndo: annotationStore.canUndo, canRedo: annotationStore.canRedo)
            rebuildCommittedAnnotationsLayer()
        }
        if let rect = selectionRect {
            updateCursorForSelection(at: currentMousePoint, in: rect)
        }
        invalidateInteractiveOverlay()
    }

    func discardActivePolyline() {
        guard !polylineDraftPoints.isEmpty || polylinePreviewPoint != nil else { return }
        polylineDraftPoints.removeAll()
        polylinePreviewPoint = nil
        if let rect = selectionRect {
            updateCursorForSelection(at: currentMousePoint, in: rect)
        }
        invalidateInteractiveOverlay()
    }

    func drawActivePolylineDraft(in ctx: CGContext) {
        guard !polylineDraftPoints.isEmpty else { return }
        ctx.saveGState()
        if polylineDraftPoints.count >= 2 {
            let committedPart = AnnotationItem.polyline(
                points: polylineDraftPoints,
                color: style.color,
                lineWidth: style.lineWidth
            )
            AnnotationRenderer.draw(item: committedPart, in: ctx, viewBounds: bounds, pixelatedCache: pixelatedCache)
        }
        if let last = polylineDraftPoints.last, let preview = polylinePreviewPoint,
           hypot(preview.x - last.x, preview.y - last.y) >= 1.0 {
            ctx.setStrokeColor(style.color.withAlphaComponent(0.75).cgColor)
            ctx.setLineWidth(style.lineWidth)
            ctx.setLineCap(.round)
            ctx.beginPath()
            ctx.move(to: last)
            ctx.addLine(to: preview)
            ctx.strokePath()
        }
        let dotR: CGFloat = 4.0
        for pt in polylineDraftPoints {
            let dotRect = CGRect(x: pt.x - dotR, y: pt.y - dotR, width: dotR * 2, height: dotR * 2)
            ctx.setFillColor(NSColor.white.cgColor)
            ctx.fillEllipse(in: dotRect)
            ctx.setStrokeColor(weChatGreen.cgColor)
            ctx.setLineWidth(1.6)
            ctx.strokeEllipse(in: dotRect)
        }
        ctx.restoreGState()
    }

    func applyHandleAdjustment(
        index: Int,
        handle: AnnotationHandle,
        originalItem: AnnotationItem,
        to pt: CGPoint,
        shiftPressed: Bool
    ) {
        guard annotationStore.indices.contains(index) else { return }
        let clampToSelection: Bool
        switch originalItem {
        case .arrow, .line, .polyline, .rectangle, .ellipse, .emoji, .image:
            clampToSelection = true
        default:
            clampToSelection = false
        }
        var targetPt = clampToSelection ? clampedToSelection(pt) : pt
        if shiftPressed, case .line(let s, let e, .free, _, _) = originalItem {
            let anchor = (handle == .lineStart) ? e : s
            targetPt = clampedToSelection(
                AnnotationItem.constrainedLinePoint(from: anchor, to: targetPt, orientation: .free, snapAxis: true)
            )
        }
        let updated = originalItem.adjustingHandle(handle, to: targetPt, clampedTo: selectionRect?.standardized)
        annotationStore.setTransient(updated, at: index)
        hoveredAnnotationIndex = index
        hoveredAnnotationHandle = handle
        setCursorIfNeeded(.crosshair)
    }

    func startDraftAnnotation(at pt: CGPoint) {
        switch activeTool {
        case .rectangle:
            draftAnnotation = .rectangle(rect: CGRect(origin: pt, size: .zero), color: style.color, lineWidth: style.lineWidth)
        case .ellipse:
            draftAnnotation = .ellipse(rect: CGRect(origin: pt, size: .zero), color: style.color, lineWidth: style.lineWidth)
        case .arrow:
            draftAnnotation = .arrow(start: pt, end: pt, color: style.color, lineWidth: style.lineWidth)
        case .line:
            draftAnnotation = .line(start: pt, end: pt, orientation: style.lineOrientation, color: style.color, lineWidth: style.lineWidth)
        case .brush:
            draftAnnotation = .brush(points: [pt], color: style.color, lineWidth: style.lineWidth)
        case .mosaic:
            ensureMosaicCache(for: style.mosaicBlockSize)
            let brushW = style.mosaicBlockSize * 2
            draftAnnotation = .mosaic(points: [pt], brushWidth: brushW, blockSize: style.mosaicBlockSize)
        case .solidMask:
            let brushW = style.mosaicBlockSize * 1.4
            draftAnnotation = .solidMask(points: [pt], brushWidth: brushW, color: style.color)
        default:
            break
        }
    }

    func updateDraftAnnotation(start: CGPoint, current: CGPoint, shiftPressed: Bool = false) {
        switch activeTool {
        case .rectangle:
            let r = CGRect(
                x: min(start.x, current.x),
                y: min(start.y, current.y),
                width: abs(current.x - start.x),
                height: abs(current.y - start.y)
            )
            draftAnnotation = .rectangle(rect: r, color: style.color, lineWidth: style.lineWidth)
        case .ellipse:
            let r = CGRect(
                x: min(start.x, current.x),
                y: min(start.y, current.y),
                width: abs(current.x - start.x),
                height: abs(current.y - start.y)
            )
            draftAnnotation = .ellipse(rect: r, color: style.color, lineWidth: style.lineWidth)
        case .arrow:
            draftAnnotation = .arrow(start: start, end: current, color: style.color, lineWidth: style.lineWidth)
        case .line:
            let clamped = clampedToSelection(current)
            let constrained = AnnotationItem.constrainedLinePoint(
                from: start,
                to: clamped,
                orientation: style.lineOrientation,
                snapAxis: shiftPressed
            )
            let finalEnd = clampedToSelection(constrained)
            draftAnnotation = .line(
                start: start,
                end: finalEnd,
                orientation: style.lineOrientation,
                color: style.color,
                lineWidth: style.lineWidth
            )
        case .brush:
            if case .brush(var pts, let c, let lw) = draftAnnotation {
                if let last = pts.last, hypot(current.x - last.x, current.y - last.y) < 1.5 { return }
                pts.append(current)
                draftAnnotation = .brush(points: pts, color: c, lineWidth: lw)
            }
        case .mosaic:
            if case .mosaic(var pts, let bw, let bs) = draftAnnotation {
                if let last = pts.last, hypot(current.x - last.x, current.y - last.y) < 2.0 { return }
                pts.append(current)
                draftAnnotation = .mosaic(points: pts, brushWidth: bw, blockSize: bs)
            }
        case .solidMask:
            if case .solidMask(var pts, let bw, let c) = draftAnnotation {
                if let last = pts.last, hypot(current.x - last.x, current.y - last.y) < 2.0 { return }
                pts.append(current)
                draftAnnotation = .solidMask(points: pts, brushWidth: bw, color: c)
            }
        default:
            break
        }
    }

    private func configureInlineTextView(_ tv: InlineAnnotationTextView, fontSize: CGFloat, textColor: NSColor) {
        tv.allowsUndo = true
        tv.font = NSFont.systemFont(ofSize: fontSize, weight: .semibold)
        tv.textColor = textColor
        tv.insertionPointColor = textColor
        tv.drawsBackground = true
        applyTextEditorContrastBackground(to: tv, textColor: textColor)
        tv.wantsLayer = true
        tv.layer?.borderColor = weChatGreen.cgColor
        tv.layer?.borderWidth = 1.2
        tv.layer?.cornerRadius = 5
        tv.isRichText = false
        tv.isVerticallyResizable = true
        tv.isHorizontallyResizable = false
        tv.delegate = self
    }

    func beginTextEditor(at pt: CGPoint) {
        commitActiveTextEditor()
        editingTextAnnotationIndex = nil
        editingTextOriginalItem = nil
        activeTextFontSize = style.fontSize
        activeTextColor = style.color
        let frame = CaptureOverlayGeometry.textEditorFrame(
            at: pt,
            selectionRect: selectionRect,
            bounds: bounds,
            fontSize: activeTextFontSize
        )
        let tv = InlineAnnotationTextView(frame: frame)
        configureInlineTextView(tv, fontSize: activeTextFontSize, textColor: activeTextColor)
        addSubview(tv, positioned: .below, relativeTo: toolbar)
        window?.makeFirstResponder(tv)
        activeTextView = tv
    }

    func beginEditingExistingTextAnnotation(at index: Int) {
        guard annotationStore.indices.contains(index),
              case .text(let origin, let text, let color, let fontSize) = annotationStore[index] else { return }
        commitActiveTextEditor()
        editingTextAnnotationIndex = index
        editingTextOriginalItem = annotationStore[index]
        activeTextFontSize = fontSize
        activeTextColor = color

        let selection = selectionRect?.standardized ?? bounds
        let inset: CGFloat = 4
        let existingBox = annotationStore[index].boundingRect()
        let availableW = max(1, selection.width - inset * 2)
        let desiredW = min(availableW, max(min(140, availableW), existingBox.width + 24))
        let clampedX = max(selection.minX + inset, min(origin.x - inset, selection.maxX - inset - desiredW))
        let desiredH = max(1, min(selection.height, max(fontSize + 14, existingBox.height + 10)))
        let clampedY = max(selection.minY, min(origin.y - inset, selection.maxY - desiredH))
        let frame = NSRect(x: clampedX, y: clampedY, width: desiredW, height: desiredH)

        rebuildCommittedAnnotationsLayer(excludingIndex: index)
        let tv = InlineAnnotationTextView(frame: frame)
        configureInlineTextView(tv, fontSize: fontSize, textColor: color)
        tv.string = text
        tv.setSelectedRange(NSRange(location: (text as NSString).length, length: 0))
        addSubview(tv, positioned: .below, relativeTo: toolbar)
        window?.makeFirstResponder(tv)
        activeTextView = tv
        resizeActiveTextViewToFit()
    }

    func applyTextEditorContrastBackground(to tv: NSTextView, textColor: NSColor) {
        let rgb = textColor.usingColorSpace(.sRGB)
        let isVeryLightText = (rgb?.brightnessComponent ?? 0) > 0.85 && (rgb?.saturationComponent ?? 1) < 0.2
        tv.backgroundColor = isVeryLightText
            ? NSColor(srgbRed: 0.12, green: 0.12, blue: 0.12, alpha: 0.55)
            : NSColor(srgbRed: 0.99, green: 0.99, blue: 0.99, alpha: 0.90)
    }

    func resizeActiveTextViewToFit() {
        guard let tv = activeTextView, let layoutManager = tv.layoutManager, let container = tv.textContainer else { return }
        let selection = selectionRect?.standardized ?? bounds
        let inset: CGFloat = 4
        let availW = max(1, selection.maxX - inset - tv.frame.minX)
        let minW = min(140, availW)
        let maxPreferredW = (editingTextAnnotationIndex != nil) ? availW : min(220, availW)
        let font = tv.font ?? NSFont.systemFont(ofSize: activeTextFontSize, weight: .semibold)
        let naturalTextW = tv.string.isEmpty
            ? 0
            : (tv.string as NSString).size(withAttributes: [.font: font]).width
        let targetW = min(availW, max(minW, min(maxPreferredW, naturalTextW + 24)))
        if abs(tv.frame.width - targetW) > 1 {
            tv.frame.size.width = targetW
        }
        layoutManager.ensureLayout(for: container)
        let used = layoutManager.usedRect(for: container)
        let newW = min(availW, max(minW, min(maxPreferredW, max(naturalTextW, used.width) + 24)))
        let newH = max(1, min(selection.height, max(activeTextFontSize + 14, used.height + 10)))
        if abs(tv.frame.width - newW) > 1 || abs(tv.frame.height - newH) > 1 {
            let topY = tv.frame.maxY
            tv.frame = NSRect(
                x: tv.frame.minX,
                y: max(selection.minY, topY - newH),
                width: newW,
                height: newH
            )
        }
    }

    func textDidChange(_ notification: Notification) {
        resizeActiveTextViewToFit()
    }

    func textView(_ textView: NSTextView, doCommandBy commandSelector: Selector) -> Bool {
        if commandSelector == #selector(NSResponder.cancelOperation(_:)) {
            commitActiveTextEditor()
            return true
        }
        if commandSelector == #selector(NSResponder.insertNewline(_:)),
           let event = NSApp.currentEvent,
           event.modifierFlags.contains(.command) {
            commitActiveTextEditor()
            return true
        }
        return false
    }

    func commitActiveTextEditor() {
        guard let tv = activeTextView else { return }
        let text = CaptureOverlayGeometry.wrappedTextForStorage(from: tv)
            .trimmingCharacters(in: .whitespacesAndNewlines)
        let frameOrigin = CGPoint(x: tv.frame.minX + 4, y: tv.frame.minY + 4)
        let editingIdx = editingTextAnnotationIndex
        let originalItem = editingTextOriginalItem
        let committedFontSize = activeTextFontSize
        let committedColor = activeTextColor

        tv.removeFromSuperview()
        activeTextView = nil
        editingTextAnnotationIndex = nil
        editingTextOriginalItem = nil
        window?.makeFirstResponder(self)

        if let idx = editingIdx, let original = originalItem, annotationStore.indices.contains(idx) {
            if !text.isEmpty {
                // Preserve exact original origin when geometry-affecting fields (text & fontSize)
                // did not change, preventing spurious 1-2pt drift or phantom Undo entries.
                let resolvedOrigin: CGPoint
                if case .text(let origOrigin, let origText, _, let origFontSize) = original,
                   origText == text,
                   abs(origFontSize - committedFontSize) < 0.01 {
                    resolvedOrigin = origOrigin
                } else {
                    resolvedOrigin = frameOrigin
                }
                let updated = AnnotationItem.text(
                    origin: resolvedOrigin,
                    text: text,
                    color: committedColor,
                    fontSize: committedFontSize
                )
                if annotationStore.commitUpdate(at: idx, from: original, to: updated) {
                    toolbar.setUndoRedoEnabled(canUndo: annotationStore.canUndo, canRedo: annotationStore.canRedo)
                }
            } else {
                annotationStore.remove(at: idx)
                toolbar.setUndoRedoEnabled(canUndo: annotationStore.canUndo, canRedo: annotationStore.canRedo)
            }
            rebuildCommittedAnnotationsLayer()
            invalidateInteractiveOverlay()
            return
        }

        if !text.isEmpty {
            let item = AnnotationItem.text(
                origin: frameOrigin,
                text: text,
                color: committedColor,
                fontSize: committedFontSize
            )
            annotationStore.commitNew(item)
            toolbar.setUndoRedoEnabled(canUndo: annotationStore.canUndo, canRedo: annotationStore.canRedo)
            rebuildCommittedAnnotationsLayer()
            invalidateInteractiveOverlay()
        }
    }

    func discardActiveTextEditor() {
        guard let tv = activeTextView else { return }
        let wasEditingExisting = (editingTextAnnotationIndex != nil)
        tv.removeFromSuperview()
        activeTextView = nil
        editingTextAnnotationIndex = nil
        editingTextOriginalItem = nil
        window?.makeFirstResponder(self)
        if wasEditingExisting {
            rebuildCommittedAnnotationsLayer()
            invalidateInteractiveOverlay()
        }
    }

    // MARK: - Annotation Context Menu (Duplicate / Delete)

    func makeAnnotationContextMenu(for index: Int) -> NSMenu {
        contextMenuTargetIndex = index
        let menu = NSMenu(title: "标注操作")
        let duplicateItem = NSMenuItem(
            title: "复制",
            action: #selector(contextMenuDuplicateAnnotation(_:)),
            keyEquivalent: ""
        )
        duplicateItem.target = self
        duplicateItem.representedObject = index
        menu.addItem(duplicateItem)

        let deleteItem = NSMenuItem(
            title: "删除",
            action: #selector(contextMenuDeleteAnnotation(_:)),
            keyEquivalent: ""
        )
        deleteItem.target = self
        deleteItem.representedObject = index
        menu.addItem(deleteItem)
        return menu
    }

    func showAnnotationContextMenu(for index: Int, with event: NSEvent) {
        let menu = makeAnnotationContextMenu(for: index)
        NSMenu.popUpContextMenu(menu, with: event, for: self)
    }

    @objc private func contextMenuDuplicateAnnotation(_ sender: NSMenuItem) {
        guard let idx = (sender.representedObject as? Int) ?? contextMenuTargetIndex else { return }
        contextMenuTargetIndex = nil
        duplicateAnnotation(at: idx)
    }

    @objc private func contextMenuDeleteAnnotation(_ sender: NSMenuItem) {
        guard let idx = (sender.representedObject as? Int) ?? contextMenuTargetIndex else { return }
        contextMenuTargetIndex = nil
        deleteAnnotation(at: idx)
    }

    func duplicateAnnotation(at index: Int) {
        guard annotationStore.indices.contains(index) else { return }
        let cloned = annotationStore[index].duplicated(within: selectionRect)
        annotationStore.commitNew(cloned)
        if case .solidMask = cloned { invalidateSanitizedMosaicCache() }
        hoveredAnnotationIndex = annotationStore.count - 1
        hoveredAnnotationHandle = nil
        toolbar.setUndoRedoEnabled(canUndo: annotationStore.canUndo, canRedo: annotationStore.canRedo)
        rebuildCommittedAnnotationsLayer()
        if cloned.isPrivacyMask { refreshOCRForPrivacyChange() }
        invalidateInteractiveOverlay()
    }

    func deleteAnnotation(at index: Int) {
        guard let removed = annotationStore.remove(at: index) else { return }
        if case .solidMask = removed { invalidateSanitizedMosaicCache() }
        hoveredAnnotationIndex = nil
        hoveredAnnotationHandle = nil
        toolbar.setUndoRedoEnabled(canUndo: annotationStore.canUndo, canRedo: annotationStore.canRedo)
        rebuildCommittedAnnotationsLayer()
        if removed.isPrivacyMask { refreshOCRForPrivacyChange() }
        if let rect = selectionRect {
            updateCursorForSelection(at: currentMousePoint, in: rect)
        }
        invalidateInteractiveOverlay()
    }
}
