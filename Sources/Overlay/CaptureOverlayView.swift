import Cocoa
import QuartzCore

enum CaptureDragMode {
    case none
    case creatingSelection(anchor: CGPoint, fallbackWindow: CGRect?)
    case movingSelection(startPoint: CGPoint, originalRect: CGRect, didMove: Bool)
    case resizingSelection(handle: ResizeHandle, originalRect: CGRect)
    case drawingAnnotation(startPoint: CGPoint)
    case placingEmoji(anchor: CGPoint, symbol: String, didDrag: Bool)
    case movingAnnotation(index: Int, startPoint: CGPoint, originalItem: AnnotationItem, didMove: Bool)
    case adjustingAnnotationHandle(index: Int, handle: AnnotationHandle, originalItem: AnnotationItem, didMove: Bool)
    case movingWatermark(startPoint: CGPoint, initialCenterNorm: CGPoint)
    case resizingWatermark(initialScale: CGFloat, center: CGPoint, initialDist: CGFloat)
    case selectingText(anchorNorm: CGPoint)
}

/// Mouse-transparent bottom host view holding the 4 GPU-composited CALayers.
final class CaptureLayerHostView: NSView {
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

struct WatermarkRasterKey: Equatable {
    let config: WatermarkConfig
    let widthPx: Int
    let heightPx: Int
    let scaleFactor: CGFloat
}

final class CaptureOverlayView: NSView, ToolbarViewDelegate, NSTextViewDelegate {
    let captured: CapturedScreen
    var onFinish: (() -> Void)?
    var onOpenPreferences: (() -> Void)?

    // 5-Layer GPU Compositing Stack
    let sceneHostView = CaptureLayerHostView()
    let backgroundLayer = CALayer()
    let dimMaskLayer = CAShapeLayer()
    let selectionClipLayer = CALayer()
    let committedAnnotationsLayer = CALayer()
    let watermarkLayer = CALayer()
    let interactiveOverlayView = CaptureInteractiveOverlayView()

    var committedAnnotationsRect: CGRect = .zero
    var movingAnnotationIndex: Int?
    var lastDimHoleRect: CGRect?
    var watermarkRasterKey: WatermarkRasterKey?
    let watermarkRasterPadding: CGFloat = 6.0

    var hoveredWindowRect: CGRect?
    var selectionRect: CGRect?
    var currentMousePoint: CGPoint = .zero
    var dragMode: CaptureDragMode = .none

    let annotationStore = AnnotationStore()
    var activeTool: AnnotationTool = .none
    var style: AnnotationStyle = .default
    var draftAnnotation: AnnotationItem?
    var polylineDraftPoints: [CGPoint] = []
    var polylinePreviewPoint: CGPoint?
    var hoveredAnnotationIndex: Int?
    var hoveredAnnotationHandle: AnnotationHandle?
    var isAnnotationDragEnabled: Bool { AppSettings.shared.isAnnotationDragEnabled }
    var isWatermarkEditMode: Bool = false
    var watermarkOverride = WatermarkSessionOverride()
    var lastWatermarkAvailabilityConfig: WatermarkConfig?
    var isWatermarkAvailable = false
    var lastCursor: NSCursor?
    var emojiCursorCache: [String: NSCursor] = [:]
    lazy var emojiSwitchCursor = makeEmojiSwitchCursor()
    var isShowingEmojiPlacementPreview = false
    var isDismissed: Bool = false
    var isRequestingMicrophonePermission = false

    // Lazy sampler avoids copying 33-86 MB full-screen pixels synchronously on main thread at launch
    // and releases backing memory cleanly in releaseHeavyResources().
    private var pixelSampler: FastPixelSampler?
    var pixelatedCache: [Int: CGImage] = [:]
    var sanitizedPixelatedCache: [Int: CGImage]?
    var activeTextView: NSTextView?
    var editingTextAnnotationIndex: Int?
    var editingTextOriginalItem: AnnotationItem?
    var activeTextFontSize: CGFloat = AnnotationStyle.default.fontSize
    var activeTextColor: NSColor = AnnotationStyle.default.color
    var contextMenuTargetIndex: Int?

