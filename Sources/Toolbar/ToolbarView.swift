import Cocoa

@MainActor
protocol ToolbarViewDelegate: AnyObject {
    func toolbarDidSelectTool(_ tool: AnnotationTool)
    func toolbarDidUpdateStyle(_ style: AnnotationStyle)
    func toolbarDidTapInsertImage()
    func toolbarDidSelectEmoji(_ symbol: String)
    func toolbarDidToggleAnnotationDrag(_ enabled: Bool)
    func toolbarDidToggleWatermarkEdit(_ enabled: Bool)
    func toolbarDidStartRecording(format: RecordingFormat, audioSelection: RecordingAudioSelection)
    func toolbarDidTapUndo()
    func toolbarDidTapRedo()
    func toolbarDidTapOCR()
    func toolbarDidTapPin()
    func toolbarDidTapSave()
    func toolbarDidTapCancel()
    func toolbarDidTapDone()
    func toolbarDidTapOpenSettings()
}

final class ToolbarView: NSView {
    weak var delegate: ToolbarViewDelegate?
    var onDragFinished: (() -> Void)?

    /// The toolbar is chrome, not part of the selection. Right-clicks inside it
    /// must not bubble to the overlay's clear-selection gesture.
    override func rightMouseDown(with event: NSEvent) {
        tooltipController.cancelAndHide()
    }

    private(set) var activeTool: AnnotationTool = .none
    private(set) var style: AnnotationStyle = .default
    private(set) var isAnnotationDragEnabled: Bool = true
    private(set) var isWatermarkEditEnabled: Bool = false
    private(set) var isWatermarkEditAvailable = false

    let mainBar = NSView()
    let mainStack = NSStackView()
    let styleBar = NSView()
    let emojiBar = NSView()
    let dragGrip = ToolbarDragGripView(frame: .zero)
    var emojiButtons: [ToolbarEmojiButton] = []
    private(set) var selectedEmoji: String?
    var onEmojiMouseMoved: ((NSEvent) -> Void)?
    private var dragStart: (mouse: CGPoint, origin: CGPoint)?
    private var manualMainOrigin: CGPoint?

    var toolButtons: [AnnotationTool: ToolbarIconButton] = [:]
    var dragToggleButton: ToolbarIconButton!
    var watermarkButton: ToolbarIconButton!
    var recordGIFButton: ToolbarIconButton!
    var recordVideoButton: ToolbarIconButton!
    var lineOrientationButtons: [LineOrientation: ToolbarIconButton] = [:]
    var lineOrientationDivider: NSView!
    var sizeButtons: [ToolbarIconButton] = []
    var colorButtons: [NSButton] = []
    var styleDivider: NSView!
    var undoButton: ToolbarIconButton!
    var redoButton: ToolbarIconButton!
    var doneButton: ToolbarIconButton!
    let tooltipController = ToolbarHoverTooltipController()

    var cachedLineModeImages: [LineOrientation: (normal: NSImage, selected: NSImage)] = [:]
    var cachedSizeDotImages: [(normal: NSImage, selected: NSImage)] = []

    let weChatGreen = WeSnapTheme.green
    let cancelRed = WeSnapTheme.cancelRed
    let iconNormalColor = WeSnapTheme.iconNormal

    let mainHeight: CGFloat = 50
    let styleHeight: CGFloat = 44
    let gap: CGFloat = 8
    let emojiButtonSize: CGFloat = 32
    let emojiSpacing: CGFloat = 4
    let emojiHorizontalPadding: CGFloat = 10
    let emojiVerticalPadding: CGFloat = 6

    static let emojiRows: [[String]] = [
        ["😀", "😂", "😍", "😎", "🤔", "😭", "😡", "👍", "❤️", "🎉", "🔥", "✅"],
        ["😃", "😆", "😊", "🥰", "😉", "😋", "😇", "🤩", "🥳", "😅", "😬", "🙃"],
        ["😮", "😱", "😳", "🥺", "😢", "😴", "🙄", "😤", "🤯", "🤫", "🤭", "🤦"],
        ["👎", "👌", "👏", "🙌", "🙏", "🤝", "💪", "✌️", "👀", "👋", "👉", "👇"],
        ["❌", "❗", "❓", "⚠️", "⭐", "✨", "💡", "📌", "🎯", "🚀", "💯", "💬"],
    ]

