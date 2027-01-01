import Cocoa
import Carbon.HIToolbox

extension CaptureOverlayView {
    // MARK: - Mouse & Keyboard Events

    override func mouseMoved(with event: NSEvent) {
        guard !isDismissed else { return }
        let pt = convert(event.locationInWindow, from: nil)
        currentMousePoint = pt

        if isPointInChrome(pt) {
            var needsRedraw = false
            if hoveredAnnotationIndex != nil || hoveredAnnotationHandle != nil {
                hoveredAnnotationIndex = nil
                hoveredAnnotationHandle = nil
                needsRedraw = true
            }
            if isShowingEmojiPlacementPreview {
                isShowingEmojiPlacementPreview = false
                needsRedraw = true
            }
            if needsRedraw {
                invalidateInteractiveOverlay()
            }
            updateCursorForChrome(at: pt)
            return
        }

        if selectionRect == nil {
            let nextHover = captured.windowRects.first(where: { $0.contains(pt) })
            if nextHover != hoveredWindowRect {
                hoveredWindowRect = nextHover
                syncSceneLayers(allowWatermarkRasterize: false)
            }
            setCursorIfNeeded(.crosshair)
            invalidateInteractiveOverlay()
        } else if let rect = selectionRect {
            if !polylineDraftPoints.isEmpty {
                polylinePreviewPoint = resolvedPolylinePoint(for: pt, shiftPressed: event.modifierFlags.contains(.shift))
                setCursorIfNeeded(.crosshair)
                invalidateInteractiveOverlay()
                return
            }
            updateCursorForSelection(at: pt, in: rect)
        }
    }

    func updateCursorForChrome(at pt: CGPoint) {
        if toolbar.isPointInDragGrip(pt) {
            setCursorIfNeeded(.openHand)
        } else if activeTool == .emoji, let hoveredEmoji = toolbar.emojiSymbol(at: pt) {
            if let selectedEmoji = toolbar.selectedEmoji, hoveredEmoji != selectedEmoji {
                setCursorIfNeeded(emojiSwitchCursor)
            } else {
                setCursorIfNeeded(.pointingHand)
            }
        } else {
            setCursorIfNeeded(.arrow)
        }
    }

    func updateCursorForSelection(at pt: CGPoint, in rect: CGRect) {
        if isWatermarkEditMode && shouldShowWatermarkInOverlay {
            let wmRect = WatermarkRenderer.resolvedRect(
                for: AppSettings.shared.watermarkConfig,
                override: watermarkOverride,
                in: rect
            )
            if let hit = WatermarkRenderer.hitTest(point: pt, watermarkRect: wmRect, allowResize: true) {
                switch hit {
                case .cornerHandle: setCursorIfNeeded(.crosshair)
                case .body: setCursorIfNeeded(.openHand)
                }
                return
            }
        }

        let isOverResizeHandle = (activeTool == .none && hitHandle(at: pt, in: rect) != nil)
        let handleHit: (index: Int, handle: AnnotationHandle)? =
            (!isOverResizeHandle && rect.insetBy(dx: -10, dy: -10).contains(pt))
            ? hitTestAnnotationHandle(at: pt)
            : nil
        let newHoveredIdx: Int? = handleHit?.index ??
            ((!isOverResizeHandle && rect.contains(pt)) ? hitTestAnnotation(at: pt) : nil)
        let newHoveredHandle: AnnotationHandle? = handleHit?.handle
        if newHoveredIdx != hoveredAnnotationIndex || newHoveredHandle != hoveredAnnotationHandle {
            hoveredAnnotationIndex = newHoveredIdx
            hoveredAnnotationHandle = newHoveredHandle
            invalidateInteractiveOverlay()
        }

        let isIdleDrag: Bool
        if case .none = dragMode { isIdleDrag = true } else { isIdleDrag = false }
        let shouldShowEmojiPlacementPreview = (
            activeTool == .emoji &&
            toolbar.selectedEmoji != nil &&
            isIdleDrag &&
            rect.contains(pt) &&
            !isOverResizeHandle &&
            newHoveredHandle == nil &&
            newHoveredIdx == nil
        )
        if shouldShowEmojiPlacementPreview != isShowingEmojiPlacementPreview || shouldShowEmojiPlacementPreview {
            isShowingEmojiPlacementPreview = shouldShowEmojiPlacementPreview
            invalidateInteractiveOverlay()
        }

        if isOverResizeHandle {
            setCursorIfNeeded(.crosshair)
        } else if newHoveredHandle != nil {
            setCursorIfNeeded(.crosshair)
        } else if newHoveredIdx != nil {
            setCursorIfNeeded(.openHand)
        } else if activeTool == .emoji {
            if let symbol = toolbar.selectedEmoji {
                setCursorIfNeeded(emojiStampCursor(for: symbol))
            } else {
                setCursorIfNeeded(.arrow)
            }
        } else if activeTool != .none && rect.contains(pt) {
            setCursorIfNeeded(activeTool == .text ? .iBeam : .crosshair)
        } else if isHoveringLiveText(at: pt, in: rect) {
            setCursorIfNeeded(.iBeam)
        } else if activeTool == .none && rect.contains(pt) {
            setCursorIfNeeded(.openHand)
        } else {
            setCursorIfNeeded(.arrow)
        }
    }

