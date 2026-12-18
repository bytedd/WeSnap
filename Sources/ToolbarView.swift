import Cocoa

protocol ToolbarViewDelegate: AnyObject {
    func toolbarDidSelectTool(_ tool: AnnotationTool)
    func toolbarDidUpdateStyle(_ style: AnnotationStyle)
    func toolbarDidTapUndo()
    func toolbarDidTapRedo()
    func toolbarDidTapOCR()
    func toolbarDidTapPin()
    func toolbarDidTapSave()
    func toolbarDidTapCancel()
    func toolbarDidTapDone()
}

/// Hoverable icon button matching macOS WeChat's clean light toolbar feel.
private final class ToolbarIconButton: NSButton {
    var isToolActive: Bool = false { didSet { refreshBackground() } }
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
    }

    override func mouseExited(with event: NSEvent) {
        isHovered = false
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

    private(set) var activeTool: AnnotationTool = .none
    private(set) var style: AnnotationStyle = .default

    private let mainBar = NSView()
    private let styleBar = NSView()

    private var toolButtons: [AnnotationTool: ToolbarIconButton] = [:]
    private var sizeButtons: [NSButton] = []
    private var colorButtons: [NSButton] = []
    private var styleDivider: NSView!
    private var undoButton: ToolbarIconButton!
    private var redoButton: ToolbarIconButton!

    private let weChatGreen = WeSnapTheme.green
    private let cancelRed = WeSnapTheme.cancelRed
    private let iconNormalColor = WeSnapTheme.iconNormal

    private let mainHeight: CGFloat = 50
    private let styleHeight: CGFloat = 44
    private let gap: CGFloat = 8

    var showsStyleBar: Bool { activeTool != .none }

    var preferredSize: NSSize {
        let width: CGFloat = 612
        let height = showsStyleBar ? (mainHeight + gap + styleHeight) : mainHeight
        return NSSize(width: width, height: height)
    }

    override init(frame frameRect: NSRect) {
        super.init(frame: frameRect)
        appearance = WeSnapTheme.lightAppearance
        wantsLayer = true
        setupMainBar()
        setupStyleBar()
        layoutBars(styleBarBelow: true)
    }

    required init?(coder: NSCoder) { fatalError() }

    private func applyCardStyle(to view: NSView) {
        WeSnapTheme.applyFloatingCardStyle(to: view)
    }

    private func setupMainBar() {
        applyCardStyle(to: mainBar)
        addSubview(mainBar)

        let stack = NSStackView()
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

        // Annotation tools (matching WeChat macOS order & crisp light-stroke icons)
        let tools: [(AnnotationTool, String, String)] = [
            (.rectangle, "rectangle", "矩形"),
            (.ellipse, "circle", "椭圆"),
            (.arrow, "arrow.up.right", "箭头"),
            (.brush, "pencil", "画笔"),
            (.mosaic, "checkerboard.rectangle", "马赛克"),
            (.text, "t.square", "文字")
        ]

        for (tool, symbol, tip) in tools {
            let btn = makeIconButton(symbol: symbol, tooltip: tip, action: #selector(toolButtonClicked(_:)))
            btn.tag = tagForTool(tool)
            toolButtons[tool] = btn
            stack.addArrangedSubview(btn)
        }

        stack.addArrangedSubview(makeDivider())

        // Utility tools: OCR, Undo, Redo, Save, Pin
        stack.addArrangedSubview(makeIconButton(symbol: "text.viewfinder", tooltip: "提取文字 (OCR)", action: #selector(ocrClicked)))

        stack.addArrangedSubview(makeDivider())

        undoButton = makeIconButton(symbol: "arrow.uturn.backward", tooltip: "撤销", action: #selector(undoClicked))
        redoButton = makeIconButton(symbol: "arrow.uturn.forward", tooltip: "重做", action: #selector(redoClicked))
        undoButton.isEnabled = false
        redoButton.isEnabled = false
        undoButton.alphaValue = 0.32
        redoButton.alphaValue = 0.32
        stack.addArrangedSubview(undoButton)
        stack.addArrangedSubview(redoButton)

        stack.addArrangedSubview(makeIconButton(symbol: "square.and.arrow.down", tooltip: "保存", action: #selector(saveClicked)))
        stack.addArrangedSubview(makeIconButton(symbol: "pin", tooltip: "贴图置顶", action: #selector(pinClicked)))

        stack.addArrangedSubview(makeDivider())

        // Cancel (soft coral red X) & Done (WeChat green checkmark)
        let cancelBtn = makeIconButton(symbol: "xmark", tooltip: "取消", action: #selector(cancelClicked), weight: .regular)
        cancelBtn.contentTintColor = cancelRed
        stack.addArrangedSubview(cancelBtn)

        let doneBtn = makeIconButton(symbol: "checkmark", tooltip: "完成并复制", action: #selector(doneClicked), weight: .semibold)
        doneBtn.contentTintColor = weChatGreen
        stack.addArrangedSubview(doneBtn)
    }

    private func setupStyleBar() {
        applyCardStyle(to: styleBar)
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

    func layoutBars(styleBarBelow: Bool) {
        let totalW = preferredSize.width
        let styleW: CGFloat = (activeTool == .mosaic) ? 132 : 336
        if showsStyleBar {
            styleBar.isHidden = false
            if styleBarBelow {
                mainBar.frame = NSRect(x: 0, y: styleHeight + gap, width: totalW, height: mainHeight)
                styleBar.frame = NSRect(x: 0, y: 0, width: styleW, height: styleHeight)
            } else {
                mainBar.frame = NSRect(x: 0, y: 0, width: totalW, height: mainHeight)
                styleBar.frame = NSRect(x: 0, y: mainHeight + gap, width: styleW, height: styleHeight)
            }
        } else {
            styleBar.isHidden = true
            mainBar.frame = NSRect(x: 0, y: 0, width: totalW, height: mainHeight)
        }
    }

    func setUndoRedoEnabled(canUndo: Bool, canRedo: Bool) {
        undoButton.isEnabled = canUndo
        redoButton.isEnabled = canRedo
        undoButton.alphaValue = canUndo ? 1.0 : 0.32
        redoButton.alphaValue = canRedo ? 1.0 : 0.32
    }

    func selectTool(_ tool: AnnotationTool) {
        activeTool = (activeTool == tool) ? .none : tool
        refreshToolButtons()
        refreshStyleSelection()
        delegate?.toolbarDidSelectTool(activeTool)
    }

    private func refreshToolButtons() {
        for (tool, btn) in toolButtons {
            let isSelected = (tool == activeTool)
            btn.isToolActive = isSelected
            btn.contentTintColor = isSelected ? weChatGreen : iconNormalColor
        }
    }

    private func refreshStyleSelection() {
        let selectedSizeIdx: Int
        if activeTool == .text {
            selectedSizeIdx = AnnotationStyle.fontSizes.firstIndex(of: style.fontSize) ?? 1
        } else if activeTool == .mosaic {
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
        tooltip: String,
        action: Selector,
        customSymbol: String? = nil,
        weight: NSFont.Weight = .light
    ) -> ToolbarIconButton {
        let btn = ToolbarIconButton(frame: NSRect(x: 0, y: 0, width: 38, height: 38))
        btn.isBordered = false
        btn.title = ""
        btn.toolTip = tooltip
        btn.target = self
        btn.action = action
        btn.wantsLayer = true
        btn.layer?.cornerRadius = 8

        let chosen = customSymbol.flatMap { NSImage(systemSymbolName: $0, accessibilityDescription: tooltip) }
            ?? NSImage(systemSymbolName: symbol, accessibilityDescription: tooltip)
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

    private func makeCircleImage(diameter: CGFloat, color: NSColor) -> NSImage {
        let img = NSImage(size: NSSize(width: diameter, height: diameter))
        img.lockFocus()
        color.setFill()
        NSBezierPath(ovalIn: NSRect(x: 0, y: 0, width: diameter, height: diameter)).fill()
        img.unlockFocus()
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
        case .text: return 6
        }
    }

    private func toolForTag(_ tag: Int) -> AnnotationTool {
        switch tag {
        case 1: return .rectangle
        case 2: return .ellipse
        case 3: return .arrow
        case 4: return .brush
        case 5: return .mosaic
        case 6: return .text
        default: return .none
        }
    }

    @objc private func toolButtonClicked(_ sender: NSButton) {
        selectTool(toolForTag(sender.tag))
    }

    @objc private func sizeClicked(_ sender: NSButton) {
        let idx = max(0, min(2, sender.tag))
        if activeTool == .text {
            style.fontSize = AnnotationStyle.fontSizes[idx]
        } else if activeTool == .mosaic {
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

    @objc private func undoClicked() { delegate?.toolbarDidTapUndo() }
    @objc private func redoClicked() { delegate?.toolbarDidTapRedo() }
    @objc private func ocrClicked() { delegate?.toolbarDidTapOCR() }
    @objc private func pinClicked() { delegate?.toolbarDidTapPin() }
    @objc private func saveClicked() { delegate?.toolbarDidTapSave() }
    @objc private func cancelClicked() { delegate?.toolbarDidTapCancel() }
    @objc private func doneClicked() { delegate?.toolbarDidTapDone() }
}
