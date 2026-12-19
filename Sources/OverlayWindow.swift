import Cocoa
import Carbon.HIToolbox

final class CaptureOverlayWindow: NSPanel {
    private let captureView: CaptureOverlayView
    var onDismiss: (() -> Void)?

    init(captured: CapturedScreen) {
        self.captureView = CaptureOverlayView(captured: captured)
        super.init(
            contentRect: captured.screenFrame,
            styleMask: [.borderless, .nonactivatingPanel],
            backing: .buffered,
            defer: false
        )

        self.level = .screenSaver
        self.isOpaque = true
        self.backgroundColor = .clear
        self.hasShadow = false
        self.collectionBehavior = [.canJoinAllSpaces, .fullScreenAuxiliary, .stationary]
        self.acceptsMouseMovedEvents = true
        self.isReleasedWhenClosed = false

        captureView.frame = NSRect(origin: .zero, size: captured.screenFrame.size)
        captureView.onFinish = { [weak self] in
            self?.dismissOverlay()
        }
        self.contentView = captureView
    }

    override var canBecomeKey: Bool { true }
    override var canBecomeMain: Bool { true }

    func present() {
        setFrame(captureView.captured.screenFrame, display: true)
        captureView.syncInitialMousePosition()
        NSApp.activate(ignoringOtherApps: true)
        makeKeyAndOrderFront(nil)
        makeFirstResponder(captureView)
        NSCursor.crosshair.set()
    }

    override func cancelOperation(_ sender: Any?) {
        captureView.cancelOperation(sender)
    }

    func dismissOverlay() {
        let finishCallback = onDismiss
        onDismiss = nil
        captureView.onFinish = nil
        captureView.releaseHeavyResources()
        NSCursor.arrow.set()
        orderOut(nil)
        contentView = nil
        close()
        finishCallback?()
    }
}

private enum DragMode {
    case none
    case creatingSelection(anchor: CGPoint)
    case movingSelection(startPoint: CGPoint, originalRect: CGRect)
    case resizingSelection(handle: ResizeHandle, originalRect: CGRect)
    case drawingAnnotation(startPoint: CGPoint)
    case movingAnnotation(index: Int, startPoint: CGPoint, originalItem: AnnotationItem)
    case selectingText(anchorNorm: CGPoint)
}

private enum ResizeHandle: CaseIterable {
    case topLeft, top, topRight, right, bottomRight, bottom, bottomLeft, left
}

final class CaptureOverlayView: NSView, ToolbarViewDelegate, NSTextViewDelegate {
    let captured: CapturedScreen
    var onFinish: (() -> Void)?

    private var hoveredWindowRect: CGRect?
    private var selectionRect: CGRect?
    private var currentMousePoint: CGPoint = .zero
    private var dragMode: DragMode = .none

    private var activeTool: AnnotationTool = .none
    private var style: AnnotationStyle = .default
    private var annotations: [AnnotationItem] = []
    private var annotationBoundsCache: [CGRect] = []
    private var redoStack: [AnnotationItem] = []
    private var draftAnnotation: AnnotationItem?
    private var hoveredAnnotationIndex: Int?
    private var isAnnotationDragEnabled: Bool { AppSettings.shared.isAnnotationDragEnabled }
    private var lastCursor: NSCursor?

    private let pixelSampler: FastPixelSampler
    private var pixelatedCache: [Int: CGImage] = [:]
    private var activeTextView: NSTextView?
    private var activeTextOrigin: CGPoint?

    private let toolbar = ToolbarView()
    private var ocrSidePanel: OCRSidePanelView?
    private let weChatGreen = WeSnapTheme.green
    private let handleSize: CGFloat = 8

    // Live-Text direct hover & drag-selection state
    private var liveTextLines: [OCRRecognizedLine] = []
    private var liveTextCompleted = false
    private var liveTextRequestID = UUID()
    private var liveTextSelectedText: String = ""
    private var liveTextHighlightRects: [CGRect] = []
    private var copyTextPillButton: NSButton?

    // Pre-allocated drawing attributes to avoid per-frame allocations during 120Hz mouse tracking
    private static let dimOverlayCGColor = NSColor(calibratedWhite: 0.0, alpha: 0.45).cgColor
    private static let badgeFillColor = NSColor(calibratedWhite: 0.985, alpha: 0.96)
    private static let badgeBorderColor = NSColor(calibratedWhite: 0.0, alpha: 0.12)
    private static let magnifierBorderCGColor = NSColor(calibratedWhite: 0.0, alpha: 0.16).cgColor
    private static let liveTextHighlightFillCGColor = NSColor(calibratedRed: 0.03, green: 0.76, blue: 0.38, alpha: 0.30).cgColor
    private static let liveTextHighlightStrokeCGColor = NSColor(calibratedRed: 0.03, green: 0.76, blue: 0.38, alpha: 0.55).cgColor
    private static let dimensionBadgeAttrs: [NSAttributedString.Key: Any] = [
        .font: NSFont.monospacedDigitSystemFont(ofSize: 12, weight: .medium),
        .foregroundColor: WeSnapTheme.textPrimary
    ]
    private static let magnifierHexAttrs: [NSAttributedString.Key: Any] = {
        let para = NSMutableParagraphStyle()
        para.alignment = .center
        return [
            .font: NSFont.monospacedSystemFont(ofSize: 12, weight: .semibold),
            .foregroundColor: WeSnapTheme.textPrimary,
            .paragraphStyle: para
        ]
    }()