    override func mouseDown(with event: NSEvent) {
        let pt = convert(event.locationInWindow, from: nil)
        currentMousePoint = pt

        // If clicking inside visible toolbar bars, copy-text pill, or OCR side panel, let them handle it.
        if isPointInChrome(pt) {
            super.mouseDown(with: event)
            return
        }

        // Commit active text editor if clicking outside it.
        if let tv = activeTextView, !tv.frame.contains(pt) {
            commitActiveTextEditor()
        }

        if let rect = selectionRect {
            // While actively placing polyline vertices, clicks inside the selection keep adding points
            // (double-click finishes; clicking outside finishes the polyline).
            if !polylineDraftPoints.isEmpty {
                if !rect.contains(pt) {
                    commitActivePolyline()
                    return
                }
                let target = resolvedPolylinePoint(for: pt, shiftPressed: event.modifierFlags.contains(.shift))
                if let last = polylineDraftPoints.last, hypot(target.x - last.x, target.y - last.y) >= 2.0 {
                    polylineDraftPoints.append(target)
                }
                polylinePreviewPoint = target
                if event.clickCount >= 2 {
                    commitActivePolyline()
                } else {
                    setCursorIfNeeded(.crosshair)
                    invalidateInteractiveOverlay()
                }
                return
            }

            // In watermark edit mode, dragging watermark body or corner handles takes priority.
            if isWatermarkEditMode && shouldShowWatermarkInOverlay {
                let wmCfg = AppSettings.shared.watermarkConfig
                let wmRect = WatermarkRenderer.resolvedRect(for: wmCfg, override: watermarkOverride, in: rect)
                if let hit = WatermarkRenderer.hitTest(point: pt, watermarkRect: wmRect, allowResize: true) {
                    clearLiveTextSelection()
                    switch hit {
                    case .body:
                        let centerNorm = CGPoint(
                            x: (wmRect.midX - rect.minX) / max(1, rect.width),
                            y: (wmRect.midY - rect.minY) / max(1, rect.height)
                        )
                        dragMode = .movingWatermark(startPoint: pt, initialCenterNorm: centerNorm)
                        setCursorIfNeeded(.closedHand)
                    case .cornerHandle:
                        let center = CGPoint(x: wmRect.midX, y: wmRect.midY)
                        let dist = max(8, hypot(pt.x - center.x, pt.y - center.y))
                        dragMode = .resizingWatermark(
                            initialScale: watermarkOverride.scaleMultiplier,
                            center: center,
                            initialDist: dist
                        )
                        setCursorIfNeeded(.crosshair)
                    }
                    invalidateInteractiveOverlay()
                    return
                }
            }

            if activeTool == .none, let handle = hitHandle(at: pt, in: rect) {
                hoveredAnnotationIndex = nil
                hoveredAnnotationHandle = nil
                clearLiveTextSelection()
                dismissOCRSidePanel()
                dragMode = .resizingSelection(handle: handle, originalRect: rect)
                toolbar.isHidden = true
                return
            }

            // Direct handle manipulation takes precedence over whole-item move (arrow head/tail, text corners).
            // Defer committed-layer rebuild until the mouse actually drags to avoid redundant offscreen rasterization.
            if rect.insetBy(dx: -10, dy: -10).contains(pt), let handleHit = hitTestAnnotationHandle(at: pt) {
                dismissOCRSidePanel()
                clearLiveTextSelection()
                hoveredAnnotationIndex = handleHit.index
                hoveredAnnotationHandle = handleHit.handle
                dragMode = .adjustingAnnotationHandle(
                    index: handleHit.index,
                    handle: handleHit.handle,
                    originalItem: annotationStore[handleHit.index],
                    didMove: false
                )
                setCursorIfNeeded(.crosshair)
                invalidateInteractiveOverlay()
                return
            }

            // Double-click existing text body to re-edit inline; single-click/drag moves the annotation.
            if rect.contains(pt), let hitIdx = hitTestAnnotation(at: pt) {
                dismissOCRSidePanel()
                clearLiveTextSelection()
                if event.clickCount == 2, case .text = annotationStore[hitIdx] {
                    hoveredAnnotationIndex = nil
                    hoveredAnnotationHandle = nil
                    beginEditingExistingTextAnnotation(at: hitIdx)
                    invalidateInteractiveOverlay()
                    return
                }
                hoveredAnnotationIndex = hitIdx
                hoveredAnnotationHandle = nil
                dragMode = .movingAnnotation(
                    index: hitIdx,
                    startPoint: pt,
                    originalItem: annotationStore[hitIdx],
                    didMove: false
                )
                setCursorIfNeeded(.closedHand)
                invalidateInteractiveOverlay()
                return
            }

            if activeTool != .none {
                guard rect.contains(pt) else { return }
                hoveredAnnotationIndex = nil
                hoveredAnnotationHandle = nil
                clearLiveTextSelection()
                if activeTool == .text {
                    beginTextEditor(at: pt)
                } else if activeTool == .emoji {
                    guard let symbol = toolbar.selectedEmoji else { return }
                    isShowingEmojiPlacementPreview = false
                    let initialRect = defaultEmojiPlacementRect(centeredAt: pt, in: rect)
                    let item = AnnotationItem.emoji(rect: initialRect, symbol: symbol)
                    guard item.isMeaningful else { return }
                    draftAnnotation = item
                    dragMode = .placingEmoji(anchor: pt, symbol: symbol, didDrag: false)
                    setCursorIfNeeded(.crosshair)
                    invalidateInteractiveOverlay()
                } else if activeTool == .line && style.lineOrientation == .polyline {
                    let start = clampedToSelection(pt)
                    polylineDraftPoints = [start]
                    polylinePreviewPoint = start
                    setCursorIfNeeded(.crosshair)
                    invalidateInteractiveOverlay()
                } else {
                    dragMode = .drawingAnnotation(startPoint: pt)
                    if activeTool == .mosaic || activeTool == .solidMask {
                        dismissOCRSidePanel()
                        resetLiveTextLayout()
                    }
                    startDraftAnnotation(at: pt)
                    invalidateInteractiveOverlay()
                }
                return
            }

            // Direct Live-Text hover & drag-selection on image text.
            if isHoveringLiveText(at: pt, in: rect) {
                let normPt = normalizedPoint(for: pt, in: rect)
                if event.clickCount == 2,
                   let lineIdx = OCRTextSelectionHelper.hitTestLine(at: normPt, in: liveTextLines) {
                    let line = liveTextLines[lineIdx]
                    liveTextSelectedText = line.text
                    liveTextHighlightRects = [viewRect(for: line.boundingBox, in: rect)]
                    showCopyTextPill(near: liveTextHighlightRects)
                    invalidateInteractiveOverlay()
                    return
                }
                clearLiveTextSelection()
                dragMode = .selectingText(anchorNorm: normPt)
                setCursorIfNeeded(.iBeam)
                invalidateInteractiveOverlay()
                return
            }

            // Double-click inside non-text area of selection -> Done & copy (WeChat behavior).
            // Only an actually-running OCR request blocks this; click 1 of a double-click keeps
            // didMove == false so it never resets liveTextPending before click 2 arrives.
            if AppSettings.shared.doubleClickCompletesCapture,
               event.clickCount == 2, rect.contains(pt), !liveTextPending {
                toolbarDidTapDone()
                return
            }

            if !liveTextHighlightRects.isEmpty {
                clearLiveTextSelection()
                invalidateInteractiveOverlay()
            }

            if rect.contains(pt) {
                dragMode = .movingSelection(startPoint: pt, originalRect: rect, didMove: false)
                return
            }
            return
        }

        // Starting a new selection; preserve hovered window as fallback for micro-drags.
        dragMode = .creatingSelection(anchor: pt, fallbackWindow: hoveredWindowRect)
    }

