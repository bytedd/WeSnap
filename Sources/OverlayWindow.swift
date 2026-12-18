import Cocoa

final class CaptureOverlayWindow: NSPanel {
    private let captureView: CaptureOverlayView
    var onDismiss: (() -> Void)?

    init(captured: CapturedScreen) {
        self.captureView = CaptureOverlayView(captured: captured)
        super.init(
            contentRect: captured.screen.frame,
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

        captureView.frame = NSRect(origin: .zero, size: captured.screen.frame.size)
        captureView.onFinish = { [weak self] in
            self?.dismissOverlay()
        }
        self.contentView = captureView
    }

    override var canBecomeKey: Bool { true }
    override var canBecomeMain: Bool { true }

    func present() {
        setFrame(captureView.captured.screen.frame, display: true)
        NSApp.activate(ignoringOtherApps: true)
        makeKeyAndOrderFront(nil)
        makeFirstResponder(captureView)
    }

    func dismissOverlay() {
        captureView.releaseHeavyResources()
        orderOut(nil)
        contentView = nil
        close()
        onDismiss?()
    }
}

private enum DragMode {
    case none
    case creatingSelection(anchor: CGPoint)
    case movingSelection(startPoint: CGPoint, originalRect: CGRect)
    case resizingSelection(handle: ResizeHandle, originalRect: CGRect)
    case drawingAnnotation(startPoint: CGPoint)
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
    private var redoStack: [AnnotationItem] = []
    private var draftAnnotation: AnnotationItem?

    private let pixelSampler: FastPixelSampler
    private var pixelatedCache: [Int: CGImage] = [:]
    private var activeTextView: NSTextView?
    private var activeTextOrigin: CGPoint?

    private let toolbar = ToolbarView()
    private var ocrSidePanel: OCRSidePanelView?
    private let weChatGreen = WeSnapTheme.green
    private let handleSize: CGFloat = 8

    init(captured: CapturedScreen) {
        self.captured = captured
        self.pixelSampler = FastPixelSampler(image: captured.cgImage)
        super.init(frame: NSRect(origin: .zero, size: captured.screen.frame.size))
        self.wantsLayer = true
        toolbar.delegate = self
        toolbar.isHidden = true
        addSubview(toolbar)
    }