    init(captured: CapturedScreen) {
        self.captured = captured
        self.pixelSampler = FastPixelSampler(image: captured.cgImage)
        super.init(frame: NSRect(origin: .zero, size: captured.screenFrame.size))
        self.wantsLayer = true
        toolbar.delegate = self
        toolbar.setAnnotationDragEnabled(AppSettings.shared.isAnnotationDragEnabled)
        toolbar.isHidden = true
        addSubview(toolbar)
        syncInitialMousePosition()
    }

    /// Syncs `currentMousePoint` and `hoveredWindowRect` to the real cursor position immediately on launch
    /// so the magnifier and hovered-window highlight never start at `(0, 0)` (bottom-left corner).
    func syncInitialMousePosition() {
        let globalMouse = NSEvent.mouseLocation
        let screenFrame = captured.screenFrame
        let localPt = CGPoint(
            x: max(0, min(screenFrame.width, globalMouse.x - screenFrame.origin.x)),
            y: max(0, min(screenFrame.height, globalMouse.y - screenFrame.origin.y))
        )
        currentMousePoint = localPt
        if selectionRect == nil {
            hoveredWindowRect = captured.windowRects.first(where: { $0.contains(localPt) })
        }
        needsDisplay = true
    }

    func releaseHeavyResources() {
        toolbar.hideTooltip()
        resetLiveTextLayout()
        activeTextView?.removeFromSuperview()
        activeTextView = nil
        activeTextOrigin = nil
        ocrSidePanel?.removeFromSuperview()
        ocrSidePanel = nil
        pixelatedCache.removeAll()
        annotations.removeAll()
        annotationBoundsCache.removeAll()
        redoStack.removeAll()
        draftAnnotation = nil
        hoveredAnnotationIndex = nil
        lastCursor = nil
    }

    private func setCursorIfNeeded(_ cursor: NSCursor) {
        guard lastCursor !== cursor else { return }
        lastCursor = cursor
        cursor.set()
    }

    private func ensureMosaicCache(for blockSize: CGFloat) {
        let key = Int(blockSize.rounded())
        guard pixelatedCache[key] == nil else { return }
        if let pix = AnnotationRenderer.makePixelatedImage(
            from: captured.cgImage,
            blockSize: blockSize,
            scaleFactor: captured.scaleFactor
        ) {
            pixelatedCache[key] = pix
        }
    }

    required init?(coder: NSCoder) { fatalError() }

    override var acceptsFirstResponder: Bool { true }

    override func updateTrackingAreas() {
        super.updateTrackingAreas()
        for area in trackingAreas { removeTrackingArea(area) }
        addTrackingArea(NSTrackingArea(
            rect: bounds,
            options: [.activeAlways, .mouseMoved, .inVisibleRect],
            owner: self,
            userInfo: nil
        ))
    }

    // MARK: - Drawing

