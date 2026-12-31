import Cocoa

@MainActor
protocol ToolbarViewDelegate: AnyObject {
    func toolbarDidSelectTool(_ tool: AnnotationTool)
    func toolbarDidUpdateStyle(_ style: AnnotationStyle)
    func toolbarDidToggleAnnotationDrag(_ enabled: Bool)
    func toolbarDidToggleWatermarkEdit(_ enabled: Bool)
    func toolbarDidStartRecording(format: RecordingFormat, captureAudio: Bool)
    func toolbarDidTapUndo()
    func toolbarDidTapRedo()
    func toolbarDidTapOCR()
    func toolbarDidTapPin()
    func toolbarDidTapSave()
    func toolbarDidTapCancel()
    func toolbarDidTapDone()
    func toolbarDidTapOpenSettings()
}

/// Custom light-themed hover tooltip rendered above the `.screenSaver` overlay window
/// after a configurable dwell delay (default 1.5s), since native NSView tooltips do not
/// reliably appear on borderless `.screenSaver` panels.
@MainActor
final class ToolbarHoverTooltipController {
    nonisolated static let defaultDelay: TimeInterval = 0.7

    // These resources are mutated only on MainActor. At deinit, the final
    // snapshot allows cancellation and asynchronous AppKit cleanup without
    // accessing non-Sendable actor state from a nonisolated destructor.
    private struct CleanupState: @unchecked Sendable {
        var pendingWorkItem: DispatchWorkItem?
        var tooltipPanel: NSPanel?
    }

    private var cleanup = CleanupState()
    private weak var hoveredButton: NSView?

    deinit {
        let state = cleanup
        state.pendingWorkItem?.cancel()
        if state.tooltipPanel != nil {
            Task { @MainActor in
                state.tooltipPanel?.orderOut(nil)
                state.tooltipPanel?.close()
            }
        }
    }

    func buttonDidEnter(_ button: NSView, title: String, detail: String, delay: TimeInterval = ToolbarHoverTooltipController.defaultDelay) {
        cancelAndHide()
        hoveredButton = button
        let work = DispatchWorkItem { [weak self, weak button] in
            MainActor.assumeIsolated {
                guard let self = self, let btn = button, self.hoveredButton === btn,
                      !btn.isHiddenOrHasHiddenAncestor, let win = btn.window, win.isVisible else { return }
                self.showTooltip(for: btn, in: win, title: title, detail: detail)
            }
        }
        cleanup.pendingWorkItem = work
        DispatchQueue.main.asyncAfter(deadline: .now() + delay, execute: work)
    }

    func buttonDidExit(_ button: NSView) {
        if hoveredButton === button {
            cancelAndHide()
        }
    }

    func cancelAndHide() {
        cleanup.pendingWorkItem?.cancel()
        cleanup.pendingWorkItem = nil
        hoveredButton = nil
        if let panel = cleanup.tooltipPanel {
            panel.orderOut(nil)
            panel.close()
            cleanup.tooltipPanel = nil
        }
    }

    private func showTooltip(for button: NSView, in hostWindow: NSWindow, title: String, detail: String) {
        let btnInWindow = button.convert(button.bounds, to: nil)
        let btnInScreen = hostWindow.convertToScreen(btnInWindow)

        let titleLbl = NSTextField(labelWithString: title)
        titleLbl.font = NSFont.systemFont(ofSize: 12, weight: .semibold)
        titleLbl.textColor = WeSnapTheme.textPrimary
        titleLbl.sizeToFit()

        let detailLbl = NSTextField(labelWithString: detail)
        detailLbl.font = NSFont.systemFont(ofSize: 11.5, weight: .regular)
        detailLbl.textColor = WeSnapTheme.textSecondary
        detailLbl.sizeToFit()

        let padX: CGFloat = 11
        let padY: CGFloat = 7
        let spacing: CGFloat = detail.isEmpty ? 0 : 2
        let contentW = max(titleLbl.frame.width, detailLbl.frame.width)
        let contentH = titleLbl.frame.height + (detail.isEmpty ? 0 : (spacing + detailLbl.frame.height))
        let panelW = ceil(contentW + padX * 2)
        let panelH = ceil(contentH + padY * 2)

        let screenFrame = hostWindow.screen?.frame ?? ScreenCaptureEngine.activeScreenFrame()
        let gap: CGFloat = 8
        var x = btnInScreen.midX - panelW / 2
        x = max(screenFrame.minX + 8, min(x, screenFrame.maxX - panelW - 8))
        var y = btnInScreen.maxY + gap
        if y + panelH > screenFrame.maxY - 8 {
            y = max(screenFrame.minY + 8, btnInScreen.minY - panelH - gap)
        }

        let panel = NSPanel(
            contentRect: NSRect(x: x.rounded(), y: y.rounded(), width: panelW, height: panelH),
            styleMask: [.borderless, .nonactivatingPanel],
            backing: .buffered,
            defer: false
        )
        panel.level = NSWindow.Level(rawValue: NSWindow.Level.screenSaver.rawValue + 1)
        panel.backgroundColor = .clear
        panel.isOpaque = false
        panel.hasShadow = true
        panel.isReleasedWhenClosed = false
        panel.ignoresMouseEvents = true
        panel.appearance = WeSnapTheme.lightAppearance
        panel.collectionBehavior = [.canJoinAllSpaces, .fullScreenAuxiliary, .transient]

        let container = NSView(frame: NSRect(x: 0, y: 0, width: panelW, height: panelH))
        WeSnapTheme.applyFloatingCardStyle(to: container, cornerRadius: 8, withShadow: false)

        if detail.isEmpty {
            titleLbl.frame = NSRect(x: padX, y: padY, width: titleLbl.frame.width, height: titleLbl.frame.height)
            container.addSubview(titleLbl)
        } else {
            detailLbl.frame = NSRect(x: padX, y: padY, width: detailLbl.frame.width, height: detailLbl.frame.height)
            titleLbl.frame = NSRect(x: padX, y: padY + detailLbl.frame.height + spacing, width: titleLbl.frame.width, height: titleLbl.frame.height)
            container.addSubview(titleLbl)
            container.addSubview(detailLbl)
        }

        panel.contentView = container
        panel.alphaValue = 0
        panel.orderFrontRegardless()
        cleanup.tooltipPanel = panel

        NSAnimationContext.runAnimationGroup { ctx in
            ctx.duration = 0.14
            panel.animator().alphaValue = 1.0
        }
    }
}

