import Cocoa
import Carbon.HIToolbox
import QuartzCore

final class CaptureOverlayWindow: NSPanel {
    private let captureView: CaptureOverlayView
    var onDismiss: (() -> Void)?
    var onOpenPreferences: (() -> Void)? {
        get { captureView.onOpenPreferences }
        set { captureView.onOpenPreferences = newValue }
    }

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
        captureView.startFullScreenBackgroundOCRIfNeeded()
        NSApp.activate(ignoringOtherApps: true)
        makeKeyAndOrderFront(nil)
        makeFirstResponder(captureView)
        NSCursor.crosshair.set()
    }

    override func cancelOperation(_ sender: Any?) {
        captureView.cancelOperation(sender)
    }

    override func performKeyEquivalent(with event: NSEvent) -> Bool {
        let modifiers = event.modifierFlags.intersection([.command, .control, .option, .shift])
        if event.keyCode == UInt16(kVK_ANSI_Z) {
            if modifiers == [.command] {
                captureView.handleUndoShortcut()
                return true
            }
            if modifiers == [.command, .shift] {
                captureView.handleRedoShortcut()
                return true
            }
        }
        return super.performKeyEquivalent(with: event)
    }

    @objc func undo(_ sender: Any?) {
        captureView.handleUndoShortcut()
    }

    @objc func redo(_ sender: Any?) {
        captureView.handleRedoShortcut()
    }

    func dismissOverlay() {
        let finishCallback = onDismiss
        onDismiss = nil
        captureView.onFinish = nil
        captureView.onOpenPreferences = nil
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
    case adjustingAnnotationHandle(index: Int, handle: AnnotationHandle, originalItem: AnnotationItem)
    case movingWatermark(startPoint: CGPoint, initialCenterNorm: CGPoint)
    case resizingWatermark(initialScale: CGFloat, center: CGPoint, initialDist: CGFloat)
    case selectingText(anchorNorm: CGPoint)
}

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
        // Clamp only the axes the dragged handle actually changes. This keeps the
        // opposite edge anchored and never changes the untouched dimension.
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

    /// Extracts non-mask annotations (rectangle, ellipse, arrow, brush, text) translated into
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

    /// Approximates a round brush stroke as a small union of axis-aligned rectangles.
    /// Recording masks only support rectangles; using the whole polyline's bounding
    /// box for a diagonal stroke would cover a large unrelated area. Splitting by
    /// short segment chunks keeps every original stroke pixel covered while limiting
    /// over-masking to a narrow neighbourhood around the stroke.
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

    /// Keeps the inline text editor inside the selected crop and reserves horizontal
    /// room for the editor's internal text inset so committed text cannot spill out.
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

    /// Converts NSTextView's visual soft wraps into explicit newlines before the
    /// text is stored as an annotation. Annotation rendering is a single attributed
    /// string draw and has no wrap width, so soft wraps would otherwise disappear
    /// on commit and the long line would be clipped by the selection.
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
            ty = max(10, rect.minY + margin)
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

/// Mouse-transparent bottom host view holding the 4 GPU-composited CALayers:
/// 1. `backgroundLayer` (frozen 4K capture set once)
/// 2. `dimMaskLayer` (even-odd CAShapeLayer)
/// 3. `selectionClipLayer` -> `committedAnnotationsLayer` (cached offscreen annotations/mosaics)
/// 4. `selectionClipLayer` -> `watermarkLayer` (cached rasterized watermark texture)
/// Inline text editor with its own isolated undo stack so ⌘Z while typing never
/// pops an unrelated canvas annotation (and vice versa once text is committed).
private final class InlineAnnotationTextView: NSTextView {
    private let textUndoManager = UndoManager()
    override var undoManager: UndoManager? { textUndoManager }
}

private final class CaptureLayerHostView: NSView {
    override func hitTest(_ point: NSPoint) -> NSView? { nil }
}

/// Lightweight transparent top overlay view (Layer 5) drawing ONLY active draft strokes,
/// moving annotation, hover anchors, Live-Text highlights, selection chrome, badge, and magnifier.
final class CaptureInteractiveOverlayView: NSView {
    var drawHandler: ((CGContext) -> Void)?

    override var isOpaque: Bool { false }
    override func hitTest(_ point: NSPoint) -> NSView? { nil }

    override func draw(_ dirtyRect: NSRect) {
        guard let ctx = NSGraphicsContext.current?.cgContext else { return }
        drawHandler?(ctx)
    }
}

private struct WatermarkRasterKey: Equatable {
    let config: WatermarkConfig
    let widthPx: Int
    let heightPx: Int
    let scaleFactor: CGFloat
}

final class CaptureOverlayView: NSView, ToolbarViewDelegate, NSTextViewDelegate {
    let captured: CapturedScreen
    var onFinish: (() -> Void)?
    var onOpenPreferences: (() -> Void)?

    // 5-Layer GPU Compositing Stack (P0-2)
    private let sceneHostView = CaptureLayerHostView()
    let backgroundLayer = CALayer()
    let dimMaskLayer = CAShapeLayer()
    let selectionClipLayer = CALayer()
    let committedAnnotationsLayer = CALayer()
    let watermarkLayer = CALayer()
    let interactiveOverlayView = CaptureInteractiveOverlayView()

    private var committedAnnotationsRect: CGRect = .zero
    private var movingAnnotationIndex: Int?
    private var lastDimHoleRect: CGRect?
    private var watermarkRasterKey: WatermarkRasterKey?
    private let watermarkRasterPadding: CGFloat = 6.0

    private var hoveredWindowRect: CGRect?
    private var selectionRect: CGRect?
    private var currentMousePoint: CGPoint = .zero
    private var dragMode: DragMode = .none

    private enum UndoCommand {
        case add(AnnotationItem)
        case update(index: Int, from: AnnotationItem, to: AnnotationItem)
        case remove(index: Int, item: AnnotationItem)
    }

    private var activeTool: AnnotationTool = .none
    private var style: AnnotationStyle = .default
    private var annotations: [AnnotationItem] = []
    private var annotationBoundsCache: [CGRect] = []
    private var undoStack: [UndoCommand] = []
    private var redoStack: [UndoCommand] = []
    private var draftAnnotation: AnnotationItem?
    private var polylineDraftPoints: [CGPoint] = []
    private var polylinePreviewPoint: CGPoint?
    private var hoveredAnnotationIndex: Int?
    private var hoveredAnnotationHandle: AnnotationHandle?
    private var isAnnotationDragEnabled: Bool { AppSettings.shared.isAnnotationDragEnabled }
    private var isWatermarkEditMode: Bool = false
    private var watermarkOverride = WatermarkSessionOverride()
    private var lastWatermarkAvailabilityConfig: WatermarkConfig?
    private var isWatermarkAvailable = false
    private var lastCursor: NSCursor?
    private var isDismissed: Bool = false

    private let pixelSampler: FastPixelSampler
    private var pixelatedCache: [Int: CGImage] = [:]
    private var activeTextView: NSTextView?
    private var activeTextOrigin: CGPoint?
    private var editingTextAnnotationIndex: Int?
    private var editingTextOriginalItem: AnnotationItem?
    private var activeTextFontSize: CGFloat = AnnotationStyle.default.fontSize
    private var activeTextColor: NSColor = AnnotationStyle.default.color
    private var contextMenuTargetIndex: Int?

    private let toolbar = ToolbarView()
    private var ocrSidePanel: OCRSidePanelView?
    private let weChatGreen = WeSnapTheme.green
    private let handleSize: CGFloat = 8

    // Live-Text direct hover & drag-selection state + P0-3 full-capture OCR cache & debounce
    private var fullScreenOCRLines: [OCRRecognizedLine] = []
    private var fullScreenOCRCompleted = false
    private var fullScreenOCRStarted = false
    private var fullScreenOCRToken: OCRRequestToken?