    let toolbar = ToolbarView()
    var ocrSidePanel: OCRSidePanelView?
    let weChatGreen = WeSnapTheme.green
    let handleSize: CGFloat = 8

    // Live-Text direct hover & drag-selection state + full-capture OCR cache & debounce
    final class CleanupTokens: @unchecked Sendable {
        var fullScreenOCRToken: OCRRequestToken?
        var liveTextOCRToken: OCRRequestToken?
        var activeCopyTask: Task<Void, Never>?

        func cancelAll() {
            fullScreenOCRToken?.cancel()
            fullScreenOCRToken = nil
            liveTextOCRToken?.cancel()
            liveTextOCRToken = nil
            activeCopyTask?.cancel()
            activeCopyTask = nil
        }
    }
    let cleanupTokens = CleanupTokens()

    var fullScreenOCRLines: [OCRRecognizedLine] = []
    var fullScreenOCRCompleted = false
    var fullScreenOCRStarted = false

    var liveTextLines: [OCRRecognizedLine] = []
    var liveTextCompleted = false
    var liveTextPending = false
    var isCompletingCopy = false
    var liveTextRequestID = UUID()
    var liveTextDebounceWorkItem: DispatchWorkItem?
    var liveTextSelectedText: String = ""
    var liveTextHighlightRects: [CGRect] = []
    var copyTextPillButton: NSButton?

    static let dimOverlayCGColor = NSColor(srgbRed: 0.0, green: 0.0, blue: 0.0, alpha: 0.45).cgColor
    static let badgeFillColor = NSColor(srgbRed: 0.985, green: 0.985, blue: 0.985, alpha: 0.96)
    static let badgeBorderColor = NSColor(srgbRed: 0.0, green: 0.0, blue: 0.0, alpha: 0.12)
    static let magnifierBorderCGColor = NSColor(srgbRed: 0.0, green: 0.0, blue: 0.0, alpha: 0.16).cgColor
    static let liveTextHighlightFillCGColor = WeSnapTheme.green.withAlphaComponent(0.30).cgColor
    static let liveTextHighlightStrokeCGColor = WeSnapTheme.green.withAlphaComponent(0.55).cgColor
    static let bitmapInfo: UInt32 =
        CGImageAlphaInfo.premultipliedFirst.rawValue | CGBitmapInfo.byteOrder32Little.rawValue
    static let dimensionBadgeAttrs: [NSAttributedString.Key: Any] = [
        .font: NSFont.monospacedDigitSystemFont(ofSize: 12, weight: .medium),
        .foregroundColor: WeSnapTheme.textPrimary
    ]
    static let emojiHintAttrs: [NSAttributedString.Key: Any] = [
        .font: NSFont.systemFont(ofSize: 12, weight: .medium),
        .foregroundColor: WeSnapTheme.textPrimary
    ]
    static let magnifierHexAttrs: [NSAttributedString.Key: Any] = {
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
        super.init(frame: NSRect(origin: .zero, size: captured.screenFrame.size))
        self.wantsLayer = true
        setupLayerStack()

        toolbar.delegate = self
        toolbar.onEmojiMouseMoved = { [weak self] event in
            self?.mouseMoved(with: event)
        }
        toolbar.onDragFinished = { [weak self] in
            self?.lastCursor = nil
        }
        toolbar.setAnnotationDragEnabled(AppSettings.shared.isAnnotationDragEnabled)
        refreshWatermarkAvailability(forceRevalidate: true)
        toolbar.isHidden = true
        addSubview(toolbar)
        syncInitialMousePosition(globalMouseOverride: initialMouseLocation)
    }