/// Hoverable icon button matching macOS WeChat's clean light toolbar feel.
private final class ToolbarIconButton: NSButton {
    var isToolActive: Bool = false { didSet { refreshBackground() } }
    var hoverTitle: String = ""
    var hoverDetail: String = ""
    var onHoverChange: ((NSButton, Bool, String, String) -> Void)?
    private var isHovered: Bool = false { didSet { refreshBackground() } }
    private var trackingAreaRef: NSTrackingArea?

    override func updateTrackingAreas() {
        super.updateTrackingAreas()
        if let existing = trackingAreaRef { removeTrackingArea(existing) }
        let area = NSTrackingArea(
            rect: bounds,
            options: [.mouseEnteredAndExited, .activeAlways, .inVisibleRect],
            owner: self,
            userInfo: nil
        )
        addTrackingArea(area)
        trackingAreaRef = area
    }

    override func mouseEntered(with event: NSEvent) {
        isHovered = true
        onHoverChange?(self, true, hoverTitle, hoverDetail)
    }

    override func mouseExited(with event: NSEvent) {
        isHovered = false
        onHoverChange?(self, false, hoverTitle, hoverDetail)
    }

    override func mouseDown(with event: NSEvent) {
        onHoverChange?(self, false, hoverTitle, hoverDetail)
        super.mouseDown(with: event)
    }

    private func refreshBackground() {
        if isToolActive {
            layer?.backgroundColor = NSColor(calibratedRed: 0.03, green: 0.76, blue: 0.38, alpha: 0.14).cgColor
        } else if isHovered && isEnabled {
            layer?.backgroundColor = NSColor(calibratedWhite: 0.0, alpha: 0.065).cgColor
        } else {
            layer?.backgroundColor = NSColor.clear.cgColor
        }
    }
}

final class ToolbarView: NSView {
    weak var delegate: ToolbarViewDelegate?

    /// The toolbar is chrome, not part of the selection. Right-clicks inside it
    /// must not bubble to the overlay's clear-selection gesture.
    override func rightMouseDown(with event: NSEvent) {
        tooltipController.cancelAndHide()
    }

    private(set) var activeTool: AnnotationTool = .none
    private(set) var style: AnnotationStyle = .default
    private(set) var isAnnotationDragEnabled: Bool = true
    private(set) var isWatermarkEditEnabled: Bool = false
    private var isWatermarkEditAvailable = false

    private let mainBar = NSView()
    private let mainStack = NSStackView()
    private let styleBar = NSView()
    private let emojiBar = NSView()
    private let dragGrip = NSImageView()
    private var emojiButtons: [NSButton] = []
    private(set) var selectedEmoji = "😀"
    private var dragStart: (mouse: CGPoint, origin: CGPoint)?
    private var manualMainOrigin: CGPoint?

    private var toolButtons: [AnnotationTool: ToolbarIconButton] = [:]
    private var dragToggleButton: ToolbarIconButton!
    private var watermarkButton: ToolbarIconButton!
    private var recordGIFButton: ToolbarIconButton!
    private var recordVideoButton: ToolbarIconButton!
    private var lineOrientationButtons: [LineOrientation: ToolbarIconButton] = [:]
    private var lineOrientationDivider: NSView!
    private var sizeButtons: [NSButton] = []
    private var colorButtons: [NSButton] = []
    private var styleDivider: NSView!
    private var undoButton: ToolbarIconButton!
    private var redoButton: ToolbarIconButton!
    private var doneButton: ToolbarIconButton!
    private let tooltipController = ToolbarHoverTooltipController()