    override func mouseDragged(with event: NSEvent) {
        let pt = convert(event.locationInWindow, from: nil)
        currentMousePoint = pt

        switch dragMode {
        case .creatingSelection(let anchor, _):
            let r = CGRect(
                x: min(anchor.x, pt.x),
                y: min(anchor.y, pt.y),
                width: abs(pt.x - anchor.x),
                height: abs(pt.y - anchor.y)
            ).intersection(bounds)
            if r.width >= 4 || r.height >= 4 {
                selectionRect = r
                hoveredWindowRect = nil
            }
            syncSceneLayers(allowWatermarkRasterize: false)
            invalidateInteractiveOverlay()

        case .movingSelection(let startPoint, let orig, let didMove):
            let dx = pt.x - startPoint.x
            let dy = pt.y - startPoint.y
            if !didMove && hypot(dx, dy) < 2.0 {
                return
            }
            if !didMove {
                dismissOCRSidePanel()
                toolbar.isHidden = true
                dragMode = .movingSelection(startPoint: startPoint, originalRect: orig, didMove: true)
            }
            var newRect = orig.offsetBy(dx: dx, dy: dy)
            newRect.origin.x = max(0, min(bounds.width - newRect.width, newRect.origin.x))
            newRect.origin.y = max(0, min(bounds.height - newRect.height, newRect.origin.y))
            selectionRect = newRect
            syncSceneLayers(allowWatermarkRasterize: false)
            invalidateInteractiveOverlay()

        case .resizingSelection(let handle, let orig):
            let next = CaptureOverlayGeometry.resizedRect(from: orig, handle: handle, to: pt, bounds: bounds)
            if !next.isNull && !next.isInfinite && next.width >= 1 && next.height >= 1 {
                selectionRect = next
            }
            syncSceneLayers(allowWatermarkRasterize: false)
            invalidateInteractiveOverlay()

        case .drawingAnnotation(let startPoint):
            updateDraftAnnotation(start: startPoint, current: pt, shiftPressed: event.modifierFlags.contains(.shift))
            invalidateInteractiveOverlay()

        case .placingEmoji(let anchor, let symbol, let didDrag):
            guard let rect = selectionRect?.standardized else { break }
            let dist = hypot(pt.x - anchor.x, pt.y - anchor.y)
            if !didDrag && dist < 4.0 {
                return
            }
            if !didDrag {
                dragMode = .placingEmoji(anchor: anchor, symbol: symbol, didDrag: true)
            }
            let maxSize = max(1, min(rect.width, rect.height))
            let minSize = min(20, maxSize)
            let size = min(maxSize, max(minSize, dist * 2))
            let placedRect = defaultEmojiPlacementRect(centeredAt: anchor, in: rect, size: size)
            draftAnnotation = .emoji(rect: placedRect, symbol: symbol)
            setCursorIfNeeded(.crosshair)
            invalidateInteractiveOverlay()

        case .movingAnnotation(let index, let startPoint, let originalItem, let didMove):
            guard annotationStore.indices.contains(index) else { break }
            let dx = pt.x - startPoint.x
            let dy = pt.y - startPoint.y
            if !didMove && hypot(dx, dy) < 1.0 {
                return
            }
            if !didMove {
                movingAnnotationIndex = index
                rebuildCommittedAnnotationsLayer(excludingIndex: index)
                dragMode = .movingAnnotation(index: index, startPoint: startPoint, originalItem: originalItem, didMove: true)
            }
            let moved = originalItem.moved(by: dx, dy: dy, within: selectionRect)
            annotationStore.setTransient(moved, at: index)
            hoveredAnnotationIndex = index
            hoveredAnnotationHandle = nil
            setCursorIfNeeded(.closedHand)
            invalidateInteractiveOverlay()

        case .adjustingAnnotationHandle(let index, let handle, let originalItem, let didMove):
            guard annotationStore.indices.contains(index) else { break }
            if !didMove {
                movingAnnotationIndex = index
                rebuildCommittedAnnotationsLayer(excludingIndex: index)
                dragMode = .adjustingAnnotationHandle(index: index, handle: handle, originalItem: originalItem, didMove: true)
            }
            applyHandleAdjustment(
                index: index,
                handle: handle,
                originalItem: originalItem,
                to: pt,
                shiftPressed: event.modifierFlags.contains(.shift)
            )
            invalidateInteractiveOverlay()

        case .movingWatermark(let startPoint, let initialCenterNorm):
            guard let rect = selectionRect?.standardized, rect.width > 1, rect.height > 1 else { break }
            let dxNorm = (pt.x - startPoint.x) / rect.width
            let dyNorm = (pt.y - startPoint.y) / rect.height
            watermarkOverride.customCenterNormalized = CGPoint(
                x: max(0.02, min(0.98, initialCenterNorm.x + dxNorm)),
                y: max(0.02, min(0.98, initialCenterNorm.y + dyNorm))
            )
            setCursorIfNeeded(.closedHand)
            syncWatermarkLayer(allowRasterize: false)
            invalidateInteractiveOverlay()

        case .resizingWatermark(let initialScale, let center, let initialDist):
            let currDist = max(6, hypot(pt.x - center.x, pt.y - center.y))
            watermarkOverride.scaleMultiplier = initialScale * (currDist / max(8, initialDist))
            watermarkOverride.clampScale()
            setCursorIfNeeded(.crosshair)
            syncWatermarkLayer(allowRasterize: false)
            invalidateInteractiveOverlay()

        case .selectingText(let anchorNorm):
            guard let rect = selectionRect?.standardized else { break }
            let currNorm = normalizedPoint(for: pt, in: rect)
            let sel = OCRTextSelectionHelper.selection(in: liveTextLines, from: anchorNorm, to: currNorm)
            let newRects = sel.rects.map { viewRect(for: $0, in: rect) }
            setCursorIfNeeded(.iBeam)
            if sel.text != liveTextSelectedText || newRects != liveTextHighlightRects {
                liveTextSelectedText = sel.text
                liveTextHighlightRects = newRects
                invalidateInteractiveOverlay()
            }

        case .none:
            break
        }
    }