    deinit {
        cleanupTokens.cancelAll()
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
        cleanupTokens.cancelAll()
        fullScreenOCRLines.removeAll()
        fullScreenOCRCompleted = false
        resetLiveTextLayout()
        activeTextView?.removeFromSuperview()
        activeTextView = nil
        editingTextAnnotationIndex = nil
        editingTextOriginalItem = nil
        contextMenuTargetIndex = nil
        ocrSidePanel?.cancelActiveOCR()
        ocrSidePanel?.removeFromSuperview()
        ocrSidePanel = nil
        pixelSampler = nil
        pixelatedCache.removeAll()
        sanitizedPixelatedCache = nil
        annotationStore.clear()
        draftAnnotation = nil
        polylineDraftPoints.removeAll()
        polylinePreviewPoint = nil
        hoveredAnnotationIndex = nil
        hoveredAnnotationHandle = nil
        movingAnnotationIndex = nil
        selectionRect = nil
        dragMode = .none
        lastCursor = nil
        emojiCursorCache.removeAll()
        isShowingEmojiPlacementPreview = false
        watermarkRasterKey = nil
        CATransaction.begin()
        CATransaction.setDisableActions(true)
        backgroundLayer.contents = nil
        committedAnnotationsLayer.contents = nil
        watermarkLayer.contents = nil
        CATransaction.commit()
    }

    func setCursorIfNeeded(_ cursor: NSCursor) {
        guard lastCursor !== cursor || NSCursor.current !== cursor else { return }
        lastCursor = cursor
        cursor.set()
    }

    /// The emoji is centered on the click point, with an add badge outside its center.
    func emojiStampCursor(for symbol: String) -> NSCursor {
        if let cached = emojiCursorCache[symbol] {
            return cached
        }
        let cursorSize = NSSize(width: 44, height: 44)
        let image = NSImage(size: cursorSize, flipped: true) { _ in
            let font = NSFont(name: "AppleColorEmoji", size: 34) ?? NSFont.systemFont(ofSize: 34)
            let attrs: [NSAttributedString.Key: Any] = [.font: font]
            let glyph = symbol as NSString
            let measured = glyph.size(withAttributes: attrs)
            let drawPt = NSPoint(
                x: cursorSize.width / 2 - measured.width / 2,
                y: cursorSize.height / 2 - measured.height / 2
            )
            glyph.draw(at: drawPt, withAttributes: attrs)

            let badgeCenter = NSPoint(x: 34.5, y: 34.5)
            Self.drawEmojiCursorBadge(center: badgeCenter, radius: 8)
            let plus = NSBezierPath()
            plus.move(to: NSPoint(x: badgeCenter.x - 3.6, y: badgeCenter.y))
            plus.line(to: NSPoint(x: badgeCenter.x + 3.6, y: badgeCenter.y))
            plus.move(to: NSPoint(x: badgeCenter.x, y: badgeCenter.y - 3.6))
            plus.line(to: NSPoint(x: badgeCenter.x, y: badgeCenter.y + 3.6))
            NSColor.white.setStroke()
            plus.lineWidth = 2
            plus.lineCapStyle = .round
            plus.stroke()
            return true
        }
        let cursor = NSCursor(image: image, hotSpot: NSPoint(x: 22, y: 22))
        emojiCursorCache[symbol] = cursor
        return cursor
    }