    private let weChatGreen = WeSnapTheme.green
    private let cancelRed = WeSnapTheme.cancelRed
    private let iconNormalColor = WeSnapTheme.iconNormal

    private let mainHeight: CGFloat = 50
    private let styleHeight: CGFloat = 44
    private let gap: CGFloat = 8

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
        let width = max(336, ceil(mainStack.fittingSize.width))
        let height = showsStyleBar ? (mainHeight + gap + styleHeight) : mainHeight
        return NSSize(width: width, height: height)
    }

    override init(frame frameRect: NSRect) {
        super.init(frame: frameRect)
        appearance = WeSnapTheme.lightAppearance
        wantsLayer = true
        setupMainBar()
        setupStyleBar()
        setupEmojiBar()
        layoutBars(styleBarBelow: true)
    }

    required init?(coder: NSCoder) { fatalError() }

    private func applyCardStyle(to view: NSView) {
        WeSnapTheme.applyFloatingCardStyle(to: view)
    }

    private func setupMainBar() {
        applyCardStyle(to: mainBar)
        mainBar.setAccessibilityIdentifier("toolbar.mainBar")
        addSubview(mainBar)

        let stack = mainStack
        stack.orientation = .horizontal
        stack.spacing = 6
        stack.alignment = .centerY
        stack.edgeInsets = NSEdgeInsets(top: 0, left: 12, bottom: 0, right: 12)
        stack.translatesAutoresizingMaskIntoConstraints = false
        mainBar.addSubview(stack)

        NSLayoutConstraint.activate([
            stack.leadingAnchor.constraint(equalTo: mainBar.leadingAnchor),
            stack.trailingAnchor.constraint(equalTo: mainBar.trailingAnchor),
            stack.topAnchor.constraint(equalTo: mainBar.topAnchor),
            stack.bottomAnchor.constraint(equalTo: mainBar.bottomAnchor)
        ])

        dragGrip.image = NSImage(systemSymbolName: "line.3.horizontal", accessibilityDescription: "拖动工具栏")
        dragGrip.contentTintColor = iconNormalColor
        dragGrip.toolTip = "按住拖动工具栏"
        dragGrip.setAccessibilityIdentifier("toolbar.dragGrip")
        dragGrip.translatesAutoresizingMaskIntoConstraints = false
        NSLayoutConstraint.activate([
            dragGrip.widthAnchor.constraint(equalToConstant: 18),
            dragGrip.heightAnchor.constraint(equalToConstant: 30)
        ])
        stack.addArrangedSubview(dragGrip)

        // Annotation tools (matching WeChat macOS order & crisp light-stroke icons)
        let tools: [(AnnotationTool, String, String, String)] = [
            (.rectangle, "rectangle", "矩形标注", "框选重点区域"),
            (.ellipse, "circle", "椭圆标注", "圈出重点内容"),
            (.arrow, "arrow.up.right", "箭头标注", "绘制指向箭头"),
            (.line, "line.diagonal", "直线 / 折线", "绘制水平直线、垂直直线、自由斜线或连续折线"),
            (.brush, "scribble", "画笔涂鸦", "自由手绘线条"),
            (.mosaic, "checkerboard.rectangle", "像素马赛克", "涂抹真实像素格马赛克（防 Depix 还原）"),
            (.solidMask, "square.fill", "色块遮罩", "纯色涂抹遮挡敏感信息，支持在下方选色"),
            (.text, "t.square", "添加文字", "在截图上输入文字说明"),
            (.emoji, "face.smiling", "添加表情", "选择表情后点击截图放置，拖动表情或四角调整位置和大小")
        ]

        for (tool, symbol, title, detail) in tools {
            let btn = makeIconButton(symbol: symbol, title: title, detail: detail, action: #selector(toolButtonClicked(_:)))
            btn.tag = tagForTool(tool)
            btn.setAccessibilityIdentifier("toolbar.tool.\(tool)")
            toolButtons[tool] = btn
            stack.addArrangedSubview(btn)
        }

        dragToggleButton = makeIconButton(
            symbol: "arrow.up.and.down.and.arrow.left.and.right",
            title: "拖动标注：已开启",
            detail: "点击关闭，避免画图时误拖动已有线条或框",
            action: #selector(dragToggleClicked)
        )
        dragToggleButton.setAccessibilityIdentifier("toolbar.dragToggle")
        refreshDragToggleButton()
        stack.addArrangedSubview(dragToggleButton)

        watermarkButton = makeIconButton(
            symbol: "seal",
            title: "调整水印位置",
            detail: "本次截图/录屏临时拖拽水印位置或缩放，不影响默认设置",
            action: #selector(watermarkEditClicked)
        )
        watermarkButton.setAccessibilityIdentifier("toolbar.watermarkEdit")
        refreshWatermarkButton()
        stack.addArrangedSubview(watermarkButton)

        stack.addArrangedSubview(makeDivider())

        // Recording tools (GIF & MP4 Video in their own dedicated group)
        recordGIFButton = makeIconButton(
            symbol: "record.circle",
            title: "录制 GIF",
            detail: "点击录制选区 GIF（12fps 静音，最长60秒，保存可选质量）",
            action: #selector(startGIFRecording)
        )
        recordGIFButton.setAccessibilityIdentifier("toolbar.recordGIF")
        recordGIFButton.image = makeGIFBadgeImage()
        stack.addArrangedSubview(recordGIFButton)

        recordVideoButton = makeIconButton(
            symbol: "video",
            title: "录制视频",
            detail: "点击选择录制选区 MP4 视频（静音或含系统音频）",
            action: #selector(recordVideoMenuClicked)
        )
        recordVideoButton.setAccessibilityIdentifier("toolbar.recordVideo")
        stack.addArrangedSubview(recordVideoButton)

        stack.addArrangedSubview(makeDivider())

        // Editing & static-screenshot utility tools: Undo, Redo, OCR, Save, Pin
        undoButton = makeIconButton(symbol: "arrow.uturn.backward", title: "撤销", detail: "撤销上一步标注（⌘Z）", action: #selector(undoClicked))
        undoButton.setAccessibilityIdentifier("toolbar.undo")
        redoButton = makeIconButton(symbol: "arrow.uturn.forward", title: "重做", detail: "恢复已撤销的标注（⇧⌘Z）", action: #selector(redoClicked))
        redoButton.setAccessibilityIdentifier("toolbar.redo")
        undoButton.isEnabled = false
        redoButton.isEnabled = false
        undoButton.alphaValue = 0.32
        redoButton.alphaValue = 0.32
        stack.addArrangedSubview(undoButton)
        stack.addArrangedSubview(redoButton)

        let ocrBtn = makeIconButton(symbol: "text.viewfinder", title: "提取文字", detail: "离线识别选区内的中英文文字", action: #selector(ocrClicked))
        ocrBtn.setAccessibilityIdentifier("toolbar.ocr")
        stack.addArrangedSubview(ocrBtn)

        let saveBtn = makeIconButton(symbol: "square.and.arrow.down", title: "保存图片", detail: "将截图导出为 PNG 文件", action: #selector(saveClicked))
        saveBtn.setAccessibilityIdentifier("toolbar.save")
        stack.addArrangedSubview(saveBtn)

        let pinBtn = makeIconButton(symbol: "pin", title: "贴图置顶", detail: "将截图悬浮钉在桌面最上层", action: #selector(pinClicked))
        pinBtn.setAccessibilityIdentifier("toolbar.pin")
        stack.addArrangedSubview(pinBtn)

        let settingsBtn = makeIconButton(symbol: "gearshape", title: "打开主界面", detail: "退出当前截图并打开 WeSnap 设置主界面", action: #selector(openSettingsClicked))
        settingsBtn.setAccessibilityIdentifier("toolbar.openSettings")
        stack.addArrangedSubview(settingsBtn)

        stack.addArrangedSubview(makeDivider())

        // Cancel (soft coral red X) & Done (WeChat green checkmark — strictly rightmost for muscle memory)
        let cancelBtn = makeIconButton(symbol: "xmark", title: "取消截图", detail: "放弃本次截图并退出（按 Esc 可退出）", action: #selector(cancelClicked), weight: .regular)
        cancelBtn.contentTintColor = cancelRed
        cancelBtn.setAccessibilityIdentifier("toolbar.cancel")
        stack.addArrangedSubview(cancelBtn)

        doneButton = makeIconButton(symbol: "checkmark", title: "完成并复制", detail: "确认截图并复制到剪贴板", action: #selector(doneClicked), weight: .semibold)
        doneButton.contentTintColor = weChatGreen
        doneButton.setAccessibilityIdentifier("toolbar.done")
        stack.addArrangedSubview(doneButton)
    }

    private func setupStyleBar() {
        applyCardStyle(to: styleBar)
        styleBar.setAccessibilityIdentifier("toolbar.styleBar")
        styleBar.isHidden = true
        addSubview(styleBar)

        let stack = NSStackView()
        stack.orientation = .horizontal
        stack.spacing = 10
        stack.alignment = .centerY
        stack.edgeInsets = NSEdgeInsets(top: 0, left: 14, bottom: 0, right: 14)
        stack.translatesAutoresizingMaskIntoConstraints = false
        styleBar.addSubview(stack)

        NSLayoutConstraint.activate([
            stack.leadingAnchor.constraint(equalTo: styleBar.leadingAnchor),
            stack.trailingAnchor.constraint(equalTo: styleBar.trailingAnchor),
            stack.topAnchor.constraint(equalTo: styleBar.topAnchor),
            stack.bottomAnchor.constraint(equalTo: styleBar.bottomAnchor)
        ])

        // 4 line modes (shown only when activeTool == .line)
        let lineModes: [(LineOrientation, Int, String, String, String)] = [
            (.horizontal, 0, "水平直线", "拖拽绘制严格水平的直线", "horizontal"),
            (.vertical, 1, "垂直直线", "拖拽绘制严格垂直的直线", "vertical"),
            (.free, 2, "自由斜线", "任意角度直线，按住 Shift 可临时吸附 45° / 水平 / 垂直", "free"),
            (.polyline, 3, "连续折线", "逐点点击绘制连续线段，双击、回车或右键结束", "polyline")
        ]
        for (mode, tag, title, detail, idSuffix) in lineModes {
            let btn = ToolbarIconButton(frame: NSRect(x: 0, y: 0, width: 28, height: 28))
            btn.isBordered = false
            btn.title = ""
            btn.tag = tag
            btn.hoverTitle = title
            btn.hoverDetail = detail
            btn.onHoverChange = { [weak self] button, entered, t, d in
                if entered {
                    self?.tooltipController.buttonDidEnter(button, title: t, detail: d)
                } else {
                    self?.tooltipController.buttonDidExit(button)
                }
            }
            btn.target = self
            btn.action = #selector(lineOrientationClicked(_:))
            btn.wantsLayer = true
            btn.layer?.cornerRadius = 7
            btn.setAccessibilityIdentifier("toolbar.lineMode.\(idSuffix)")
            btn.translatesAutoresizingMaskIntoConstraints = false
            NSLayoutConstraint.activate([
                btn.widthAnchor.constraint(equalToConstant: 28),
                btn.heightAnchor.constraint(equalToConstant: 28)
            ])
            lineOrientationButtons[mode] = btn
            stack.addArrangedSubview(btn)
        }

        lineOrientationDivider = makeDivider()
        stack.addArrangedSubview(lineOrientationDivider)

        // 3 size dots (small, medium, large)
        let dotDiameters: [CGFloat] = [7, 11, 15]
        for (idx, d) in dotDiameters.enumerated() {
            let btn = NSButton(frame: NSRect(x: 0, y: 0, width: 28, height: 28))
            btn.isBordered = false
            btn.title = ""
            btn.tag = idx
            btn.target = self
            btn.action = #selector(sizeClicked(_:))
            btn.toolTip = ["细 / 小", "中", "粗 / 大"][idx]
            btn.wantsLayer = true
            btn.layer?.cornerRadius = 14
            btn.image = makeCircleImage(diameter: d, color: NSColor(calibratedWhite: 0.35, alpha: 1.0))
            btn.translatesAutoresizingMaskIntoConstraints = false
            NSLayoutConstraint.activate([
                btn.widthAnchor.constraint(equalToConstant: 28),
                btn.heightAnchor.constraint(equalToConstant: 28)
            ])
            sizeButtons.append(btn)
            stack.addArrangedSubview(btn)
        }

        styleDivider = makeDivider()
        stack.addArrangedSubview(styleDivider)

        // 6 WeChat palette colors
        for (idx, color) in AnnotationStyle.palette.enumerated() {
            let btn = NSButton(frame: NSRect(x: 0, y: 0, width: 22, height: 22))
            btn.isBordered = false
            btn.title = ""
            btn.tag = idx
            btn.target = self
            btn.action = #selector(colorClicked(_:))
            btn.wantsLayer = true
            btn.layer?.cornerRadius = 5
            btn.layer?.backgroundColor = color.cgColor
            btn.layer?.borderWidth = 1.0
            btn.layer?.borderColor = NSColor(calibratedWhite: 0.0, alpha: 0.18).cgColor
            btn.translatesAutoresizingMaskIntoConstraints = false
            NSLayoutConstraint.activate([
                btn.widthAnchor.constraint(equalToConstant: 22),
                btn.heightAnchor.constraint(equalToConstant: 22)
            ])
            colorButtons.append(btn)
            stack.addArrangedSubview(btn)
        }

        refreshStyleSelection()
    }

    private func setupEmojiBar() {
        applyCardStyle(to: emojiBar)
        emojiBar.setAccessibilityIdentifier("toolbar.emojiBar")
        addSubview(emojiBar)
        let stack = NSStackView()
        stack.orientation = .horizontal
        stack.alignment = .centerY
        stack.spacing = 4
        stack.edgeInsets = NSEdgeInsets(top: 0, left: 10, bottom: 0, right: 10)
        stack.translatesAutoresizingMaskIntoConstraints = false
        emojiBar.addSubview(stack)
        NSLayoutConstraint.activate([
            stack.leadingAnchor.constraint(equalTo: emojiBar.leadingAnchor),
            stack.trailingAnchor.constraint(equalTo: emojiBar.trailingAnchor),
            stack.topAnchor.constraint(equalTo: emojiBar.topAnchor),
            stack.bottomAnchor.constraint(equalTo: emojiBar.bottomAnchor)
        ])
        for symbol in ["😀", "😂", "😍", "😎", "🤔", "😭", "😡", "👍", "❤️", "🎉", "🔥", "✅"] {
            let button = NSButton(title: symbol, target: self, action: #selector(emojiClicked(_:)))
            button.isBordered = false
            button.font = NSFont.systemFont(ofSize: 23)
            button.wantsLayer = true
            button.layer?.cornerRadius = 7
            button.setAccessibilityIdentifier("toolbar.emoji.\(symbol)")
            button.translatesAutoresizingMaskIntoConstraints = false
            NSLayoutConstraint.activate([
                button.widthAnchor.constraint(equalToConstant: 32),
                button.heightAnchor.constraint(equalToConstant: 32)
            ])
            emojiButtons.append(button)
            stack.addArrangedSubview(button)
        }
        refreshEmojiSelection()
    }

    @objc private func emojiClicked(_ sender: NSButton) {
        selectedEmoji = sender.title
        refreshEmojiSelection()
    }

    private func refreshEmojiSelection() {
        for button in emojiButtons {
            button.layer?.backgroundColor = (button.title == selectedEmoji
                ? weChatGreen.withAlphaComponent(0.15) : NSColor.clear).cgColor
        }
    }

    func layoutBars(styleBarBelow: Bool) {
        let totalW = preferredSize.width
        let styleW: CGFloat
        if activeTool == .mosaic {
            styleW = 132
        } else if activeTool == .line {
            styleW = 502
        } else if activeTool == .emoji {
            styleW = 448
        } else {
            styleW = 336
        }
        styleBar.isHidden = !showsStyleBar || activeTool == .emoji
        emojiBar.isHidden = activeTool != .emoji
        if showsStyleBar {
            let mainY = styleBarBelow ? styleHeight + gap : 0
            let styleY = styleBarBelow ? 0 : mainHeight + gap
            mainBar.frame = NSRect(x: 0, y: mainY, width: totalW, height: mainHeight)
            let styleFrame = NSRect(x: 0, y: styleY, width: styleW, height: styleHeight)
            styleBar.frame = styleFrame
            emojiBar.frame = styleFrame
        } else {
            mainBar.frame = NSRect(x: 0, y: 0, width: totalW, height: mainHeight)
        }
    }

    /// Preserve the main bar's position when opening or closing its options after a manual drag.
    func place(at defaultFrame: CGRect, styleBarBelow defaultStyleBelow: Bool) {
        let below = manualMainOrigin.map { $0.y - styleHeight - gap >= (superview?.bounds.minY ?? 0) }
            ?? defaultStyleBelow
        frame = defaultFrame
        layoutBars(styleBarBelow: below)
        if let origin = manualMainOrigin {
            setFrameOrigin(clampedOrigin(CGPoint(x: origin.x, y: origin.y - mainBar.frame.minY)))
        }
    }

    private func clampedOrigin(_ origin: CGPoint) -> CGPoint {
        guard let bounds = superview?.bounds else { return origin }
        return CGPoint(x: max(bounds.minX, min(origin.x, bounds.maxX - frame.width)),
                       y: max(bounds.minY, min(origin.y, bounds.maxY - frame.height)))
    }

    override func hitTest(_ point: NSPoint) -> NSView? {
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

    private func refreshDragToggleButton() {
        guard let btn = dragToggleButton else { return }
        btn.isToolActive = isAnnotationDragEnabled
        btn.contentTintColor = isAnnotationDragEnabled ? weChatGreen : iconNormalColor
        if isAnnotationDragEnabled {
            btn.hoverTitle = "拖动标注：已开启"
            btn.hoverDetail = "点击关闭，避免画图时误拖动已有线条或框"
        } else {
            btn.hoverTitle = "拖动标注：已关闭"
            btn.hoverDetail = "点击开启，悬停已有标注可拖动调整位置"
        }
    }

    private func refreshWatermarkButton() {
        guard let btn = watermarkButton else { return }
        btn.isEnabled = isWatermarkEditAvailable
        btn.alphaValue = isWatermarkEditAvailable ? 1.0 : 0.32
        btn.isToolActive = isWatermarkEditEnabled
        btn.contentTintColor = isWatermarkEditEnabled ? weChatGreen : iconNormalColor
        if !isWatermarkEditAvailable {
            btn.hoverTitle = "未设置有效水印"
            btn.hoverDetail = "请先在设置中启用水印并填写内容或选择有效图片"
        } else if isWatermarkEditEnabled {
            btn.hoverTitle = "调整水印：进行中"
            btn.hoverDetail = "拖拽水印移动位置，拖拽四角缩放（仅对本次生效）"
        } else {
            btn.hoverTitle = "调整水印位置"
            btn.hoverDetail = "本次截图/录屏临时拖拽水印位置或缩放，不影响默认设置"
        }
    }

    private func refreshToolButtons() {
        for (tool, btn) in toolButtons {
            let isSelected = (tool == activeTool)
            btn.isToolActive = isSelected
            btn.contentTintColor = isSelected ? weChatGreen : iconNormalColor
        }
    }

    private func refreshStyleSelection() {
        let showLineModes = (activeTool == .line)
        lineOrientationDivider?.isHidden = !showLineModes
        for (mode, btn) in lineOrientationButtons {
            btn.isHidden = !showLineModes
            let selected = (mode == style.lineOrientation)
            btn.isToolActive = selected
            btn.image = makeLineOrientationImage(
                mode,
                color: selected ? weChatGreen : NSColor(calibratedWhite: 0.35, alpha: 1.0)
            )
        }

        let selectedSizeIdx: Int
        if activeTool == .text {
            selectedSizeIdx = AnnotationStyle.fontSizes.firstIndex(of: style.fontSize) ?? 1
        } else if activeTool == .mosaic || activeTool == .solidMask {
            selectedSizeIdx = AnnotationStyle.mosaicSizes.firstIndex(of: style.mosaicBlockSize) ?? 1
        } else {
            selectedSizeIdx = AnnotationStyle.lineWidths.firstIndex(of: style.lineWidth) ?? 0
        }

        let dotDiameters: [CGFloat] = [7, 11, 15]
        for (idx, btn) in sizeButtons.enumerated() {
            let selected = (idx == selectedSizeIdx)
            btn.layer?.backgroundColor = selected
                ? weChatGreen.withAlphaComponent(0.15).cgColor
                : NSColor.clear.cgColor
            btn.image = makeCircleImage(
                diameter: dotDiameters[idx],
                color: selected ? weChatGreen : NSColor(calibratedWhite: 0.38, alpha: 1.0)
            )
        }

        let hideColors = (activeTool == .mosaic)
        styleDivider?.isHidden = hideColors
        for (idx, btn) in colorButtons.enumerated() {
            btn.isHidden = hideColors
            let isSelected = (AnnotationStyle.palette[idx] == style.color)
            btn.layer?.borderWidth = isSelected ? 2.5 : 1.0
            btn.layer?.borderColor = isSelected ? weChatGreen.cgColor : NSColor(calibratedWhite: 0.0, alpha: 0.18).cgColor
        }
    }

    private func makeIconButton(
        symbol: String,
        title: String,
        detail: String,
        action: Selector,
        customSymbol: String? = nil,
        weight: NSFont.Weight = .light
    ) -> ToolbarIconButton {
        let btn = ToolbarIconButton(frame: NSRect(x: 0, y: 0, width: 38, height: 38))
        btn.isBordered = false
        btn.title = ""
        btn.hoverTitle = title
        btn.hoverDetail = detail
        btn.onHoverChange = { [weak self] button, entered, t, d in
            if entered {
                self?.tooltipController.buttonDidEnter(button, title: t, detail: d)
            } else {
                self?.tooltipController.buttonDidExit(button)
            }
        }
        btn.target = self
        btn.action = action
        btn.wantsLayer = true
        btn.layer?.cornerRadius = 8

        let chosen = customSymbol.flatMap { NSImage(systemSymbolName: $0, accessibilityDescription: title) }
            ?? NSImage(systemSymbolName: symbol, accessibilityDescription: title)
        if let img = chosen {
            let cfg = NSImage.SymbolConfiguration(pointSize: 18, weight: weight)
            btn.image = img.withSymbolConfiguration(cfg)
        }
        btn.contentTintColor = iconNormalColor
        btn.translatesAutoresizingMaskIntoConstraints = false
        NSLayoutConstraint.activate([
            btn.widthAnchor.constraint(equalToConstant: 38),
            btn.heightAnchor.constraint(equalToConstant: 38)
        ])
        return btn
    }

    private func makeDivider() -> NSView {
        let v = NSView()
        v.wantsLayer = true
        v.layer?.backgroundColor = NSColor(calibratedWhite: 0.0, alpha: 0.10).cgColor
        v.translatesAutoresizingMaskIntoConstraints = false
        NSLayoutConstraint.activate([
            v.widthAnchor.constraint(equalToConstant: 1),
            v.heightAnchor.constraint(equalToConstant: 22)
        ])
        return v
    }

    private func makeLineOrientationImage(_ orientation: LineOrientation, color: NSColor) -> NSImage {
        let size = NSSize(width: 18, height: 18)
        let img = NSImage(size: size, flipped: false) { _ in
            let path = NSBezierPath()
            path.lineWidth = 1.9
            path.lineCapStyle = .round
            switch orientation {
            case .horizontal:
                path.move(to: NSPoint(x: 3, y: 9))
                path.line(to: NSPoint(x: 15, y: 9))
            case .vertical:
                path.move(to: NSPoint(x: 9, y: 3))
                path.line(to: NSPoint(x: 9, y: 15))
            case .free:
                path.move(to: NSPoint(x: 4, y: 4))
                path.line(to: NSPoint(x: 14, y: 14))
            case .polyline:
                path.lineJoinStyle = .round
                path.move(to: NSPoint(x: 3, y: 5))
                path.line(to: NSPoint(x: 7.5, y: 13))
                path.line(to: NSPoint(x: 11, y: 6.5))
                path.line(to: NSPoint(x: 15, y: 13.5))
            }
            color.setStroke()
            path.stroke()
            return true
        }
        return img
    }

    private func makeCircleImage(diameter: CGFloat, color: NSColor) -> NSImage {
        let img = NSImage(size: NSSize(width: diameter, height: diameter))
        img.lockFocus()
        color.setFill()
        NSBezierPath(ovalIn: NSRect(x: 0, y: 0, width: diameter, height: diameter)).fill()
        img.unlockFocus()
        return img
    }

    private func makeGIFBadgeImage() -> NSImage {
        let size = NSSize(width: 24, height: 17)
        let img = NSImage(size: size, flipped: false) { rect in
            let box = rect.insetBy(dx: 1.0, dy: 1.0)
            let path = NSBezierPath(roundedRect: box, xRadius: 3.5, yRadius: 3.5)
            path.lineWidth = 1.35
            NSColor.black.setStroke()
            path.stroke()

            let attrs: [NSAttributedString.Key: Any] = [
                .font: NSFont.systemFont(ofSize: 8.5, weight: .bold),
                .foregroundColor: NSColor.black
            ]
            let str = "GIF" as NSString
            let sz = str.size(withAttributes: attrs)
            let pt = NSPoint(x: (rect.width - sz.width) * 0.5, y: (rect.height - sz.height) * 0.5 + 0.2)
            str.draw(at: pt, withAttributes: attrs)
            return true
        }
        img.isTemplate = true
        return img
    }

    private func tagForTool(_ tool: AnnotationTool) -> Int {
        switch tool {
        case .none: return 0
        case .rectangle: return 1
        case .ellipse: return 2
        case .arrow: return 3
        case .brush: return 4
        case .mosaic: return 5
        case .solidMask: return 6
        case .text: return 7
        case .line: return 8
        case .emoji: return 9
        }
    }

    private func toolForTag(_ tag: Int) -> AnnotationTool {
        switch tag {
        case 1: return .rectangle
        case 2: return .ellipse
        case 3: return .arrow
        case 4: return .brush
        case 5: return .mosaic
        case 6: return .solidMask
        case 7: return .text
        case 8: return .line
        case 9: return .emoji
        default: return .none
        }
    }

    @objc private func toolButtonClicked(_ sender: NSButton) {
        selectTool(toolForTag(sender.tag))
    }

    @objc private func lineOrientationClicked(_ sender: NSButton) {
        let orientation: LineOrientation
        switch sender.tag {
        case 0: orientation = .horizontal
        case 1: orientation = .vertical
        case 2: orientation = .free
        default: orientation = .polyline
        }
        selectLineOrientation(orientation)
    }

    @objc private func sizeClicked(_ sender: NSButton) {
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

    @objc private func colorClicked(_ sender: NSButton) {
        guard sender.tag >= 0, sender.tag < AnnotationStyle.palette.count else { return }
        style.color = AnnotationStyle.palette[sender.tag]
        refreshStyleSelection()
        delegate?.toolbarDidUpdateStyle(style)
    }

    @objc private func dragToggleClicked() {
        let next = !isAnnotationDragEnabled
        setAnnotationDragEnabled(next)
        delegate?.toolbarDidToggleAnnotationDrag(next)
    }

    @objc private func watermarkEditClicked() {
        guard isWatermarkEditAvailable else { return }
        let next = !isWatermarkEditEnabled
        setWatermarkEditEnabled(next)
        delegate?.toolbarDidToggleWatermarkEdit(next)
    }

    @objc private func recordVideoMenuClicked() {
        tooltipController.cancelAndHide()
        let menu = NSMenu(title: "录制视频")
        menu.appearance = WeSnapTheme.lightAppearance

        let defaultAudio = AppSettings.shared.recordSystemAudio
        let mp4Silent = NSMenuItem(title: defaultAudio ? "录制 MP4 视频（静音）" : "录制 MP4 视频（静音 · 默认）", action: #selector(startMP4SilentRecording), keyEquivalent: "")
        mp4Silent.target = self
        menu.addItem(mp4Silent)

        let mp4Audio = NSMenuItem(title: defaultAudio ? "录制 MP4 视频（含系统音频 · 默认）" : "录制 MP4 视频（含系统音频）", action: #selector(startMP4AudioRecording), keyEquivalent: "")
        mp4Audio.target = self
        menu.addItem(mp4Audio)

        let origin = NSPoint(x: 0, y: recordVideoButton.bounds.height + 4)
        menu.popUp(positioning: nil, at: origin, in: recordVideoButton)
    }

    @objc private func startGIFRecording() {
        tooltipController.cancelAndHide()
        delegate?.toolbarDidStartRecording(format: .gif, captureAudio: false)
    }
    @objc private func startMP4SilentRecording() { delegate?.toolbarDidStartRecording(format: .mp4, captureAudio: false) }
    @objc private func startMP4AudioRecording() { delegate?.toolbarDidStartRecording(format: .mp4, captureAudio: true) }

    @objc private func undoClicked() { delegate?.toolbarDidTapUndo() }
    @objc private func redoClicked() { delegate?.toolbarDidTapRedo() }
    @objc private func ocrClicked() { delegate?.toolbarDidTapOCR() }
    @objc private func pinClicked() { delegate?.toolbarDidTapPin() }
    @objc private func saveClicked() { delegate?.toolbarDidTapSave() }
    @objc private func cancelClicked() { delegate?.toolbarDidTapCancel() }
    @objc private func doneClicked() { delegate?.toolbarDidTapDone() }
    @objc private func openSettingsClicked() {
        tooltipController.cancelAndHide()
        delegate?.toolbarDidTapOpenSettings()
    }
}