    override func draw(_ dirtyRect: NSRect) {
        guard let ctx = NSGraphicsContext.current?.cgContext else { return }

        // 1. Draw full-screen frozen screenshot
        ctx.draw(captured.cgImage, in: bounds)

        // 2. Dim outside selection (or hovered window)
        let activeRect = selectionRect ?? hoveredWindowRect
        ctx.saveGState()
        ctx.setFillColor(Self.dimOverlayCGColor)
        if let rect = activeRect?.standardized, rect.width > 1, rect.height > 1 {
            let path = CGMutablePath()
            path.addRect(bounds)
            path.addRect(rect)
            ctx.addPath(path)
            ctx.fillPath(using: .evenOdd)
        } else {
            ctx.fill(bounds)
        }
        ctx.restoreGState()

        // 3. Draw Live-Text highlights & annotations clipped inside selection
        if let rect = selectionRect?.standardized {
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
            for item in annotations {
                AnnotationRenderer.draw(item: item, in: ctx, viewBounds: bounds, pixelatedCache: pixelatedCache)
            }
            if let draft = draftAnnotation {
                AnnotationRenderer.draw(item: draft, in: ctx, viewBounds: bounds, pixelatedCache: pixelatedCache)
            }
            if let hoverIdx = hoveredAnnotationIndex,
               annotations.indices.contains(hoverIdx),
               draftAnnotation == nil {
                drawAnnotationHoverOverlay(for: annotations[hoverIdx], in: ctx)
            }
            ctx.restoreGState()

            // Selection border + 8 resize handles
            drawSelectionChrome(in: ctx, rect: rect, isFinalized: true)
            drawDimensionBadge(for: rect)
        } else if let hover = hoveredWindowRect?.standardized {
            drawSelectionChrome(in: ctx, rect: hover, isFinalized: false)
            drawDimensionBadge(for: hover)
        }

        // 4. Magnifier & color picker before finalizing or while dragging selection
        let showMagnifier: Bool
        switch dragMode {
        case .creatingSelection, .resizingSelection: showMagnifier = true
        case .none: showMagnifier = (selectionRect == nil)
        default: showMagnifier = false
        }
        if showMagnifier {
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

    private func drawAnnotationHoverOverlay(for item: AnnotationItem, in ctx: CGContext) {
        ctx.saveGState()
        if case .text = item {
            let box = item.boundingRect().insetBy(dx: -4, dy: -3)
            let dashed = CGPath(roundedRect: box, cornerWidth: 4, cornerHeight: 4, transform: nil)
            ctx.addPath(dashed)
            ctx.setStrokeColor(weChatGreen.withAlphaComponent(0.85).cgColor)
            ctx.setLineWidth(1.2)
            ctx.setLineDash(phase: 0, lengths: [4, 3])
            ctx.strokePath()
            ctx.setLineDash(phase: 0, lengths: [])
        }

        let dotR: CGFloat = 4.5
        for pt in item.hoverHandles() {
            let dotRect = CGRect(x: pt.x - dotR, y: pt.y - dotR, width: dotR * 2, height: dotR * 2)
            ctx.setFillColor(NSColor.white.cgColor)
            ctx.fillEllipse(in: dotRect)
            ctx.setStrokeColor(weChatGreen.cgColor)
            ctx.setLineWidth(1.8)
            ctx.strokeEllipse(in: dotRect)
        }
        ctx.restoreGState()
    }

    func hitTestAnnotation(at pt: CGPoint) -> Int? {
        guard isAnnotationDragEnabled, activeTextView == nil else { return nil }
        let hasValidCache = (annotationBoundsCache.count == annotations.count)
        for idx in annotations.indices.reversed() {
            if hasValidCache && !annotationBoundsCache[idx].insetBy(dx: -24, dy: -24).contains(pt) {
                continue
            }
            if annotations[idx].hitTest(point: pt) {
                return idx
            }
        }
        return nil
    }

    func setAnnotationsForTesting(_ items: [AnnotationItem]) {
        annotations = items
        annotationBoundsCache = items.map { $0.boundingRect() }
        hoveredAnnotationIndex = nil
    }

    private func drawDimensionBadge(for rect: CGRect) {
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

        // Crop small patch around cursor from CGImage (CGImage origin is top-left)
        let px = Int((pt.x * captured.scaleFactor).rounded())
        let pyTop = Int(((bounds.height - pt.y) * captured.scaleFactor).rounded())
        let sampleW = 24
        let sampleH = 18
        let cropX = max(0, min(captured.cgImage.width - sampleW, px - sampleW / 2))
        let cropY = max(0, min(captured.cgImage.height - sampleH, pyTop - sampleH / 2))

        if let patch = captured.cgImage.cropping(to: CGRect(x: cropX, y: cropY, width: sampleW, height: sampleH)) {
            ctx.interpolationQuality = .none
            ctx.draw(patch, in: imageRect)
        }

        // Crosshair
        ctx.setStrokeColor(weChatGreen.withAlphaComponent(0.9).cgColor)
        ctx.setLineWidth(1.5)
        ctx.move(to: CGPoint(x: imageRect.midX, y: imageRect.minY))
        ctx.addLine(to: CGPoint(x: imageRect.midX, y: imageRect.maxY))
        ctx.move(to: CGPoint(x: imageRect.minX, y: imageRect.midY))
        ctx.addLine(to: CGPoint(x: imageRect.maxX, y: imageRect.midY))
        ctx.strokePath()

        // Bottom info bar with HEX color (unified light WeChat card style)
        ctx.setFillColor(NSColor(calibratedWhite: 0.985, alpha: 0.97).cgColor)
        ctx.fill(CGRect(x: ox, y: oy, width: loupeW, height: infoH))
        ctx.setFillColor(NSColor(calibratedWhite: 0.0, alpha: 0.08).cgColor)
        ctx.fill(CGRect(x: ox, y: oy + infoH - 0.75, width: loupeW, height: 0.75))

        let hex = sampledHexColor(atPixelX: px, pixelYTop: pyTop)
        (hex as NSString).draw(in: CGRect(x: ox + 4, y: oy + 12, width: loupeW - 8, height: infoH - 16), withAttributes: Self.magnifierHexAttrs)
        ctx.restoreGState()

        // Border around magnifier card
        ctx.saveGState()
        ctx.addPath(rounded)
        ctx.setStrokeColor(Self.magnifierBorderCGColor)
        ctx.setLineWidth(1.0)
        ctx.strokePath()
        ctx.restoreGState()
    }

    private func sampledHexColor(atPixelX px: Int, pixelYTop py: Int) -> String {
        return pixelSampler.hexColor(atPixelX: px, pixelYTop: py)
    }

    // MARK: - Mouse & Keyboard Events

    override func mouseMoved(with event: NSEvent) {
        let pt = convert(event.locationInWindow, from: nil)
        currentMousePoint = pt

        if (!toolbar.isHidden && toolbar.frame.contains(pt))
            || (ocrSidePanel?.frame.contains(pt) == true)
            || (copyTextPillButton?.frame.contains(pt) == true) {
            if hoveredAnnotationIndex != nil {
                hoveredAnnotationIndex = nil
                needsDisplay = true
            }
            setCursorIfNeeded(.arrow)
            return
        }

        if selectionRect == nil {
            hoveredWindowRect = captured.windowRects.first(where: { $0.contains(pt) })
            setCursorIfNeeded(.crosshair)
            needsDisplay = true
        } else if let rect = selectionRect {
            updateCursorForSelection(at: pt, in: rect)
        }
    }

    private func updateCursorForSelection(at pt: CGPoint, in rect: CGRect) {
        let isOverResizeHandle = (activeTool == .none && hitHandle(at: pt, in: rect) != nil)
        let newHoveredIdx: Int? = (!isOverResizeHandle && rect.contains(pt)) ? hitTestAnnotation(at: pt) : nil
        if newHoveredIdx != hoveredAnnotationIndex {
            hoveredAnnotationIndex = newHoveredIdx
            needsDisplay = true
        }

        if isOverResizeHandle {
            setCursorIfNeeded(.crosshair)
        } else if newHoveredIdx != nil {
            setCursorIfNeeded(.openHand)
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

        // If clicking inside toolbar, copy-text pill, or OCR side panel, let them handle it
        if !toolbar.isHidden && toolbar.frame.contains(pt) {
            super.mouseDown(with: event)
            return
        }
        if let pill = copyTextPillButton, pill.frame.contains(pt) {
            super.mouseDown(with: event)
            return
        }
        if let panel = ocrSidePanel, panel.frame.contains(pt) {
            super.mouseDown(with: event)
            return
        }

        // Commit active text editor if clicking outside it
        if let tv = activeTextView, !tv.frame.contains(pt) {
            commitActiveTextEditor()
        }

        if let rect = selectionRect {
            if activeTool == .none, let handle = hitHandle(at: pt, in: rect) {
                hoveredAnnotationIndex = nil
                clearLiveTextSelection()
                dismissOCRSidePanel()
                dragMode = .resizingSelection(handle: handle, originalRect: rect)
                toolbar.isHidden = true
                return
            }

            // Grab & reposition any existing annotation (works both with active tool or pointer mode)
            if rect.contains(pt), let hitIdx = hitTestAnnotation(at: pt) {
                clearLiveTextSelection()
                hoveredAnnotationIndex = hitIdx
                dragMode = .movingAnnotation(index: hitIdx, startPoint: pt, originalItem: annotations[hitIdx])
                NSCursor.closedHand.set()
                needsDisplay = true
                return
            }

            if activeTool != .none {
                guard rect.contains(pt) else { return }
                hoveredAnnotationIndex = nil
                clearLiveTextSelection()
                if activeTool == .text {
                    beginTextEditor(at: pt)
                } else {
                    dragMode = .drawingAnnotation(startPoint: pt)
                    startDraftAnnotation(at: pt)
                }
                return
            }

            // Direct Live-Text hover & drag-selection on image text
            if isHoveringLiveText(at: pt, in: rect) {
                let normPt = normalizedPoint(for: pt, in: rect)
                if event.clickCount == 2,
                   let lineIdx = OCRTextSelectionHelper.hitTestLine(at: normPt, in: liveTextLines) {
                    let line = liveTextLines[lineIdx]
                    liveTextSelectedText = line.text
                    liveTextHighlightRects = [viewRect(for: line.boundingBox, in: rect)]
                    showCopyTextPill(near: liveTextHighlightRects)
                    needsDisplay = true
                    return
                }
                clearLiveTextSelection()
                dragMode = .selectingText(anchorNorm: normPt)
                NSCursor.iBeam.set()
                needsDisplay = true
                return
            }

            // Double-click inside non-text area of selection -> Done & copy (WeChat behavior)
            if event.clickCount == 2 && rect.contains(pt) {
                toolbarDidTapDone()
                return
            }

            if !liveTextHighlightRects.isEmpty {
                clearLiveTextSelection()
                needsDisplay = true
            }

            if rect.contains(pt) {
                dismissOCRSidePanel()
                dragMode = .movingSelection(startPoint: pt, originalRect: rect)
                toolbar.isHidden = true
                return
            }
            return
        }

        // Starting a new selection
        dragMode = .creatingSelection(anchor: pt)
    }

    override func mouseDragged(with event: NSEvent) {
        let pt = convert(event.locationInWindow, from: nil)
        currentMousePoint = pt

        switch dragMode {
        case .creatingSelection(let anchor):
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
            needsDisplay = true

        case .movingSelection(let startPoint, let orig):
            let dx = pt.x - startPoint.x
            let dy = pt.y - startPoint.y
            var newRect = orig.offsetBy(dx: dx, dy: dy)
            newRect.origin.x = max(0, min(bounds.width - newRect.width, newRect.origin.x))
            newRect.origin.y = max(0, min(bounds.height - newRect.height, newRect.origin.y))
            selectionRect = newRect
            needsDisplay = true

        case .resizingSelection(let handle, let orig):
            selectionRect = resizedRect(from: orig, handle: handle, to: pt).intersection(bounds)
            needsDisplay = true

        case .drawingAnnotation(let startPoint):
            updateDraftAnnotation(start: startPoint, current: pt)
            needsDisplay = true

        case .movingAnnotation(let index, let startPoint, let originalItem):
            guard annotations.indices.contains(index) else { break }
            let dx = pt.x - startPoint.x
            let dy = pt.y - startPoint.y
            let moved = originalItem.translated(by: dx, dy: dy)
            annotations[index] = moved
            if annotationBoundsCache.indices.contains(index) {
                annotationBoundsCache[index] = moved.boundingRect()
            }
            hoveredAnnotationIndex = index
            setCursorIfNeeded(.closedHand)
            needsDisplay = true

        case .selectingText(let anchorNorm):
            guard let rect = selectionRect?.standardized else { break }
            let currNorm = normalizedPoint(for: pt, in: rect)
            let sel = OCRTextSelectionHelper.selection(in: liveTextLines, from: anchorNorm, to: currNorm)
            let newRects = sel.rects.map { viewRect(for: $0, in: rect) }
            NSCursor.iBeam.set()
            if sel.text != liveTextSelectedText || newRects != liveTextHighlightRects {
                liveTextSelectedText = sel.text
                liveTextHighlightRects = newRects
                needsDisplay = true
            }

        case .none:
            break
        }
    }

    override func mouseUp(with event: NSEvent) {
        switch dragMode {
        case .creatingSelection:
            if selectionRect == nil, let hover = hoveredWindowRect {
                // Single click locks hovered window
                selectionRect = hover
            }
            if let r = selectionRect, r.width < 8 || r.height < 8 {
                selectionRect = hoveredWindowRect
            }
            dragMode = .none
            if selectionRect != nil {
                positionAndShowToolbar()
                triggerBackgroundLiveTextOCR()
            }
            needsDisplay = true

        case .movingSelection, .resizingSelection:
            dragMode = .none
            positionAndShowToolbar()
            triggerBackgroundLiveTextOCR()
            needsDisplay = true

        case .drawingAnnotation:
            if let draft = draftAnnotation {
                annotations.append(draft)
                annotationBoundsCache.append(draft.boundingRect())
                redoStack.removeAll()
                draftAnnotation = nil
                toolbar.setUndoRedoEnabled(canUndo: !annotations.isEmpty, canRedo: !redoStack.isEmpty)
            }
            dragMode = .none
            needsDisplay = true

        case .movingAnnotation:
            dragMode = .none
            if let rect = selectionRect {
                updateCursorForSelection(at: currentMousePoint, in: rect)
            }
            needsDisplay = true

        case .selectingText:
            dragMode = .none
            if !liveTextSelectedText.isEmpty && !liveTextHighlightRects.isEmpty {
                showCopyTextPill(near: liveTextHighlightRects)
            } else {
                clearLiveTextSelection()
            }
            needsDisplay = true

        case .none:
            break
        }
    }

    override func keyDown(with event: NSEvent) {
        let modifiers = event.modifierFlags.intersection([.command, .control, .option, .shift])
        if event.keyCode == UInt16(kVK_Escape), modifiers.isEmpty {
            cancelOperation(nil)
        }
    }

    override func cancelOperation(_ sender: Any?) {
        toolbarDidTapCancel()
    }

    // MARK: - Annotation Drafting & Inline Text

    private func startDraftAnnotation(at pt: CGPoint) {
        switch activeTool {
        case .rectangle:
            draftAnnotation = .rectangle(rect: CGRect(origin: pt, size: .zero), color: style.color, lineWidth: style.lineWidth)
        case .ellipse:
            draftAnnotation = .ellipse(rect: CGRect(origin: pt, size: .zero), color: style.color, lineWidth: style.lineWidth)
        case .arrow:
            draftAnnotation = .arrow(start: pt, end: pt, color: style.color, lineWidth: style.lineWidth)
        case .brush:
            draftAnnotation = .brush(points: [pt], color: style.color, lineWidth: style.lineWidth)
        case .mosaic:
            ensureMosaicCache(for: style.mosaicBlockSize)
            let brushW = style.mosaicBlockSize * 1.4
            draftAnnotation = .mosaic(points: [pt], brushWidth: brushW, blockSize: style.mosaicBlockSize)
        default:
            break
        }
    }

    private func updateDraftAnnotation(start: CGPoint, current: CGPoint) {
        switch activeTool {
        case .rectangle:
            let r = CGRect(x: min(start.x, current.x), y: min(start.y, current.y), width: abs(current.x - start.x), height: abs(current.y - start.y))
            draftAnnotation = .rectangle(rect: r, color: style.color, lineWidth: style.lineWidth)
        case .ellipse:
            let r = CGRect(x: min(start.x, current.x), y: min(start.y, current.y), width: abs(current.x - start.x), height: abs(current.y - start.y))
            draftAnnotation = .ellipse(rect: r, color: style.color, lineWidth: style.lineWidth)
        case .arrow:
            draftAnnotation = .arrow(start: start, end: current, color: style.color, lineWidth: style.lineWidth)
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
        default:
            break
        }
    }

    private func beginTextEditor(at pt: CGPoint) {
        commitActiveTextEditor()
        let tv = NSTextView(frame: NSRect(x: pt.x, y: pt.y - style.fontSize - 8, width: 220, height: style.fontSize + 14))
        tv.font = NSFont.systemFont(ofSize: style.fontSize, weight: .semibold)
        tv.textColor = style.color
        tv.insertionPointColor = style.color
        tv.drawsBackground = true
        let rgb = style.color.usingColorSpace(.sRGB)
        let isVeryLightText = (rgb?.brightnessComponent ?? 0) > 0.85 && (rgb?.saturationComponent ?? 1) < 0.2
        tv.backgroundColor = isVeryLightText
            ? NSColor(calibratedWhite: 0.12, alpha: 0.55)
            : NSColor(calibratedWhite: 0.99, alpha: 0.90)
        tv.wantsLayer = true
        tv.layer?.borderColor = weChatGreen.cgColor
        tv.layer?.borderWidth = 1.2
        tv.layer?.cornerRadius = 5
        tv.isRichText = false
        tv.isVerticallyResizable = true
        tv.isHorizontallyResizable = false
        tv.delegate = self
        addSubview(tv)
        window?.makeFirstResponder(tv)
        activeTextView = tv
        activeTextOrigin = pt
    }

    func textDidChange(_ notification: Notification) {
        guard let tv = activeTextView, let layoutManager = tv.layoutManager, let container = tv.textContainer else { return }
        layoutManager.ensureLayout(for: container)
        let used = layoutManager.usedRect(for: container)
        let newW = min(max(220, used.width + 24), bounds.width - tv.frame.minX - 12)
        let newH = max(style.fontSize + 14, used.height + 10)
        if abs(tv.frame.width - newW) > 1 || abs(tv.frame.height - newH) > 1 {
            let topY = tv.frame.maxY
            tv.frame = NSRect(x: tv.frame.minX, y: max(8, topY - newH), width: newW, height: newH)
        }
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

    override func rightMouseDown(with event: NSEvent) {
        if case .movingAnnotation(let index, _, let originalItem) = dragMode {
            if annotations.indices.contains(index) {
                annotations[index] = originalItem
                if annotationBoundsCache.indices.contains(index) {
                    annotationBoundsCache[index] = originalItem.boundingRect()
                }
            }
            dragMode = .none
            if let rect = selectionRect {
                updateCursorForSelection(at: currentMousePoint, in: rect)
            }
            needsDisplay = true
            return
        }
        if activeTextView != nil {
            commitActiveTextEditor()
            return
        }
        if !liveTextHighlightRects.isEmpty {
            clearLiveTextSelection()
            needsDisplay = true
            return
        }
        if ocrSidePanel != nil {
            dismissOCRSidePanel()
            return
        }
        if selectionRect != nil {
            selectionRect = nil
            resetLiveTextLayout()
            annotations.removeAll()
            annotationBoundsCache.removeAll()
            redoStack.removeAll()
            hoveredAnnotationIndex = nil
            activeTool = .none
            toolbar.isHidden = true
            needsDisplay = true
        } else {
            toolbarDidTapCancel()
        }
    }

    // MARK: - Live-Text Background OCR & Direct Image Selection

    private func normalizedPoint(for viewPt: CGPoint, in rect: CGRect) -> CGPoint {
        CGPoint(
            x: max(0, min(1, (viewPt.x - rect.minX) / max(1, rect.width))),
            y: max(0, min(1, (viewPt.y - rect.minY) / max(1, rect.height)))
        )
    }

    private func viewRect(for normRect: CGRect, in rect: CGRect) -> CGRect {
        CGRect(
            x: rect.minX + normRect.minX * rect.width,
            y: rect.minY + normRect.minY * rect.height,
            width: normRect.width * rect.width,
            height: normRect.height * rect.height
        )
    }

    private func isHoveringLiveText(at pt: CGPoint, in rect: CGRect) -> Bool {
        guard activeTool == .none, !liveTextLines.isEmpty, rect.contains(pt) else { return false }
        let normPt = normalizedPoint(for: pt, in: rect)
        return OCRTextSelectionHelper.hitTestLine(at: normPt, in: liveTextLines) != nil
    }

    private func clearLiveTextSelection() {
        liveTextSelectedText = ""
        liveTextHighlightRects.removeAll()
        copyTextPillButton?.removeFromSuperview()
        copyTextPillButton = nil
    }

    private func resetLiveTextLayout() {
        liveTextRequestID = UUID()
        liveTextCompleted = false
        liveTextLines.removeAll()
        clearLiveTextSelection()
    }

    private func triggerBackgroundLiveTextOCR() {
        resetLiveTextLayout()
        guard let rect = selectionRect?.standardized, rect.width >= 20, rect.height >= 16,
              let cleanImage = renderedFinalImage(includeAnnotations: false) else { return }
        let reqID = liveTextRequestID
        OCREngine.shared.recognizeTextLayout(in: cleanImage) { [weak self] result in
            guard let self = self, self.liveTextRequestID == reqID else { return }
            if case .success(let lines) = result {
                self.liveTextLines = lines
                self.liveTextCompleted = true
                if let r = self.selectionRect?.standardized, r.contains(self.currentMousePoint) {
                    self.updateCursorForSelection(at: self.currentMousePoint, in: r)
                }
            }
        }
    }

    private func showCopyTextPill(near rects: [CGRect]) {
        copyTextPillButton?.removeFromSuperview()
        copyTextPillButton = nil
        guard let lastRect = rects.last else { return }

        let btn = NSButton(title: "复制文字", target: self, action: #selector(copySelectedLiveTextTapped))
        btn.isBordered = false
        btn.wantsLayer = true
        btn.appearance = NSAppearance(named: .aqua)
        btn.font = NSFont.systemFont(ofSize: 12.5, weight: .semibold)
        btn.attributedTitle = NSAttributedString(
            string: "复制文字",
            attributes: [
                .font: NSFont.systemFont(ofSize: 12.5, weight: .semibold),
                .foregroundColor: NSColor.white
            ]
        )
        btn.layer?.backgroundColor = weChatGreen.cgColor
        btn.layer?.cornerRadius = 14
        btn.shadow = {
            let s = NSShadow()
            s.shadowOffset = NSSize(width: 0, height: -2)
            s.shadowBlurRadius = 8
            s.shadowColor = NSColor(calibratedWhite: 0.0, alpha: 0.25)
            return s
        }()

        let pillW: CGFloat = 84
        let pillH: CGFloat = 28
        var px = lastRect.maxX - pillW
        px = max(10, min(px, bounds.width - pillW - 10))
        var py = lastRect.minY - pillH - 6
        if py < 10 || (!toolbar.isHidden && toolbar.frame.intersects(CGRect(x: px, y: py, width: pillW, height: pillH))) {
            py = min(bounds.height - pillH - 10, (rects.first?.maxY ?? lastRect.maxY) + 6)
        }
        btn.frame = NSRect(x: px, y: py, width: pillW, height: pillH)
        addSubview(btn)
        copyTextPillButton = btn
    }

    @objc private func copySelectedLiveTextTapped() {
        let text = liveTextSelectedText
        guard !text.isEmpty else { return }
        NSPasteboard.general.clearContents()
        NSPasteboard.general.setString(text, forType: .string)
        clearLiveTextSelection()
        needsDisplay = true
        ToastHUD.show("已复制选中文字")
    }

    private func commitActiveTextEditor() {
        guard let tv = activeTextView else { return }
        let text = tv.string.trimmingCharacters(in: .whitespacesAndNewlines)
        let origin = CGPoint(x: tv.frame.minX + 4, y: tv.frame.minY + 4)
        tv.removeFromSuperview()
        activeTextView = nil
        activeTextOrigin = nil
        window?.makeFirstResponder(self)

        if !text.isEmpty {
            let item = AnnotationItem.text(origin: origin, text: text, color: style.color, fontSize: style.fontSize)
            annotations.append(item)
            annotationBoundsCache.append(item.boundingRect())
            redoStack.removeAll()
            toolbar.setUndoRedoEnabled(canUndo: true, canRedo: false)
            needsDisplay = true
        }
    }

    // MARK: - Handle & Toolbar Geometry

    private func point(for handle: ResizeHandle, in r: CGRect) -> CGPoint {
        switch handle {
        case .topLeft: return CGPoint(x: r.minX, y: r.maxY)
        case .top: return CGPoint(x: r.midX, y: r.maxY)
        case .topRight: return CGPoint(x: r.maxX, y: r.maxY)
        case .right: return CGPoint(x: r.maxX, y: r.midY)
        case .bottomRight: return CGPoint(x: r.maxX, y: r.minY)
        case .bottom: return CGPoint(x: r.midX, y: r.minY)
        case .bottomLeft: return CGPoint(x: r.minX, y: r.minY)
        case .left: return CGPoint(x: r.minX, y: r.midY)
        }
    }

    private func hitHandle(at pt: CGPoint, in rect: CGRect) -> ResizeHandle? {
        for h in ResizeHandle.allCases {
            let hp = point(for: h, in: rect)
            if hypot(pt.x - hp.x, pt.y - hp.y) <= 10 {
                return h
            }
        }
        return nil
    }

    private func resizedRect(from orig: CGRect, handle: ResizeHandle, to pt: CGPoint) -> CGRect {
        var minX = orig.minX, maxX = orig.maxX, minY = orig.minY, maxY = orig.maxY
        switch handle {
        case .topLeft: minX = pt.x; maxY = pt.y
        case .top: maxY = pt.y
        case .topRight: maxX = pt.x; maxY = pt.y
        case .right: maxX = pt.x
        case .bottomRight: maxX = pt.x; minY = pt.y
        case .bottom: minY = pt.y
        case .bottomLeft: minX = pt.x; minY = pt.y
        case .left: minX = pt.x
        }
        let x = min(minX, maxX), y = min(minY, maxY)
        return CGRect(x: x, y: y, width: max(12, abs(maxX - minX)), height: max(12, abs(maxY - minY)))
    }

    private func positionAndShowToolbar() {
        guard let rect = selectionRect?.standardized else {
            toolbar.isHidden = true
            return
        }
        let size = toolbar.preferredSize
        var tx = rect.maxX - size.width
        tx = max(10, min(tx, bounds.width - size.width - 10))

        let margin: CGFloat = 10
        let tyBelow = rect.minY - size.height - margin
        var styleBelow = true
        var ty: CGFloat
        if tyBelow >= 10 {
            ty = tyBelow
            styleBelow = true
        } else if rect.maxY + size.height + margin <= bounds.height - 10 {
            ty = rect.maxY + margin
            styleBelow = false
        } else {
            ty = max(10, rect.minY + margin)
            styleBelow = true
        }

        toolbar.frame = NSRect(x: tx, y: ty, width: size.width, height: size.height)
        toolbar.layoutBars(styleBarBelow: styleBelow)
        toolbar.isHidden = false
    }

    private func renderedFinalImage(includeAnnotations: Bool = true) -> CGImage? {
        commitActiveTextEditor()
        guard let rect = selectionRect?.standardized else { return nil }
        return AnnotationRenderer.renderCroppedImage(
            baseImage: captured.cgImage,
            viewSize: bounds.size,
            scaleFactor: captured.scaleFactor,
            selectionRect: rect,
            annotations: annotations,
            pixelatedCache: pixelatedCache,
            includeAnnotations: includeAnnotations
        )
    }

    // MARK: - ToolbarViewDelegate

    func toolbarDidSelectTool(_ tool: AnnotationTool) {
        commitActiveTextEditor()
        if tool != .none {
            clearLiveTextSelection()
        }
        activeTool = tool
        if tool == .mosaic {
            ensureMosaicCache(for: style.mosaicBlockSize)
        }
        positionAndShowToolbar()
        needsDisplay = true
    }

    func toolbarDidUpdateStyle(_ style: AnnotationStyle) {
        self.style = style
        if activeTool == .mosaic {
            ensureMosaicCache(for: style.mosaicBlockSize)
        }
        if let tv = activeTextView {
            tv.font = NSFont.systemFont(ofSize: style.fontSize, weight: .semibold)
            tv.textColor = style.color
            tv.insertionPointColor = style.color
        }
    }

    func toolbarDidToggleAnnotationDrag(_ enabled: Bool) {
        AppSettings.shared.isAnnotationDragEnabled = enabled
        toolbar.setAnnotationDragEnabled(enabled)
        if !enabled {
            hoveredAnnotationIndex = nil
            if case .movingAnnotation = dragMode {
                dragMode = .none
            }
        }
        if let rect = selectionRect {
            updateCursorForSelection(at: currentMousePoint, in: rect)
        }
        needsDisplay = true
        ToastHUD.show(enabled ? "已开启拖动标注" : "已关闭拖动标注", duration: 1.1)
    }

    func toolbarDidTapUndo() {
        commitActiveTextEditor()
        guard let last = annotations.popLast() else { return }
        if !annotationBoundsCache.isEmpty { annotationBoundsCache.removeLast() }
        redoStack.append(last)
        hoveredAnnotationIndex = nil
        toolbar.setUndoRedoEnabled(canUndo: !annotations.isEmpty, canRedo: !redoStack.isEmpty)
        needsDisplay = true
    }

    func toolbarDidTapRedo() {
        guard let item = redoStack.popLast() else { return }
        annotations.append(item)
        annotationBoundsCache.append(item.boundingRect())
        hoveredAnnotationIndex = nil
        toolbar.setUndoRedoEnabled(canUndo: !annotations.isEmpty, canRedo: !redoStack.isEmpty)
        needsDisplay = true
    }

    func toolbarDidTapOCR() {
        guard let rect = selectionRect?.standardized else { return }
        if liveTextCompleted {
            showOCRSidePanel(beside: rect, precomputedLines: liveTextLines, fallbackImage: nil)
            return
        }
        guard let cleanImage = renderedFinalImage(includeAnnotations: false) else { return }
        showOCRSidePanel(beside: rect, precomputedLines: nil, fallbackImage: cleanImage)
    }

    private func showOCRSidePanel(beside rect: CGRect, precomputedLines: [OCRRecognizedLine]?, fallbackImage: CGImage?) {
        dismissOCRSidePanel()

        let panelW: CGFloat = min(380, max(300, bounds.width * 0.28))
        let panelH: CGFloat = min(bounds.height - 80, max(280, rect.height))
        let gap: CGFloat = 10

        let px: CGFloat
        if rect.maxX + gap + panelW <= bounds.width - 10 {
            px = rect.maxX + gap // Right side of selection (preferred)
        } else if rect.minX - gap - panelW >= 10 {
            px = rect.minX - gap - panelW // Flip to left if near right edge
        } else {
            px = max(12, bounds.width - panelW - 16) // Dock cleanly inside right edge
        }

        // Align top with selection top, clamped within screen bounds
        var py = rect.maxY - panelH
        py = max(16, min(py, bounds.height - panelH - 16))

        let panel = OCRSidePanelView(frame: NSRect(x: px, y: py, width: panelW, height: panelH))
        panel.onClose = { [weak self] in
            self?.dismissOCRSidePanel()
        }
        addSubview(panel)
        ocrSidePanel = panel
        if let precomputed = precomputedLines {
            panel.displayPrecomputedLines(precomputed)
        } else if let image = fallbackImage {
            panel.runOCR(on: image)
        }
    }

    private func dismissOCRSidePanel() {
        ocrSidePanel?.removeFromSuperview()
        ocrSidePanel = nil
        window?.makeFirstResponder(self)
    }


    func toolbarDidTapPin() {
        guard let rect = selectionRect?.standardized,
              let finalImg = renderedFinalImage(includeAnnotations: true) else { return }
        let globalRect = NSRect(
            x: captured.screenFrame.origin.x + rect.origin.x,
            y: captured.screenFrame.origin.y + rect.origin.y,
            width: rect.width,
            height: rect.height
        )
        onFinish?()
        PinnedWindow.pin(cgImage: finalImg, scaleFactor: captured.scaleFactor, at: globalRect)
    }

    func toolbarDidTapSave() {
        guard let finalImg = renderedFinalImage(includeAnnotations: true) else { return }
        onFinish?()
        DispatchQueue.main.asyncAfter(deadline: .now() + 0.08) {
            ImageExportHelper.saveWithPanel(finalImg)
        }
    }

    func toolbarDidTapCancel() {
        commitActiveTextEditor()
        onFinish?()
    }

    func toolbarDidTapDone() {
        guard let finalImg = renderedFinalImage(includeAnnotations: true) else { return }
        ImageExportHelper.copyToClipboard(finalImg, scaleFactor: captured.scaleFactor)
        onFinish?()
        ToastHUD.show("已复制到剪贴板")
    }
}