    private func makeEmojiSwitchCursor() -> NSCursor {
        let image = NSImage(size: NSSize(width: 36, height: 36), flipped: true) { _ in
            let silhouette = CGMutablePath()
            silhouette.move(to: CGPoint(x: 8, y: 19.5))
            silhouette.addLine(to: CGPoint(x: 8, y: 7))
            silhouette.addQuadCurve(to: CGPoint(x: 10.4, y: 4), control: CGPoint(x: 8, y: 4))
            silhouette.addQuadCurve(to: CGPoint(x: 12.6, y: 7), control: CGPoint(x: 12.6, y: 4))
            silhouette.addLine(to: CGPoint(x: 12.6, y: 13))
            silhouette.addQuadCurve(to: CGPoint(x: 14.8, y: 10.6), control: CGPoint(x: 12.6, y: 10.6))
            silhouette.addQuadCurve(to: CGPoint(x: 17, y: 13), control: CGPoint(x: 17, y: 10.6))
            silhouette.addLine(to: CGPoint(x: 17, y: 14.2))
            silhouette.addQuadCurve(to: CGPoint(x: 19.2, y: 12), control: CGPoint(x: 17, y: 12))
            silhouette.addQuadCurve(to: CGPoint(x: 21.3, y: 14.3), control: CGPoint(x: 21.3, y: 12))
            silhouette.addLine(to: CGPoint(x: 21.3, y: 15.7))
            silhouette.addQuadCurve(to: CGPoint(x: 23.3, y: 13.8), control: CGPoint(x: 21.4, y: 13.8))
            silhouette.addQuadCurve(to: CGPoint(x: 25.4, y: 16.5), control: CGPoint(x: 25.4, y: 13.8))
            silhouette.addLine(to: CGPoint(x: 25.4, y: 22.3))
            silhouette.addQuadCurve(to: CGPoint(x: 23, y: 28.2), control: CGPoint(x: 25.4, y: 25))
            silhouette.addLine(to: CGPoint(x: 21.9, y: 31.2))
            silhouette.addLine(to: CGPoint(x: 11.4, y: 31.2))
            silhouette.addLine(to: CGPoint(x: 10.2, y: 28))
            silhouette.addLine(to: CGPoint(x: 4.3, y: 21.7))
            silhouette.addQuadCurve(to: CGPoint(x: 4.1, y: 18.5), control: CGPoint(x: 2.8, y: 19.8))
            silhouette.addQuadCurve(to: CGPoint(x: 7, y: 18.5), control: CGPoint(x: 5.5, y: 17.3))
            silhouette.closeSubpath()

            let hand = NSBezierPath(cgPath: silhouette)
            hand.lineJoinStyle = .round
            // A white outer stroke and dark inner outline keep the fingers visible on any screenshot.
            NSColor.white.setStroke()
            hand.lineWidth = 3.1
            hand.stroke()
            NSColor.white.setFill()
            hand.fill()
            WeSnapTheme.textPrimary.setStroke()
            hand.lineWidth = 1.3
            hand.stroke()

            let fingers = NSBezierPath()
            fingers.move(to: NSPoint(x: 12.6, y: 13))
            fingers.line(to: NSPoint(x: 12.6, y: 18))
            fingers.move(to: NSPoint(x: 17, y: 14.2))
            fingers.line(to: NSPoint(x: 17, y: 18))
            fingers.move(to: NSPoint(x: 21.3, y: 15.7))
            fingers.line(to: NSPoint(x: 21.3, y: 19))
            fingers.lineWidth = 1
            fingers.lineCapStyle = .round
            fingers.stroke()

            Self.drawEmojiCursorBadge(center: NSPoint(x: 27.5, y: 26.8), radius: 7.7)
            let arrows = NSBezierPath()
            arrows.move(to: NSPoint(x: 23.5, y: 24.5))
            arrows.line(to: NSPoint(x: 31, y: 24.5))
            arrows.move(to: NSPoint(x: 28.7, y: 22.4))
            arrows.line(to: NSPoint(x: 31, y: 24.5))
            arrows.line(to: NSPoint(x: 28.7, y: 26.6))
            arrows.move(to: NSPoint(x: 31.5, y: 29.1))
            arrows.line(to: NSPoint(x: 24, y: 29.1))
            arrows.move(to: NSPoint(x: 26.3, y: 27))
            arrows.line(to: NSPoint(x: 24, y: 29.1))
            arrows.line(to: NSPoint(x: 26.3, y: 31.2))
            NSColor.white.setStroke()
            arrows.lineWidth = 1.45
            arrows.lineCapStyle = .round
            arrows.lineJoinStyle = .round
            arrows.stroke()
            return true
        }
        return NSCursor(image: image, hotSpot: NSPoint(x: 10.4, y: 4))
    }