    func releaseHeavyResources() {
        activeTextView?.removeFromSuperview()
        activeTextView = nil
        activeTextOrigin = nil
        ocrSidePanel?.removeFromSuperview()
        ocrSidePanel = nil
        pixelatedCache.removeAll()
        annotations.removeAll()
        redoStack.removeAll()
        draftAnnotation = nil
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
        ctx.setFillColor(NSColor(calibratedWhite: 0.0, alpha: 0.45).cgColor)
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

        // 3. Draw committed & draft annotations clipped inside selection
        if let rect = selectionRect?.standardized {
            ctx.saveGState()
            ctx.clip(to: rect)
            for item in annotations {
                AnnotationRenderer.draw(item: item, in: ctx, viewBounds: bounds, pixelatedCache: pixelatedCache)
            }
            if let draft = draftAnnotation {
                AnnotationRenderer.draw(item: draft, in: ctx, viewBounds: bounds, pixelatedCache: pixelatedCache)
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

    private func drawDimensionBadge(for rect: CGRect) {
        let w = Int((rect.width * captured.scaleFactor).rounded())
        let h = Int((rect.height * captured.scaleFactor).rounded())
        let text = "\(w) × \(h)" as NSString
        let attrs: [NSAttributedString.Key: Any] = [
            .font: NSFont.monospacedDigitSystemFont(ofSize: 12, weight: .medium),
            .foregroundColor: NSColor(calibratedWhite: 0.16, alpha: 1.0)
        ]
        let textSize = text.size(withAttributes: attrs)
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
        NSColor(calibratedWhite: 0.985, alpha: 0.96).setFill()
        path.fill()
        NSColor(calibratedWhite: 0.0, alpha: 0.12).setStroke()
        path.lineWidth = 0.75
        path.stroke()
        text.draw(at: NSPoint(x: bx + 8, y: by + 4), withAttributes: attrs)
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
        let infoStr = hex as NSString
        let para = NSMutableParagraphStyle()
        para.alignment = .center
        let attrs: [NSAttributedString.Key: Any] = [
            .font: NSFont.monospacedSystemFont(ofSize: 12, weight: .semibold),
            .foregroundColor: WeSnapTheme.textPrimary,
            .paragraphStyle: para
        ]
        infoStr.draw(in: CGRect(x: ox + 4, y: oy + 12, width: loupeW - 8, height: infoH - 16), withAttributes: attrs)
        ctx.restoreGState()

        // Border around magnifier card
        ctx.saveGState()
        ctx.addPath(rounded)
        ctx.setStrokeColor(NSColor(calibratedWhite: 0.0, alpha: 0.16).cgColor)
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

        if (!toolbar.isHidden && toolbar.frame.contains(pt)) || (ocrSidePanel?.frame.contains(pt) == true) {
            NSCursor.arrow.set()
            return
        }

        if selectionRect == nil {
            hoveredWindowRect = captured.windowRects.first(where: { $0.contains(pt) })
            NSCursor.crosshair.set()
            needsDisplay = true
        } else if let rect = selectionRect {
            if activeTool != .none && rect.contains(pt) {
                (activeTool == .text ? NSCursor.iBeam : NSCursor.crosshair).set()
            } else if activeTool == .none, let _ = hitHandle(at: pt, in: rect) {
                NSCursor.crosshair.set()
            } else if activeTool == .none && rect.contains(pt) {
                NSCursor.openHand.set()
            } else {
                NSCursor.arrow.set()
            }
        }
    }

    override func mouseDown(with event: NSEvent) {
        let pt = convert(event.locationInWindow, from: nil)
        currentMousePoint = pt

        // If clicking inside toolbar or OCR side panel, let them handle it
        if !toolbar.isHidden && toolbar.frame.contains(pt) {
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
            // Double-click inside selection with no active tool -> Done & copy (WeChat behavior)
            if event.clickCount == 2 && activeTool == .none && rect.contains(pt) {
                toolbarDidTapDone()
                return
            }

            if activeTool != .none {
                guard rect.contains(pt) else { return }
                if activeTool == .text {
                    beginTextEditor(at: pt)
                } else {
                    dragMode = .drawingAnnotation(startPoint: pt)
                    startDraftAnnotation(at: pt)
                }
                return
            }

            if let handle = hitHandle(at: pt, in: rect) {
                dragMode = .resizingSelection(handle: handle, originalRect: rect)
                toolbar.isHidden = true
                return
            }

            if rect.contains(pt) {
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
            }
            needsDisplay = true

        case .movingSelection, .resizingSelection:
            dragMode = .none
            positionAndShowToolbar()
            needsDisplay = true

        case .drawingAnnotation:
            if let draft = draftAnnotation {
                annotations.append(draft)
                redoStack.removeAll()
                draftAnnotation = nil
                toolbar.setUndoRedoEnabled(canUndo: !annotations.isEmpty, canRedo: !redoStack.isEmpty)
            }
            dragMode = .none
            needsDisplay = true

        case .none:
            break
        }
    }

    override func keyDown(with event: NSEvent) {
        // Intentionally no extra in-app keyboard shortcuts (only Command+Q and user-configured global capture shortcut).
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
        if activeTextView != nil {
            commitActiveTextEditor()
            return
        }
        if ocrSidePanel != nil {
            dismissOCRSidePanel()
            return
        }
        if selectionRect != nil {
            selectionRect = nil
            annotations.removeAll()
            redoStack.removeAll()
            activeTool = .none
            toolbar.isHidden = true
            needsDisplay = true
        } else {
            toolbarDidTapCancel()
        }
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
            annotations.append(.text(origin: origin, text: text, color: style.color, fontSize: style.fontSize))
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

    func toolbarDidTapUndo() {
        commitActiveTextEditor()
        guard let last = annotations.popLast() else { return }
        redoStack.append(last)
        toolbar.setUndoRedoEnabled(canUndo: !annotations.isEmpty, canRedo: !redoStack.isEmpty)
        needsDisplay = true
    }

    func toolbarDidTapRedo() {
        guard let item = redoStack.popLast() else { return }
        annotations.append(item)
        toolbar.setUndoRedoEnabled(canUndo: !annotations.isEmpty, canRedo: !redoStack.isEmpty)
        needsDisplay = true
    }

    func toolbarDidTapOCR() {
        guard let rect = selectionRect?.standardized,
              let cleanImage = renderedFinalImage(includeAnnotations: false) else { return }
        showOCRSidePanel(beside: rect, image: cleanImage)
    }

    private func showOCRSidePanel(beside rect: CGRect, image: CGImage) {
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
        panel.runOCR(on: image)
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
            x: captured.screen.frame.origin.x + rect.origin.x,
            y: captured.screen.frame.origin.y + rect.origin.y,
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