    override func mouseUp(with event: NSEvent) {
        switch dragMode {
        case .creatingSelection(_, let fallbackWindow):
            if selectionRect == nil, let hover = hoveredWindowRect ?? fallbackWindow {
                selectionRect = hover
            }
            if let r = selectionRect, r.width < 8 || r.height < 8 {
                selectionRect = hoveredWindowRect ?? fallbackWindow
            }
            dragMode = .none
            if selectionRect != nil {
                positionAndShowToolbar()
                triggerBackgroundLiveTextOCR()
            }
            syncSceneLayers(allowWatermarkRasterize: true)
            invalidateInteractiveOverlay()

        case .movingSelection(_, _, let didMove):
            dragMode = .none
            if didMove {
                positionAndShowToolbar()
                triggerBackgroundLiveTextOCR()
                syncSceneLayers(allowWatermarkRasterize: true)
                invalidateInteractiveOverlay()
            }

        case .resizingSelection:
            dragMode = .none
            positionAndShowToolbar()
            triggerBackgroundLiveTextOCR()
            syncSceneLayers(allowWatermarkRasterize: true)
            invalidateInteractiveOverlay()

        case .drawingAnnotation:
            if let draft = draftAnnotation, draft.isMeaningful {
                annotationStore.commitNew(draft)
                if case .solidMask = draft { invalidateSanitizedMosaicCache() }
                draftAnnotation = nil
                toolbar.setUndoRedoEnabled(canUndo: annotationStore.canUndo, canRedo: annotationStore.canRedo)
                rebuildCommittedAnnotationsLayer()
                if draft.isPrivacyMask { refreshOCRForPrivacyChange() }
            } else {
                draftAnnotation = nil
            }
            dragMode = .none
            invalidateInteractiveOverlay()

        case .placingEmoji:
            currentMousePoint = convert(event.locationInWindow, from: nil)
            dragMode = .none
            if let draft = draftAnnotation, draft.isMeaningful {
                annotationStore.commitNew(draft)
                draftAnnotation = nil
                toolbar.setUndoRedoEnabled(canUndo: annotationStore.canUndo, canRedo: annotationStore.canRedo)
                rebuildCommittedAnnotationsLayer()
                if activeTool == .emoji {
                    toolbar.selectTool(.none)
                }
                if let rect = selectionRect {
                    updateCursorForSelection(at: currentMousePoint, in: rect)
                } else {
                    setCursorIfNeeded(.arrow)
                }
            } else {
                draftAnnotation = nil
            }
            invalidateInteractiveOverlay()

        case .movingAnnotation(let index, _, let originalItem, let didMove):
            var privacyChanged = false
            if didMove, annotationStore.indices.contains(index) {
                let finalItem = annotationStore[index]
                if annotationStore.commitUpdate(at: index, from: originalItem, to: finalItem) {
                    if case .solidMask = finalItem { invalidateSanitizedMosaicCache() }
                    privacyChanged = originalItem.isPrivacyMask || finalItem.isPrivacyMask
                    toolbar.setUndoRedoEnabled(canUndo: annotationStore.canUndo, canRedo: annotationStore.canRedo)
                }
            }
            if movingAnnotationIndex != nil {
                movingAnnotationIndex = nil
                rebuildCommittedAnnotationsLayer()
            }
            dragMode = .none
            if privacyChanged { refreshOCRForPrivacyChange() }
            if let rect = selectionRect {
                updateCursorForSelection(at: currentMousePoint, in: rect)
            }
            invalidateInteractiveOverlay()

        case .adjustingAnnotationHandle(let index, _, let originalItem, let didMove):
            var privacyChanged = false
            if didMove, annotationStore.indices.contains(index) {
                let finalItem = annotationStore[index]
                if !finalItem.isMeaningful {
                    annotationStore.setTransient(originalItem, at: index)
                } else if annotationStore.commitUpdate(at: index, from: originalItem, to: finalItem) {
                    if case .solidMask = finalItem { invalidateSanitizedMosaicCache() }
                    privacyChanged = originalItem.isPrivacyMask || finalItem.isPrivacyMask
                    toolbar.setUndoRedoEnabled(canUndo: annotationStore.canUndo, canRedo: annotationStore.canRedo)
                }
            }
            if movingAnnotationIndex != nil {
                movingAnnotationIndex = nil
                rebuildCommittedAnnotationsLayer()
            }
            dragMode = .none
            if privacyChanged { refreshOCRForPrivacyChange() }
            if let rect = selectionRect {
                updateCursorForSelection(at: currentMousePoint, in: rect)
            }
            invalidateInteractiveOverlay()

        case .movingWatermark, .resizingWatermark:
            dragMode = .none
            syncWatermarkLayer(allowRasterize: true)
            if let rect = selectionRect {
                updateCursorForSelection(at: currentMousePoint, in: rect)
            }
            invalidateInteractiveOverlay()

        case .selectingText:
            dragMode = .none
            if !liveTextSelectedText.isEmpty && !liveTextHighlightRects.isEmpty {
                showCopyTextPill(near: liveTextHighlightRects)
            } else {
                clearLiveTextSelection()
            }
            invalidateInteractiveOverlay()

        case .none:
            break
        }
    }