    private static func drawEmojiCursorBadge(center: NSPoint, radius: CGFloat) {
        let badge = NSBezierPath(ovalIn: NSRect(x: center.x - radius, y: center.y - radius,
                                               width: radius * 2, height: radius * 2))
        WeSnapTheme.greenText.setFill()
        badge.fill()
        NSColor.white.setStroke()
        badge.lineWidth = 1.8
        badge.stroke()
    }

    func defaultEmojiPlacementRect(centeredAt pt: CGPoint, in rect: CGRect, size preferredSize: CGFloat = 44) -> CGRect {
        let size = min(preferredSize, rect.width, rect.height)
        let origin = CGPoint(
            x: max(rect.minX, min(pt.x - size / 2, rect.maxX - size)),
            y: max(rect.minY, min(pt.y - size / 2, rect.maxY - size))
        )
        return CGRect(origin: origin, size: CGSize(width: size, height: size))
    }

    func sampledHexColor(atPixelX px: Int, pixelYTop py: Int) -> String {
        if pixelSampler == nil {
            pixelSampler = FastPixelSampler(image: captured.cgImage)
        }
        return pixelSampler?.hexColor(atPixelX: px, pixelYTop: py) ?? "#000000"
    }

    func ensureMosaicCache(for blockSize: CGFloat) {
        let key = Int(blockSize.rounded())
        if pixelatedCache[key] != nil { return }
        if let pix = AnnotationRenderer.makePixelatedImage(
            from: captured.cgImage,
            blockSize: blockSize,
            scaleFactor: captured.scaleFactor
        ) {
            pixelatedCache[key] = pix
            sanitizedPixelatedCache = nil
        }
    }

    func invalidateSanitizedMosaicCache() {
        sanitizedPixelatedCache = nil
    }

    /// Returns a sanitized mosaic cache whenever solid masks & mosaics coexist so live overlay preview
    /// never averages pixels hidden beneath a solid mask (matching export privacy guarantees).
    func effectivePreviewPixelatedCache(extraDraft: AnnotationItem? = nil) -> [Int: CGImage] {
        let solids = annotationStore.solidMasks
        var hasMosaic = annotationStore.hasMosaics
        if !hasMosaic, case .mosaic = extraDraft { hasMosaic = true }
        guard !solids.isEmpty && hasMosaic else { return pixelatedCache }
        if let cached = sanitizedPixelatedCache {
            return cached
        }
        var result = pixelatedCache
        if let sanitized = AnnotationRenderer.makeSanitizedMosaicSource(
            from: captured.cgImage, viewSize: bounds.size, solidMasks: solids
        ) {
            let sx = bounds.width > 0 ? CGFloat(captured.cgImage.width) / bounds.width : captured.scaleFactor
            for key in pixelatedCache.keys {
                if let pix = AnnotationRenderer.makePixelatedImage(from: sanitized, blockSize: CGFloat(key), scaleFactor: sx) {
                    result[key] = pix
                }
            }
        }
        sanitizedPixelatedCache = result
        return result
    }