    private var liveTextLines: [OCRRecognizedLine] = []
    private var liveTextCompleted = false
    private var liveTextPending = false
    private var isCompletingCopy = false
    private var liveTextRequestID = UUID()
    private var liveTextDebounceWorkItem: DispatchWorkItem?
    private var liveTextOCRToken: OCRRequestToken?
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
    private static let bitmapInfo: UInt32 =
        CGImageAlphaInfo.premultipliedFirst.rawValue | CGBitmapInfo.byteOrder32Little.rawValue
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

    init(captured: CapturedScreen, initialMouseLocation: CGPoint? = nil) {
        self.captured = captured
        self.pixelSampler = FastPixelSampler(image: captured.cgImage)
        super.init(frame: NSRect(origin: .zero, size: captured.screenFrame.size))
        self.wantsLayer = true
        setupLayerStack()

        toolbar.delegate = self
        toolbar.setAnnotationDragEnabled(AppSettings.shared.isAnnotationDragEnabled)
        refreshWatermarkAvailability(forceRevalidate: true)
        toolbar.isHidden = true
        addSubview(toolbar)
        syncInitialMousePosition(globalMouseOverride: initialMouseLocation)
    }

    private func setupLayerStack() {
        sceneHostView.frame = bounds
        sceneHostView.autoresizingMask = [.width, .height]
        sceneHostView.wantsLayer = true
        addSubview(sceneHostView)

        backgroundLayer.frame = bounds
        backgroundLayer.contents = captured.cgImage
        backgroundLayer.contentsGravity = .resize
        backgroundLayer.contentsScale = captured.scaleFactor

        dimMaskLayer.frame = bounds
        dimMaskLayer.fillColor = Self.dimOverlayCGColor
        dimMaskLayer.fillRule = .evenOdd

        selectionClipLayer.masksToBounds = true
        selectionClipLayer.isHidden = true

        committedAnnotationsLayer.contentsScale = captured.scaleFactor
        committedAnnotationsLayer.contentsGravity = .resize

        watermarkLayer.contentsScale = captured.scaleFactor
        watermarkLayer.contentsGravity = .resize
        watermarkLayer.isHidden = true

        selectionClipLayer.addSublayer(committedAnnotationsLayer)
        selectionClipLayer.addSublayer(watermarkLayer)

        sceneHostView.layer?.addSublayer(backgroundLayer)
        sceneHostView.layer?.addSublayer(dimMaskLayer)
        sceneHostView.layer?.addSublayer(selectionClipLayer)

        interactiveOverlayView.frame = bounds
        interactiveOverlayView.autoresizingMask = [.width, .height]
        interactiveOverlayView.wantsLayer = true
        interactiveOverlayView.layer?.isOpaque = false
        interactiveOverlayView.drawHandler = { [weak self] ctx in
            self?.drawInteractiveOverlay(in: ctx)
        }
        addSubview(interactiveOverlayView)
    }

    override func layout() {
        super.layout()
        CATransaction.begin()
        CATransaction.setDisableActions(true)
        backgroundLayer.frame = bounds
        dimMaskLayer.frame = bounds
        CATransaction.commit()
        lastDimHoleRect = nil
        syncSceneLayers(allowWatermarkRasterize: true)
    }

    /// Starts a single background full-screen Vision OCR pass when the overlay is presented
    /// so subsequent selection moves/resizes reuse the cached lines in O(N) (<0.2 ms).
    func startFullScreenBackgroundOCRIfNeeded() {
        guard !fullScreenOCRStarted, !isDismissed else { return }
        fullScreenOCRStarted = true
        fullScreenOCRToken = OCREngine.shared.recognizeTextLayout(in: captured.cgImage, priority: .background) { [weak self] result in
            guard let self = self, !self.isDismissed else { return }
            if case .success(let lines) = result {
                self.fullScreenOCRLines = lines
                self.fullScreenOCRCompleted = true
                if let rect = self.selectionRect?.standardized, !self.liveTextCompleted, self.privacyMasks.isEmpty {
                    self.applyFullScreenOCRCache(for: rect)
                }
            }
        }
    }

    /// Syncs `currentMousePoint` and `hoveredWindowRect` to the real cursor position immediately on launch
    /// so the magnifier and hovered-window highlight never start at `(0, 0)` (bottom-left corner).
    func syncInitialMousePosition(globalMouseOverride: CGPoint? = nil) {
        let globalMouse = globalMouseOverride ?? NSEvent.mouseLocation
        let screenFrame = captured.screenFrame
        let localPt = CGPoint(
            x: max(0, min(screenFrame.width, globalMouse.x - screenFrame.origin.x)),
            y: max(0, min(screenFrame.height, globalMouse.y - screenFrame.origin.y))
        )
        currentMousePoint = localPt
        if selectionRect == nil {
            hoveredWindowRect = captured.windowRects.first(where: { $0.contains(localPt) })
        }
        syncSceneLayers(allowWatermarkRasterize: true)
        invalidateInteractiveOverlay()
    }

    func releaseHeavyResources() {
        isDismissed = true
        toolbar.hideTooltip()
        fullScreenOCRToken?.cancel()
        fullScreenOCRToken = nil
        fullScreenOCRLines.removeAll()
        fullScreenOCRCompleted = false
        resetLiveTextLayout()
        activeTextView?.removeFromSuperview()
        activeTextView = nil
        activeTextOrigin = nil
        editingTextAnnotationIndex = nil
        editingTextOriginalItem = nil
        contextMenuTargetIndex = nil
        ocrSidePanel?.cancelActiveOCR()
        ocrSidePanel?.removeFromSuperview()
        ocrSidePanel = nil
        pixelatedCache.removeAll()
        annotations.removeAll()
        annotationBoundsCache.removeAll()
        undoStack.removeAll()
        redoStack.removeAll()
        draftAnnotation = nil
        polylineDraftPoints.removeAll()
        polylinePreviewPoint = nil
        hoveredAnnotationIndex = nil
        hoveredAnnotationHandle = nil
        movingAnnotationIndex = nil
        selectionRect = nil
        dragMode = .none
        lastCursor = nil
        watermarkRasterKey = nil
        CATransaction.begin()
        CATransaction.setDisableActions(true)
        backgroundLayer.contents = nil
        committedAnnotationsLayer.contents = nil
        watermarkLayer.contents = nil
        CATransaction.commit()
    }

    private func setCursorIfNeeded(_ cursor: NSCursor) {
        guard lastCursor !== cursor else { return }
        lastCursor = cursor
        cursor.set()
    }

    private func ensureMosaicCache(for blockSize: CGFloat) {
        let key = Int(blockSize.rounded())
        if pixelatedCache[key] != nil { return }
        if let pix = AnnotationRenderer.makePixelatedImage(
            from: captured.cgImage,
            blockSize: blockSize,
            scaleFactor: captured.scaleFactor
        ) {
            pixelatedCache[key] = pix
        }
    }

    // Cache validation by config so mouse-move/drag rendering does not repeatedly read
    // an image file from disk. Revalidate at selection, edit entry and final output.
    private func refreshWatermarkAvailability(forceRevalidate: Bool = false) {
        let config = AppSettings.shared.watermarkConfig
        guard forceRevalidate || lastWatermarkAvailabilityConfig != config else { return }
        if forceRevalidate && config.kind == .image {
            watermarkRasterKey = nil
        }
        lastWatermarkAvailabilityConfig = config
        isWatermarkAvailable = config.isAnyEnabled && WatermarkRenderer.hasRenderableContent(for: config)
        toolbar.setWatermarkEditAvailable(isWatermarkAvailable)
        if !isWatermarkAvailable {
            isWatermarkEditMode = false
            switch dragMode {
            case .movingWatermark, .resizingWatermark:
                dragMode = .none
            default:
                break
            }
            watermarkOverride = WatermarkSessionOverride()
            watermarkRasterKey = nil
            watermarkLayer.contents = nil
            watermarkLayer.isHidden = true
        }
    }

