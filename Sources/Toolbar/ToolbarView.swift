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
    private var fittedWidth: CGFloat?

    var toolButtons: [AnnotationTool: ToolbarIconButton] = [:]
    var optionsButton: ToolbarIconButton!
    var overflowCandidates: [ToolbarIconButton] = []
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
    var cachedTextSizeImages: [(normal: NSImage, selected: NSImage)] = []
    var cachedMosaicSizeImages: [(normal: NSImage, selected: NSImage)] = []

    let weChatGreen = WeSnapTheme.green
    let iconNormalColor = WeSnapTheme.textPrimary

    static let symbolPointSize: CGFloat = 18
    static let symbolWeight: NSFont.Weight = .light
    static let menuButtonWidth: CGFloat = 44

    let mainHeight: CGFloat = 50
    let styleHeight: CGFloat = 44
    let gap: CGFloat = 8
    let emojiButtonSize: CGFloat = 30
    let emojiSpacing: CGFloat = 2
    let emojiHorizontalPadding: CGFloat = 10
    let emojiVerticalPadding: CGFloat = 6
    let imageInsertHeight: CGFloat = 28
    let emojiLabelHeight: CGFloat = 18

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
        // The photo action, divider and emoji label sit above the existing grid.
        return rowCount * emojiButtonSize + (rowCount + 2) * emojiSpacing +
            2 * emojiVerticalPadding + imageInsertHeight + emojiLabelHeight + 1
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

    var mainPreferredSize: NSSize {
        NSSize(width: ceil(mainStack.fittingSize.width), height: mainHeight)
    }

    private var optionWidth: CGFloat {
        switch activeTool {
        case .mosaic: return 132
        case .line: return 502
        case .emoji: return emojiBarWidth
        default: return 336
        }
    }

    var preferredSize: NSSize {
        let width = max(mainPreferredSize.width, showsStyleBar ? optionWidth : 0)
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

    /// On small displays, put secondary commands in the options menu in a
    /// predictable order. Keep the remaining controls at their normal hit size.
    func fitMainBar(to availableWidth: CGFloat) {
        guard fittedWidth != availableWidth else { return }
        fittedWidth = availableWidth
        for button in overflowCandidates { button.isHidden = false }
        for button in overflowCandidates where mainPreferredSize.width > availableWidth {
            button.isHidden = true
        }
        refreshOptionsButton()
    }

    func layoutBars(styleBarBelow: Bool) {
        let mainY = showsStyleBar && styleBarBelow ? optionsHeight + gap : 0
        layoutCards(mainFrame: CGRect(x: 0, y: mainY, width: mainPreferredSize.width, height: mainHeight),
                    preferBelow: styleBarBelow,
                    limitingBounds: CGRect(origin: .zero, size: preferredSize))
    }

    private var prefersOptionsBelow = true

    private func layoutCards(mainFrame: CGRect, preferBelow: Bool, limitingBounds: CGRect?) {
        styleBar.isHidden = !showsStyleBar || activeTool == .emoji
        emojiBar.isHidden = activeTool != .emoji
        var main = mainFrame
        if let bounds = limitingBounds {
            main.origin.x = max(bounds.minX, min(main.minX, bounds.maxX - main.width))
            main.origin.y = max(bounds.minY, min(main.minY, bounds.maxY - main.height))
        }
        guard showsStyleBar else {
            frame = main
            mainBar.frame = CGRect(origin: .zero, size: main.size)
            return
        }

        mainBar.frame = CGRect(origin: .zero, size: main.size)
        mainBar.layoutSubtreeIfNeeded()
        let anchor = toolButtons[activeTool].flatMap { $0.isHidden ? nil : $0 } ?? optionsButton!
        let anchorX = main.minX + anchor.convert(anchor.bounds, to: mainBar).midX
        var below = preferBelow
        if let bounds = limitingBounds {
            let required = optionsHeight + gap
            let roomBelow = main.minY - bounds.minY
            let roomAbove = bounds.maxY - main.maxY
            if below && roomBelow < required && roomAbove > roomBelow {
                below = false
            } else if !below && roomAbove < required && roomBelow > roomAbove {
                below = true
            }
            // Move the main bar only if neither side can fit the panel at its
            // existing origin. Closing the panel restores the original position.
            if below {
                main.origin.y = min(bounds.maxY - main.height, max(main.minY, bounds.minY + required))
            } else {
                main.origin.y = max(bounds.minY, min(main.minY, bounds.maxY - main.height - required))
            }
        }
        var optionX = anchorX - optionWidth * 0.5
        if let bounds = limitingBounds {
            optionX = max(bounds.minX, min(optionX, bounds.maxX - optionWidth))
        }
        let options = CGRect(x: optionX,
                             y: below ? main.minY - gap - optionsHeight : main.maxY + gap,
                             width: optionWidth, height: optionsHeight)
        let combined = main.union(options)
        frame = combined
        mainBar.frame = main.offsetBy(dx: -combined.minX, dy: -combined.minY)
        let optionsFrame = options.offsetBy(dx: -combined.minX, dy: -combined.minY)
        if activeTool == .emoji {
            emojiBar.frame = optionsFrame
        } else {
            styleBar.frame = optionsFrame
        }
    }

    /// The selection determines the main bar's origin independently of its
    /// options. Secondary cards can flip or extend sideways without moving it.
    func place(mainFrame defaultFrame: CGRect, styleBarBelow: Bool) {
        prefersOptionsBelow = styleBarBelow
        let main = CGRect(origin: manualMainOrigin ?? defaultFrame.origin, size: mainPreferredSize)
        layoutCards(mainFrame: main, preferBelow: styleBarBelow, limitingBounds: superview?.bounds.insetBy(dx: 8, dy: 8))
    }

    var visibleChromeFrames: [CGRect] {
        guard !isHidden else { return [] }
        return [mainBar, styleBar, emojiBar].filter { !$0.isHidden }.map { convert($0.frame, to: superview) }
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
        dragStart = (event.locationInWindow, convert(mainBar.frame, to: superview).origin)
        NSCursor.closedHand.set()
    }

    override func mouseDragged(with event: NSEvent) {
        guard let start = dragStart else { return }
        let mouse = event.locationInWindow
        let origin = CGPoint(x: start.origin.x + mouse.x - start.mouse.x,
                             y: start.origin.y + mouse.y - start.mouse.y)
        layoutCards(mainFrame: CGRect(origin: origin, size: mainPreferredSize),
                    preferBelow: prefersOptionsBelow, limitingBounds: superview?.bounds.insetBy(dx: 8, dy: 8))
        manualMainOrigin = convert(mainBar.frame, to: superview).origin
    }

    override func mouseUp(with event: NSEvent) {
        dragStart = nil
        NSCursor.arrow.set()
        onDragFinished?()
    }

    func setUndoRedoEnabled(canUndo: Bool, canRedo: Bool) {
        undoButton.isEnabled = canUndo
        redoButton.isEnabled = canRedo
        undoButton.alphaValue = canUndo ? 1.0 : 0.60
        redoButton.alphaValue = canRedo ? 1.0 : 0.60
    }

    /// The async clipboard path disables Done until encoding settles so repeated
    /// clicks cannot start competing pasteboard writes.
    func setDoneEnabled(_ enabled: Bool) {
        doneButton.isEnabled = enabled
        doneButton.alphaValue = enabled ? 1.0 : 0.45
        updateDoneTitle(enabled: enabled)
    }

    func selectTool(_ tool: AnnotationTool) {
        activeTool = (activeTool == tool) ? .none : tool
        selectedEmoji = nil
        refreshEmojiSelection()
        refreshToolButtons()
        refreshOptionsButton()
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
        refreshOptionsButton()
    }

    func setWatermarkEditAvailable(_ available: Bool) {
        isWatermarkEditAvailable = available
        if !available {
            isWatermarkEditEnabled = false
        }
        refreshOptionsButton()
    }

    func setWatermarkEditEnabled(_ enabled: Bool) {
        isWatermarkEditEnabled = enabled && isWatermarkEditAvailable
        refreshOptionsButton()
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

    func makeRecordingMenu() -> NSMenu {
        let menu = NSMenu(title: "录制选区")
        menu.appearance = WeSnapTheme.lightAppearance
        let gif = NSMenuItem(title: "GIF 动图 · 静音，最长 60 秒", action: #selector(startGIFRecording), keyEquivalent: "")
        gif.target = self
        menu.addItem(gif)
        menu.addItem(.separator())

        let defaultAudio = AppSettings.shared.recordingAudioSelection
        // Each item is a temporary pair of independent source switches.
        // Explicitly identify the saved default; selecting another does not change it.
        for (index, selection) in RecordingAudioSelection.all.enumerated() {
            let suffix = selection == defaultAudio ? " · 默认" : ""
            let audioTitle = selection == .both ? "系统声音和麦克风" : selection.summary
            let item = NSMenuItem(title: "MP4 · \(audioTitle)\(suffix)", action: #selector(startMP4Recording(_:)), keyEquivalent: "")
            item.tag = index
            item.target = self
            item.state = selection == defaultAudio ? .on : .off
            menu.addItem(item)
        }
        return menu
    }

    @objc func recordVideoMenuClicked() {
        showMenu(makeRecordingMenu(), from: recordVideoButton)
    }

    func makeOptionsMenu() -> NSMenu {
        let menu = NSMenu(title: "编辑选项")
        menu.appearance = WeSnapTheme.lightAppearance
        menu.autoenablesItems = false
        let drag = NSMenuItem(title: "允许拖动标注", action: #selector(dragToggleClicked), keyEquivalent: "")
        drag.target = self
        drag.state = isAnnotationDragEnabled ? .on : .off
        menu.addItem(drag)
        let watermark = NSMenuItem(
            title: isWatermarkEditAvailable ? "调整水印（本次）" : "调整水印（未设置有效水印）",
            action: #selector(watermarkEditClicked), keyEquivalent: "")
        watermark.target = self
        watermark.isEnabled = isWatermarkEditAvailable
        watermark.state = isWatermarkEditEnabled ? .on : .off
        menu.addItem(watermark)
        let hidden = overflowCandidates.filter(\.isHidden)
        if !hidden.isEmpty {
            menu.addItem(.separator())
            for button in hidden {
                let item = NSMenuItem(title: button.hoverTitle, action: #selector(overflowItemClicked(_:)), keyEquivalent: "")
                item.target = self
                item.representedObject = button
                item.isEnabled = button.isEnabled
                item.state = button.isToolActive ? .on : .off
                menu.addItem(item)
            }
        }
        menu.addItem(.separator())
        let preferences = NSMenuItem(title: "打开主界面…", action: #selector(openSettingsClicked), keyEquivalent: "")
        preferences.target = self
        preferences.image = NSImage(systemSymbolName: "gearshape", accessibilityDescription: nil)?
            .withSymbolConfiguration(.init(pointSize: 13, weight: .regular))
        preferences.toolTip = "结束本次截图并打开 WeSnap 主界面"
        preferences.isEnabled = doneButton.isEnabled
        menu.addItem(preferences)
        return menu
    }

    @objc func optionsMenuClicked() {
        showMenu(makeOptionsMenu(), from: optionsButton)
    }

    @objc func openSettingsClicked() {
        guard doneButton.isEnabled else { return }
        tooltipController.cancelAndHide()
        delegate?.toolbarDidTapOpenSettings()
    }

    @objc private func overflowItemClicked(_ item: NSMenuItem) {
        guard let button = item.representedObject as? ToolbarIconButton,
              button.isEnabled, let action = button.action else { return }
        NSApp.sendAction(action, to: button.target, from: button)
    }

    private func showMenu(_ menu: NSMenu, from button: ToolbarIconButton) {
        tooltipController.cancelAndHide()
        button.isMenuOpen = true
        defer { button.isMenuOpen = false }
        menu.popUp(positioning: nil, at: NSPoint(x: 0, y: -4), in: button)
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
}