    override func flagsChanged(with event: NSEvent) {
        let shiftPressed = event.modifierFlags.contains(.shift)
        if !polylineDraftPoints.isEmpty {
            polylinePreviewPoint = resolvedPolylinePoint(for: currentMousePoint, shiftPressed: shiftPressed)
            invalidateInteractiveOverlay()
            super.flagsChanged(with: event)
            return
        }
        switch dragMode {
        case .drawingAnnotation(let startPoint):
            if activeTool == .line && style.lineOrientation == .free {
                updateDraftAnnotation(start: startPoint, current: currentMousePoint, shiftPressed: shiftPressed)
                invalidateInteractiveOverlay()
            }
        case .adjustingAnnotationHandle(let index, let handle, let originalItem, let didMove) where didMove:
            if case .line(_, _, .free, _, _) = originalItem {
                applyHandleAdjustment(
                    index: index,
                    handle: handle,
                    originalItem: originalItem,
                    to: currentMousePoint,
                    shiftPressed: shiftPressed
                )
                invalidateInteractiveOverlay()
            }
        default:
            break
        }
        super.flagsChanged(with: event)
    }

    override func keyDown(with event: NSEvent) {
        let modifiers = event.modifierFlags.intersection([.command, .control, .option, .shift])
        let isZKey = (event.charactersIgnoringModifiers?.lowercased() == "z")
            || (event.keyCode == UInt16(kVK_ANSI_Z))
        if isZKey, modifiers == [.command] || modifiers == [.command, .shift] {
            if modifiers.contains(.shift) {
                handleRedoShortcut()
            } else {
                handleUndoShortcut()
            }
            return
        }
        let isReturn = event.keyCode == UInt16(kVK_Return) || event.keyCode == UInt16(kVK_ANSI_KeypadEnter)
        if isReturn, modifiers.isEmpty {
            // Preserve editor/IME and polyline semantics before considering a screenshot shortcut.
            if activeTextView != nil { return }
            if !polylineDraftPoints.isEmpty {
                commitActivePolyline()
                return
            }
            guard AppSettings.shared.returnCompletesCapture, !event.isARepeat,
                  !isDismissed, selectionRect != nil, !isCompletingCopy,
                  ocrSidePanel == nil, liveTextSelectedText.isEmpty,
                  draftAnnotation == nil, case .none = dragMode else { return }
            // Only the capture view owns this shortcut; never steal an active text/control responder.
            if let responder = window?.firstResponder, responder !== self { return }
            toolbarDidTapDone()
            return
        }
        if event.keyCode == UInt16(kVK_Escape), modifiers.isEmpty {
            cancelOperation(nil)
        }
    }