    private var shouldShowWatermarkInOverlay: Bool {
        refreshWatermarkAvailability()
        return isWatermarkAvailable &&
            (lastWatermarkAvailabilityConfig?.enabledForScreenshot == true || isWatermarkEditMode)
    }

    private var privacyMasks: [AnnotationItem] {
        annotations.filter {
            switch $0 {
            case .mosaic, .solidMask: return true
            default: return false
            }
        }
    }

    private func safeOCRImage() -> CGImage? {
        guard let rect = selectionRect?.standardized else { return nil }
        // OCR must never read behind a privacy mask. An empty mosaic cache makes
        // the renderer use its opaque fail-closed fallback, even for pixel mosaic.
        return AnnotationRenderer.renderCroppedImage(
            baseImage: captured.cgImage, viewSize: bounds.size, scaleFactor: captured.scaleFactor,
            selectionRect: rect, annotations: privacyMasks, pixelatedCache: [:])
    }

    private func refreshOCRForPrivacyChange() {
        dismissOCRSidePanel()
        resetLiveTextLayout()
        if privacyMasks.isEmpty { triggerBackgroundLiveTextOCR() }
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

    // MARK: - 5-Layer GPU Scene Synchronization & Incremental Redraw (P0-2)

    private func invalidateInteractiveOverlay() {
        interactiveOverlayView.needsDisplay = true
    }

    private func syncSceneLayers(allowWatermarkRasterize: Bool) {
        CATransaction.begin()
        CATransaction.setDisableActions(true)

        // Layer 2: Dimming overlay (even-odd hole for selectionRect or hoveredWindowRect)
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

        // Layer 3 & 4 container: Clipped strictly inside selectionRect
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

    private func syncWatermarkLayer(allowRasterize: Bool) {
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
        case .text, .emoji:
            return 12
        }
    }

    /// Re-rasterizes committed annotations (excluding any currently dragged item) into a tight offscreen CGImage.
    /// Runs ONLY on annotation commit/undo/redo/move-finish — NEVER during 120Hz cursor movement or drafting.
    private func rebuildCommittedAnnotationsLayer(excludingIndex: Int? = nil) {
        var unionRect = CGRect.null
        for (idx, item) in annotations.enumerated() {
            if idx == excludingIndex { continue }
            let pad = annotationPadding(for: item)
            let b = (annotationBoundsCache.indices.contains(idx) ? annotationBoundsCache[idx] : item.boundingRect())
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
        let visibleItems: [AnnotationItem] = annotations.enumerated().compactMap { idx, item in
            idx == excludingIndex ? nil : item
        }
        AnnotationRenderer.drawAnnotations(visibleItems, in: ctx, viewBounds: bounds, pixelatedCache: pixelatedCache)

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

    private func drawInteractiveOverlay(in ctx: CGContext) {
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
            if let movingIdx = movingAnnotationIndex, annotations.indices.contains(movingIdx) {
                AnnotationRenderer.draw(item: annotations[movingIdx], in: ctx, viewBounds: bounds, pixelatedCache: pixelatedCache)
                if case .mosaic = annotations[movingIdx] {
                    for item in annotations {
                        if case .solidMask = item {
                            AnnotationRenderer.draw(item: item, in: ctx, viewBounds: bounds, pixelatedCache: pixelatedCache)
                        }
                    }
                }
            }
            if let draft = draftAnnotation {
                AnnotationRenderer.draw(item: draft, in: ctx, viewBounds: bounds, pixelatedCache: pixelatedCache)
                if case .mosaic = draft {
                    for item in annotations {
                        if case .solidMask = item {
                            AnnotationRenderer.draw(item: item, in: ctx, viewBounds: bounds, pixelatedCache: pixelatedCache)
                        }
                    }
                }
            }
            if !polylineDraftPoints.isEmpty {
                drawActivePolylineDraft(in: ctx)
            }
            if let hoverIdx = hoveredAnnotationIndex,
               annotations.indices.contains(hoverIdx),
               draftAnnotation == nil,
               polylineDraftPoints.isEmpty,
               activeTextView == nil {
                drawAnnotationHoverOverlay(for: annotations[hoverIdx], hoveredHandle: hoveredAnnotationHandle, in: ctx)
            }
            if shouldShowWatermarkInOverlay && isWatermarkEditMode {
                let wmCfg = AppSettings.shared.watermarkConfig
                let wmRect = WatermarkRenderer.resolvedRect(for: wmCfg, override: watermarkOverride, in: rect)
                WatermarkRenderer.drawInteractiveFrame(for: wmRect, allowResize: true, in: ctx)
            }
            ctx.restoreGState()

            // Selection border + 8 resize handles
            drawSelectionChrome(in: ctx, rect: rect, isFinalized: true)
            drawDimensionBadge(for: rect)
        } else if let hover = hoveredWindowRect?.standardized {
            drawSelectionChrome(in: ctx, rect: hover, isFinalized: false)
            drawDimensionBadge(for: hover)
        }

        // Magnifier & color picker before finalizing or while dragging selection
        let showMagnifier: Bool
        switch dragMode {
        case .creatingSelection, .resizingSelection: showMagnifier = true
        case .none: showMagnifier = (selectionRect == nil)
        default: showMagnifier = false
        }
        // The loupe samples the immutable original capture. Once a privacy mask
        // exists, allowing it to run while resizing would reveal pixels the user
        // explicitly covered (including the HEX value underneath the mask).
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
        case .emoji: selectionBox = item.boundingRect()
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

    /// Visual z-order matching `AnnotationRenderer.drawAnnotations`: ordinary marks on top,
    /// then solid masks, then pixel mosaics, with most recently created winning within each layer.
    private func orderedAnnotationIndices() -> [Int] {
        annotations.indices.reversed().filter { idx in
            switch annotations[idx] {
            case .mosaic, .solidMask: return false
            default: return true
            }
        } +
        annotations.indices.reversed().filter { idx in
            if case .solidMask = annotations[idx] { return true }
            return false
        } +
        annotations.indices.reversed().filter { idx in
            if case .mosaic = annotations[idx] { return true }
            return false
        }
    }

    func hitTestAnnotationHandle(at pt: CGPoint) -> (index: Int, handle: AnnotationHandle)? {
        guard isAnnotationDragEnabled, activeTextView == nil else { return nil }
        if let hoveredIdx = hoveredAnnotationIndex,
           annotations.indices.contains(hoveredIdx),
           let handle = annotations[hoveredIdx].hitTestHandle(point: pt) {
            return (hoveredIdx, handle)
        }
        let hasValidCache = (annotationBoundsCache.count == annotations.count)
        for idx in orderedAnnotationIndices() {
            if hasValidCache && !annotationBoundsCache[idx].insetBy(dx: -24, dy: -24).contains(pt) {
                continue
            }
            if let handle = annotations[idx].hitTestHandle(point: pt) {
                return (idx, handle)
            }
        }
        return nil
    }

    func hitTestAnnotation(at pt: CGPoint) -> Int? {
        guard isAnnotationDragEnabled, activeTextView == nil else { return nil }
        let hasValidCache = (annotationBoundsCache.count == annotations.count)
        for idx in orderedAnnotationIndices() {
            if hasValidCache && !annotationBoundsCache[idx].insetBy(dx: -24, dy: -24).contains(pt) {
                continue
            }
            if annotations[idx].hitTest(point: pt) {
                return idx
            }
        }
        return nil
    }

    // Read-only state inspection & deterministic test drivers
    var currentSelectionRect: CGRect? { selectionRect }
    var currentAnnotations: [AnnotationItem] { annotations }
    var currentAnnotationBoundsCache: [CGRect] { annotationBoundsCache }
    var currentActiveTool: AnnotationTool { activeTool }
    var isWatermarkEditActive: Bool { isWatermarkEditMode }
    var canUndoAnnotations: Bool { !undoStack.isEmpty }
    var canRedoAnnotations: Bool { !redoStack.isEmpty }
    var isOCRSidePanelVisible: Bool { ocrSidePanel != nil }
    var hasCommittedAnnotationsContent: Bool { committedAnnotationsLayer.contents != nil }
    var hasBackgroundContent: Bool { backgroundLayer.contents != nil }
    var hasWatermarkContent: Bool { watermarkLayer.contents != nil }

    func setSelectionRectForTesting(_ rect: CGRect?) {
        selectionRect = rect
        positionAndShowToolbar()
        syncSceneLayers(allowWatermarkRasterize: true)
        invalidateInteractiveOverlay()
    }

    func setAnnotationsForTesting(_ items: [AnnotationItem]) {
        annotations = items
        annotationBoundsCache = items.map { $0.boundingRect() }
        hoveredAnnotationIndex = nil
        hoveredAnnotationHandle = nil
        movingAnnotationIndex = nil
        rebuildCommittedAnnotationsLayer()
        invalidateInteractiveOverlay()
    }

    func setLiveTextPendingForTesting(_ pending: Bool) {
        liveTextPending = pending
    }

    var currentActiveTextView: NSTextView? { activeTextView }
    var currentHoveredAnnotationIndex: Int? { hoveredAnnotationIndex }
    var currentHoveredAnnotationHandle: AnnotationHandle? { hoveredAnnotationHandle }
    var currentLastCursor: NSCursor? { lastCursor }
    var currentPolylineDraftPoints: [CGPoint] { polylineDraftPoints }
    var isDrawingPolyline: Bool { !polylineDraftPoints.isEmpty }

    func beginTextEditorForTesting(at pt: CGPoint) {
        beginTextEditor(at: pt)
    }

    func commitAnnotationForTesting(_ item: AnnotationItem) {
        annotations.append(item)
        annotationBoundsCache.append(item.boundingRect())
        undoStack.append(.add(item))
        redoStack.removeAll()
        toolbar.setUndoRedoEnabled(canUndo: !undoStack.isEmpty, canRedo: !redoStack.isEmpty)
        rebuildCommittedAnnotationsLayer()
        invalidateInteractiveOverlay()
    }

    func moveAnnotationForTesting(at index: Int, by dx: CGFloat, dy: CGFloat) {
        guard annotations.indices.contains(index) else { return }
        let original = annotations[index]
        let moved = original.translated(by: dx, dy: dy)
        annotations[index] = moved
        if annotationBoundsCache.indices.contains(index) {
            annotationBoundsCache[index] = moved.boundingRect()
        }
        if moved != original {
            undoStack.append(.update(index: index, from: original, to: moved))
            redoStack.removeAll()
            toolbar.setUndoRedoEnabled(canUndo: !undoStack.isEmpty, canRedo: !redoStack.isEmpty)
        }
        rebuildCommittedAnnotationsLayer()
        invalidateInteractiveOverlay()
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
            if hoveredAnnotationIndex != nil || hoveredAnnotationHandle != nil {
                hoveredAnnotationIndex = nil
                hoveredAnnotationHandle = nil
                invalidateInteractiveOverlay()
            }
            setCursorIfNeeded(.arrow)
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

    private func updateCursorForSelection(at pt: CGPoint, in rect: CGRect) {
        if isWatermarkEditMode && shouldShowWatermarkInOverlay {
            let wmRect = WatermarkRenderer.resolvedRect(for: AppSettings.shared.watermarkConfig, override: watermarkOverride, in: rect)
            if let hit = WatermarkRenderer.hitTest(point: pt, watermarkRect: wmRect, allowResize: true) {
                switch hit {
                case .cornerHandle: setCursorIfNeeded(.crosshair)
                case .body: setCursorIfNeeded(.openHand)
                }
                return
            }
        }

        let isOverResizeHandle = (activeTool == .none && hitHandle(at: pt, in: rect) != nil)
        let handleHit: (index: Int, handle: AnnotationHandle)? = (!isOverResizeHandle && rect.insetBy(dx: -10, dy: -10).contains(pt))
            ? hitTestAnnotationHandle(at: pt)
            : nil
        let newHoveredIdx: Int? = handleHit?.index ?? ((!isOverResizeHandle && rect.contains(pt)) ? hitTestAnnotation(at: pt) : nil)
        let newHoveredHandle: AnnotationHandle? = handleHit?.handle
        if newHoveredIdx != hoveredAnnotationIndex || newHoveredHandle != hoveredAnnotationHandle {
            hoveredAnnotationIndex = newHoveredIdx
            hoveredAnnotationHandle = newHoveredHandle
            invalidateInteractiveOverlay()
        }

        if isOverResizeHandle {
            setCursorIfNeeded(.crosshair)
        } else if newHoveredHandle != nil {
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

            // In watermark edit mode, dragging watermark body or corner handles takes priority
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
                        dragMode = .resizingWatermark(initialScale: watermarkOverride.scaleMultiplier, center: center, initialDist: dist)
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

            // Direct handle manipulation takes precedence over whole-item move (arrow head/tail, text corners)
            if rect.insetBy(dx: -10, dy: -10).contains(pt), let handleHit = hitTestAnnotationHandle(at: pt) {
                dismissOCRSidePanel()
                clearLiveTextSelection()
                hoveredAnnotationIndex = handleHit.index
                hoveredAnnotationHandle = handleHit.handle
                movingAnnotationIndex = handleHit.index
                rebuildCommittedAnnotationsLayer(excludingIndex: handleHit.index)
                dragMode = .adjustingAnnotationHandle(
                    index: handleHit.index,
                    handle: handleHit.handle,
                    originalItem: annotations[handleHit.index]
                )
                setCursorIfNeeded(.crosshair)
                invalidateInteractiveOverlay()
                return
            }

            // Double-click existing text body to re-edit inline; single-click/drag moves the annotation
            if rect.contains(pt), let hitIdx = hitTestAnnotation(at: pt) {
                dismissOCRSidePanel()
                clearLiveTextSelection()
                if event.clickCount == 2, case .text = annotations[hitIdx] {
                    hoveredAnnotationIndex = nil
                    hoveredAnnotationHandle = nil
                    beginEditingExistingTextAnnotation(at: hitIdx)
                    invalidateInteractiveOverlay()
                    return
                }
                hoveredAnnotationIndex = hitIdx
                hoveredAnnotationHandle = nil
                movingAnnotationIndex = hitIdx
                rebuildCommittedAnnotationsLayer(excludingIndex: hitIdx)
                dragMode = .movingAnnotation(index: hitIdx, startPoint: pt, originalItem: annotations[hitIdx])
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
                    let size = min(44, rect.width, rect.height)
                    let origin = CGPoint(x: max(rect.minX, min(pt.x - size / 2, rect.maxX - size)),
                                         y: max(rect.minY, min(pt.y - size / 2, rect.maxY - size)))
                    let item = AnnotationItem.emoji(rect: CGRect(origin: origin, size: CGSize(width: size, height: size)),
                                                    symbol: toolbar.selectedEmoji)
                    guard item.isMeaningful else { return }
                    annotations.append(item)
                    annotationBoundsCache.append(item.boundingRect())
                    undoStack.append(.add(item))
                    redoStack.removeAll()
                    toolbar.setUndoRedoEnabled(canUndo: true, canRedo: false)
                    hoveredAnnotationIndex = annotations.count - 1
                    rebuildCommittedAnnotationsLayer()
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

            // Direct Live-Text hover & drag-selection on image text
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
            // Only an actually-running OCR request blocks this; completed OCR (with or
            // without text), failed OCR, tiny selections and privacy-masked regions all
            // allow the blank-area shortcut to keep working.
            if event.clickCount == 2 && rect.contains(pt) && !liveTextPending {
                toolbarDidTapDone()
                return
            }

            if !liveTextHighlightRects.isEmpty {
                clearLiveTextSelection()
                invalidateInteractiveOverlay()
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
            syncSceneLayers(allowWatermarkRasterize: false)
            invalidateInteractiveOverlay()

        case .movingSelection(let startPoint, let orig):
            let dx = pt.x - startPoint.x
            let dy = pt.y - startPoint.y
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
            hoveredAnnotationHandle = nil
            setCursorIfNeeded(.closedHand)
            invalidateInteractiveOverlay()

        case .adjustingAnnotationHandle(let index, let handle, let originalItem):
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
            syncSceneLayers(allowWatermarkRasterize: true)
            invalidateInteractiveOverlay()

        case .movingSelection, .resizingSelection:
            dragMode = .none
            positionAndShowToolbar()
            triggerBackgroundLiveTextOCR()
            syncSceneLayers(allowWatermarkRasterize: true)
            invalidateInteractiveOverlay()

        case .drawingAnnotation:
            if let draft = draftAnnotation, draft.isMeaningful {
                annotations.append(draft)
                annotationBoundsCache.append(draft.boundingRect())
                undoStack.append(.add(draft))
                redoStack.removeAll()
                draftAnnotation = nil
                toolbar.setUndoRedoEnabled(canUndo: !undoStack.isEmpty, canRedo: !redoStack.isEmpty)
                rebuildCommittedAnnotationsLayer()
                if !privacyMasks.isEmpty { refreshOCRForPrivacyChange() }
            } else {
                draftAnnotation = nil
            }
            dragMode = .none
            invalidateInteractiveOverlay()

        case .movingAnnotation(let index, _, let originalItem):
            if annotations.indices.contains(index) {
                let finalItem = annotations[index]
                if finalItem != originalItem {
                    undoStack.append(.update(index: index, from: originalItem, to: finalItem))
                    redoStack.removeAll()
                    toolbar.setUndoRedoEnabled(canUndo: !undoStack.isEmpty, canRedo: !redoStack.isEmpty)
                }
            }
            movingAnnotationIndex = nil
            rebuildCommittedAnnotationsLayer()
            dragMode = .none
            if !privacyMasks.isEmpty { refreshOCRForPrivacyChange() }
            if let rect = selectionRect {
                updateCursorForSelection(at: currentMousePoint, in: rect)
            }
            invalidateInteractiveOverlay()

        case .adjustingAnnotationHandle(let index, _, let originalItem):
            if annotations.indices.contains(index) {
                let finalItem = annotations[index]
                if !finalItem.isMeaningful {
                    annotations[index] = originalItem
                    if annotationBoundsCache.indices.contains(index) {
                        annotationBoundsCache[index] = originalItem.boundingRect()
                    }
                } else if finalItem != originalItem {
                    undoStack.append(.update(index: index, from: originalItem, to: finalItem))
                    redoStack.removeAll()
                    toolbar.setUndoRedoEnabled(canUndo: !undoStack.isEmpty, canRedo: !redoStack.isEmpty)
                }
            }
            movingAnnotationIndex = nil
            rebuildCommittedAnnotationsLayer()
            dragMode = .none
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
        case .adjustingAnnotationHandle(let index, let handle, let originalItem):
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
        if event.keyCode == UInt16(kVK_ANSI_Z), modifiers == [.command] || modifiers == [.command, .shift] {
            if modifiers.contains(.shift) {
                handleRedoShortcut()
            } else {
                handleUndoShortcut()
            }
            return
        }
        if !polylineDraftPoints.isEmpty, modifiers.isEmpty,
           event.keyCode == UInt16(kVK_Return) || event.keyCode == UInt16(kVK_ANSI_KeypadEnter) {
            commitActivePolyline()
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
            commitActivePolyline()
            return
        }
        toolbarDidTapCancel()
    }

    // MARK: - Annotation Drafting & Inline Text

    private func clampedToSelection(_ pt: CGPoint) -> CGPoint {
        guard let rect = selectionRect?.standardized else { return pt }
        return CGPoint(
            x: max(rect.minX, min(rect.maxX, pt.x)),
            y: max(rect.minY, min(rect.maxY, pt.y))
        )
    }

    private func resolvedPolylinePoint(for pt: CGPoint, shiftPressed: Bool) -> CGPoint {
        let clamped = clampedToSelection(pt)
        guard shiftPressed, let anchor = polylineDraftPoints.last else { return clamped }
        let snapped = AnnotationItem.constrainedLinePoint(from: anchor, to: clamped, orientation: .polyline, snapAxis: true)
        return clampedToSelection(snapped)
    }

    func commitActivePolyline() {
        guard !polylineDraftPoints.isEmpty else { return }
        let pts = polylineDraftPoints
        polylineDraftPoints.removeAll()
        polylinePreviewPoint = nil
        let item = AnnotationItem.polyline(points: pts, color: style.color, lineWidth: style.lineWidth)
        if item.isMeaningful {
            annotations.append(item)
            annotationBoundsCache.append(item.boundingRect())
            undoStack.append(.add(item))
            redoStack.removeAll()
            toolbar.setUndoRedoEnabled(canUndo: !undoStack.isEmpty, canRedo: !redoStack.isEmpty)
            rebuildCommittedAnnotationsLayer()
        }
        if let rect = selectionRect {
            updateCursorForSelection(at: currentMousePoint, in: rect)
        }
        invalidateInteractiveOverlay()
    }

    private func discardActivePolyline() {
        guard !polylineDraftPoints.isEmpty || polylinePreviewPoint != nil else { return }
        polylineDraftPoints.removeAll()
        polylinePreviewPoint = nil
        invalidateInteractiveOverlay()
    }

    private func drawActivePolylineDraft(in ctx: CGContext) {
        guard !polylineDraftPoints.isEmpty else { return }
        ctx.saveGState()
        if polylineDraftPoints.count >= 2 {
            let committedPart = AnnotationItem.polyline(points: polylineDraftPoints, color: style.color, lineWidth: style.lineWidth)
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

    private func applyHandleAdjustment(
        index: Int,
        handle: AnnotationHandle,
        originalItem: AnnotationItem,
        to pt: CGPoint,
        shiftPressed: Bool
    ) {
        guard annotations.indices.contains(index) else { return }
        var targetPt: CGPoint
        let clampToSelection: Bool
        switch originalItem {
        case .arrow, .line, .polyline, .rectangle, .ellipse, .emoji: clampToSelection = true
        default: clampToSelection = false
        }
        targetPt = clampToSelection ? clampedToSelection(pt) : pt
        if shiftPressed, case .line(let s, let e, .free, _, _) = originalItem {
            let anchor = (handle == .lineStart) ? e : s
            targetPt = clampedToSelection(
                AnnotationItem.constrainedLinePoint(from: anchor, to: targetPt, orientation: .free, snapAxis: true)
            )
        }
        let updated = originalItem.adjustingHandle(handle, to: targetPt)
        annotations[index] = updated
        if annotationBoundsCache.indices.contains(index) {
            annotationBoundsCache[index] = updated.boundingRect()
        }
        hoveredAnnotationIndex = index
        hoveredAnnotationHandle = handle
        setCursorIfNeeded(.crosshair)
    }

    private func startDraftAnnotation(at pt: CGPoint) {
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

    private func updateDraftAnnotation(start: CGPoint, current: CGPoint, shiftPressed: Bool = false) {
        switch activeTool {
        case .rectangle:
            let r = CGRect(x: min(start.x, current.x), y: min(start.y, current.y), width: abs(current.x - start.x), height: abs(current.y - start.y))
            draftAnnotation = .rectangle(rect: r, color: style.color, lineWidth: style.lineWidth)
        case .ellipse:
            let r = CGRect(x: min(start.x, current.x), y: min(start.y, current.y), width: abs(current.x - start.x), height: abs(current.y - start.y))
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
            draftAnnotation = .line(start: start, end: finalEnd, orientation: style.lineOrientation, color: style.color, lineWidth: style.lineWidth)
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

    private func beginTextEditor(at pt: CGPoint) {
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
        addSubview(tv)
        window?.makeFirstResponder(tv)
        activeTextView = tv
        activeTextOrigin = pt
    }

    private func beginEditingExistingTextAnnotation(at index: Int) {
        guard annotations.indices.contains(index),
              case .text(let origin, let text, let color, let fontSize) = annotations[index] else { return }
        commitActiveTextEditor()
        editingTextAnnotationIndex = index
        editingTextOriginalItem = annotations[index]
        activeTextFontSize = fontSize
        activeTextColor = color

        let selection = selectionRect?.standardized ?? bounds
        let inset: CGFloat = 4
        let existingBox = annotations[index].boundingRect()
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
        addSubview(tv)
        window?.makeFirstResponder(tv)
        activeTextView = tv
        activeTextOrigin = origin
        resizeActiveTextViewToFit()
    }

    private func applyTextEditorContrastBackground(to tv: NSTextView, textColor: NSColor) {
        let rgb = textColor.usingColorSpace(.sRGB)
        let isVeryLightText = (rgb?.brightnessComponent ?? 0) > 0.85 && (rgb?.saturationComponent ?? 1) < 0.2
        tv.backgroundColor = isVeryLightText
            ? NSColor(calibratedWhite: 0.12, alpha: 0.55)
            : NSColor(calibratedWhite: 0.99, alpha: 0.90)
    }

    private func resizeActiveTextViewToFit() {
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

    override func rightMouseDown(with event: NSEvent) {
        let pt = convert(event.locationInWindow, from: nil)
        // Right-clicking toolbar/side-panel chrome must not trigger overlay gestures.
        if (!toolbar.isHidden && toolbar.frame.contains(pt))
            || (ocrSidePanel?.frame.contains(pt) == true)
            || (copyTextPillButton?.frame.contains(pt) == true) {
            return
        }
        switch dragMode {
        case .movingAnnotation(let index, _, let originalItem),
             .adjustingAnnotationHandle(let index, _, let originalItem):
            if annotations.indices.contains(index) {
                annotations[index] = originalItem
                if annotationBoundsCache.indices.contains(index) {
                    annotationBoundsCache[index] = originalItem.boundingRect()
                }
            }
            movingAnnotationIndex = nil
            hoveredAnnotationHandle = nil
            rebuildCommittedAnnotationsLayer()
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
            // Once a selection is established, right-clicking empty space is strictly disabled
            // to prevent accidental loss of annotations or selection (use Esc or Cancel to exit).
            return
        } else {
            toolbarDidTapCancel()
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

    private func showAnnotationContextMenu(for index: Int, with event: NSEvent) {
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
        guard annotations.indices.contains(index) else { return }
        let cloned = annotations[index].duplicated(within: selectionRect)
        let isPrivacyMask: Bool
        switch cloned {
        case .mosaic, .solidMask: isPrivacyMask = true
        default: isPrivacyMask = false
        }
        annotations.append(cloned)
        annotationBoundsCache.append(cloned.boundingRect())
        undoStack.append(.add(cloned))
        redoStack.removeAll()
        hoveredAnnotationIndex = annotations.count - 1
        hoveredAnnotationHandle = nil
        toolbar.setUndoRedoEnabled(canUndo: !undoStack.isEmpty, canRedo: !redoStack.isEmpty)
        rebuildCommittedAnnotationsLayer()
        if isPrivacyMask { refreshOCRForPrivacyChange() }
        invalidateInteractiveOverlay()
    }

    func deleteAnnotation(at index: Int) {
        guard annotations.indices.contains(index) else { return }
        let removed = annotations.remove(at: index)
        if annotationBoundsCache.indices.contains(index) {
            annotationBoundsCache.remove(at: index)
        }
        let wasPrivacyMask: Bool
        switch removed {
        case .mosaic, .solidMask: wasPrivacyMask = true
        default: wasPrivacyMask = false
        }
        undoStack.append(.remove(index: index, item: removed))
        redoStack.removeAll()
        hoveredAnnotationIndex = nil
        hoveredAnnotationHandle = nil
        toolbar.setUndoRedoEnabled(canUndo: !undoStack.isEmpty, canRedo: !redoStack.isEmpty)
        rebuildCommittedAnnotationsLayer()
        if wasPrivacyMask { refreshOCRForPrivacyChange() }
        if let rect = selectionRect {
            updateCursorForSelection(at: currentMousePoint, in: rect)
        }
        invalidateInteractiveOverlay()
    }

    // MARK: - Live-Text Background OCR & Direct Image Selection (P0-3)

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
        liveTextDebounceWorkItem?.cancel()
        liveTextDebounceWorkItem = nil
        liveTextOCRToken?.cancel()
        liveTextOCRToken = nil
        liveTextRequestID = UUID()
        liveTextCompleted = false
        liveTextPending = false
        liveTextLines.removeAll()
        clearLiveTextSelection()
    }

    private func applyFullScreenOCRCache(for rect: CGRect) {
        liveTextDebounceWorkItem?.cancel()
        liveTextDebounceWorkItem = nil
        liveTextOCRToken?.cancel()
        liveTextOCRToken = nil

        let normCrop = CGRect(
            x: rect.minX / max(1, bounds.width),
            y: rect.minY / max(1, bounds.height),
            width: rect.width / max(1, bounds.width),
            height: rect.height / max(1, bounds.height)
        )
        liveTextLines = OCRTextSelectionHelper.filterLines(fullScreenOCRLines, toNormalizedCrop: normCrop)
        liveTextCompleted = true
        liveTextPending = false
        if rect.contains(currentMousePoint) {
            updateCursorForSelection(at: currentMousePoint, in: rect)
        }
    }

    private func triggerBackgroundLiveTextOCR() {
        resetLiveTextLayout()
        guard privacyMasks.isEmpty, let rect = selectionRect?.standardized, rect.width >= 20, rect.height >= 16 else { return }

        // O(N) (<0.2 ms) spatial reuse when full-screen OCR cache is ready
        if fullScreenOCRCompleted {
            applyFullScreenOCRCache(for: rect)
            return
        }

        // 150 ms debounce + cooperative cancellation if full-screen OCR is still running
        let reqID = liveTextRequestID
        liveTextPending = true
        let workItem = DispatchWorkItem { [weak self] in
            guard let self = self, self.liveTextRequestID == reqID else { return }
            guard self.privacyMasks.isEmpty else {
                self.liveTextPending = false
                return
            }
            guard let currentRect = self.selectionRect?.standardized,
                  currentRect.width >= 20, currentRect.height >= 16 else {
                self.liveTextPending = false
                return
            }
            if self.fullScreenOCRCompleted {
                self.applyFullScreenOCRCache(for: currentRect)
                return
            }
            // Background OCR must not commit/interrupt an in-progress text
            // annotation as a side effect of taking its own clean snapshot.
            guard let cleanImage = self.renderedFinalImage(includeAnnotations: false, commitActiveText: false) else {
                self.liveTextPending = false
                return
            }
            self.liveTextOCRToken = OCREngine.shared.recognizeTextLayout(in: cleanImage) { [weak self] result in
                guard let self = self, self.liveTextRequestID == reqID else { return }
                self.liveTextPending = false
                if case .success(let lines) = result {
                    self.liveTextLines = lines
                    self.liveTextCompleted = true
                    if let r = self.selectionRect?.standardized, r.contains(self.currentMousePoint) {
                        self.updateCursorForSelection(at: self.currentMousePoint, in: r)
                    }
                }
            }
        }
        liveTextDebounceWorkItem = workItem
        DispatchQueue.main.asyncAfter(deadline: .now() + 0.15, execute: workItem)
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
        if NSPasteboard.general.setString(text, forType: .string) {
            clearLiveTextSelection()
            invalidateInteractiveOverlay()
        }
    }

    func commitActiveTextEditor() {
        guard let tv = activeTextView else { return }
        let text = CaptureOverlayGeometry.wrappedTextForStorage(from: tv)
            .trimmingCharacters(in: .whitespacesAndNewlines)
        let origin = CGPoint(x: tv.frame.minX + 4, y: tv.frame.minY + 4)
        let editingIdx = editingTextAnnotationIndex
        let originalItem = editingTextOriginalItem
        let committedFontSize = activeTextFontSize
        let committedColor = activeTextColor

        tv.removeFromSuperview()
        activeTextView = nil
        activeTextOrigin = nil
        editingTextAnnotationIndex = nil
        editingTextOriginalItem = nil
        window?.makeFirstResponder(self)

        if let idx = editingIdx, let original = originalItem, annotations.indices.contains(idx) {
            if !text.isEmpty {
                let updated = AnnotationItem.text(origin: origin, text: text, color: committedColor, fontSize: committedFontSize)
                annotations[idx] = updated
                if annotationBoundsCache.indices.contains(idx) {
                    annotationBoundsCache[idx] = updated.boundingRect()
                }
                if updated != original {
                    undoStack.append(.update(index: idx, from: original, to: updated))
                    redoStack.removeAll()
                    toolbar.setUndoRedoEnabled(canUndo: !undoStack.isEmpty, canRedo: !redoStack.isEmpty)
                }
            } else {
                annotations.remove(at: idx)
                if annotationBoundsCache.indices.contains(idx) {
                    annotationBoundsCache.remove(at: idx)
                }
                undoStack.append(.remove(index: idx, item: original))
                redoStack.removeAll()
                toolbar.setUndoRedoEnabled(canUndo: !undoStack.isEmpty, canRedo: !redoStack.isEmpty)
            }
            rebuildCommittedAnnotationsLayer()
            invalidateInteractiveOverlay()
            return
        }

        if !text.isEmpty {
            let item = AnnotationItem.text(origin: origin, text: text, color: committedColor, fontSize: committedFontSize)
            annotations.append(item)
            annotationBoundsCache.append(item.boundingRect())
            undoStack.append(.add(item))
            redoStack.removeAll()
            toolbar.setUndoRedoEnabled(canUndo: true, canRedo: false)
            rebuildCommittedAnnotationsLayer()
            invalidateInteractiveOverlay()
        }
    }

    private func discardActiveTextEditor() {
        guard let tv = activeTextView else { return }
        tv.removeFromSuperview()
        activeTextView = nil
        activeTextOrigin = nil
        editingTextAnnotationIndex = nil
        editingTextOriginalItem = nil
        window?.makeFirstResponder(self)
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

    private func positionAndShowToolbar() {
        guard let rect = selectionRect?.standardized else {
            toolbar.isHidden = true
            return
        }
        refreshWatermarkAvailability(forceRevalidate: true)
        let placement = CaptureOverlayGeometry.toolbarPlacement(
            selectionRect: rect,
            toolbarSize: toolbar.preferredSize,
            bounds: bounds
        )
        toolbar.place(at: placement.frame, styleBarBelow: placement.styleBarBelow)
        toolbar.isHidden = false
        syncWatermarkLayer(allowRasterize: true)
    }

    private func renderedFinalImage(includeAnnotations: Bool = true, commitActiveText: Bool = true) -> CGImage? {
        if commitActiveText {
            commitActiveTextEditor()
            commitActivePolyline()
        }
        guard let rect = selectionRect?.standardized else { return nil }
        refreshWatermarkAvailability(forceRevalidate: true)
        let wmActive = includeAnnotations && isWatermarkAvailable &&
            AppSettings.shared.watermarkConfig.enabledForScreenshot
        return AnnotationRenderer.renderCroppedImage(
            baseImage: captured.cgImage,
            viewSize: bounds.size,
            scaleFactor: captured.scaleFactor,
            selectionRect: rect,
            annotations: annotations,
            pixelatedCache: pixelatedCache,
            includeAnnotations: includeAnnotations,
            watermarkConfig: wmActive ? AppSettings.shared.watermarkConfig : nil,
            watermarkOverride: wmActive ? watermarkOverride : nil
        )
    }

    // MARK: - ToolbarViewDelegate

    func toolbarDidSelectTool(_ tool: AnnotationTool) {
        commitActiveTextEditor()
        commitActivePolyline()
        if tool != .none {
            clearLiveTextSelection()
            if isWatermarkEditMode {
                isWatermarkEditMode = false
                toolbar.setWatermarkEditEnabled(false)
            }
        }
        activeTool = tool
        if tool == .mosaic {
            ensureMosaicCache(for: style.mosaicBlockSize)
        }
        positionAndShowToolbar()
        invalidateInteractiveOverlay()
    }

    func toolbarDidUpdateStyle(_ style: AnnotationStyle) {
        if style.lineOrientation != .polyline {
            commitActivePolyline()
        }
        self.style = style
        if activeTool == .mosaic {
            ensureMosaicCache(for: style.mosaicBlockSize)
        }
        if let tv = activeTextView {
            activeTextFontSize = style.fontSize
            activeTextColor = style.color
            tv.font = NSFont.systemFont(ofSize: activeTextFontSize, weight: .semibold)
            tv.textColor = activeTextColor
            tv.insertionPointColor = activeTextColor
            applyTextEditorContrastBackground(to: tv, textColor: activeTextColor)
            resizeActiveTextViewToFit()
        }
    }

    func toolbarDidToggleAnnotationDrag(_ enabled: Bool) {
        AppSettings.shared.isAnnotationDragEnabled = enabled
        toolbar.setAnnotationDragEnabled(enabled)
        if !enabled {
            hoveredAnnotationIndex = nil
            hoveredAnnotationHandle = nil
            switch dragMode {
            case .movingAnnotation(let index, _, let originalItem),
                 .adjustingAnnotationHandle(let index, _, let originalItem):
                if annotations.indices.contains(index) {
                    annotations[index] = originalItem
                    if annotationBoundsCache.indices.contains(index) {
                        annotationBoundsCache[index] = originalItem.boundingRect()
                    }
                }
                movingAnnotationIndex = nil
                rebuildCommittedAnnotationsLayer()
                dragMode = .none
            default:
                break
            }
        }
        if let rect = selectionRect {
            updateCursorForSelection(at: currentMousePoint, in: rect)
        }
        invalidateInteractiveOverlay()
    }

    func toolbarDidToggleWatermarkEdit(_ enabled: Bool) {
        refreshWatermarkAvailability(forceRevalidate: true)
        guard !enabled || isWatermarkAvailable else {
            syncWatermarkLayer(allowRasterize: true)
            invalidateInteractiveOverlay()
            return
        }
        isWatermarkEditMode = enabled
        toolbar.setWatermarkEditEnabled(enabled)
        if enabled, activeTool != .none {
            toolbar.selectTool(.none)
        }
        syncWatermarkLayer(allowRasterize: true)
        if let rect = selectionRect {
            updateCursorForSelection(at: currentMousePoint, in: rect)
        }
        invalidateInteractiveOverlay()
    }

    func toolbarDidStartRecording(format: RecordingFormat, captureAudio: Bool) {
        commitActiveTextEditor()
        commitActivePolyline()
        guard let rect = selectionRect?.standardized, rect.width >= 16, rect.height >= 16 else {
            presentRecordingStartError(.invalidSelection)
            return
        }
        if let issue = ScreenRecordingController.preflight() {
            presentRecordingStartError(issue)
            return
        }

        let maskRegions = CaptureOverlayGeometry.buildRecordingMaskRegions(
            from: annotations,
            selectionRect: rect,
            solidMosaicMode: AppSettings.shared.solidMosaicMode
        )
        let overlayAnnotations = CaptureOverlayGeometry.buildRecordingOverlayAnnotations(
            from: annotations,
            selectionRect: rect
        )

        refreshWatermarkAvailability(forceRevalidate: true)
        let options = RecordingOptions(
            format: format,
            captureSystemAudio: captureAudio,
            maskRegions: maskRegions,
            overlayAnnotations: overlayAnnotations,
            selectionSize: rect.size,
            watermarkConfig: AppSettings.shared.watermarkConfig,
            watermarkOverride: watermarkOverride
        )
        let displayID = captured.displayID
        let screenFrame = captured.screenFrame
        let scaleFactor = captured.scaleFactor
        // Keep the capture overlay (selection + annotations) alive until the
        // recorder has actually accepted the session. A low-disk/conflict/startup
        // failure must never leave the user with neither a capture nor a video.
        if let issue = ScreenRecordingController.start(
            displayID: displayID, screenFrame: screenFrame, selectionRectLocal: rect,
            scaleFactor: scaleFactor, options: options
        ) {
            presentRecordingStartError(issue)
            return
        }
        onFinish?()
    }

    @MainActor
    private func presentRecordingStartError(_ error: RecordingStartError) {
        let alert = NSAlert()
        alert.messageText = "无法开始录制"
        alert.informativeText = error.localizedDescription
        alert.alertStyle = .warning
        alert.addButton(withTitle: "好")
        // The capture overlay lives at screen-saver level; keep the alert above
        // it so the failure message is visible and the selection remains intact.
        alert.window.level = NSWindow.Level(rawValue: NSWindow.Level.screenSaver.rawValue + 2)
        NSApp.activate(ignoringOtherApps: true)
        alert.runModal()
    }

    func toolbarDidTapUndo() {
        commitActiveTextEditor()
        guard let cmd = undoStack.popLast() else { return }
        switch cmd {
        case .add:
            guard !annotations.isEmpty else { return }
            annotations.removeLast()
            if !annotationBoundsCache.isEmpty { annotationBoundsCache.removeLast() }
        case .update(let index, let from, _):
            if annotations.indices.contains(index) {
                annotations[index] = from
                if annotationBoundsCache.indices.contains(index) {
                    annotationBoundsCache[index] = from.boundingRect()
                }
            }
        case .remove(let index, let item):
            let clampedIdx = max(0, min(index, annotations.count))
            annotations.insert(item, at: clampedIdx)
            let cacheIdx = max(0, min(clampedIdx, annotationBoundsCache.count))
            annotationBoundsCache.insert(item.boundingRect(), at: cacheIdx)
        }
        redoStack.append(cmd)
        hoveredAnnotationIndex = nil
        hoveredAnnotationHandle = nil
        toolbar.setUndoRedoEnabled(canUndo: !undoStack.isEmpty, canRedo: !redoStack.isEmpty)
        rebuildCommittedAnnotationsLayer()
        refreshOCRForPrivacyChange()
        invalidateInteractiveOverlay()
    }

    func toolbarDidTapRedo() {
        commitActiveTextEditor()
        guard let cmd = redoStack.popLast() else { return }
        switch cmd {
        case .add(let item):
            annotations.append(item)
            annotationBoundsCache.append(item.boundingRect())
        case .update(let index, _, let to):
            if annotations.indices.contains(index) {
                annotations[index] = to
                if annotationBoundsCache.indices.contains(index) {
                    annotationBoundsCache[index] = to.boundingRect()
                }
            }
        case .remove(let index, _):
            if annotations.indices.contains(index) {
                annotations.remove(at: index)
            }
            if annotationBoundsCache.indices.contains(index) {
                annotationBoundsCache.remove(at: index)
            }
        }
        undoStack.append(cmd)
        hoveredAnnotationIndex = nil
        hoveredAnnotationHandle = nil
        toolbar.setUndoRedoEnabled(canUndo: !undoStack.isEmpty, canRedo: !redoStack.isEmpty)
        rebuildCommittedAnnotationsLayer()
        refreshOCRForPrivacyChange()
        invalidateInteractiveOverlay()
    }

    func toolbarDidTapOCR() {
        commitActiveTextEditor()
        commitActivePolyline()
        guard let rect = selectionRect?.standardized else { return }
        if privacyMasks.isEmpty && liveTextCompleted {
            showOCRSidePanel(beside: rect, precomputedLines: liveTextLines, fallbackImage: nil)
            return
        }
        guard let cleanImage = safeOCRImage() else { return }
        showOCRSidePanel(beside: rect, precomputedLines: nil, fallbackImage: cleanImage)
    }

    private func showOCRSidePanel(beside rect: CGRect, precomputedLines: [OCRRecognizedLine]?, fallbackImage: CGImage?) {
        dismissOCRSidePanel()

        let frame = CaptureOverlayGeometry.ocrSidePanelFrame(
            beside: rect,
            bounds: bounds,
            avoiding: toolbar.isHidden ? [] : [toolbar.frame]
        )
        let panel = OCRSidePanelView(frame: frame)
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
        ocrSidePanel?.cancelActiveOCR()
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
        window?.orderOut(nil)
        if ImageExportHelper.saveWithPanel(finalImg) {
            onFinish?()
        } else if !isDismissed {
            window?.makeKeyAndOrderFront(nil)
            window?.makeFirstResponder(self)
        }
    }

    func toolbarDidTapCancel() {
        discardActiveTextEditor()
        discardActivePolyline()
        onFinish?()
    }

    func toolbarDidTapDone() {
        guard !isCompletingCopy else { return }
        guard let finalImg = renderedFinalImage(includeAnnotations: true) else { return }
        isCompletingCopy = true
        toolbar.setDoneEnabled(false)
        ImageExportHelper.copyToClipboardWhenReady(finalImg, scaleFactor: captured.scaleFactor) { [weak self] success in
            guard let self else { return }
            guard !self.isDismissed else { return }
            self.isCompletingCopy = false
            self.toolbar.setDoneEnabled(true)
            if success {
                self.onFinish?()
            } else {
                let alert = NSAlert()
                alert.messageText = "复制到剪贴板失败"
                alert.informativeText = "无法生成截图图像，原剪贴板内容已保留。请重试。"
                alert.alertStyle = .warning
                alert.addButton(withTitle: "好")
                alert.window.level = NSWindow.Level(rawValue: NSWindow.Level.screenSaver.rawValue + 2)
                NSApp.activate(ignoringOtherApps: true)
                alert.runModal()
            }
        }
    }

    func toolbarDidTapOpenSettings() {
        commitActiveTextEditor()
        let openSettings = onOpenPreferences
        onFinish?()
        DispatchQueue.main.asyncAfter(deadline: .now() + 0.08) {
            openSettings?()
        }
    }
}