    private var optionsHeight: CGFloat {
        activeTool == .emoji ? emojiBarHeight : styleHeight
    }

    private var emojiBarHeight: CGFloat {
        let rowCount = CGFloat(Self.emojiRows.count)
        return rowCount * emojiButtonSize + (rowCount - 1) * emojiSpacing + 2 * emojiVerticalPadding
    }

    private var emojiBarWidth: CGFloat {
        let columnCount = CGFloat(Self.emojiRows.map(\.count).max() ?? 0)
        return columnCount * emojiButtonSize + (columnCount - 1) * emojiSpacing + 2 * emojiHorizontalPadding
    }

    override var isHidden: Bool {
        didSet {
            if isHidden { tooltipController.cancelAndHide() }
        }
    }

    func hideTooltip() {
        tooltipController.cancelAndHide()
    }

    var showsStyleBar: Bool { activeTool != .none }

    var preferredSize: NSSize {
        let width = max(336, ceil(mainStack.fittingSize.width), activeTool == .emoji ? emojiBarWidth : 0)
        let height = showsStyleBar ? (mainHeight + gap + optionsHeight) : mainHeight
        return NSSize(width: width, height: height)
    }

    override init(frame frameRect: NSRect) {
        super.init(frame: frameRect)
        appearance = WeSnapTheme.lightAppearance
        wantsLayer = true
        setupMainBar()
        setupStyleBar()
        emojiBar.frame = NSRect(x: 0, y: 0, width: emojiBarWidth, height: emojiBarHeight)
        setupEmojiBar()
        layoutBars(styleBarBelow: true)
    }

    required init?(coder: NSCoder) { fatalError() }

    func layoutBars(styleBarBelow: Bool) {
        let totalW = preferredSize.width
        let styleW: CGFloat
        if activeTool == .mosaic {
            styleW = 132
        } else if activeTool == .line {
            styleW = 502
        } else if activeTool == .emoji {
            styleW = emojiBarWidth
        } else {
            styleW = 336
        }
        styleBar.isHidden = !showsStyleBar || activeTool == .emoji
        emojiBar.isHidden = activeTool != .emoji
        if showsStyleBar {
            let mainY = styleBarBelow ? optionsHeight + gap : 0
            let styleY = styleBarBelow ? 0 : mainHeight + gap
            mainBar.frame = NSRect(x: 0, y: mainY, width: totalW, height: mainHeight)
            let styleFrame = NSRect(x: 0, y: styleY, width: styleW, height: optionsHeight)
            if activeTool == .emoji {
                emojiBar.frame = styleFrame
            } else {
                styleBar.frame = styleFrame
            }
        } else {
            mainBar.frame = NSRect(x: 0, y: 0, width: totalW, height: mainHeight)
        }
    }

    /// Preserve the main bar's position when opening or closing its options after a manual drag.
    func place(at defaultFrame: CGRect, styleBarBelow defaultStyleBelow: Bool) {
        let below = manualMainOrigin.map { $0.y - optionsHeight - gap >= (superview?.bounds.minY ?? 0) }
            ?? defaultStyleBelow
        frame = defaultFrame
        layoutBars(styleBarBelow: below)
        if let origin = manualMainOrigin {
            setFrameOrigin(clampedOrigin(CGPoint(x: origin.x, y: origin.y - mainBar.frame.minY)))
        }
    }

    /// Returns `true` only if `pointInSuperview` hits one of the visible toolbar cards (`mainBar`,
    /// or the currently visible `styleBar` / `emojiBar`), excluding the transparent dead-zone beside narrow sub-bars.
    func containsChromePoint(_ pointInSuperview: CGPoint) -> Bool {
        guard !isHidden else { return false }
        let localPt = convert(pointInSuperview, from: superview)
        return containsLocalChromePoint(localPt)
    }

    func isPointInDragGrip(_ pointInSuperview: CGPoint) -> Bool {
        guard !isHidden else { return false }
        let localPt = convert(pointInSuperview, from: superview)
        return convert(dragGrip.bounds, from: dragGrip).contains(localPt)
    }