    @objc func undo(_ sender: Any?) {
        handleUndoShortcut()
    }

    @objc func redo(_ sender: Any?) {
        handleRedoShortcut()
    }

    func handleUndoShortcut() {
        cancelActiveDragIfNeeded()
        if !polylineDraftPoints.isEmpty {
            polylineDraftPoints.removeLast()
            if polylineDraftPoints.isEmpty {
                polylinePreviewPoint = nil
                if let rect = selectionRect {
                    updateCursorForSelection(at: currentMousePoint, in: rect)
                }
            }
            invalidateInteractiveOverlay()
            return
        }
        if let tv = activeTextView {
            if let um = tv.undoManager, um.canUndo {
                um.undo()
                resizeActiveTextViewToFit()
            }
            return
        }
        toolbarDidTapUndo()
    }

    func handleRedoShortcut() {
        cancelActiveDragIfNeeded()
        if let tv = activeTextView {
            if let um = tv.undoManager, um.canRedo {
                um.redo()
                resizeActiveTextViewToFit()
            }
            return
        }
        toolbarDidTapRedo()
    }

    override func cancelOperation(_ sender: Any?) {
        if !polylineDraftPoints.isEmpty {
            discardActivePolyline()
            return
        }
        if toolbar.showsStyleBar {
            toolbar.selectTool(.none)
            return
        }
        toolbarDidTapCancel()
    }