    func refreshWatermarkAvailability(forceRevalidate: Bool = false) {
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

    var shouldShowWatermarkInOverlay: Bool {
        refreshWatermarkAvailability()
        return isWatermarkAvailable &&
            (lastWatermarkAvailabilityConfig?.enabledForScreenshot == true || isWatermarkEditMode)
    }

    var privacyMasks: [AnnotationItem] { annotationStore.privacyMasks }

    func shouldInterceptUndoShortcut(for responder: NSResponder?) -> Bool {
        if let panel = ocrSidePanel, let view = responder as? NSView, view.isDescendant(of: panel) {
            return false
        }
        return true
    }

    func isPointInChrome(_ pt: CGPoint) -> Bool {
        toolbar.containsChromePoint(pt)
            || (ocrSidePanel?.frame.contains(pt) == true)
            || (copyTextPillButton?.frame.contains(pt) == true)
    }

    func hitTestAnnotationHandle(at pt: CGPoint) -> (index: Int, handle: AnnotationHandle)? {
        guard isAnnotationDragEnabled, activeTextView == nil else { return nil }
        return annotationStore.hitTestHandle(at: pt, prioritizedIndex: hoveredAnnotationIndex)
    }

    func hitTestAnnotation(at pt: CGPoint) -> Int? {
        guard isAnnotationDragEnabled, activeTextView == nil else { return nil }
        return annotationStore.hitTestAnnotation(at: pt)
    }

    // MARK: - Read-only state inspection & deterministic test drivers

    var currentSelectionRect: CGRect? { selectionRect }
    var currentAnnotations: [AnnotationItem] { annotationStore.annotations }
    var currentAnnotationBoundsCache: [CGRect] { annotationStore.boundsCache }
    var currentActiveTool: AnnotationTool { activeTool }
    var isWatermarkEditActive: Bool { isWatermarkEditMode }
    var canUndoAnnotations: Bool { annotationStore.canUndo }
    var canRedoAnnotations: Bool { annotationStore.canRedo }
    var isOCRSidePanelVisible: Bool { ocrSidePanel != nil }
    var hasCommittedAnnotationsContent: Bool { committedAnnotationsLayer.contents != nil }
    var hasBackgroundContent: Bool { backgroundLayer.contents != nil }
    var hasWatermarkContent: Bool { watermarkLayer.contents != nil }
    var currentActiveTextView: NSTextView? { activeTextView }
    var currentHoveredAnnotationIndex: Int? { hoveredAnnotationIndex }
    var currentHoveredAnnotationHandle: AnnotationHandle? { hoveredAnnotationHandle }
    var currentLastCursor: NSCursor? { lastCursor }
    var currentPolylineDraftPoints: [CGPoint] { polylineDraftPoints }
    var isDrawingPolyline: Bool { !polylineDraftPoints.isEmpty }

    func setSelectionRectForTesting(_ rect: CGRect?) {
        selectionRect = rect
        positionAndShowToolbar()
        syncSceneLayers(allowWatermarkRasterize: true)
        invalidateInteractiveOverlay()
    }

    func setAnnotationsForTesting(_ items: [AnnotationItem]) {
        annotationStore.replaceAll(items)
        invalidateSanitizedMosaicCache()
        hoveredAnnotationIndex = nil
        hoveredAnnotationHandle = nil
        movingAnnotationIndex = nil
        rebuildCommittedAnnotationsLayer()
        invalidateInteractiveOverlay()
    }

    func setLiveTextPendingForTesting(_ pending: Bool) {
        liveTextPending = pending
    }

    func beginTextEditorForTesting(at pt: CGPoint) {
        beginTextEditor(at: pt)
    }

    func commitAnnotationForTesting(_ item: AnnotationItem) {
        annotationStore.commitNew(item)
        if case .solidMask = item { invalidateSanitizedMosaicCache() }
        toolbar.setUndoRedoEnabled(canUndo: annotationStore.canUndo, canRedo: annotationStore.canRedo)
        rebuildCommittedAnnotationsLayer()
        invalidateInteractiveOverlay()
    }

    func moveAnnotationForTesting(at index: Int, by dx: CGFloat, dy: CGFloat) {
        guard annotationStore.indices.contains(index) else { return }
        let original = annotationStore[index]
        let moved = original.translated(by: dx, dy: dy)
        if annotationStore.commitUpdate(at: index, from: original, to: moved) {
            if case .solidMask = moved { invalidateSanitizedMosaicCache() }
            toolbar.setUndoRedoEnabled(canUndo: annotationStore.canUndo, canRedo: annotationStore.canRedo)
        }
        rebuildCommittedAnnotationsLayer()
        invalidateInteractiveOverlay()
    }
}