    func emojiSymbol(at pointInSuperview: CGPoint) -> String? {
        guard !isHidden, !emojiBar.isHidden else { return nil }
        let localPt = convert(pointInSuperview, from: superview)
        guard emojiBar.frame.contains(localPt) else { return nil }
        return emojiButtons.first { button in
            button.bounds.contains(button.convert(localPt, from: self))
        }?.title
    }

    private func containsLocalChromePoint(_ localPt: CGPoint) -> Bool {
        if mainBar.frame.contains(localPt) { return true }
        if !styleBar.isHidden && styleBar.frame.contains(localPt) { return true }
        if !emojiBar.isHidden && emojiBar.frame.contains(localPt) { return true }
        return false
    }

    private func clampedOrigin(_ origin: CGPoint) -> CGPoint {
        guard let bounds = superview?.bounds else { return origin }
        return CGPoint(x: max(bounds.minX, min(origin.x, bounds.maxX - frame.width)),
                       y: max(bounds.minY, min(origin.y, bounds.maxY - frame.height)))
    }

    override func hitTest(_ point: NSPoint) -> NSView? {
        guard !isHidden else { return nil }
        let localPt = convert(point, from: superview)
        guard containsLocalChromePoint(localPt) else { return nil }
        guard let hit = super.hitTest(point) else { return nil }
        return hit is NSButton ? hit : self
    }

    override var mouseDownCanMoveWindow: Bool { false }

    override func resetCursorRects() {
        super.resetCursorRects()
        addCursorRect(convert(dragGrip.bounds, from: dragGrip), cursor: .openHand)
    }

    override func mouseDown(with event: NSEvent) {
        tooltipController.cancelAndHide()
        dragGrip.resetHoverState()
        dragStart = (event.locationInWindow, frame.origin)
        NSCursor.closedHand.set()
    }

    override func mouseDragged(with event: NSEvent) {
        guard let start = dragStart else { return }
        let mouse = event.locationInWindow
        let origin = clampedOrigin(CGPoint(x: start.origin.x + mouse.x - start.mouse.x,
                                           y: start.origin.y + mouse.y - start.mouse.y))
        setFrameOrigin(origin)
        manualMainOrigin = CGPoint(x: origin.x, y: origin.y + mainBar.frame.minY)
    }

    override func mouseUp(with event: NSEvent) {
        dragStart = nil
        NSCursor.arrow.set()
        onDragFinished?()
    }

    func setUndoRedoEnabled(canUndo: Bool, canRedo: Bool) {
        undoButton.isEnabled = canUndo
        redoButton.isEnabled = canRedo
        undoButton.alphaValue = canUndo ? 1.0 : 0.32
        redoButton.alphaValue = canRedo ? 1.0 : 0.32
    }

    /// The async clipboard path disables Done until encoding settles so repeated
    /// clicks cannot start competing pasteboard writes.
    func setDoneEnabled(_ enabled: Bool) {
        doneButton.isEnabled = enabled
        doneButton.alphaValue = enabled ? 1.0 : 0.45
    }

    func selectTool(_ tool: AnnotationTool) {
        activeTool = (activeTool == tool) ? .none : tool
        selectedEmoji = nil
        refreshEmojiSelection()
        refreshToolButtons()
        refreshStyleSelection()
        delegate?.toolbarDidSelectTool(activeTool)
    }

    func selectLineOrientation(_ orientation: LineOrientation) {
        style.lineOrientation = orientation
        refreshStyleSelection()
        delegate?.toolbarDidUpdateStyle(style)
    }

    func setAnnotationDragEnabled(_ enabled: Bool) {
        isAnnotationDragEnabled = enabled
        refreshDragToggleButton()
    }

    func setWatermarkEditAvailable(_ available: Bool) {
        isWatermarkEditAvailable = available
        if !available {
            isWatermarkEditEnabled = false
        }
        refreshWatermarkButton()
    }

    func setWatermarkEditEnabled(_ enabled: Bool) {
        isWatermarkEditEnabled = enabled && isWatermarkEditAvailable
        refreshWatermarkButton()
    }

    @objc func insertImageClicked() {
        tooltipController.cancelAndHide()
        delegate?.toolbarDidTapInsertImage()
    }