    override func rightMouseDown(with event: NSEvent) {
        let pt = convert(event.locationInWindow, from: nil)
        // Right-clicking visible toolbar/side-panel chrome must not trigger overlay gestures.
        if isPointInChrome(pt) {
            return
        }
        switch dragMode {
        case .drawingAnnotation, .placingEmoji:
            draftAnnotation = nil
            dragMode = .none
            if let rect = selectionRect {
                updateCursorForSelection(at: currentMousePoint, in: rect)
            }
            invalidateInteractiveOverlay()
            return
        case .movingAnnotation(let index, _, let originalItem, let didMove),
             .adjustingAnnotationHandle(let index, _, let originalItem, let didMove):
            if didMove {
                annotationStore.setTransient(originalItem, at: index)
            }
            if movingAnnotationIndex != nil {
                movingAnnotationIndex = nil
                rebuildCommittedAnnotationsLayer()
            }
            hoveredAnnotationHandle = nil
            dragMode = .none
            if let rect = selectionRect {
                updateCursorForSelection(at: currentMousePoint, in: rect)
            }
            invalidateInteractiveOverlay()
            return
        default:
            break
        }
        if !polylineDraftPoints.isEmpty {
            commitActivePolyline()
            return
        }
        if activeTextView != nil {
            commitActiveTextEditor()
            return
        }
        if !liveTextHighlightRects.isEmpty {
            clearLiveTextSelection()
            invalidateInteractiveOverlay()
            return
        }
        if ocrSidePanel != nil {
            dismissOCRSidePanel()
            return
        }
        if let rect = selectionRect {
            // Right-clicking any movable annotation (body or handle) opens Copy / Delete context menu.
            if let handleHit = (rect.insetBy(dx: -10, dy: -10).contains(pt) ? hitTestAnnotationHandle(at: pt) : nil) {
                hoveredAnnotationIndex = handleHit.index
                hoveredAnnotationHandle = handleHit.handle
                invalidateInteractiveOverlay()
                showAnnotationContextMenu(for: handleHit.index, with: event)
            } else if rect.contains(pt), let hitIdx = hitTestAnnotation(at: pt) {
                hoveredAnnotationIndex = hitIdx
                hoveredAnnotationHandle = nil
                invalidateInteractiveOverlay()
                showAnnotationContextMenu(for: hitIdx, with: event)
            }
            // Once a selection is established, right-clicking empty space is disabled
            // to prevent accidental loss of annotations or selection.
            return
        } else {
            toolbarDidTapCancel()
        }
    }

    /// Safely reverts any in-flight annotation drag/draft before Undo/Redo or mode switches
    /// so stale indices can never corrupt `annotationStore`.
    func cancelActiveDragIfNeeded() {
        switch dragMode {
        case .drawingAnnotation, .placingEmoji:
            draftAnnotation = nil
            dragMode = .none
            invalidateInteractiveOverlay()
        case .movingAnnotation(let index, _, let originalItem, let didMove),
             .adjustingAnnotationHandle(let index, _, let originalItem, let didMove):
            if didMove {
                annotationStore.setTransient(originalItem, at: index)
            }
            if movingAnnotationIndex != nil {
                movingAnnotationIndex = nil
                rebuildCommittedAnnotationsLayer()
            }
            hoveredAnnotationHandle = nil
            dragMode = .none
            invalidateInteractiveOverlay()
        default:
            break
        }
    }
}