    @objc func emojiClicked(_ sender: NSButton) {
        guard activeTool == .emoji else { return }
        selectedEmoji = sender.title
        refreshEmojiSelection()
        delegate?.toolbarDidSelectEmoji(sender.title)
    }

    @objc func toolButtonClicked(_ sender: NSButton) {
        selectTool(toolForTag(sender.tag))
    }

    @objc func lineOrientationClicked(_ sender: NSButton) {
        let orientation: LineOrientation
        switch sender.tag {
        case 0: orientation = .horizontal
        case 1: orientation = .vertical
        case 2: orientation = .free
        default: orientation = .polyline
        }
        selectLineOrientation(orientation)
    }

    @objc func sizeClicked(_ sender: NSButton) {
        let idx = max(0, min(2, sender.tag))
        if activeTool == .text {
            style.fontSize = AnnotationStyle.fontSizes[idx]
        } else if activeTool == .mosaic || activeTool == .solidMask {
            style.mosaicBlockSize = AnnotationStyle.mosaicSizes[idx]
        } else {
            style.lineWidth = AnnotationStyle.lineWidths[idx]
        }
        refreshStyleSelection()
        delegate?.toolbarDidUpdateStyle(style)
    }

    @objc func colorClicked(_ sender: NSButton) {
        guard sender.tag >= 0, sender.tag < AnnotationStyle.palette.count else { return }
        style.color = AnnotationStyle.palette[sender.tag]
        refreshStyleSelection()
        delegate?.toolbarDidUpdateStyle(style)
    }

    @objc func dragToggleClicked() {
        let next = !isAnnotationDragEnabled
        setAnnotationDragEnabled(next)
        delegate?.toolbarDidToggleAnnotationDrag(next)
    }

    @objc func watermarkEditClicked() {
        guard isWatermarkEditAvailable else { return }
        let next = !isWatermarkEditEnabled
        setWatermarkEditEnabled(next)
        delegate?.toolbarDidToggleWatermarkEdit(next)
    }

    @objc func recordVideoMenuClicked() {
        tooltipController.cancelAndHide()
        let menu = NSMenu(title: "录制视频")
        menu.appearance = WeSnapTheme.lightAppearance

        let defaultAudio = AppSettings.shared.recordingAudioSelection
        // Each item is a temporary pair of independent source switches.
        // Explicitly identify the saved default; selecting another does not change it.
        for (index, selection) in RecordingAudioSelection.all.enumerated() {
            let suffix = selection == defaultAudio ? " · 默认" : ""
            let item = NSMenuItem(title: "录制 MP4（\(selection.summary)\(suffix)）", action: #selector(startMP4Recording(_:)), keyEquivalent: "")
            item.tag = index
            item.target = self
            item.state = selection == defaultAudio ? .on : .off
            menu.addItem(item)
        }
        let origin = NSPoint(x: 0, y: recordVideoButton.bounds.height + 4)
        menu.popUp(positioning: nil, at: origin, in: recordVideoButton)
    }

    @objc func startGIFRecording() {
        tooltipController.cancelAndHide()
        delegate?.toolbarDidStartRecording(format: .gif, audioSelection: .silent)
    }
    @objc func startMP4Recording(_ item: NSMenuItem) {
        guard RecordingAudioSelection.all.indices.contains(item.tag) else { return }
        delegate?.toolbarDidStartRecording(format: .mp4, audioSelection: RecordingAudioSelection.all[item.tag])
    }

    @objc func undoClicked() { delegate?.toolbarDidTapUndo() }
    @objc func redoClicked() { delegate?.toolbarDidTapRedo() }
    @objc func ocrClicked() { delegate?.toolbarDidTapOCR() }
    @objc func pinClicked() { delegate?.toolbarDidTapPin() }
    @objc func saveClicked() { delegate?.toolbarDidTapSave() }
    @objc func cancelClicked() { delegate?.toolbarDidTapCancel() }
    @objc func doneClicked() { delegate?.toolbarDidTapDone() }
    @objc func openSettingsClicked() {
        tooltipController.cancelAndHide()
        delegate?.toolbarDidTapOpenSettings()
    }
}
